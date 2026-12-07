-- Generic SPI master for the RV64G core (Phase 11).
--
-- Panel / peripheral-agnostic full-duplex SPI master: SPI mode 0 (CPOL=0,
-- CPHA=0), MSB first, 8-bit frames. One component drives both Phase 11's
-- SSD1306-class OLED (Digilent PmodOLED: CS / MOSI / SCLK / D-C / RES, write
-- only) and the Digilent Pmod MicroSD (CS / MOSI / MISO / SCLK), because both
-- are SPI peripherals. The runtime clock divider covers the SD card's slow
-- identification clock (<= 400 kHz) as well as the OLED's fast clock (<= 10 MHz);
-- CS_HOLD covers the SD card's multi-byte transactions (CS asserted across a
-- command + response + data block) as well as the OLED's per-byte framing.
--
-- MMIO map (proposed region 0x40007000, 256-byte window):
--   +0x00  CTRL    (write)  b0 EN, b1 DC level (SSD1306 D/C: 1=data, 0=cmd),
--                                 b2 CS_HOLD (1 = CS stays asserted across bytes),
--                                 b3 RES_N level (active-low reset output)
--   +0x04  STATUS  (read)   b0 BUSY, b1 DONE (sticky until the next TX),
--                                 b2 RX_VALID (a byte was received)
--   +0x08  TXDATA  (write)  write a byte (bits 7:0) to start a transfer
--   +0x0C  RXDATA  (read)   last received byte (bits 7:0); reading clears RX_VALID
--   +0x10  DIV     (write)  SCLK half-period in core clocks (bits 7:0).
--                                 0 = use the CLK_DIV generic default.
--
-- Bus protocol: same as the UART / GPIO controllers (re / we / wdata / rdata /
-- ready; one-cycle registered read). Register offsets are multiples of 4 so the
-- fabric's byte-lane shift (addr(2 downto 0)) lines up.
--
-- SPI mode 0 timing: SCLK idles low; the slave samples MOSI on the rising edge;
-- the master changes MOSI on the falling edge; MISO is sampled on the rising
-- edge. CS asserts before the first rising edge and (in per-byte mode) deasserts
-- after the last falling edge, with a half-period of CS hold after the final
-- edge. In CS_HOLD mode CS stays low whenever EN=1.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity spi_master is
    generic (
        CLK_DIV : integer := 24    -- default SCLK half-period = CLK_DIV + 1 core clocks
    );                                  -- 50 MHz / (2*25) = 1 MHz SCLK
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        -- MMIO slave (matches the UART / GPIO bus protocol)
        addr      : in  std_logic_vector(31 downto 0);
        re        : in  std_logic;
        we        : in  std_logic;
        wdata     : in  std_logic_vector(63 downto 0);
        rdata     : out std_logic_vector(63 downto 0);
        ready     : out std_logic;
        -- SPI pins
        sclk      : out std_logic;    -- serial clock (mode 0: idles low)
        mosi      : out std_logic;    -- master out, slave in
        miso      : in  std_logic;    -- master in, slave out (tied '0' for the write-only OLED)
        cs_n      : out std_logic;    -- chip select, active low
        dc        : out std_logic;    -- SSD1306 D/C: 1 = data, 0 = command
        res_n     : out std_logic     -- SSD1306 RES, active low (tie high if unused)
    );
end entity spi_master;

architecture rtl of spi_master is

    constant HALF_DFLT : integer := CLK_DIV + 1;   -- default half-period (core clocks)

    signal ctrl_en       : std_logic := '0';
    signal ctrl_dc       : std_logic := '0';
    signal ctrl_cs_hold  : std_logic := '0';
    signal ctrl_res_n    : std_logic := '1';

    signal div_reg       : integer range 0 to 255 := 0;
    signal half_per      : integer range 1 to 256;

    signal tx_byte       : std_logic_vector(7 downto 0) := (others => '0');
    signal rx_byte       : std_logic_vector(7 downto 0) := (others => '0');
    signal bit_idx       : integer range 0 to 7 := 0;
    signal cnt           : integer range 0 to 65535 := 0;

    type fsm_state is (SPI_IDLE, SPI_SETUP, SPI_HIGH, SPI_END);
    signal fsm : fsm_state := SPI_IDLE;

    signal busy      : std_logic := '0';
    signal done      : std_logic := '0';
    signal rx_valid  : std_logic := '0';

    signal sclk_i    : std_logic := '0';
    signal mosi_i    : std_logic := '0';

    signal ctrl_sel, status_sel, tx_sel, rx_sel, div_sel : std_logic;

begin

    half_per <= div_reg + 1 when div_reg /= 0 else HALF_DFLT;

    -- Address decode (offsets within the 256-byte region)
    ctrl_sel   <= '1' when (addr(7 downto 0) = x"00") else '0';
    status_sel <= '1' when (addr(7 downto 0) = x"04") else '0';
    tx_sel     <= '1' when (addr(7 downto 0) = x"08") else '0';
    rx_sel     <= '1' when (addr(7 downto 0) = x"0C") else '0';
    div_sel    <= '1' when (addr(7 downto 0) = x"10") else '0';

    -- SPI pins: SCLK / MOSI are registered by the FSM; CS, D/C and RES_N follow
    -- the control bits (CS also follows the FSM so it frames each transfer).
    sclk  <= sclk_i;
    mosi  <= mosi_i;
    cs_n  <= '0' when (fsm /= SPI_IDLE) or (ctrl_cs_hold = '1' and ctrl_en = '1') else '1';
    dc    <= ctrl_dc;
    res_n <= ctrl_res_n;

    -- ---------------------------------------------------------------
    -- Write port + SPI FSM (single clocked process)
    -- ---------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                ctrl_en      <= '0';
                ctrl_dc      <= '0';
                ctrl_cs_hold <= '0';
                ctrl_res_n   <= '1';
                div_reg      <= 0;
                tx_byte      <= (others => '0');
                rx_byte      <= (others => '0');
                bit_idx      <= 0;
                cnt          <= 0;
                fsm          <= SPI_IDLE;
                busy         <= '0';
                done         <= '0';
                rx_valid     <= '0';
                sclk_i       <= '0';
                mosi_i       <= '0';
            else
                -- RXDATA read consumes RX_VALID
                if re = '1' and rx_sel = '1' then
                    rx_valid <= '0';
                end if;

                -- Write port
                if we = '1' then
                    if ctrl_sel = '1' then
                        ctrl_en      <= wdata(0);
                        ctrl_dc      <= wdata(1);
                        ctrl_cs_hold <= wdata(2);
                        ctrl_res_n   <= wdata(3);
                    elsif tx_sel = '1' then
                        if ctrl_en = '1' and busy = '0' then
                            tx_byte <= wdata(7 downto 0);
                            -- the FSM (same process, SPI_IDLE below) starts on the
                            -- same write, so no separate start pulse is needed
                        end if;
                    elsif div_sel = '1' then
                        div_reg <= to_integer(unsigned(wdata(7 downto 0)));
                    end if;
                end if;

                -- SPI state machine
                case fsm is
                    when SPI_IDLE =>
                        sclk_i <= '0';
                        if we = '1' and tx_sel = '1' and ctrl_en = '1' and busy = '0' then
                            busy    <= '1';
                            done    <= '0';
                            bit_idx <= 0;
                            cnt     <= 0;
                            fsm     <= SPI_SETUP;
                        end if;

                    when SPI_SETUP =>
                        -- SCLK low: set up MOSI for the current bit (MSB first)
                        sclk_i <= '0';
                        mosi_i <= tx_byte(7 - bit_idx);
                        cnt    <= cnt + 1;
                        if cnt = half_per - 1 then
                            sclk_i <= '1';                       -- rising edge
                            rx_byte(7 - bit_idx) <= miso;        -- sample MISO
                            cnt    <= 0;
                            fsm    <= SPI_HIGH;
                        end if;

                    when SPI_HIGH =>
                        -- SCLK high: slave samples MOSI here; MISO already stable
                        sclk_i <= '1';
                        cnt    <= cnt + 1;
                        if cnt = half_per - 1 then
                            sclk_i <= '0';                       -- falling edge
                            cnt    <= 0;
                            if bit_idx = 7 then
                                fsm <= SPI_END;
                            else
                                bit_idx <= bit_idx + 1;
                                fsm     <= SPI_SETUP;
                            end if;
                        end if;

                    when SPI_END =>
                        -- CS hold after the last falling edge, then release
                        sclk_i <= '0';
                        cnt    <= cnt + 1;
                        if cnt = half_per - 1 then
                            done     <= '1';
                            rx_valid <= '1';
                            busy     <= '0';
                            cnt      <= 0;
                            fsm      <= SPI_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- ---------------------------------------------------------------
    -- Read port: one-cycle registered read (matches UART / GPIO)
    -- ---------------------------------------------------------------
    process(clk)
        variable status_val : integer range 0 to 7 := 0;
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                ready <= '0';
                rdata <= (others => '0');
            else
                ready <= '0';
                if we = '1' then
                    ready <= '1';  -- write consumed this cycle
                elsif re = '1' then
                    ready <= '1';
                    case addr(7 downto 0) is
                        when x"04" =>  -- STATUS
                            status_val := 0;
                            if busy = '1' then status_val := status_val + 1; end if;
                            if done = '1' then status_val := status_val + 2; end if;
                            if rx_valid = '1' then status_val := status_val + 4; end if;
                            rdata <= std_logic_vector(to_unsigned(status_val, 64));
                        when x"0C" =>  -- RXDATA
                            rdata <= std_logic_vector(to_unsigned(to_integer(unsigned(rx_byte)), 64));
                        when others =>
                            rdata <= (others => '0');
                        end case;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
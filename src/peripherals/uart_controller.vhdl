-- UART controller (115200 8N1, 100 MHz fabric clock) for the RV64G core.
--
-- MMIO map (region 0x40000000):
--   +0x00  TXDATA  (write, bit 7:0) — write a byte to start TX
--   +0x04  RXDATA  (read,  bit 7:0) — read the last received byte (sticky)
--   +0x08  STATUS  (read)           — b0 TX ready, b1 RX valid, b2 RX overrun
--   +0x0C  CTRL    (reserved, read-write-0)
--
-- Bus protocol (matches memory_interface):
--   re = '1' -> present registered read data; ready = '1' next cycle
--   we = '1' -> write a register; ready = '1' next cycle

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity uart_controller is
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        addr      : in  std_logic_vector(31 downto 0);
        re        : in  std_logic;
        we        : in  std_logic;
        wdata     : in  std_logic_vector(63 downto 0);
        rdata     : out std_logic_vector(63 downto 0);
        ready     : out std_logic;
        tx_pin    : out std_logic;
        rx_pin    : in  std_logic
    );
end entity uart_controller;

architecture rtl of uart_controller is

    constant BAUD_CYCLES : integer := 434;  -- 50 MHz / 115200 ≈ 434

    -- TX FSM
    type tx_fsm_state is (TX_IDLE, TX_START, TX_DATA, TX_STOP);
    signal tx_fsm : tx_fsm_state := TX_IDLE;
    signal tx_byte  : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_idx   : integer range 0 to 7 := 0;
    signal tx_count : integer range 0 to BAUD_CYCLES-1 := 0;

    -- RX FSM
    type rx_fsm_state is (RX_IDLE, RX_START, RX_DATA, RX_STOP);
    signal rx_fsm : rx_fsm_state := RX_IDLE;
    signal rx_byte  : std_logic_vector(7 downto 0) := (others => '0');
    signal rx_idx   : integer range 0 to 7 := 0;
    signal rx_count : integer range 0 to BAUD_CYCLES-1 := 0;

    signal tx_ready     : std_logic := '1';
    signal rx_valid     : std_logic := '0';
    signal rx_overrun   : std_logic := '0';
    signal rx_byte_out  : std_logic_vector(7 downto 0) := (others => '0');

    signal txd     : std_logic := '1';

    -- MMIO decode
    signal rx_sel  : std_logic;
    signal tx_sel  : std_logic;
    signal status_sel : std_logic;

begin

    -- Address decode (offset within the region is 0..0xFF)
    tx_sel     <= '1' when (addr(7 downto 0) = x"00") else '0';
    rx_sel     <= '1' when (addr(7 downto 0) = x"04") else '0';
    status_sel <= '1' when (addr(7 downto 0) = x"08") else '0';

    -- write port (TXDATA)
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                tx_fsm    <= TX_IDLE;
                txd          <= '1';
                tx_ready     <= '1';
                rx_valid     <= '0';
                rx_overrun   <= '0';
                rx_byte_out  <= (others => '0');
                rx_fsm     <= RX_IDLE;
                tx_count     <= 0;
                rx_count     <= 0;
                tx_idx       <= 0;
                rx_idx       <= 0;
                rx_byte      <= (others => '0');
            else
                -- sticky-clear: RXDATA read consumes the byte
                if re = '1' and rx_sel = '1' then
                    rx_valid    <= '0';
                    rx_byte_out <= (others => '0');
                    rx_overrun  <= '0';
                end if;

                -- writes
                if we = '1' and tx_sel = '1' then
                    if tx_ready = '1' then
                        tx_byte  <= wdata(7 downto 0);
                        tx_fsm <= TX_START;
                        tx_ready <= '0';
                    end if;
                end if;

                -- TX state machine
                case tx_fsm is
                    when TX_IDLE =>
                        txd <= '1';
                    when TX_START =>
                        txd <= '0';
                        if tx_count = BAUD_CYCLES - 1 then
                            tx_count <= 0;
                            tx_fsm <= TX_DATA;
                            tx_idx   <= 0;
                        else
                            tx_count <= tx_count + 1;
                        end if;
                    when TX_DATA =>
                        txd <= tx_byte(tx_idx);
                        if tx_count = BAUD_CYCLES - 1 then
                            tx_count <= 0;
                            if tx_idx = 7 then
                                tx_fsm <= TX_STOP;
                            else
                                tx_idx <= tx_idx + 1;
                            end if;
                        else
                            tx_count <= tx_count + 1;
                        end if;
                    when TX_STOP =>
                        txd <= '1';
                        if tx_count = BAUD_CYCLES - 1 then
                            tx_count <= 0;
                            tx_fsm <= TX_IDLE;
                            tx_ready <= '1';
                        else
                            tx_count <= tx_count + 1;
                        end if;
                end case;

                -- RX state machine
                case rx_fsm is
                    when RX_IDLE =>
                        if rx_pin = '0' then
                            rx_fsm <= RX_START;
                            rx_count <= 0;
                        end if;
                    when RX_START =>
                        if rx_count = BAUD_CYCLES/2 - 1 then
                            if rx_pin = '0' then
                                rx_fsm <= RX_DATA;
                                rx_count <= 0;
                                rx_idx   <= 0;
                            else
                                rx_fsm <= RX_IDLE;
                            end if;
                        else
                            rx_count <= rx_count + 1;
                        end if;
                    when RX_DATA =>
                        if rx_count = BAUD_CYCLES - 1 then
                            rx_count <= 0;
                            rx_byte(rx_idx) <= rx_pin;
                            if rx_idx = 7 then
                                rx_fsm <= RX_STOP;
                            else
                                rx_idx <= rx_idx + 1;
                            end if;
                        else
                            rx_count <= rx_count + 1;
                        end if;
                    when RX_STOP =>
                        if rx_count = BAUD_CYCLES - 1 then
                            rx_count <= 0;
                            -- validate stop bit
                            if rx_pin = '1' then
                                -- overrun: a previous byte was still unread
                                if rx_valid = '1' then
                                    rx_overrun <= '1';
                                end if;
                                rx_valid <= '1';
                                rx_byte_out <= rx_byte;
                            end if;
                            rx_fsm <= RX_IDLE;
                        else
                            rx_count <= rx_count + 1;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- read port: 1-cycle registered read
    process(clk)
        variable status_val : integer := 0;
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                ready <= '0';
                rdata <= (others => '0');
            else
                ready <= '0';
                if we = '1' then
                    ready <= '1';  -- write consumed this cycle (TX latched in main process)
                elsif re = '1' then
                    ready <= '1';
                    if status_sel = '1' then
                        status_val := 0;
                        if tx_ready = '1' then status_val := status_val + 1; end if;
                        if rx_valid = '1' then status_val := status_val + 2; end if;
                        if rx_overrun = '1' then status_val := status_val + 4; end if;
                        rdata <= std_logic_vector(to_unsigned(status_val, 64));
                    elsif rx_sel = '1' then
                        rdata <= std_logic_vector(to_unsigned(to_integer(unsigned(rx_byte_out)), 64));
                    else
                        rdata <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- expose TX pin (always driven high when idle)
    tx_pin <= txd;

end architecture rtl;

-- XADC controller for the RV64G core.
--
-- Instantiates the Xilinx UNISIM XADC primitive (no vendor wizard required)
-- and wires the ARTY A7 ChipKit analog headers (VAUXP/VAUXN) through it.
--
-- The XADC is configured at boot in DEFAULT sequencer mode, continuously
-- sampling the on-chip sensors (temp/VCCINT/VCCAUX/VCCBRAM) and the nine
-- ARTY A7 aux channels (0, 4, 5, 6, 7, 12, 13, 14, 15). The CPU picks a
-- channel to read via the CTRL MMIO write, and results are captured from
-- DO via DRDY using a small FIFO.
--
-- MMIO map (region 0x40004000):
--   +0x00  DATA (read)   — FIFO pop; returns bits[16:0] = {sample[11:0], channel[4:0]}
--   +0x04  STATUS (read) — bits[4:0] = fifo count, bit5 = busy, bit6 = alarm, bit7 = ready
--   +0x08  CTRL (write)  — bit0 = start sampling, bits[6:1] = ADC channel (0-31)
--
-- ADC channel select encoding (bits[6:1] of CTRL):
--   0     = Temperature (status 0x00)
--   1     = VCCINT       (status 0x01)
--   2     = VCCAUX       (status 0x02)
--   3     = VP/VN        (status 0x03)
--   6     = VCCBRAM      (status 0x06)
--   16..31 = aux channels 0..15 (status 0x10 + channel - 16)
--
-- Bus protocol: same 1-cycle registered read as the rest of the fabric.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library unisim;
use unisim.vcomponents.all;

entity xadc_controller is
    port (
        clk      : in  std_logic;
        rst_n    : in  std_logic;
        addr     : in  std_logic_vector(31 downto 0);
        re       : in  std_logic;
        we       : in  std_logic;
        wdata    : in  std_logic_vector(63 downto 0);
        rdata    : out std_logic_vector(63 downto 0);
        ready    : out std_logic;
        -- analog inputs (driven by the top level from the ARTY A7 headers)
        vaux0_p  : in  std_logic;
        vaux0_n  : in  std_logic;
        vaux4_p  : in  std_logic;
        vaux4_n  : in  std_logic;
        vaux5_p  : in  std_logic;
        vaux5_n  : in  std_logic;
        vaux6_p  : in  std_logic;
        vaux6_n  : in  std_logic;
        vaux7_p  : in  std_logic;
        vaux7_n  : in  std_logic;
        vaux12_p : in  std_logic;
        vaux12_n : in  std_logic;
        vaux13_p : in  std_logic;
        vaux13_n : in  std_logic;
        vaux14_p : in  std_logic;
        vaux14_n : in  std_logic;
        vaux15_p : in  std_logic;
        vaux15_n : in  std_logic
    );
end entity xadc_controller;

architecture rtl of xadc_controller is

    constant FIFO_DEPTH : natural := 16;

    type fifo_t is array (0 to FIFO_DEPTH-1) of std_logic_vector(16 downto 0);

    type xadc_state_t is (S_IDLE, S_DEN_PULSE, S_WAIT_DRDY);

    -- XADC internals
    signal drp_den, drp_we : std_logic := '0';
    signal drp_addr  : std_logic_vector(6 downto 0) := (others => '0');
    signal drp_do    : std_logic_vector(15 downto 0);
    signal drp_drdy  : std_logic;
    signal xadc_busy  : std_logic;
    signal xadc_alarm : std_logic;
    signal xadc_alm8  : std_logic_vector(7 downto 0);

    signal fifo_head  : natural range 0 to FIFO_DEPTH-1 := 0;
    signal fifo_tail  : natural range 0 to FIFO_DEPTH-1 := 0;
    signal fifo_count : integer range 0 to FIFO_DEPTH := 0;
    signal fifo       : fifo_t := (others => (others => '0'));

    signal state      : xadc_state_t := S_IDLE;
    signal last_chan  : integer range 0 to 31 := 0;

    -- MMIO address decode
    signal ctrl_sel  : std_logic;
    signal count_sel : std_logic;
    signal data_sel  : std_logic;

    -- channel -> status address function
    function status_addr(channel : integer) return std_logic_vector is
    begin
        if channel < 16 then
            -- on-chip sensors and reserved/VP-VN channel
            if channel = 0 then return "0000000";       -- temperature
            elsif channel = 1 then return "0000001";    -- VCCINT
            elsif channel = 2 then return "0000010";    -- VCCAUX
            elsif channel = 3 then return "0000011";    -- VP/VN
            elsif channel = 6 then return "0000110";    -- VCCBRAM
            else return "0000000";                      -- invalid -> temperature
            end if;
        else
            return std_logic_vector(to_unsigned(channel, 7));
        end if;
    end function status_addr;

begin

    -- Address decode
    ctrl_sel  <= '1' when (addr(7 downto 0) = x"08") else '0';
    count_sel <= '1' when (addr(7 downto 0) = x"04") else '0';
    data_sel  <= '1' when (addr(7 downto 0) = x"00") else '0';

    -- -------------------------------------------------------------------
    -- XADC instantiation (UNISIM primitive, no wizard required).
    --
    -- Configuration: DEFAULT sequencer mode (bits 15:12 = "0000").
    -- INIT_40: continuous, unipolar, no external mux, 16-sample averaging
    -- INIT_41: disable all alarms (bits 0-3 = '1', bits 8-11 = '1'),
    --          enable calibration corrections (bits 4-7 = '1')
    -- INIT_42: ADCCLK ratio = 7
    -- INIT_48: enable temperature(8) + VCCINT(9) + VCCAUX(10) + VCCBRAM(14)
    -- INIT_49: enable aux 0, 4, 5, 6, 7, 12, 13, 14, 15
    -- -------------------------------------------------------------------
    u_xadc : XADC
        generic map (
            INIT_40 => X"1000",
            INIT_41 => X"0FFF",
            INIT_42 => X"0700",
            INIT_48 => X"4700",
            INIT_49 => X"F0F1",
            INIT_50 => X"0000",
            INIT_51 => X"0000",
            INIT_52 => X"0000",
            INIT_53 => X"0000",
            INIT_54 => X"0000",
            INIT_55 => X"0000",
            INIT_56 => X"0000",
            INIT_57 => X"0000",
            INIT_58 => X"0000",
            INIT_59 => X"0000",
            INIT_5A => X"0000",
            INIT_5B => X"0000",
            INIT_5C => X"0000",
            INIT_5D => X"0000",
            INIT_5E => X"0000",
            INIT_5F => X"0000"
        )
        port map (
            CONVST       => '0',
            CONVSTCLK    => '0',
            DADDR        => drp_addr,
            DCLK         => clk,
            DEN          => drp_den,
            DI           => (others => '0'),
            DO           => drp_do,
            DRDY         => drp_drdy,
            DWE          => drp_we,
            RESET        => '0',
            VAUXN(15)    => vaux15_n,
            VAUXN(14)    => vaux14_n,
            VAUXN(13)    => vaux13_n,
            VAUXN(12)    => vaux12_n,
            VAUXN(11)    => '0',
            VAUXN(10)    => '0',
            VAUXN(9)     => '0',
            VAUXN(8)     => '0',
            VAUXN(7)     => vaux7_n,
            VAUXN(6)     => vaux6_n,
            VAUXN(5)     => vaux5_n,
            VAUXN(4)     => vaux4_n,
            VAUXN(3)     => '0',
            VAUXN(2)     => '0',
            VAUXN(1)     => '0',
            VAUXN(0)     => vaux0_n,
            VAUXP(15)    => vaux15_p,
            VAUXP(14)    => vaux14_p,
            VAUXP(13)    => vaux13_p,
            VAUXP(12)    => vaux12_p,
            VAUXP(11)    => '0',
            VAUXP(10)    => '0',
            VAUXP(9)     => '0',
            VAUXP(8)     => '0',
            VAUXP(7)     => vaux7_p,
            VAUXP(6)     => vaux6_p,
            VAUXP(5)     => vaux5_p,
            VAUXP(4)     => vaux4_p,
            VAUXP(3)     => '0',
            VAUXP(2)     => '0',
            VAUXP(1)     => '0',
            VAUXP(0)     => vaux0_p,
            VN           => '0',
            VP           => '0',
            ALM          => xadc_alm8,
            BUSY         => xadc_busy,
            CHANNEL      => open,
            EOC          => open,
            EOS          => open,
            JTAGBUSY     => open,
            JTAGLOCKED   => open,
            JTAGMODIFIED => open,
            MUXADDR      => open,
            OT           => open
        );

    -- -------------------------------------------------------------------
    -- Sampling / capture FSM.
    --
    -- IDLE -> DEN_PULSE: CTRL write sets DEN for one clock and DADDR to
    --                  the selected status register.
    -- DEN_PULSE -> WAIT_DRDY: DEN de-asserted (one clock).
    -- WAIT_DRDY: wait for DRDY='1'; latch DO; push to FIFO; back to IDLE.
    -- -------------------------------------------------------------------
    process(clk)
        variable new_head  : natural;
        variable new_tail  : natural;
        variable new_count : integer;
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                state      <= S_IDLE;
                drp_den    <= '0';
                drp_we     <= '0';
                drp_addr   <= (others => '0');
                last_chan  <= 0;
                fifo_count <= 0;
                fifo_head  <= 0;
                fifo_tail  <= 0;
                fifo       <= (others => (others => '0'));
            else
                new_head  := fifo_head;
                new_tail  := fifo_tail;
                new_count := fifo_count;

                -- FIFO pop on DATA read
                if re = '1' and data_sel = '1' and fifo_count > 0 then
                    new_head  := (fifo_head + 1) mod FIFO_DEPTH;
                    new_count := fifo_count - 1;
                end if;

                case state is
                    when S_IDLE =>
                        if we = '1' and ctrl_sel = '1' and wdata(0) = '1' then
                            last_chan <= to_integer(unsigned(wdata(6 downto 1)));
                            drp_addr  <= status_addr(to_integer(unsigned(wdata(6 downto 1))));
                            drp_den   <= '1';
                            state     <= S_DEN_PULSE;
                        end if;
                    when S_DEN_PULSE =>
                        drp_den <= '0';
                        state   <= S_WAIT_DRDY;
                    when S_WAIT_DRDY =>
                        if drp_drdy = '1' then
                            -- latch the 12-bit sample (top 12 bits of DO)
                            -- and push {sample, channel} onto the FIFO
                            if new_count < FIFO_DEPTH then
                                fifo(fifo_tail) <=
                                    std_logic_vector(drp_do(15 downto 4)) &
                                    std_logic_vector(to_unsigned(last_chan, 5))
                                ;
                                new_tail  := (fifo_tail + 1) mod FIFO_DEPTH;
                                new_count := new_count + 1;
                            end if;
                            state <= S_IDLE;
                        end if;
                end case;

                fifo_head  <= new_head;
                fifo_tail  <= new_tail;
                fifo_count <= new_count;
            end if;
        end if;
    end process;

    -- -------------------------------------------------------------------
    -- Read port: 1-cycle registered read.
    -- -------------------------------------------------------------------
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
                    ready <= '1';  -- write consumed this cycle
                elsif re = '1' then
                    ready <= '1';
                    if count_sel = '1' then
                        -- STATUS: bits[4:0]=fifo count, bit5=busy, bit6=alarm, bit7=ready
                        status_val := fifo_count;
                        if xadc_busy = '1' then status_val := status_val + 32; end if;
                        if xadc_alarm = '1' then status_val := status_val + 64; end if;
                        if fifo_count > 0 then status_val := status_val + 128; end if;
                        rdata <= std_logic_vector(to_unsigned(status_val, 64));
                    elsif data_sel = '1' then
                        -- DATA pop (bits[16:5]=sample, bits[4:0]=channel)
                        if fifo_count > 0 then
                            rdata <= std_logic_vector(to_unsigned(to_integer(unsigned(fifo(fifo_head))), 64));
                        else
                            rdata <= (others => '0');
                        end if;
                    else
                        rdata <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

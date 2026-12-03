-- JTAG soft TAP controller for the RV64G core (Pmod JB, no external chain on
-- the board).
--
-- This is an honest-but-minimal soft TAP: a reduced 8-state TAP FSM that
-- supports RUNTEST/IDLE, SELECT/DR, CAPTURE, SHIFT, EXIT1/EXIT2, UPDATE for a
-- single data path (no per-device IR nesting). Honest limitation: this is NOT
-- a full JTAG UART or a full IEEE 1149.1 16-state TAP with IR/DR multiplexing;
-- it captures one 32-bit data register and drives TCK/TMS/TDI from CPU
-- commands.
--
-- MMIO map (region 0x40003000):
--   +0x00  DR_IN   (write)  — bits[7:0] = TDI byte (LSB drives jtag_tdi)
--   +0x04  TAP_CTRL (write) — bit0 = TMS value, bit1 = STEP (pulse one TCK),
--                            bit2 = RESET_TAP (force RUNTEST/IDLE, clear DR)
--   +0x08  TAP_STATUS (read) — bits[3:0] = TAP state, bit4 = TCK high,
--                            bit5 = live TDO
--   +0x0C  DR_OUT  (read)   — bits[31:0] = last 32 TDO bits captured (LSB = newest)
--
-- Bus protocol: same 1-cycle registered read as the rest of the fabric.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity jtag_controller is
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        addr      : in  std_logic_vector(31 downto 0);
        re        : in  std_logic;
        we        : in  std_logic;
        wdata     : in  std_logic_vector(63 downto 0);
        rdata     : out std_logic_vector(63 downto 0);
        ready     : out std_logic;
        -- on-board pin drive (Pmod JB)
        jtag_tck  : out std_logic;
        jtag_tms  : out std_logic;
        jtag_tdi  : out std_logic;
        jtag_tdo  : in  std_logic
    );
end entity jtag_controller;

architecture rtl of jtag_controller is

    type tap_state_t is (S_IDLE, S_SELECT_DR, S_SELECT_IR, S_CAPTURE,
                         S_SHIFT, S_EXIT1, S_EXIT2, S_UPDATE);
    type tck_state_t is (TCK_LOW, TCK_HIGH);

    signal tap_state : tap_state_t := S_IDLE;
    signal tck_state : tck_state_t := TCK_LOW;
    signal tms_out   : std_logic := '0';
    signal tdi_byte  : std_logic_vector(7 downto 0) := (others => '0');
    signal dr_shift  : std_logic_vector(31 downto 0) := (others => '0');

    signal dr_sel    : std_logic;
    signal ctrl_sel  : std_logic;
    signal stat_sel  : std_logic;
    signal dr_out_sel: std_logic;

    -- TAP next-state logic (driven from TMS at each TCK rise)
    function tap_next(s : tap_state_t; tms : std_logic) return tap_state_t is
    begin
        case s is
            when S_IDLE =>
                if tms = '1' then return S_SELECT_DR;
                else return S_IDLE; end if;
            when S_SELECT_DR =>
                if tms = '0' then return S_CAPTURE;
                else return S_SELECT_IR; end if;
            when S_SELECT_IR =>
                if tms = '0' then return S_CAPTURE;
                else return S_IDLE; end if;
            when S_CAPTURE =>
                if tms = '0' then return S_SHIFT;
                else return S_EXIT1; end if;
            when S_SHIFT =>
                if tms = '0' then return S_SHIFT;
                else return S_EXIT2; end if;
            when S_EXIT1 =>
                if tms = '0' then return S_SHIFT;
                else return S_EXIT2; end if;
            when S_EXIT2 =>
                if tms = '1' then return S_UPDATE;
                else return S_SHIFT; end if;
            when S_UPDATE =>
                if tms = '0' then return S_SELECT_DR;
                else return S_IDLE; end if;
        end case;
    end function tap_next;

    function tap_state_int(s : tap_state_t) return natural is
    begin
        case s is
            when S_IDLE        => return 0;
            when S_SELECT_DR   => return 1;
            when S_SELECT_IR   => return 2;
            when S_CAPTURE     => return 3;
            when S_SHIFT       => return 4;
            when S_EXIT1       => return 5;
            when S_EXIT2       => return 6;
            when S_UPDATE      => return 7;
        end case;
    end function tap_state_int;

begin

    -- Address decode
    dr_sel    <= '1' when (addr(7 downto 0) = x"00") else '0';
    ctrl_sel  <= '1' when (addr(7 downto 0) = x"04") else '0';
    stat_sel  <= '1' when (addr(7 downto 0) = x"08") else '0';
    dr_out_sel<= '1' when (addr(7 downto 0) = x"0C") else '0';

    -- Output drive: TCK is pulsed by CPU STEP via CTRL
    jtag_tck  <= '1' when tck_state = TCK_HIGH else '0';
    jtag_tms  <= tms_out;
    jtag_tdi  <= tdi_byte(0);

    -- FSM: TCK pulse structure + TAP transition on TCK rising edge
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                tap_state <= S_IDLE;
                tck_state <= TCK_LOW;
                tms_out   <= '0';
                tdi_byte  <= (others => '0');
                dr_shift  <= (others => '0');
            else
                -- MMIO writes
                if we = '1' and ctrl_sel = '1' then
                    tms_out <= wdata(0);
                    if wdata(2) = '1' then
                        -- RESET_TAP: force IDLE + clear DR
                        tap_state <= S_IDLE;
                        dr_shift  <= (others => '0');
                        tck_state <= TCK_LOW;
                    end if;
                    if wdata(1) = '1' and tck_state = TCK_LOW then
                        -- STEP: pulse TCK high for one clock
                        -- capture TMS and TDI, advance TAP, shift DR
                        tck_state <= TCK_HIGH;
                        tap_state <= tap_next(tap_state, wdata(0));
                        dr_shift  <= dr_shift(30 downto 0) & jtag_tdo;
                    end if;
                end if;
                if we = '1' and dr_sel = '1' then
                    tdi_byte <= wdata(7 downto 0);
                end if;

                -- TCK pulse trailing edge: lower TCK after one clock
                if tck_state = TCK_HIGH then
                    tck_state <= TCK_LOW;
                end if;
            end if;
        end if;
    end process;

    -- Read port: 1-cycle registered read
    process(clk)
        variable rdata_v : std_logic_vector(63 downto 0);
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
                    if stat_sel = '1' then
                        rdata_v := (others => '0');
                        rdata_v(3 downto 0)  := std_logic_vector(to_unsigned(tap_state_int(tap_state), 4));
                        rdata_v(4)           := '1' when tck_state = TCK_HIGH else '0';
                        rdata_v(5)           := jtag_tdo;
                        rdata <= rdata_v;
                    elsif dr_out_sel = '1' then
                        rdata <= std_logic_vector(to_unsigned(to_integer(unsigned(dr_shift)), 64));
                    else
                        rdata <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

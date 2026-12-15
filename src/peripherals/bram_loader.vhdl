-- BRAM loader over the USER2 boundary-scan chain (host-driven, no CPU).
--
-- Part of the GDB-over-JTAG path (see doc/planning.md, Phase 13):
--   GDB (riscv64-elf-gdb)  ->  host shim (prog/gdb_loader.py)  ->  OpenOCD
--   ->  USER2 scan chain (this module)  ->  async FIFO  ->  core-domain FSM
--   ->  memory.vhdl write  ->  optional reset pulse ->  re-run loaded code
--
-- Chain protocol (host-paced, 32-bit words, MSB-first per Xilinx convention):
--   word[31:28]  opcode: 0x1 = write cell, 0x2 = reset  (0x0 = ignored)
--   word[27:16]  cell address (12 bits, 0..4095)         (op 1 only)
--   word[15:0]   reserved (must be 0)
--   data words   two 32-bit words follow the write header:
--                  word A = cell data[63:32]
--                  word B = cell data[31:0]
--   reset word   a single 32-bit word with opcode 2 (no data words follow)
--
-- The chain is flushed one word at a time (a completed word is pushed into
-- the FIFO on the first shift of the NEXT word, which is why the host sends
-- one dummy word after the reset word). The core-domain FSM pops the FIFO
-- and commits the memory write immediately (byte_en = 0xFF, no offset).
--
-- Reset window: pulses `reset_pulse` for RESTART_CYCLES of core clock, during
-- which the caller holds rst_n low (the CPU and peripheral fabric reset).
-- The memory contents (BRAM array) persist across reset, so the loaded
-- program survives.
-- NOTE (A4 wiring discipline): rst_n in THIS entity must be the btn-debounced
-- reset only (NOT the reset_pulse OR'd in at the top level). The loader's own
-- reset window would otherwise clear its FSM + reset counter every cycle and
-- never complete. The async FIFO read side must see the same btn reset, not
-- the window, or it would re-sync its read pointer to a stale head after the
-- window. The top level ORs `reset_pulse` into the rst_n it feeds the CPU
-- and memory only.
--
-- FSM pop discipline: fifo_rd_en is COMBINATIONAL (gated on non-empty +
-- no-reset-window + out-of-reset), so the FSM consumes exactly the head word
-- the FIFO pops at this edge. A registered pop would drift by one word and
-- misalign the header/hi/lo assembly (the draft originally shipped this bug;
-- fixed 2026-12-15).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity bram_loader is
    generic (
        RESTART_CYCLES : integer := 1000   -- ~20 us at 50 MHz
    );
    port (
        clk        : in  std_logic;                    -- core_clk (50 MHz)
        rst_n      : in  std_logic;                    -- btn-debounced reset only (NOT the loader's own pulse)
        we         : out std_logic;                    -- single-cycle write pulse to memory
        addr       : out std_logic_vector(31 downto 0);
        wdata      : out std_logic_vector(63 downto 0);
        byte_en    : out std_logic_vector(7 downto 0);
        reset_pulse : out std_logic                    -- asserted for RESTART_CYCLES
    );
end entity bram_loader;

architecture rtl of bram_loader is

    -- Xilinx BSCANE2 primitive (Verilog model from the Vivado install)
    component BSCANE2
        generic (
            JTAG_CHAIN  : integer := 1;
            DISABLE_JTAG : string := "FALSE"
        );
        port (
            CAPTURE : out std_logic;
            DRCK    : out std_logic;
            RESET   : out std_logic;
            RUNTEST : out std_logic;
            SEL     : out std_logic;
            SHIFT   : out std_logic;
            TCK     : out std_logic;
            TDI     : out std_logic;
            TMS     : out std_logic;
            UPDATE  : out std_logic;
            TDO     : in  std_logic
        );
    end component;

    component async_fifo is
        generic (
            WIDTH : natural := 8;
            DEPTH : natural := 2048
        );
        port (
            wr_clk   : in  std_logic;
            wr_rst_n : in  std_logic;
            wr_en    : in  std_logic;
            wr_data  : in  std_logic_vector(WIDTH-1 downto 0);
            wr_full  : out std_logic;
            wr_empty : out std_logic;
            rd_clk   : in  std_logic;
            rd_rst_n : in  std_logic;
            rd_en    : in  std_logic;
            rd_data  : out std_logic_vector(WIDTH-1 downto 0);
            rd_empty : out std_logic
        );
    end component;

    signal sel_s   : std_logic := '0';
    signal shift_s : std_logic := '0';
    signal drck_s  : std_logic := '0';
    signal tdi_s   : std_logic := '0';

    -- JTAG-domain chain accumulator (shift on the 32nd shift of each word)
    signal scan     : std_logic_vector(31 downto 0) := (others => '0');
    signal shift_cnt : unsigned(5 downto 0) := (others => '0');
    signal push_en_r  : std_logic := '0';
    signal push_data_r : std_logic_vector(31 downto 0) := (others => '0');

    -- FIFO bridge between the JTAG domain and the core domain
    signal fifo_wr_en   : std_logic := '0';
    signal fifo_wr_data : std_logic_vector(31 downto 0) := (others => '0');
    signal fifo_wr_full : std_logic;
    signal fifo_wr_empty : std_logic;
    signal fifo_rd_en   : std_logic := '0';
    signal fifo_rd_data : std_logic_vector(31 downto 0);
    signal fifo_rd_empty : std_logic;

    -- core-domain state
    type fsm_state_t is (IDLE, WAIT_HI, WAIT_LO);
    signal state          : fsm_state_t := IDLE;
    signal addr_reg       : std_logic_vector(31 downto 0) := (others => '0');
    signal hi_reg         : std_logic_vector(31 downto 0) := (others => '0');
    signal lo_reg         : std_logic_vector(31 downto 0) := (others => '0');
    signal reset_cnt      : unsigned(15 downto 0) := (others => '0');
    signal out_we         : std_logic := '0';
    signal out_reset      : std_logic := '0';

begin

    -- ---------------------------------------------------------------
    -- USER2 chain (BSCANE2)
    -- ---------------------------------------------------------------
    bscane2_inst : BSCANE2
        generic map (JTAG_CHAIN => 2)
        port map (
            CAPTURE => open,
            DRCK    => drck_s,
            RESET   => open,
            RUNTEST => open,
            SEL     => sel_s,
            SHIFT   => shift_s,
            TCK     => open,
            TDI     => tdi_s,
            TMS     => open,
            UPDATE  => open,
            TDO     => scan(0)
        );

    -- Shift gated to the SHIFT state only (DRCK pulses with TCK during
    -- SHIFT/CAPTURE and stays high in rest states -- see fabric_jtag).
    -- The completed word is pushed into the FIFO on the first shift of the
    -- NEXT word (see the tail-flush note in the header comment).
    process(drck_s)
        variable new_scan : std_logic_vector(31 downto 0);
    begin
        if rising_edge(drck_s) then
            if sel_s = '1' and shift_s = '1' then
                new_scan := tdi_s & scan(31 downto 1);
                scan <= new_scan;
                if shift_cnt == 31 then
                    -- 32nd bit of this word just shifted in: hold the
                    -- completed word for the FIFO write (fires on the next shift)
                    push_data_r <= new_scan;
                    push_en_r   <= '1';
                    shift_cnt  <= (others => '0');
                else
                    if shift_cnt == 0 then
                        push_en_r <= '0';
                    end if;
                    shift_cnt <= shift_cnt + 1;
                end if;
            end if;
        end if;
    end process;

    -- FIFO write side (JTAG domain, 1-cycle hold on SHIFT)
    fifo_wr_en   <= push_en_r and (sel_s = '1' and shift_s = '1');
    fifo_wr_data <= push_data_r;

    u_fifo : entity work.async_fifo
        generic map (
            WIDTH => 32,
            DEPTH => 16
        )
        port map (
            wr_clk   => drck_s,
            wr_rst_n => '1',
            wr_en    => fifo_wr_en,
            wr_data  => fifo_wr_data,
            wr_full  => fifo_wr_full,
            wr_empty => fifo_wr_empty,
            rd_clk   => clk,
            rd_rst_n => rst_n,
            rd_en    => fifo_rd_en,
            rd_data  => fifo_rd_data,
            rd_empty => fifo_rd_empty
        );

    -- ---------------------------------------------------------------
    -- Core-domain FSM: pop each word, commit memory writes, pulse reset.
    -- The current head is processed in the same cycle it is popped (no lag),
    -- so each FIFO word is consumed exactly once and no pending registers are
    -- needed. `we_pulse` is assigned exactly once per cycle (default '0',
    -- then '1' when a cell completes) and consumed by memory.vhdl in the next
    -- cycle. All signal reads/writes in this FSM are on the register-visible
    -- values, so the one-cycle `we` pulse lines up with `addr`/`wdata`.
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                state      <= IDLE;
                addr_reg   <= (others => '0');
                hi_reg     <= (others => '0');
                lo_reg     <= (others => '0');
                reset_cnt  <= (others => '0');
                out_we     <= '0';
                out_reset  <= '0';
            else
                -- reset window: hold the pulse, hold the write side, stop popping
                if reset_cnt > 0 then
                    out_reset  <= '1';
                    reset_cnt  <= reset_cnt - 1;
                    out_we     <= '0';
                else
                    out_reset  <= '0';

                    -- process the current head in-cycle
                    if fifo_rd_empty = '0' then
                        out_we     <= '0';
                        case state is
                            when IDLE =>
                                case to_integer(unsigned(fifo_rd_data(31 downto 28))) is
                                    when 1 =>
                                        -- write header: cell index in [27:16] (12 bits)
                                        addr_reg <= std_logic_vector(to_unsigned(
                                            to_integer(unsigned(fifo_rd_data(27 downto 16))) * 8, 32));
                                        state    <= WAIT_HI;
                                    when 2 =>
                                        -- reset word: pulse the reset window
                                        reset_cnt <= to_unsigned(RESTART_CYCLES, 16);
                                    when others =>
                                        null;  -- dummy / reserved: ignore
                                end case;
                            when WAIT_HI =>
                                hi_reg <= fifo_rd_data;
                                state  <= WAIT_LO;
                            when WAIT_LO =>
                                lo_reg <= fifo_rd_data;
                                out_we <= '1';
                                state  <= IDLE;
                        end case;
                    else
                        out_we     <= '0';
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- Pop combinationally whenever data is present and no reset window is
    -- open (and the core is out of reset), so the FSM consumes exactly the
    -- same head word the FIFO pops at this edge -- a registered pop signal
    -- would drift by one word and misalign the header/hi/lo assembly.
    fifo_rd_en <= '1' when (rst_n = '1' and reset_cnt = 0
                           and fifo_rd_empty = '0') else '0';

    we    <= out_we;
    addr  <= addr_reg;
    wdata <= hi_reg & lo_reg;
    byte_en <= x"FF";
    reset_pulse <= out_reset;

end architecture rtl;

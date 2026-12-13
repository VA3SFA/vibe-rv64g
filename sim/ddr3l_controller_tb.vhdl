-- Self-checking DDR3L controller testbench (Phase 7).
-- Verifies:
--   1. Reset / idle PHY hygiene (all command lines HIGH, DQS idle, no request -> ready low)
--   2. Arbitration: the lowest-id hart wins; a non-winning hart gets bus_ready = '0'
--   3. WRITE burst (ROW=0, BANK=0, DATA=0xDEADBEEFDEADBEEF) observed by the
--      behavioral SDRAM model in this testbench (sampling DQ during DQS windows)
--   4. READ burst (behavioral SDRAM model drives DQ back) and readback check
--      bus_rdata == previously written data; error flag stays low
-- Ends with "DDR3L TB: PASS" (note) or "DDR3L TB: FAIL" (failure).
--
-- Honest scope: this models ONE 16-bit column burst of 64 bits at (bank 0, row 0)
-- behind the 256-byte MMIO window. DQS is used as the window marker (per-word
-- pulse); the DUT toggles DQS each column window.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ddr3l_controller_tb is
end entity ddr3l_controller_tb;

architecture tb of ddr3l_controller_tb is

    component ddr3l_controller
        port (
            clk         : in  std_logic;
            rst_n       : in  std_logic;
            hart_id     : in  std_logic_vector(3 downto 0);
            hart_ready  : in  std_logic;
            hart_busy   : in  std_logic;
            bus_addr    : in  std_logic_vector(31 downto 0);
            bus_wdata   : in  std_logic_vector(63 downto 0);
            bus_we      : in  std_logic;
            bus_re      : in  std_logic;
            bus_rdata   : out std_logic_vector(63 downto 0);
            bus_ready   : out std_logic;
            dq          : inout std_logic_vector(15 downto 0);
            dqs_p       : out std_logic;
            dqs_n       : out std_logic;
            dm          : out std_logic;
            odt         : out std_logic;
            ras_n       : out std_logic;
            cas_n       : out std_logic;
            we_n        : out std_logic;
            ba          : out std_logic_vector(2 downto 0);
            a           : out std_logic_vector(13 downto 0)
        );
    end component;

    -- Test clocks / resets
    signal clk_s     : std_logic := '0';
    signal rst_n_s   : std_logic := '0';

    -- Multi-core request signals (single presentation, like the fabric)
    signal hart_id_s     : std_logic_vector(3 downto 0) := "0000";
    signal hart_ready_s  : std_logic := '0';
    signal hart_busy_s   : std_logic := '0';

    -- System bus
    signal bus_addr_s : std_logic_vector(31 downto 0) := (others => '0');
    signal bus_wdata_s: std_logic_vector(63 downto 0) := (others => '0');
    signal bus_we_s   : std_logic := '0';
    signal bus_re_s   : std_logic := '0';
    signal bus_rdata_s: std_logic_vector(63 downto 0) := (others => '0');
    signal bus_ready_s: std_logic := '0';

    -- PHY signals
    signal dq_s       : std_logic_vector(15 downto 0) := (others => 'Z');
    signal dqs_p_s    : std_logic := '0';
    signal dqs_n_s    : std_logic := '1';
    signal dm_s       : std_logic := '0';
    signal odt_s      : std_logic := '0';
    signal ras_n_s    : std_logic := '1';
    signal cas_n_s    : std_logic := '1';
    signal we_n_s     : std_logic := '1';
    signal ba_s       : std_logic_vector(2 downto 0) := (others => '0');
    signal a_s        : std_logic_vector(13 downto 0) := (others => '0');

    -- Behavioral SDRAM model (TB-side only; models what the SDRAM would do)
    signal model_data  : std_logic_vector(63 downto 0) := (others => '0');
    signal model_valid : std_logic := '0';
    signal model_col   : integer range 0 to 3 := 0;

begin

    DUT : ddr3l_controller
        port map (
            clk         => clk_s,
            rst_n       => rst_n_s,
            hart_id     => hart_id_s,
            hart_ready  => hart_ready_s,
            hart_busy   => hart_busy_s,
            bus_addr    => bus_addr_s,
            bus_wdata   => bus_wdata_s,
            bus_we      => bus_we_s,
            bus_re      => bus_re_s,
            bus_rdata   => bus_rdata_s,
            bus_ready   => bus_ready_s,
            dq          => dq_s,
            dqs_p       => dqs_p_s,
            dqs_n       => dqs_n_s,
            dm          => dm_s,
            odt         => odt_s,
            ras_n       => ras_n_s,
            cas_n       => cas_n_s,
            we_n        => we_n_s,
            ba          => ba_s,
            a           => a_s
        );

    -- 50 MHz core clock, like the board (10 ns half period)
    CLK_GEN : process
    begin
        clk_s <= '0';
        wait for 10 ns;
        clk_s <= '1';
        wait for 10 ns;
    end process CLK_GEN;

    -- ---- Behavioral SDRAM model (single process, single drivers) -------------
    -- Watches DQS windows. In the WRITE phase (we_n = '0') the DUT drives DQ;
    -- we sample the 16-bit word into model_data. In the READ phase (we_n = '1',
    -- cas_n = '0') we hold DQ driven with the recorded word until DQS falls.
    SDRAM_MODEL : process
        variable idx : integer;
        variable w   : std_logic_vector(15 downto 0);
    begin
        wait until rising_edge(dqs_p_s);
        if we_n_s = '0' and cas_n_s = '0' then
            wait for 2 ns;
            idx := model_col;
            w := dq_s;
            model_data(63 - 16*idx downto 48 - 16*idx) <= w;
            if idx = 3 then
                model_valid <= '1';
                model_col <= 0;
            else
                model_col <= idx + 1;
            end if;
        elsif we_n_s = '1' and cas_n_s = '0' then
            idx := model_col;
            w := model_data(63 - 16*idx downto 48 - 16*idx);
            dq_s <= w;
            wait until falling_edge(dqs_p_s);
            dq_s <= (others => 'Z');
            if idx = 3 then
                model_col <= 0;
            else
                model_col <= idx + 1;
            end if;
        end if;
    end process SDRAM_MODEL;

    -- ---- Stimulus ----------------------------------------------------------
    STIMULUS : process
        variable write_done : boolean;
        variable read_done  : boolean;
        variable poll_count : integer;
        variable error_flag : std_logic;
    begin
        -- 1. Reset
        hart_id_s    <= "0000";
        hart_ready_s <= '0';
        hart_busy_s  <= '0';
        rst_n_s      <= '0';
        wait for 100 ns;
        rst_n_s      <= '1';
        wait for 100 ns;

        -- 2. Reset/idle sanity: PHY lines idle, no request -> ready low
        if ras_n_s = '0' or cas_n_s = '0' or we_n_s = '0' then
            report "DDR3L TB: FAIL: a command line is asserted after reset" severity failure;
        end if;
        if dqs_p_s = '1' or dm_s = '1' or odt_s = '1' then
            report "DDR3L TB: FAIL: DQS/DM/ODT not idle after reset" severity failure;
        end if;
        if bus_ready_s = '1' then
            report "DDR3L TB: FAIL: bus_ready asserted with no hart request" severity failure;
        end if;

        -- 3. Arbitration sanity: hart 0 pins the winner; hart 1 is rejected
        hart_id_s    <= "0000";
        hart_ready_s <= '1';
        hart_busy_s  <= '0';
        wait for 40 ns;
        hart_id_s    <= "0001";
        bus_addr_s   <= x"40008001";
        bus_wdata_s  <= x"0000000000000001";
        bus_we_s     <= '1';
        bus_re_s     <= '0';
        wait for 50 ns;
        if bus_ready_s = '1' then
            report "DDR3L TB: FAIL: non-winning hart 1 was accepted (bus_ready high)" severity failure;
        end if;
        bus_we_s <= '0';
        hart_id_s <= "0000";
        wait for 40 ns;

        -- 4. Write ROW=0
        bus_addr_s  <= x"40008001";
        bus_wdata_s <= x"0000000000000000";
        bus_we_s    <= '1';
        bus_re_s    <= '0';
        wait until bus_ready_s = '1';
        bus_we_s <= '0';

        -- Write BANK=0
        bus_addr_s  <= x"40008003";
        bus_wdata_s <= x"0000000000000000";
        bus_we_s    <= '1';
        wait until bus_ready_s = '1';
        bus_we_s <= '0';

        -- Write DATA = 0xDEADBEEFDEADBEEF
        bus_addr_s  <= x"40008004";
        bus_wdata_s <= x"DEADBEEFDEADBEEF";
        bus_we_s    <= '1';
        wait until bus_ready_s = '1';
        bus_we_s <= '0';

        -- 5. CMD = WRITE (0x02)
        bus_addr_s  <= x"40008000";
        bus_wdata_s <= x"0000000000000002";
        bus_we_s    <= '1';
        bus_re_s    <= '0';
        wait until bus_ready_s = '1';
        bus_we_s <= '0';

        -- 6. Wait for write burst completion
        write_done := false;
        poll_count := 0;
        while not write_done and poll_count < 300 loop
            bus_addr_s <= x"40008010";
            bus_re_s   <= '1';
            bus_we_s   <= '0';
            wait until bus_ready_s = '1';
            bus_re_s <= '0';
            poll_count := poll_count + 1;
            wait for 30 ns;
            if bus_rdata_s(1) = '1' then
                write_done := true;
            end if;
        end loop;

        if not write_done then
            report "DDR3L TB: FAIL: WRITE burst never completed" severity failure;
        end if;

        -- 7. Check the behavioral SDRAM model recorded the written data
        wait for 50 ns;
        if model_valid = '0' then
            report "DDR3L TB: FAIL: behavioral SDRAM model saw no write data" severity failure;
        end if;
        if model_data /= x"DEADBEEFDEADBEEF" then
            report "DDR3L TB: FAIL: behavioral model mismatch (written=0xDEADBEEFDEADBEEF)"
                severity failure;
        end if;

        -- 8. CMD = READ (0x03)
        bus_addr_s  <= x"40008000";
        bus_wdata_s <= x"0000000000000003";
        bus_we_s    <= '1';
        bus_re_s    <= '0';
        wait until bus_ready_s = '1';
        bus_we_s <= '0';

        -- 9. Wait for read burst completion
        read_done := false;
        poll_count := 0;
        while not read_done and poll_count < 300 loop
            bus_addr_s <= x"40008010";
            bus_re_s   <= '1';
            bus_we_s   <= '0';
            wait until bus_ready_s = '1';
            bus_re_s <= '0';
            poll_count := poll_count + 1;
            wait for 30 ns;
            if bus_rdata_s(1) = '1' then
                read_done := true;
            end if;
        end loop;

        if not read_done then
            report "DDR3L TB: FAIL: READ burst never completed" severity failure;
        end if;

        -- 10. Check the error flag (b2) is clear after the read
        bus_addr_s <= x"40008010";
        bus_re_s   <= '1';
        wait until bus_ready_s = '1';
        bus_re_s <= '0';
        wait for 30 ns;
        if bus_rdata_s(2) = '1' then
            report "DDR3L TB: FAIL: controller reported an error flag after READ" severity failure;
        end if;

        -- 11. Read DATA register and verify the readback
        bus_addr_s <= x"40008004";
        bus_re_s   <= '1';
        bus_we_s   <= '0';
        wait until bus_ready_s = '1';
        bus_re_s <= '0';
        wait for 30 ns;

        if bus_rdata_s = x"DEADBEEFDEADBEEF" then
            report "DDR3L TB: PASS" severity note;
        else
            report "DDR3L TB: FAIL: readback mismatch (expected 0xDEADBEEFDEADBEEF)"
                severity failure;
        end if;

        hart_ready_s <= '0';
        bus_we_s <= '0';
        bus_re_s <= '0';
        wait for 50 ns;
        wait;
    end process STIMULUS;

end architecture tb;

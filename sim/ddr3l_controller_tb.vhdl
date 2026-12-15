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
--
-- Robustness: every `wait until` in this testbench is bounded (1 ms ceiling);
-- the stimulus always reaches the end and sets sim_done, which stops the clock
-- and the model, so xsim always terminates.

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

    -- Termination / bookkeeping
    signal sim_done  : std_logic := '0';
    signal failures : integer := 0;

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

    -- 50 MHz core clock, like the board (10 ns half period). Stops when the
    -- testbench sets sim_done, so xsim always terminates.
    CLK_GEN : process
    begin
        while sim_done = '0' loop
            clk_s <= '0';
            wait for 10 ns;
            clk_s <= '1';
            wait for 10 ns;
        end loop;
        clk_s <= '0';
        wait;
    end process CLK_GEN;

    -- ---- Behavioral SDRAM model (single process, single drivers) -------------
    -- Watches DQS windows. In the WRITE phase (we_n = '0') the DUT drives DQ;
    -- we sample the 16-bit word into model_data. In the READ phase (we_n = '1',
    -- cas_n = '0') we hold DQ driven with the recorded word until DQS falls.
    -- All waits are bounded (1 ms ceiling) and the process exits on sim_done.
    SDRAM_MODEL : process
        variable idx  : integer;
        variable w    : std_logic_vector(15 downto 0);
        variable prev : std_logic := '0';
        variable tr   : integer;
    begin
        loop
            exit when sim_done = '1';

            -- bounded wait for the next rising edge of DQS-P (1 ms ceiling)
            tr := 0;
            loop
                exit when sim_done = '1';
                wait for 5 ns;
                if dqs_p_s = '1' and prev = '0' then
                    exit;                          -- rising edge caught
                end if;
                prev := dqs_p_s;
                tr := tr + 1;
                exit when tr >= 200000;            -- 1 ms timeout: stay idle
            end loop;

            if sim_done = '1' then
                exit;
            end if;
            if not (dqs_p_s = '1' and prev = '0') then
                -- no edge within timeout: stay idle, do not consume the window
                next;
            end if;
            prev := '1';

            if we_n_s = '0' and cas_n_s = '0' then
                -- WRITE window: DUT drives DQ, we sample it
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
                -- READ window: drive DQ back with the recorded word
                idx := model_col;
                w := model_data(63 - 16*idx downto 48 - 16*idx);
                dq_s <= w;
                -- bounded wait for the falling edge of DQS-P (1 ms ceiling)
                tr := 0;
                wait for 5 ns;
                loop
                    exit when sim_done = '1';
                    exit when dqs_p_s = '0';
                    wait for 5 ns;
                    tr := tr + 1;
                    exit when tr >= 200000;        -- 1 ms timeout
                end loop;
                dq_s <= (others => 'Z');
                if idx = 3 then
                    model_col <= 0;
                else
                    model_col <= idx + 1;
                end if;
            end if;
        end loop;
        dq_s <= (others => 'Z');
        wait;
    end process SDRAM_MODEL;

    -- ---- Stimulus ----------------------------------------------------------
    STIMULUS : process
        variable write_done   : boolean;
        variable read_done    : boolean;
        variable write_started: boolean;
        variable read_started : boolean;
        variable poll_count   : integer;
        variable v            : std_logic_vector(63 downto 0);

        -- Edge-aligned bus write: the DUT samples we/addr/wdata on the edge
        -- AFTER we go high, so the handshake is exactly one cycle. Drives
        -- we for one cycle and clears it after the next edge.
        procedure bus_write(a : std_logic_vector(31 downto 0);
                            d : std_logic_vector(63 downto 0)) is
        begin
            wait until rising_edge(clk_s);
            bus_we_s <= '1'; bus_re_s <= '0'; bus_addr_s <= a; bus_wdata_s <= d;
            wait until rising_edge(clk_s);
            bus_we_s <= '0';
            wait until rising_edge(clk_s);
        end procedure;

        -- Edge-aligned bus read: re sampled on the edge after it goes high;
        -- returns the registered value one edge after re falls.
        procedure bus_read(a : std_logic_vector(31 downto 0);
                           value : out std_logic_vector(63 downto 0)) is
        begin
            wait until rising_edge(clk_s);
            bus_re_s <= '1'; bus_we_s <= '0'; bus_addr_s <= a;
            wait until rising_edge(clk_s);
            bus_re_s <= '0';
            wait until rising_edge(clk_s);
            value := bus_rdata_s;
        end procedure;

        -- record one check result; PASS reports OK, FAIL reports + counts it
        procedure check(cond : boolean; msg : string) is
        begin
            if cond then
                report "OK  " & msg severity note;
            else
                failures <= failures + 1;
                report "DDR3L TB: FAIL: " & msg severity failure;
            end if;
        end procedure;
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
        check(not (ras_n_s = '0' or cas_n_s = '0' or we_n_s = '0'),
              "reset: command lines idle");
        check(dqs_p_s = '0' and dm_s = '0' and odt_s = '0',
              "reset: DQS/DM/ODT idle");
        check(bus_ready_s = '0',
              "reset: bus_ready low with no hart request");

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
        check(bus_ready_s = '0',
              "arbitration: non-winning hart 1 rejected (bus_ready low)");
        bus_we_s <= '0';
        hart_id_s <= "0000";
        wait for 40 ns;

        -- 4. Write ROW=0
        report "DBG before ROW write" severity note;
        bus_write(x"40008001", x"0000000000000000");
        report "DBG after ROW write" severity note;

        -- Write BANK=0
        bus_write(x"40008003", x"0000000000000000");

        -- Write DATA = 0xDEADBEEFDEADBEEF
        bus_write(x"40008004", x"DEADBEEFDEADBEEF");
        report "DBG after DATA write" severity note;

        -- 5. CMD = WRITE (0x02)
        bus_write(x"40008000", x"0000000000000002");
        report "DBG after CMD write: dqs=" & std_logic'image(dqs_p_s) & " we_n=" & std_logic'image(we_n_s) & " cas_n=" & std_logic'image(cas_n_s) & " ras_n=" & std_logic'image(ras_n_s) severity note;

        -- 6. Wait for write burst completion. Require the burst to have
        -- STARTED (busy) before accepting done — done is '1' at rest, so
        -- a naive done-poll can false-positive before the burst even starts.
        write_done := false;
        write_started := false;
        poll_count := 0;
        write_poll : while not write_done and poll_count < 300 loop
            bus_read(x"40008010", v);
            poll_count := poll_count + 1;
            if poll_count <= 12 or poll_count >= 295 then
                report "DEBUG wpoll " & integer'image(poll_count) & " v=" & integer'image(to_integer(unsigned(v(7 downto 0)))) & " dqs=" & std_logic'image(dqs_p_s) & " reset=" & std_logic'image(rst_n_s) severity note;
            end if;
            if v(0) = '1' then
                write_started := true;
            elsif v(1) = '1' and write_started then
                write_done := true;
            end if;
        end loop write_poll;

        if not write_done then
            failures <= failures + 1;
            report "DDR3L TB: FAIL: WRITE burst never completed" severity failure;
        end if;

        -- 7. Check the behavioral SDRAM model recorded the written data
        wait for 50 ns;
        check(model_valid = '1',
              "behavioral SDRAM model saw write data");
        check(model_data = x"DEADBEEFDEADBEEF",
              "behavioral model data matches (0xDEADBEEFDEADBEEF)");

        -- 8. CMD = READ (0x03)
        bus_write(x"40008000", x"0000000000000003");

        -- 9. Wait for read burst completion
        read_done := false;
        read_started := false;
        poll_count := 0;
        read_poll : while not read_done and poll_count < 300 loop
            bus_read(x"40008010", v);
            poll_count := poll_count + 1;
            if v(0) = '1' then
                read_started := true;
            elsif v(1) = '1' and read_started then
                read_done := true;
            end if;
        end loop read_poll;

        if not read_done then
            failures <= failures + 1;
            report "DDR3L TB: FAIL: READ burst never completed" severity failure;
        end if;

        -- 10. Check the error flag (b2) is clear after the read
        bus_read(x"40008010", v);
        check(v(2) = '0',
              "controller error flag clear after READ");

        -- 11. Read DATA register and verify the readback
        bus_read(x"40008004", v);
        check(v = x"DEADBEEFDEADBEEF",
              "readback matches (0xDEADBEEFDEADBEEF)");

        -- Summary + termination
        hart_ready_s <= '0';
        bus_we_s <= '0';
        bus_re_s <= '0';
        wait for 50 ns;        -- let pending signal assignments propagate

        if failures = 0 then
            report "DDR3L TB: PASS" severity note;
        else
            report "DDR3L TB: FAIL" severity failure;
        end if;

        sim_done <= '1';
        wait;
    end process STIMULUS;

end architecture tb;

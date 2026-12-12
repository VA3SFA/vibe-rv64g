-- Testbench for the UART controller (115200 8N1 @ 50 MHz core clock).
--
-- Self-checking: a bit-level UART monitor decodes every TX frame emitted on
-- tx_pin (start, 8 data bits LSB-first, stop) and a behavioral transmitter
-- drives correct 8N1 frames into rx_pin. Checks:
--   T1. Reset STATUS: b0 TX ready=1, b1 RX valid=0, b2 overrun=0.
--   T2. TXDATA write 'A': one correct frame monitored; TX ready clears right
--       after the write and returns when the frame completes.
--   T3. Write while TX busy is ignored (single-buffer TX): only the first
--       byte is sent.
--   T4. RX path: a '5A' frame is delivered to RXDATA zero-extended to 64
--       bits; reading RXDATA clears RX valid.
--   T5. RX overrun: two back-to-back frames without an intervening read set
--       STATUS b2; the second byte wins; the read clears both flags.
--   T6. Stop-bit validity is checked by the monitor (mon_stop_ok).
--
-- Not synthesizable; simulation only. Run via sim/run_uart_sim.sh (xsim).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity uart_controller_tb is
end entity uart_controller_tb;

architecture sim of uart_controller_tb is

    constant CLK_PERIOD : time := 20 ns;      -- 50 MHz core clock
    constant UART_BASE  : std_logic_vector(31 downto 0) := x"40000000";
    constant BIT_T      : time := 8680 ns;    -- 434 cycles * 20 ns = 115200 baud
    constant BIT_HALF   : time := 4340 ns;    -- mid-bit sampling point

    signal clk   : std_logic := '0';
    signal rst_n : std_logic := '0';

    signal addr  : std_logic_vector(31 downto 0) := (others => '0');
    signal re    : std_logic := '0';
    signal we    : std_logic := '0';
    signal wdata : std_logic_vector(63 downto 0) := (others => '0');
    signal rdata : std_logic_vector(63 downto 0);
    signal ready : std_logic;

    signal tx_pin : std_logic;
    signal rx_pin : std_logic := '1';

    -- TX monitor outputs
    signal mon_rcv     : std_logic_vector(7 downto 0) := (others => '0');
    signal mon_frames  : integer := 0;
    signal mon_stop_ok : boolean := true;

    signal sim_done : std_logic := '0';
    signal failures : integer := 0;

begin

    -- clock (runs until the stimulus sets sim_done, then the sim drains)
    process
    begin
        while sim_done = '0' loop
            clk <= '0'; wait for CLK_PERIOD / 2;
            clk <= '1'; wait for CLK_PERIOD / 2;
        end loop;
        clk <= '0';
        wait;
    end process;

    dut : entity work.uart_controller
        port map (
            clk    => clk,
            rst_n  => rst_n,
            addr   => addr,
            re     => re,
            we     => we,
            wdata  => wdata,
            rdata  => rdata,
            ready  => ready,
            tx_pin => tx_pin,
            rx_pin => rx_pin
        );

    -- bit-level TX monitor: decode 8N1 frames from tx_pin
    process
        variable bits : std_logic_vector(7 downto 0);
        variable i    : integer;
    begin
        loop
            wait until falling_edge(tx_pin);       -- start-bit edge
            wait for BIT_HALF;                     -- mid of the start bit
            if tx_pin /= '0' then
                mon_stop_ok <= false;              -- glitch, not a real start bit
            end if;
            for i in 0 to 7 loop
                wait for BIT_T;                    -- mid of data bit i
                bits(i) := tx_pin;                 -- LSB first
            end loop;
            wait for BIT_T;                        -- mid of the stop bit
            if tx_pin /= '1' then
                mon_stop_ok <= false;
            end if;
            mon_rcv    <= bits;
            mon_frames <= mon_frames + 1;
        end loop;
    end process;

    -- ---------------------------------------------------------------
    -- Stimulus + checks
    -- ---------------------------------------------------------------
    process
        procedure bus_write(a : std_logic_vector(31 downto 0);
                            d : std_logic_vector(63 downto 0)) is
        begin
            wait until rising_edge(clk);
            we <= '1'; re <= '0'; addr <= a; wdata <= d;
            wait until rising_edge(clk);
            we <= '0';
            wait until rising_edge(clk);
        end procedure;

        procedure bus_read(a : std_logic_vector(31 downto 0);
                           value : out std_logic_vector(63 downto 0)) is
        begin
            wait until rising_edge(clk);
            re <= '1'; we <= '0'; addr <= a;
            wait until rising_edge(clk);
            re <= '0';
            wait until rising_edge(clk);
            value := rdata;
        end procedure;

        -- poll STATUS until bit b is set (b = 0 TX ready, 1 RX valid, 2 overrun)
        procedure wait_status_bit(b : integer; timeout : integer) is
            variable v  : std_logic_vector(63 downto 0);
            variable tr : integer := 0;
        begin
            loop
                bus_read(x"40000008", v);
                exit when v(b) = '1';
                tr := tr + 1;
                exit when tr > timeout;
            end loop;
        end procedure;

        -- wait until the TX monitor has decoded n frames
        procedure wait_mon(n : integer; timeout : integer) is
            variable tr : integer := 0;
        begin
            loop
                wait for CLK_PERIOD;
                exit when mon_frames >= n;
                tr := tr + 1;
                exit when tr > timeout;
            end loop;
        end procedure;

        -- behavioral transmitter: one 8N1 frame on rx_pin
        procedure send_rx_frame(b : std_logic_vector(7 downto 0)) is
        begin
            rx_pin <= '0';
            wait for BIT_T;
            for i in 0 to 7 loop
                rx_pin <= b(i);
                wait for BIT_T;
            end loop;
            rx_pin <= '1';
            wait for BIT_T;
            wait for 4 * CLK_PERIOD;            -- small inter-frame gap
        end procedure;

        procedure check(cond : boolean; msg : string) is
        begin
            if cond then
                report "OK  " & msg severity note;
            else
                failures <= failures + 1;
                report "FAIL " & msg severity error;
            end if;
        end procedure;

        variable v : std_logic_vector(63 downto 0);
    begin
        rst_n <= '0';
        wait for 5 * CLK_PERIOD;
        rst_n <= '1';
        wait for 5 * CLK_PERIOD;

        -- T1: reset status
        bus_read(x"40000008", v);
        check(v(0) = '1', "T1 reset: TX ready set");
        check(v(1) = '0', "T1 reset: RX valid clear");
        check(v(2) = '0', "T1 reset: overrun clear");

        -- T2: single 'A' frame; ready clears then returns
        check(mon_frames = 0, "T2 no frames before TX");
        bus_write(x"40000000", x"0000000000000041");
        bus_read(x"40000008", v);
        check(v(0) = '0', "T2 TX ready cleared while frame in flight");
        wait_mon(1, 10000);
        check(mon_rcv = x"41", "T2 monitor decoded 0x41");
        check(mon_stop_ok, "T2 stop bit valid");
        wait_status_bit(0, 10000);              -- poll until the FSM returns to idle
        bus_read(x"40000008", v);
        check(v(0) = '1', "T2 TX ready returns after frame");

        -- T3: write while busy is ignored
        bus_write(x"40000000", x"0000000000000042");
        bus_write(x"40000000", x"0000000000000043");  -- must be dropped
        wait_mon(2, 10000);
        check(mon_frames = 2, "T3 exactly two frames total");
        check(mon_rcv = x"42", "T3 second byte was 0x42 (0x43 dropped)");

        -- T4: RX delivery + 64-bit zero extension + read consumes the byte
        send_rx_frame(x"5A");
        wait_status_bit(1, 50000);
        bus_read(x"40000004", v);
        check(v(7 downto 0) = x"5A", "T4 RXDATA = 0x5A");
        check(v(63 downto 8) = x"00000000000000", "T4 RXDATA zero-extended");
        bus_read(x"40000008", v);
        check(v(1) = '0', "T4 RX valid cleared by the RXDATA read");

        -- T5: overrun — two frames, no read in between
        send_rx_frame(x"11");
        send_rx_frame(x"22");
        wait_status_bit(2, 50000);
        bus_read(x"40000008", v);
        check(v(2) = '1', "T5 overrun flag set");
        bus_read(x"40000004", v);
        check(v(7 downto 0) = x"22", "T5 second byte wins after overrun");
        bus_read(x"40000008", v);
        check(v(1) = '0' and v(2) = '0', "T5 flags cleared by the RXDATA read");

        ---------------------------------------------------------------
        -- Summary
        ---------------------------------------------------------------
        if failures = 0 then
            report "UART TB: PASS (" & integer'image(mon_frames) & " TX frames monitored)"
                severity note;
        else
            report "UART TB: FAIL (" & integer'image(failures) & " failures)"
                severity failure;
        end if;
        sim_done <= '1';
        wait;
    end process;

end architecture sim;

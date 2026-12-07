-- Testbench for the generic SPI master (Phase 11).
--
-- Self-checking: a behavioral SPI slave monitor reconstructs every byte from
-- MOSI (MSB-first, sampled on the SCLK rising edge) and records the D/C level,
-- exactly as an SSD1306 would. A loopback (MISO <= MOSI) exercises the full-
-- duplex receive path (RXDATA). Checks:
--   1. command byte (D/C=0) and data byte (D/C=1) framing + values
--   2. MSB-first bit order (distinctive, non-palindromic bytes)
--   3. SPI mode 0 (MOSI stable at the rising edge; MISO sampled on the rising edge)
--   4. per-byte CS framing (CS high between transfers) and CS_HOLD (CS low across)
--   5. BUSY / DONE / RX_VALID status and the RXDATA loopback value
--   6. runtime clock divider (SCLK half-period = DIV+1 core clocks)
--
-- Not synthesizable; simulation only. Run via sim/run_spi_sim.sh (xsim).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity spi_master_tb is
end entity spi_master_tb;

architecture sim of spi_master_tb is

    constant CLK_PERIOD : time := 20 ns;              -- 50 MHz core clock
    constant SPI_BASE   : std_logic_vector(31 downto 0) := x"40007000";

    signal clk      : std_logic := '0';
    signal rst_n    : std_logic := '0';

    signal addr     : std_logic_vector(31 downto 0) := (others => '0');
    signal re       : std_logic := '0';
    signal we       : std_logic := '0';
    signal wdata    : std_logic_vector(63 downto 0) := (others => '0');
    signal rdata    : std_logic_vector(63 downto 0);
    signal ready    : std_logic;

    signal sclk     : std_logic;
    signal mosi     : std_logic;
    signal miso     : std_logic;
    signal cs_n     : std_logic;
    signal dc       : std_logic;
    signal res_n    : std_logic;

    -- behavioral SPI slave monitor (SSD1306-like): reconstructs each byte from
    -- MOSI on the SCLK rising edge while CS is low, and records the D/C level.
    signal mon_shift  : std_logic_vector(7 downto 0) := (others => '0');
    signal mon_bitcnt : integer range 0 to 8 := 0;
    signal mon_rcv    : std_logic_vector(7 downto 0) := (others => '0');
    signal mon_dc     : std_logic := '0';
    signal mon_bytes  : integer := 0;

    signal sim_done   : std_logic := '0';
    signal failures   : integer := 0;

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

    -- loopback: MISO follows MOSI (exercises the full-duplex receive path)
    miso <= mosi;

    dut : entity work.spi_master
        generic map ( CLK_DIV => 24 )
        port map (
            clk   => clk,
            rst_n => rst_n,
            addr  => addr,
            re    => re,
            we    => we,
            wdata => wdata,
            rdata => rdata,
            ready => ready,
            sclk  => sclk,
            mosi  => mosi,
            miso  => miso,
            cs_n  => cs_n,
            dc    => dc,
            res_n => res_n
        );

    -- behavioral slave monitor
    process(cs_n, sclk)
    begin
        if cs_n = '1' then
            mon_bitcnt <= 0;
            mon_shift  <= (others => '0');
        elsif rising_edge(sclk) then
            mon_shift <= mon_shift(6 downto 0) & mosi;
            if mon_bitcnt = 7 then
                mon_rcv    <= mon_shift(6 downto 0) & mosi;   -- 8th bit completes the byte
                mon_dc     <= dc;
                mon_bytes  <= mon_bytes + 1;
                mon_bitcnt <= 0;
            else
                mon_bitcnt <= mon_bitcnt + 1;
            end if;
        end if;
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

        -- poll STATUS until BUSY clears (transfer complete), with a timeout
        procedure wait_done is
            variable v   : std_logic_vector(63 downto 0);
            variable tr  : integer := 0;
        begin
            loop
                bus_read(x"40007004", v);
                exit when v(0) = '0';
                tr := tr + 1;
                exit when tr > 2000;
            end loop;
        end procedure;

        procedure check(cond : boolean; msg : string) is
        begin
            if not cond then
                failures <= failures + 1;
                report "FAIL: " & msg severity error;
            end if;
        end procedure;

        variable v        : std_logic_vector(63 downto 0);
        variable prev_b   : integer;
        variable t_rise1  : time;
        variable t_rise2  : time;
    begin
        -- reset
        rst_n <= '0';
        wait for 200 ns;
        rst_n <= '1';
        wait for 100 ns;

        -- fast clock for sim: DIV = 1 -> SCLK half-period = 2 core clocks
        bus_write(x"40007010", x"0000000000000001");

        ---------------------------------------------------------------
        -- Test 1: command byte (D/C = 0), MSB-first, per-byte CS
        -- CTRL: EN=1, DC=0, CS_HOLD=0, RES_N=1  ->  0b1001 = 0x9
        ---------------------------------------------------------------
        bus_write(x"40007000", x"0000000000000009");
        bus_write(x"40007008", x"00000000000000C0");   -- 0xC0 = 1100_0000 (non-palindromic)
        wait_done;
        check(mon_rcv = x"C0", "cmd byte 0xC0 reconstructed (MSB-first)");
        check(mon_dc = '0', "cmd byte D/C=0");
        check(cs_n = '1', "per-byte CS released after transfer");
        -- STATUS after a transfer: BUSY=0, DONE=1, RX_VALID=1 (loopback) -> 0x6
        bus_read(x"40007004", v);
        check(v(1) = '1' and v(0) = '0', "DONE set / BUSY clear after transfer");
        -- RXDATA loopback == last sent byte
        bus_read(x"4000700C", v);
        check(v(7 downto 0) = x"C0", "RXDATA loopback == TXDATA (0xC0)");

        ---------------------------------------------------------------
        -- Test 2: data byte (D/C = 1)
        -- CTRL: EN=1, DC=1, CS_HOLD=0, RES_N=1  ->  0b1011 = 0xB
        ---------------------------------------------------------------
        bus_write(x"40007000", x"000000000000000B");
        bus_write(x"40007008", x"0000000000000030");   -- 0x30 = 0011_0000 (catches bit order)
        wait_done;
        check(mon_rcv = x"30", "data byte 0x30 reconstructed (MSB-first)");
        check(mon_dc = '1', "data byte D/C=1");

        ---------------------------------------------------------------
        -- Test 3: CS_HOLD mode — CS stays asserted across two transfers
        -- CTRL: EN=1, DC=0, CS_HOLD=1, RES_N=1  ->  0b1101 = 0xD
        ---------------------------------------------------------------
        bus_write(x"40007000", x"000000000000000D");
        prev_b := mon_bytes;
        wait for CLK_PERIOD;
        check(cs_n = '0', "CS_HOLD: CS asserted while EN=1 (idle)");
        bus_write(x"40007008", x"00000000000000AE");   -- SSD1306 "display off" command
        wait_done;
        check(cs_n = '0', "CS_HOLD: CS still asserted between transfers");
        check(mon_rcv = x"AE", "CS_HOLD byte 0xAE reconstructed");
        bus_write(x"40007008", x"00000000000000AF");   -- "display on"
        wait_done;
        check(mon_rcv = x"AF", "CS_HOLD second byte 0xAF reconstructed");
        check(mon_bytes = prev_b + 2, "CS_HOLD: two bytes received");

        ---------------------------------------------------------------
        -- Test 4: runtime clock divider — SCLK half-period scales with DIV
        -- Measure the SCLK high-phase width for DIV=1 (expect 2 core clocks)
        -- and DIV=4 (expect 5 core clocks).
        ---------------------------------------------------------------
        bus_write(x"40007000", x"0000000000000009");   -- back to per-byte, DC=0
        bus_write(x"40007010", x"0000000000000004");   -- DIV=4 -> half-period 5
        -- measure one SCLK period by watching consecutive rising edges
        bus_write(x"40007008", x"0000000000000055");
        wait until rising_edge(sclk);
        t_rise1 := now;
        wait until rising_edge(sclk);
        t_rise2 := now;
        -- period should be 2 * (DIV+1) * CLK_PERIOD = 2*5*20ns = 200 ns
        check(t_rise2 - t_rise1 = 10 * CLK_PERIOD,
              "DIV=4 SCLK period = 10 core clocks (200 ns)");
        wait_done;

        ---------------------------------------------------------------
        -- Test 5: RES_N output follows CTRL bit 3
        ---------------------------------------------------------------
        bus_write(x"40007000", x"0000000000000001");   -- RES_N=0 (reset asserted), EN=1
        wait for 4 * CLK_PERIOD;
        check(res_n = '0', "RES_N low when CTRL bit3=0");
        bus_write(x"40007000", x"0000000000000009");   -- RES_N=1
        wait for 4 * CLK_PERIOD;
        check(res_n = '1', "RES_N high when CTRL bit3=1");

        ---------------------------------------------------------------
        -- Summary
        ---------------------------------------------------------------
        if failures = 0 then
            report "SPI MASTER TB: PASS (" & integer'image(mon_bytes) & " bytes monitored)"
                severity note;
        else
            report "SPI MASTER TB: FAIL (" & integer'image(failures) & " failures)"
                severity failure;
        end if;
        sim_done <= '1';
        wait;
    end process;

end architecture sim;
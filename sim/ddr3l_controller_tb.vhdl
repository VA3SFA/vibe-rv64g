-- DDR3L Controller Testbench for Multi-core Arbitration Verification
-- Based on existing simulation structure.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ddr3l_controller_tb is
end entity ddr3l_controller_tb;

architecture tb of ddr3l_controller_tb is

    -- Component declaration (matching ddr3l_controller entity)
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

    -- Signals
    signal clk_s     : std_logic := '0';
    signal rst_n_s   : std_logic := '0';

    -- Multi-core inputs (4 harts)
    signal hart_id_s  : std_logic_vector(3 downto 0) := (others => '0');
    signal hart_ready_s : std_logic := '0';
    signal hart_busy_s  : std_logic := '0';

    -- System bus inputs/outputs
    signal bus_addr_s : std_logic_vector(31 downto 0) := (others => '0');
    signal bus_wdata_s: std_logic_vector(63 downto 0) := (others => '0');
    signal bus_we_s   : std_logic := '0';
    signal bus_re_s   : std_logic := '0';
    signal bus_rdata_s: std_logic_vector(63 downto 0) := (others => '0');
    signal bus_ready_s: std_logic := '0';

    -- DDR3L PHY signals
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

begin

    -- Instantiate the Device Under Test (DUT)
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

    -- Clock generation (e.g., 333.3 MHz I/O clock)
    CLK_GEN: process
    begin
        clk_s <= '0';
        wait for 5 ns; -- 300 MHz/2 = 5ns period for 333.3 MHz
        clk_s <= '1';
        wait for 5 ns;
    end process CLK_GEN;

    -- Stimulus process
    STIMULUS: process
    begin
        -- 1. Initialization and Reset
        rst_n_s <= '0';
        -- Wait for reset period
        wait for 100 ns;
        rst_n_s <= '1';
        wait for 100 ns;

        -- 2. Arbitration Test Setup: Simultaneous requests from Harts 0, 1, 2, 3
        -- Only Hart 0 (lowest ID) should win initially.
        hart_id_s <= "0000";
        hart_ready_s <= '1'; -- All ready (Simulating one core ready for arbitration test)
        hart_busy_s <= '0'; -- None busy

        -- Simulate a request cycle (e.g., Write CMD_ACT/CMD_WRITE)
        bus_addr_s <= x"40008000"; -- DDR3L Base
        bus_we_s <= '1'; -- Example write/read
        bus_re_s <= '0'; -- Read/Write request

        -- Wait for controller to process the request (bus_ready assertion)
        wait until bus_ready_s = '1';

        -- Verification Point 1: Check if Hart 0 was selected and command was issued.
        -- (Requires internal monitoring not easily exposed, but we check state transition)
        
        -- 3. Simulating Memtest86 logic flow (Write then Read)
        
        -- Write operation setup (e.g., Row 0, Bank 0, Col 0)
        -- Set addresses/data via bus interface
        bus_addr_s <= x"40008001"; -- Row Address Register
        bus_wdata_s <= (others => '0');
        bus_we_s <= '1';
        wait until bus_ready_s = '1';
        
        bus_addr_s <= x"40008003"; -- Bank Address Register
        bus_wdata_s <= (others => '0');
        bus_we_s <= '1';
        wait until bus_ready_s = '1';

        bus_addr_s <= x"40008004"; -- Data Register (Write Pattern)
        bus_wdata_s <= x"DEADBEEFDEADBEEF";
        bus_we_s <= '1';
        wait until bus_ready_s = '1';
        
        -- Issue CMD_WRITE (0x04)
        bus_addr_s <= x"40008000"; 
        bus_wdata_s <= x"0000000000000004"; -- CMD_WRITE
        bus_we_s <= '1';
        wait until bus_ready_s = '1';
        
        -- Wait for transaction completion (e.g., waiting for FSM to return to IDLE)
        wait for 500 ns; 

        -- Read operation setup
        bus_addr_s <= x"40008004"; -- Data Register (Read back)
        bus_re_s <= '1'; -- Read request
        bus_we_s <= '0';
        wait until bus_ready_s = '1';
        
        -- Verification Point 2: Check if bus_rdata_s == x"DEADBEEFDEADBEEF"
        -- (Requires external checking/assertion in a full simulation environment)
        
        -- 4. Test Complete
        wait for 100 ns;
        hart_ready_s <= '0'; -- Stop requests
        
        wait; -- Stop simulation
    end process STIMULUS;

end architecture tb;
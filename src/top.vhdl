-- Top level for the RV64G core on the Digilent ARTY A7 100T.
--
-- Wiring:
--   clk (100 MHz) -> CPU + system bus
--   btn[0] -> CPU reset (debounced, active high)
--   btn[1..3], sw[0..3] -> GPIO MMIO inputs
--   led[0..3], led0..3 RGB -> GPIO MMIO outputs (mono + RGB)
--   uart_txd/rxd  -> UART MMIO (external FTDI)
--   jtag_tck/tms/tdi/tdo -> JTAG TAP (Pmod JB)
--   usb_dp/usb_dm -> USB FS PHY stub (jd[0]/jd[1])
--   sclk/mosi/miso/cs_n/dc/res_n -> SPI master (Pmod JD jd[2..7])
--   vaux*_p/n -> XADC ADC inputs (ChipKit headers)
--   eth_* -> Ethernet PHY (MII pins: REF_CLK out, RSTN out, TX/RX clocks in,
--           TX_EN/TXD out, RX_DV/RXD/RXERR in, CRS/COL in, MDIO/MDC out)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity top is
    port (
        clk : in  std_logic;
        btn : in  std_logic_vector(3 downto 0);
        sw  : in  std_logic_vector(3 downto 0);
        led : out std_logic_vector(3 downto 0);
        led0_r : out std_logic;
        led0_g : out std_logic;
        led0_b : out std_logic;
        led1_r : out std_logic;
        led1_g : out std_logic;
        led1_b : out std_logic;
        led2_r : out std_logic;
        led2_g : out std_logic;
        led2_b : out std_logic;
        led3_r : out std_logic;
        led3_g : out std_logic;
        led3_b : out std_logic;
        uart_txd : out std_logic;
        uart_rxd : in  std_logic;
        jtag_tck : out std_logic;
        jtag_tms : out std_logic;
        jtag_tdi : out std_logic;
        jtag_tdo : in  std_logic;
        usb_dp   : out std_logic;
        usb_dm   : out std_logic;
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
        vaux15_n : in  std_logic;
        sclk     : out std_logic;
        mosi     : out std_logic;
        miso     : in  std_logic;
        cs_n     : out std_logic;
        dc       : out std_logic;
        res_n    : out std_logic;
        eth_ref_clk  : out std_logic;
        eth_phy_rstn : out std_logic;
        eth_tx_clk   : in  std_logic;
        eth_tx_en    : out std_logic;
        eth_txd      : out std_logic_vector(3 downto 0);
        eth_rx_clk   : in  std_logic;
        eth_rx_dv    : in  std_logic;
        eth_rxd      : in  std_logic_vector(3 downto 0);
        eth_rx_err   : in  std_logic;
        eth_crs      : in  std_logic;
        eth_col      : in  std_logic;
        eth_mdio     : out std_logic;
        eth_mdc      : out std_logic
    );
end entity top;

architecture rtl of top is

    constant DEBOUNCE : integer := 1_000_000;   -- ~20 ms at 50 MHz (divide-by-2)

    signal rst_n : std_logic;
    signal reset_cnt : integer range 0 to DEBOUNCE := 0;

    -- 50 MHz core clock: divide the 100 MHz board oscillator by 2
    signal core_clk : std_logic := '0';

    signal bus_addr      : std_logic_vector(31 downto 0);
    signal bus_wdata     : std_logic_vector(63 downto 0);
    signal bus_we        : std_logic;
    signal bus_byte_en   : std_logic_vector(7 downto 0);
    signal bus_re        : std_logic;
    signal bus_rdata     : std_logic_vector(63 downto 0);
    signal bus_ready     : std_logic;
    signal bus_mtime     : std_logic_vector(63 downto 0);

    signal trap_pulse : std_logic;
    signal led_rgb_out : std_logic_vector(11 downto 0);

    -- Fabric-side USER1 boundary-scan chain (BSCANE2), host-driven over the
    -- hard JTAG (see src/peripherals/fabric_jtag.vhdl). Coexists with the Pmod JB
    -- soft TAP (legacy path).
    component fabric_jtag
        generic (JTAG_CHAIN : integer := 1);
    end component;

begin

    -- 100 MHz fabric clock -> 50 MHz core clock (divide by 2)
    process(clk)
    begin
        if rising_edge(clk) then
            core_clk <= not core_clk;
        end if;
    end process;

    -- debounced active-high btn[0] -> CPU reset (running on the core clock)
    process(core_clk)
    begin
        if rising_edge(core_clk) then
            if btn(0) = '1' then
                if reset_cnt < DEBOUNCE then
                    reset_cnt <= reset_cnt + 1;
                end if;
            else
                reset_cnt <= 0;
            end if;
        end if;
    end process;

    rst_n <= '0' when reset_cnt >= DEBOUNCE else '1';

    -- CPU
    cpu_inst : entity work.rv64g_cpu
        port map (
            clk        => core_clk,
            rst_n      => rst_n,
            bus_addr     => bus_addr,
            bus_wdata   => bus_wdata,
            bus_we      => bus_we,
            bus_byte_en => bus_byte_en,
            bus_re      => bus_re,
            bus_rdata   => bus_rdata,
            bus_ready   => bus_ready,
            mtime       => bus_mtime,
            trap_pulse  => trap_pulse
        );

    -- System bus: memory, peripherals, CLINT
    bus_inst : entity work.system_bus
        port map (
            clk         => core_clk,
            rst_n       => rst_n,
            cpu_addr    => bus_addr,
            cpu_wdata   => bus_wdata,
            cpu_we      => bus_we,
            cpu_byte_en => bus_byte_en,
            cpu_re      => bus_re,
            cpu_rdata   => bus_rdata,
            cpu_ready   => bus_ready,
            mtime       => bus_mtime,
            sw          => sw,
            btn         => btn,
            led         => led,
            led_rgb     => led_rgb_out,
            uart_txd    => uart_txd,
            uart_rxd    => uart_rxd,
            jtag_tck    => jtag_tck,
            jtag_tms    => jtag_tms,
            jtag_tdi    => jtag_tdi,
            jtag_tdo    => jtag_tdo,
            usb_dp      => usb_dp,
            usb_dm      => usb_dm,
            vaux0_p     => vaux0_p,
            vaux0_n     => vaux0_n,
            vaux4_p     => vaux4_p,
            vaux4_n     => vaux4_n,
            vaux5_p     => vaux5_p,
            vaux5_n     => vaux5_n,
            vaux6_p     => vaux6_p,
            vaux6_n     => vaux6_n,
            vaux7_p     => vaux7_p,
            vaux7_n     => vaux7_n,
            vaux12_p    => vaux12_p,
            vaux12_n    => vaux12_n,
            vaux13_p    => vaux13_p,
            vaux13_n    => vaux13_n,
            vaux14_p    => vaux14_p,
            vaux14_n    => vaux14_n,
            vaux15_p    => vaux15_p,
            vaux15_n    => vaux15_n,
            sclk        => sclk,
            mosi        => mosi,
            miso        => miso,
            cs_n        => cs_n,
            dc          => dc,
            res_n       => res_n,
            eth_ref_clk  => eth_ref_clk,
            eth_phy_rstn => eth_phy_rstn,
            eth_tx_clk   => eth_tx_clk,
            eth_tx_en    => eth_tx_en,
            eth_txd      => eth_txd,
            eth_rx_clk   => eth_rx_clk,
            eth_rx_dv    => eth_rx_dv,
            eth_rxd      => eth_rxd,
            eth_rx_err   => eth_rx_err,
            eth_crs      => eth_crs,
            eth_col      => eth_col,
            eth_mdio     => eth_mdio,
            eth_mdc      => eth_mdc
        );

    -- RGB LED decomposition (active high, 12 pins)
    led0_r <= led_rgb_out(2);
    led0_g <= led_rgb_out(1);
    led0_b <= led_rgb_out(0);
    led1_r <= led_rgb_out(5);
    led1_g <= led_rgb_out(4);
    led1_b <= led_rgb_out(3);
    led2_r <= led_rgb_out(8);
    led2_g <= led_rgb_out(7);
    led2_b <= led_rgb_out(6);
    led3_r <= led_rgb_out(11);
    led3_g <= led_rgb_out(10);
    led3_b <= led_rgb_out(9);


    -- Instantiate the fabric USER1 chain (hard JTAG boundary-scan, host-driven)
    fabric_jtag_inst : fabric_jtag
        generic map (JTAG_CHAIN => 1);

end architecture rtl;


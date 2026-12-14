-- System Bus for the RV64G core.
--
-- Single-driver address mux over the fabric:
--   0x00000000-0x00007FFF  BRAM (memory.vhdl)
--   0x40000000-0x400001FF  UART    (uart_controller.vhdl)
--   0x40001000-0x400011FF  USB host(usb_host_controller.vhdl)
--   0x40002000-0x400021FF  GPIO    (gpio_controller.vhdl)
--   0x40003000-0x400031FF  JTAG    (jtag_controller.vhdl)
--   0x40004000-0x400041FF  XADC    (xadc_controller.vhdl)
--   0x40005000-0x400051FF  CLINT    (64-bit free-running mtime counter)
--
-- The CPU is the only bus master (memory_interface asserts cpu_re/cpu_we).
-- JTAG is NOT a separate master here: the JTAG controller is a CPU-driven
-- peripheral (MMIO) driven via the bus.
--
-- The 64-bit free-running mtime counter lives inside the bus; it drives
-- both the CPU's mtime input port and the CLINT MMIO window.
--
-- Peripheral pins are passed through as direct ports so the top level can
-- wire them to board pins.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity system_bus is
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;

        -- CPU -> bus
        cpu_addr     : in  std_logic_vector(31 downto 0);
        cpu_wdata    : in  std_logic_vector(63 downto 0);
        cpu_we       : in  std_logic;
        cpu_byte_en  : in  std_logic_vector(7 downto 0);
        cpu_re       : in  std_logic;

        -- bus -> CPU
        cpu_rdata    : out std_logic_vector(63 downto 0);
        cpu_ready    : out std_logic;

        -- CLINT counter for the CPU (fabric-level free-running mtime)
        mtime        : out std_logic_vector(63 downto 0);

        -- GPIO pins (switches in, buttons in, LEDs out)
        sw        : in  std_logic_vector(3 downto 0);
        btn       : in  std_logic_vector(3 downto 0);
        led       : out std_logic_vector(3 downto 0);
        led_rgb   : out std_logic_vector(11 downto 0);

        -- UART pins
        uart_txd  : out std_logic;
        uart_rxd  : in  std_logic;

        -- JTAG pins (Pmod JB)
        jtag_tck  : out std_logic;
        jtag_tms  : out std_logic;
        jtag_tdi  : out std_logic;
        jtag_tdo  : in  std_logic;

        -- USB pins (Pmod JD)
        usb_dp    : out std_logic;
        usb_dm    : out std_logic;

        -- XADC analog pins (ChipKit)
        vaux0_p   : in  std_logic;
        vaux0_n   : in  std_logic;
        vaux4_p   : in  std_logic;
        vaux4_n   : in  std_logic;
        vaux5_p   : in  std_logic;
        vaux5_n   : in  std_logic;
        vaux6_p   : in  std_logic;
        vaux6_n   : in  std_logic;
        vaux7_p   : in  std_logic;
        vaux7_n   : in  std_logic;
        vaux12_p  : in  std_logic;
        vaux12_n  : in  std_logic;
        vaux13_p  : in  std_logic;
        vaux13_n  : in  std_logic;
        vaux14_p  : in  std_logic;
        vaux14_n  : in  std_logic;
        vaux15_p  : in  std_logic;
        vaux15_n  : in  std_logic;

        -- SPI pins (Pmod JD; see constraints/arty_a7.xdc)
        sclk     : out std_logic;
        mosi     : out std_logic;
        miso     : in  std_logic;
        cs_n     : out std_logic;
        dc       : out std_logic;
        res_n    : out std_logic;

        -- Ethernet MII pins (Pmod JD or fixed board net)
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
end entity system_bus;

architecture rtl of system_bus is

    -- ---------------------------------------------------------------
    -- Address decode
    -- ---------------------------------------------------------------
    signal is_bram : std_logic;
    signal is_uart : std_logic;
    signal is_usb  : std_logic;
    signal is_gpio : std_logic;
    signal is_jtag : std_logic;
    signal is_xadc : std_logic;
    signal is_clint: std_logic;
    signal is_eth  : std_logic;
    signal is_spi  : std_logic;

    signal bram_rdata  : std_logic_vector(63 downto 0);
    signal bram_ready  : std_logic;
    signal uart_rdata  : std_logic_vector(63 downto 0);
    signal uart_ready  : std_logic;
    signal usb_rdata   : std_logic_vector(63 downto 0);
    signal usb_ready   : std_logic;
    signal gpio_rdata  : std_logic_vector(63 downto 0);
    signal gpio_ready  : std_logic;
    signal jtag_rdata  : std_logic_vector(63 downto 0);
    signal jtag_ready  : std_logic;
    signal xadc_rdata  : std_logic_vector(63 downto 0);
    signal xadc_ready  : std_logic;
    signal eth_rdata   : std_logic_vector(63 downto 0);
    signal eth_ready   : std_logic;
    signal spi_rdata   : std_logic_vector(63 downto 0);
    signal spi_ready   : std_logic;

    -- CLINT mtime counter
    signal mtime_counter : unsigned(63 downto 0) := (others => '0');

    -- CLINT MMIO read
    signal clint_rdata : std_logic_vector(63 downto 0) := (others => '0');
    signal clint_ready : std_logic := '0';

    -- gated peripheral requests (routed only to the decoded region)
    signal bram_re  : std_logic;
    signal bram_we  : std_logic;
    signal uart_re  : std_logic;
    signal uart_we  : std_logic;
    signal usb_re   : std_logic;
    signal usb_we   : std_logic;
    signal gpio_re  : std_logic;
    signal gpio_we  : std_logic;
    signal jtag_re  : std_logic;
    signal jtag_we  : std_logic;
    signal xadc_re  : std_logic;
    signal xadc_we  : std_logic;
    signal eth_re   : std_logic;
    signal eth_we   : std_logic;
    signal spi_re   : std_logic;
    signal spi_we   : std_logic;

    -- Peripherals return values zero-extended at byte 0; shift them into the
    -- (addr & 7) byte slot to match the aligned-cell bus contract that the
    -- memory_interface extracts through (byte i of a cell = byte at addr&~7+i).
    function shift_cell(v : std_logic_vector(63 downto 0); off : natural) return std_logic_vector is
        variable val : unsigned(63 downto 0);
    begin
        val := shift_left(unsigned(v), 8 * off);
        return std_logic_vector(val);
    end function;

    signal mmio_off : natural := 0;
    -- connect mmio_off to the address offset (set in the concurrent section)
begin

    mmio_off <= to_integer(unsigned(cpu_addr(2 downto 0)));

    -- Region decode (256-byte windows, offsets 0x00-0xFF)
    is_bram  <= '1' when (unsigned(cpu_addr) < x"00008000") else '0';
    is_uart  <= '1' when (unsigned(cpu_addr) >= x"40000000" and unsigned(cpu_addr) < x"40000200") else '0';
    is_usb   <= '1' when (unsigned(cpu_addr) >= x"40001000" and unsigned(cpu_addr) < x"40001200") else '0';
    is_gpio  <= '1' when (unsigned(cpu_addr) >= x"40002000" and unsigned(cpu_addr) < x"40002200") else '0';
    is_jtag  <= '1' when (unsigned(cpu_addr) >= x"40003000" and unsigned(cpu_addr) < x"40003200") else '0';
    is_xadc  <= '1' when (unsigned(cpu_addr) >= x"40004000" and unsigned(cpu_addr) < x"40004200") else '0';
    is_clint <= '1' when (unsigned(cpu_addr) >= x"40005000" and unsigned(cpu_addr) < x"40005200") else '0';
    is_eth   <= '1' when (unsigned(cpu_addr) >= x"40006000" and unsigned(cpu_addr) < x"40007000") else '0';
    is_spi   <= '1' when (unsigned(cpu_addr) >= x"40007000" and unsigned(cpu_addr) < x"40008000") else '0';

    -- ---------------------------------------------------------------
    -- CLINT mtime counter (free-running 64-bit)
    -- ---------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                mtime_counter <= (others => '0');
            else
                mtime_counter <= mtime_counter + 1;
            end if;
        end if;
    end process;

    mtime <= std_logic_vector(mtime_counter);

    -- route gated requests (only the decoded region forwards)
    bram_re  <= cpu_re  when is_bram  = '1' else '0';
    bram_we  <= cpu_we  when is_bram  = '1' else '0';
    uart_re  <= cpu_re  when is_uart  = '1' else '0';
    uart_we  <= cpu_we  when is_uart  = '1' else '0';
    usb_re   <= cpu_re  when is_usb   = '1' else '0';
    usb_we   <= cpu_we  when is_usb   = '1' else '0';
    gpio_re  <= cpu_re  when is_gpio  = '1' else '0';
    gpio_we  <= cpu_we  when is_gpio  = '1' else '0';
    jtag_re  <= cpu_re  when is_jtag  = '1' else '0';
    jtag_we  <= cpu_we  when is_jtag  = '1' else '0';
    xadc_re  <= cpu_re  when is_xadc  = '1' else '0';
    xadc_we  <= cpu_we  when is_xadc  = '1' else '0';
    eth_re   <= cpu_re  when is_eth   = '1' else '0';
    eth_we   <= cpu_we  when is_eth   = '1' else '0';
    spi_re   <= cpu_re  when is_spi   = '1' else '0';
    spi_we   <= cpu_we  when is_spi   = '1' else '0';

    -- ---------------------------------------------------------------
    -- BRAM
    -- ---------------------------------------------------------------
    u_mem : entity work.memory
        port map (
            clk       => clk,
            rst_n     => rst_n,
            addr      => cpu_addr,
            re        => bram_re,
            we        => bram_we,
            wdata     => cpu_wdata,
            byte_en   => cpu_byte_en,
            rdata     => bram_rdata,
            ready     => bram_ready
        );

    -- ---------------------------------------------------------------
    -- UART
    -- ---------------------------------------------------------------
    u_uart : entity work.uart_controller
        port map (
            clk       => clk,
            rst_n     => rst_n,
            addr      => cpu_addr,
            re        => uart_re,
            we        => uart_we,
            wdata     => cpu_wdata,
            rdata     => uart_rdata,
            ready     => uart_ready,
            tx_pin    => uart_txd,
            rx_pin    => uart_rxd
        );

    -- ---------------------------------------------------------------
    -- USB host
    -- ---------------------------------------------------------------
    u_usb : entity work.usb_host_controller
        port map (
            clk        => clk,
            rst_n      => rst_n,
            addr       => cpu_addr,
            re         => usb_re,
            we         => usb_we,
            wdata      => cpu_wdata,
            rdata      => usb_rdata,
            ready      => usb_ready,
            usb_dp     => usb_dp,
            usb_dm     => usb_dm
        );

    -- ---------------------------------------------------------------
    -- GPIO
    -- ---------------------------------------------------------------
    u_gpio : entity work.gpio_controller
        port map (
            clk       => clk,
            rst_n     => rst_n,
            addr      => cpu_addr,
            re        => gpio_re,
            we        => gpio_we,
            wdata     => cpu_wdata,
            rdata     => gpio_rdata,
            ready     => gpio_ready,
            sw_in     => sw,
            btn_in    => btn,
            led_mono  => led,
            led_rgb   => led_rgb
        );

    -- ---------------------------------------------------------------
    -- JTAG
    -- ---------------------------------------------------------------
    u_jtag : entity work.jtag_controller
        port map (
            clk       => clk,
            rst_n     => rst_n,
            addr      => cpu_addr,
            re        => jtag_re,
            we        => jtag_we,
            wdata     => cpu_wdata,
            rdata     => jtag_rdata,
            ready     => jtag_ready,
            jtag_tck  => jtag_tck,
            jtag_tms  => jtag_tms,
            jtag_tdi  => jtag_tdi,
            jtag_tdo  => jtag_tdo
        );

    -- ---------------------------------------------------------------
    -- XADC
    -- ---------------------------------------------------------------
    u_xadc : entity work.xadc_controller
        port map (
            clk      => clk,
            rst_n    => rst_n,
            addr     => cpu_addr,
            re       => xadc_re,
            we       => xadc_we,
            wdata    => cpu_wdata,
            rdata    => xadc_rdata,
            ready    => xadc_ready,
            vaux0_p  => vaux0_p,
            vaux0_n  => vaux0_n,
            vaux4_p  => vaux4_p,
            vaux4_n  => vaux4_n,
            vaux5_p  => vaux5_p,
            vaux5_n  => vaux5_n,
            vaux6_p  => vaux6_p,
            vaux6_n  => vaux6_n,
            vaux7_p  => vaux7_p,
            vaux7_n  => vaux7_n,
            vaux12_p => vaux12_p,
            vaux12_n => vaux12_n,
            vaux13_p => vaux13_p,
            vaux13_n => vaux13_n,
            vaux14_p => vaux14_p,
            vaux14_n => vaux14_n,
            vaux15_p => vaux15_p,
            vaux15_n => vaux15_n
        );

    -- ---------------------------------------------------------------
    -- Ethernet MAC
    -- ---------------------------------------------------------------
    u_eth : entity work.ethernet_mac
        port map (
            clk       => clk,
            rst_n     => rst_n,
            addr      => cpu_addr,
            re        => eth_re,
            we        => eth_we,
            wdata     => cpu_wdata,
            rdata     => eth_rdata,
            ready     => eth_ready,
            ref_clk   => eth_ref_clk,
            phy_rstn  => eth_phy_rstn,
            tx_clk    => eth_tx_clk,
            tx_en     => eth_tx_en,
            txd       => eth_txd,
            rx_clk    => eth_rx_clk,
            rx_dv     => eth_rx_dv,
            rxd       => eth_rxd,
            rx_err    => eth_rx_err,
            crs       => eth_crs,
            col       => eth_col,
            mdio      => eth_mdio,
            mdc       => eth_mdc
        );

    -- ---------------------------------------------------------------
    -- SPI master (Phase 11)
    -- ---------------------------------------------------------------
    u_spi : entity work.spi_master
        port map (
            clk       => clk,
            rst_n     => rst_n,
            addr      => cpu_addr,
            re        => spi_re,
            we        => spi_we,
            wdata     => cpu_wdata,
            rdata     => spi_rdata,
            ready     => spi_ready,
            sclk      => sclk,
            mosi      => mosi,
            miso      => miso,
            cs_n      => cs_n,
            dc        => dc,
            res_n     => res_n
        );

    -- ---------------------------------------------------------------
    -- CLINT: read-only window over the mtime counter
    -- ---------------------------------------------------------------
    process(clk)
        variable clint_val : std_logic_vector(63 downto 0);
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                clint_ready <= '0';
                clint_rdata <= (others => '0');
            else
                clint_ready <= '0';
                if is_clint = '1' and cpu_we = '1' then
                    clint_ready <= '1';  -- writes silently ignored (read-only window)
                elsif is_clint = '1' and cpu_re = '1' then
                    clint_ready <= '1';
                    case cpu_addr(7 downto 0) is
                        when x"00" =>  -- MTIME_LO (low 32 bits, zero-extended)
                            clint_val := (others => '0');
                            clint_val(31 downto 0) := std_logic_vector(mtime_counter(31 downto 0));
                            clint_rdata <= clint_val;
                        when x"04" =>  -- MTIME_HI (high 32 bits, zero-extended)
                            clint_val := (others => '0');
                            clint_val(31 downto 0) := std_logic_vector(mtime_counter(63 downto 32));
                            clint_rdata <= clint_val;
                        when others =>
                            clint_rdata <= (others => '0');
                    end case;
                end if;
            end if;
        end if;
    end process;

    -- ---------------------------------------------------------------
    -- Output bus mux (combinational passthrough; selected peripheral's
    -- registered ready/rdata are valid in the cycle after the request)
    -- ---------------------------------------------------------------
    cpu_ready <= bram_ready  when is_bram  = '1' else
                 uart_ready  when is_uart  = '1' else
                 usb_ready   when is_usb   = '1' else
                 gpio_ready  when is_gpio  = '1' else
                 jtag_ready  when is_jtag  = '1' else
                 xadc_ready  when is_xadc  = '1' else
                 clint_ready when is_clint = '1' else
                 eth_ready  when is_eth   = '1' else
                 spi_ready  when is_spi   = '1' else
                 '0';

    cpu_rdata <= bram_rdata  when is_bram  = '1' else
                 shift_cell(uart_rdata,  mmio_off) when is_uart  = '1' else
                 shift_cell(usb_rdata,   mmio_off) when is_usb   = '1' else
                 shift_cell(gpio_rdata,  mmio_off) when is_gpio  = '1' else
                 shift_cell(jtag_rdata,  mmio_off) when is_jtag  = '1' else
                 shift_cell(xadc_rdata,  mmio_off) when is_xadc  = '1' else
                 shift_cell(clint_rdata, mmio_off) when is_clint = '1' else
                 shift_cell(eth_rdata,   mmio_off) when is_eth   = '1' else
                 shift_cell(spi_rdata,   mmio_off) when is_spi   = '1' else
                 (others => '0');

end architecture rtl;

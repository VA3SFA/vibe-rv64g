-- Ethernet MAC for the RV64G core - MII interface to the board's TI DP83848J PHY.
--
-- TI DP83848J PHY (from the datasheet + Arty A7 reference manual):
--   - MII mode, 10/100 Mbps
--   - REF_CLK = 25 MHz, generated on-board by the MAC (derived from the 50 MHz
--     core clock: toggled once per core clock (25 MHz))
--   - Nibble ordering (LSB first): bytes are sent/received with bits 3:0 first,
--     then bits 7:4 (nibble 0 = bits 3:0 of the octet, nibble 1 = bits 7:4)
--   - TX_CLK (RX_CLK) is clocked by the PHY: 2.5 MHz (10 Mbps) or 25 MHz (100 Mbps)
--   - RX_DV asserts at the SFD (PHY strips the preamble); RX_DV falling = frame end
--   - RX_LEN = SFD + header + payload + FCS (bytes)
--
-- Everything here is written from scratch for this core - no Xilinx IP, no
-- vendor drivers.
--
-- MMIO map (region 0x40006000, window 0x000-0xFFF):
--   +0x000  CONTROL    W  bit0: PHY reset pulse (self-clearing), bit1: MAC_EN,
--                      bit2: RX_EN, bit3: TX_EN, bit4: clear sticky errors
--                            (R: enable bits)
--   +0x004  STATUS     R  bit0: CRS (link), bit1: RX_VALID (FIFO non-empty),
--                      bit2: RX_ERROR sticky, bit3: TX_BUSY (FIFO non-empty),
--                      bit4: TX_DONE sticky, bit5: RX_OVERFLOW sticky,
--                      bit6: COL
--   +0x008  RX_LEN     R  sticky byte count of the last completed frame
--   +0x010..0x5FF  RX_DATA  R  8-byte cells, zero-padded; each 64-bit read pops
--                              up to 8 bytes out of the RX FIFO (multi-cycle handler)
--   +0x600..0xBFF  TX_DATA  W  8-byte cells; each 64-bit write pushes up to 8 bytes
--                              into the TX FIFO (multi-cycle handler, stalls on full)
--   +0xF00  TX_START   W  clears the TX_DONE sticky bit (FSM auto-triggers from
--                              the non-empty TX FIFO)
--
-- Bus protocol: 1-cycle-ready for the scalar registers; the RX/TX data windows
-- are multi-cycle (ready='0' during the burst, '1' at completion) and are
-- tolerated by the CPU/memory_interface (it waits on bus_ready).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ethernet_mac is
    port (
        -- CPU/MMIO side (core_clk domain, 50 MHz)
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        addr      : in  std_logic_vector(31 downto 0);
        re        : in  std_logic;
        we        : in  std_logic;
        wdata     : in  std_logic_vector(63 downto 0);
        rdata     : out std_logic_vector(63 downto 0);
        ready     : out std_logic;

        -- PHY pins (board-level)
        ref_clk   : out std_logic;              -- 25 MHz reference clock (gen)
        phy_rstn  : out std_logic;              -- PHY reset (active low)
        tx_clk    : in  std_logic;              -- PHY-provided TX clock
        tx_en     : out std_logic;
        txd       : out std_logic_vector(3 downto 0);
        rx_clk    : in  std_logic;              -- PHY-provided RX clock
        rx_dv     : in  std_logic;
        rxd       : in  std_logic_vector(3 downto 0);
        rx_err    : in  std_logic;
        crs       : in  std_logic;
        col       : in  std_logic;
        mdio      : out std_logic;              -- unused in this MVP: driven low
        mdc       : out std_logic               -- unused in this MVP: driven low
    );
end entity;

architecture rtl of ethernet_mac is

    --------------------------------------------------------------------
    -- Constants
    --------------------------------------------------------------------
    constant RESET_HOLD_CYCLES : natural := 2000000;     -- 40 ms at 50 MHz, minimum for PHY auto-negotiation
    constant RX_LEN_MAX        : natural := 1520;       -- 190 cells x 8 bytes

    --------------------------------------------------------------------
    -- MMIO decode
    --------------------------------------------------------------------
    signal sel_control  : std_logic;
    signal sel_status   : std_logic;
    signal sel_rx_len   : std_logic;
    signal sel_rx_data  : std_logic;
    signal sel_tx_data  : std_logic;
    signal sel_tx_start : std_logic;

    --------------------------------------------------------------------
    -- Latched control registers
    --------------------------------------------------------------------
    signal mac_en_r     : std_logic := '0';
    signal rx_en_r      : std_logic := '0';
    signal tx_en_r      : std_logic := '0';

    -- Sticky flags (core_clk domain)
    signal rx_error_sticky_r    : std_logic := '0';
    signal rx_overflow_sticky_r : std_logic := '0';
    signal tx_done_sticky_r     : std_logic := '0';
    signal rx_len_sticky_r : std_logic_vector(15 downto 0) := (others => '0');

    --------------------------------------------------------------------
    -- RX read burst (core_clk): one burst consumes up to 8 bytes out of the FIFO
    --------------------------------------------------------------------
    type rx_burst_state_t is (RX_IDLE, RX_RUNNING, RX_DONE);
    signal prev_re, prev_we : std_logic := '0';
    signal rx_burst_state : rx_burst_state_t := RX_IDLE;
    signal rx_burst_pc    : integer range 0 to 8 := 0;
    signal rx_burst_idle  : integer range 0 to 32 := 0;
    signal rx_cell        : std_logic_vector(63 downto 0) := (others => '0');
    signal rx_fifo_rd_en  : std_logic := '0';

    --------------------------------------------------------------------
    -- TX write burst (core_clk): one burst pushes up to 8 bytes into the FIFO
    --------------------------------------------------------------------
    type tx_burst_state_t is (TX_IDLE, TX_RUNNING, TX_DONE);
    signal tx_burst_state : tx_burst_state_t := TX_IDLE;
    signal tx_burst_pc    : integer range 0 to 8 := 0;
    signal tx_wdata_r     : std_logic_vector(63 downto 0) := (others => '0');
    signal tx_fifo_wr_en  : std_logic := '0';
    signal tx_fifo_wr_data : std_logic_vector(7 downto 0) := (others => '0');

    --------------------------------------------------------------------
    -- Ref clock generation (core_clk domain)
    --------------------------------------------------------------------
    signal ref_clk_r  : std_logic := '0';

    --------------------------------------------------------------------
    -- PHY reset generation (core_clk domain)
    --------------------------------------------------------------------
    signal phy_rstn_r       : std_logic := '0';
    signal phy_reset_active : std_logic := '0';
    signal phy_reset_ctr    : integer range 0 to RESET_HOLD_CYCLES := 0;
    signal prev_rst_n       : std_logic := '0';

    --------------------------------------------------------------------
    -- CRS/COL synchronizer (core_clk)
    --------------------------------------------------------------------
    signal crs_sync_1 : std_logic := '0';
    signal crs_sync_2 : std_logic := '0';
    signal col_sync_1 : std_logic := '0';
    signal col_sync_2 : std_logic := '0';

    --------------------------------------------------------------------
    -- TX domain (TX_CLK)
    --------------------------------------------------------------------
    type tx_fsm_t is (TX_IDLE, TX_SEND_LO, TX_SEND_HI);
    signal tx_fsm              : tx_fsm_t := TX_IDLE;
    signal head_r              : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_fifo_rd_en_r     : std_logic := '0';
    signal tx_done_hold_r      : integer range 0 to 4 := 0;
    signal tx_done_pulse_r     : std_logic := '0';
    signal last_byte_sent_r    : std_logic := '0';
    signal reset_sync1_tx      : std_logic := '0';
    signal reset_sync2_tx      : std_logic := '0';
    signal reset_active_tx     : std_logic := '1';
    signal tx_gate_sync_1      : std_logic := '0';
    signal tx_gate_sync_2      : std_logic := '0';

    -- TX_CLK -> core_clk done pulse chain
    signal tx_done_sync_1 : std_logic := '0';
    signal tx_done_sync_2 : std_logic := '0';
    signal tx_done_prev   : std_logic := '0';

    --------------------------------------------------------------------
    -- RX domain (RX_CLK)
    --------------------------------------------------------------------
    signal half_r         : std_logic := '0';
    signal assembly_r     : std_logic_vector(3 downto 0) := "0000";
    signal byte_count_r   : integer range 0 to RX_LEN_MAX := 0;
    signal rx_len_r       : std_logic_vector(15 downto 0) := (others => '0');
    signal rx_overflow_r  : std_logic := '0';
    signal frame_err_r    : std_logic := '0';
    signal rx_end_hold_r  : integer range 0 to 4 := 0;
    signal rx_end_pulse_r : std_logic := '0';
    signal rx_dv_d        : std_logic := '0';
    signal reset_sync1_rx : std_logic := '0';
    signal reset_sync2_rx : std_logic := '0';
    signal reset_active_rx : std_logic := '1';
    signal rx_gate_sync_1 : std_logic := '0';
    signal rx_gate_sync_2 : std_logic := '0';

    -- RX_CLK -> core_clk sync chains
    signal rx_end_sync_1 : std_logic := '0';
    signal rx_end_sync_2 : std_logic := '0';
    signal rx_end_prev   : std_logic := '0';

    -- RX-domain end-of-frame stickies (latched at frame end; sticky until next frame end)
    signal rx_end_err_r : std_logic := '0';
    signal rx_end_ovr_r : std_logic := '0';

    -- per-bit 2-flop sync of the end-of-frame stickies (rx_clk -> core_clk)
    signal rx_len_sync_1 : std_logic_vector(15 downto 0) := (others => '0');
    signal rx_len_sync_2 : std_logic_vector(15 downto 0) := (others => '0');
    signal end_err_sync_1 : std_logic := '0';
    signal end_err_sync_2 : std_logic := '0';
    signal end_ovr_sync_1 : std_logic := '0';
    signal end_ovr_sync_2 : std_logic := '0';

    --------------------------------------------------------------------
    -- FIFOs
    --------------------------------------------------------------------
    signal rx_fifo_wr_en   : std_logic := '0';
    signal rx_fifo_wr_data : std_logic_vector(7 downto 0) := (others => '0');
    signal rx_fifo_wr_full  : std_logic;
    signal rx_fifo_rd_data  : std_logic_vector(7 downto 0);
    signal rx_fifo_rd_empty : std_logic;

    signal tx_fifo_wr_full   : std_logic;
    signal tx_fifo_wr_empty  : std_logic;
    signal tx_fifo_rd_data   : std_logic_vector(7 downto 0);
    signal tx_fifo_rd_empty  : std_logic;

begin

    --------------------------------------------------------------------
    -- MMIO decode
    --------------------------------------------------------------------
    sel_control  <= '1' when addr(11 downto 0) = x"000" else '0';
    sel_status   <= '1' when addr(11 downto 0) = x"004" else '0';
    sel_rx_len   <= '1' when addr(11 downto 0) = x"008" else '0';
    sel_rx_data  <= '1' when (unsigned(addr(11 downto 0)) >= x"010" and unsigned(addr(11 downto 0)) <= x"5FF") else '0';
    sel_tx_data  <= '1' when (unsigned(addr(11 downto 0)) >= x"600" and unsigned(addr(11 downto 0)) <= x"BFF") else '0';
    sel_tx_start <= '1' when addr(11 downto 0) = x"F00" else '0';

    --------------------------------------------------------------------
    -- Ref clock: 25 MHz (toggle once per core clock of 50 MHz)
    --------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                ref_clk_r <= '0';
            else
                ref_clk_r <= not ref_clk_r;
            end if;
        end if;
    end process;

    ref_clk <= ref_clk_r;

    --------------------------------------------------------------------
    -- PHY reset generation: boot release + CONTROL bit0 write
    --------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                phy_rstn_r       <= '0';
                phy_reset_active <= '0';
                phy_reset_ctr    <= 0;
            else
                if (prev_rst_n = '0' and rst_n = '1')
                   or (we = '1' and sel_control = '1' and wdata(0) = '1') then
                    -- boot release, or CONTROL bit0 (reset pulse) write:
                    -- hold the PHY held in reset for RESET_HOLD_CYCLES cycles
                    phy_reset_active <= '1';
                    phy_reset_ctr    <= RESET_HOLD_CYCLES - 1;
                    phy_rstn_r       <= '0';
                elsif phy_reset_active = '1' then
                    phy_rstn_r <= '0';
                    if phy_reset_ctr = 0 then
                        phy_reset_active <= '0';
                        phy_rstn_r       <= '1';
                    else
                        phy_reset_ctr <= phy_reset_ctr - 1;
                    end if;
                else
                    phy_rstn_r <= '1';
                end if;
            end if;
            prev_rst_n <= rst_n;
        end if;
    end process;

    phy_rstn <= phy_rstn_r;

    --------------------------------------------------------------------
    -- CRS/COL synchronizers (core_clk)
    --------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                crs_sync_1 <= '0'; crs_sync_2 <= '0';
                col_sync_1 <= '0'; col_sync_2 <= '0';
            else
                crs_sync_1 <= crs;
                crs_sync_2 <= crs_sync_1;
                col_sync_1 <= col;
                col_sync_2 <= col_sync_1;
            end if;
        end if;
    end process;

    --------------------------------------------------------------------
    -- TX-domain reset + gate sync chains (2-flop into TX_CLK)
    --------------------------------------------------------------------
    process(tx_clk)
    begin
        if rising_edge(tx_clk) then
            reset_sync1_tx  <= phy_rstn_r;
            reset_sync2_tx  <= reset_sync1_tx;
            tx_gate_sync_1  <= mac_en_r and tx_en_r;
            tx_gate_sync_2  <= tx_gate_sync_1;
        end if;
    end process;

    reset_active_tx <= not reset_sync2_tx;

    --------------------------------------------------------------------
    -- RX-domain reset + gate sync chains (2-flop into RX_CLK)
    --------------------------------------------------------------------
    process(rx_clk)
    begin
        if rising_edge(rx_clk) then
            reset_sync1_rx  <= phy_rstn_r;
            reset_sync2_rx  <= reset_sync1_rx;
            rx_gate_sync_1  <= mac_en_r and rx_en_r;
            rx_gate_sync_2  <= rx_gate_sync_1;
        end if;
    end process;

    reset_active_rx <= not reset_sync2_rx;

    --------------------------------------------------------------------
    -- TX_DONE pulse: TX_CLK -> core_clk (2-flop)
    --------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            tx_done_sync_1 <= tx_done_pulse_r;
            tx_done_sync_2 <= tx_done_sync_1;
        end if;
    end process;

    --------------------------------------------------------------------
    -- RX end-of-frame pulse: RX_CLK -> core_clk (2-flop)
    --------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            rx_end_sync_1 <= rx_end_pulse_r;
            rx_end_sync_2 <= rx_end_sync_1;
        end if;
    end process;

    --------------------------------------------------------------------
    -- RX-domain end-of-frame stickies: per-bit 2-flop sync to core_clk
    --------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            rx_len_sync_1 <= rx_len_r;
            rx_len_sync_2 <= rx_len_sync_1;
            end_err_sync_1 <= rx_end_err_r;
            end_err_sync_2 <= end_err_sync_1;
            end_ovr_sync_1 <= rx_end_ovr_r;
            end_ovr_sync_2 <= end_ovr_sync_1;
        end if;
    end process;

    --------------------------------------------------------------------
    -- FIFOs
    --------------------------------------------------------------------

    -- RX FIFO: rx_clk write (FSM) / core_clk read (CPU)
    u_rx_fifo : entity work.async_fifo
        generic map (
            WIDTH => 8,
            DEPTH => 2048
        )
        port map (
            wr_clk   => rx_clk,
            wr_rst_n => reset_sync2_rx,
            wr_en    => rx_fifo_wr_en,
            wr_data  => rx_fifo_wr_data,
            wr_full  => rx_fifo_wr_full,
            wr_empty => open,
            rd_clk   => clk,
            rd_rst_n => rst_n,
            rd_en    => rx_fifo_rd_en,
            rd_data  => rx_fifo_rd_data,
            rd_empty => rx_fifo_rd_empty
        );

    -- TX FIFO: core_clk write (CPU) / tx_clk read (FSM)
    u_tx_fifo : entity work.async_fifo
        generic map (
            WIDTH => 8,
            DEPTH => 2048
        )
        port map (
            wr_clk   => clk,
            wr_rst_n => rst_n,
            wr_en    => tx_fifo_wr_en,
            wr_data  => tx_fifo_wr_data,
            wr_full  => tx_fifo_wr_full,
            wr_empty => tx_fifo_wr_empty,
            rd_clk   => tx_clk,
            rd_rst_n => reset_sync2_tx,
            rd_en    => tx_fifo_rd_en_r,
            rd_data  => tx_fifo_rd_data,
            rd_empty => tx_fifo_rd_empty
        );

    --------------------------------------------------------------------
    -- RX FSM (RX_CLK domain)
    --------------------------------------------------------------------
    process(rx_clk)
    begin
        if rising_edge(rx_clk) then
            if reset_active_rx = '1' then
                half_r         <= '0';
                assembly_r      <= "0000";
                byte_count_r    <= 0;
                rx_len_r        <= (others => '0');
                rx_end_err_r    <= '0';
                rx_end_ovr_r    <= '0';
                frame_err_r     <= '0';
                rx_overflow_r   <= '0';
                rx_end_hold_r   <= 0;
                rx_fifo_wr_en   <= '0';
                rx_fifo_wr_data <= "00000000";
                rx_dv_d         <= '0';
            else
                rx_fifo_wr_en   <= '0';
                rx_fifo_wr_data <= "00000000";

                -- (1) frame start: rx_dv rising
                if rx_dv = '1' and rx_dv_d = '0' then
                    byte_count_r  <= 0;
                    half_r        <= '0';
                    assembly_r    <= "0000";
                    frame_err_r   <= '0';
                    rx_overflow_r <= '0';
                end if;

                -- (2) frame end: rx_dv falling (sticky latch of end-of-frame state)
                if rx_dv = '0' and rx_dv_d = '1' then
                    rx_len_r    <= std_logic_vector(to_unsigned(byte_count_r, 16));
                    if half_r = '1' then
                        -- partial nibble at end of frame
                        rx_end_err_r <= '1';
                    else
                        rx_end_err_r <= frame_err_r;
                    end if;
                    rx_end_ovr_r <= rx_overflow_r;
                    rx_end_hold_r <= 4;
                    half_r        <= '0';
                    assembly_r    <= "0000";
                end if;

                -- (3) byte assembly (gate active, rx_dv high, mid-frame)
                if rx_gate_sync_2 = '1' and rx_dv = '1' then
                    if half_r = '0' then
                        assembly_r <= rxd(3 downto 0);
                        half_r     <= '1';
                    else
                        -- assemble byte: bits 7:4 = second nibble (rxd),
                        --                bits 3:0 = first nibble (assembly_r)
                        if rx_fifo_wr_full = '0' then
                            rx_fifo_wr_en   <= '1';
                            rx_fifo_wr_data <= rxd(3 downto 0) & assembly_r(3 downto 0);
                            byte_count_r    <= byte_count_r + 1;
                        else
                            rx_overflow_r <= '1';
                        end if;
                        half_r <= '0';
                    end if;

                    -- (4) error pin sticky for this frame
                    if rx_err = '1' then
                        frame_err_r <= '1';
                    end if;
                end if;

                -- (5) end-pulse hold
                if rx_end_hold_r > 0 then
                    rx_end_hold_r <= rx_end_hold_r - 1;
                end if;

                rx_dv_d <= rx_dv;
            end if;
        end if;
    end process;

    -- combinational end-of-frame pulse (4-cycle hold)
    rx_end_pulse_r <= '1' when rx_end_hold_r > 0 else '0';

    --------------------------------------------------------------------
    -- TX FSM (TX_CLK domain)
    --------------------------------------------------------------------
    process(tx_clk)
    begin
        if rising_edge(tx_clk) then
            if reset_active_tx = '1' then
                tx_fsm <= TX_IDLE;
                head_r <= (others => '0');
                tx_fifo_rd_en_r <= '0';
                tx_done_hold_r <= 0;
                last_byte_sent_r <= '0';
            else
                tx_fifo_rd_en_r <= '0';

                case tx_fsm is
                    when TX_IDLE =>
                        if tx_gate_sync_2 = '1' and tx_fifo_rd_empty = '0' then
                            head_r          <= tx_fifo_rd_data;
                            tx_fifo_rd_en_r <= '1';
                            tx_fsm          <= TX_SEND_LO;
                            last_byte_sent_r <= '0';
                        else
                            if last_byte_sent_r = '1' then
                                tx_done_hold_r <= 4;
                                last_byte_sent_r <= '0';
                            end if;
                            if tx_done_hold_r > 0 then
                                tx_done_hold_r <= tx_done_hold_r - 1;
                            end if;
                        end if;
                    when TX_SEND_LO =>
                        tx_fsm <= TX_SEND_HI;
                    when TX_SEND_HI =>
                        tx_fsm <= TX_IDLE;
                        last_byte_sent_r <= '1';
                end case;
            end if;
        end if;
    end process;

    -- TX output drivers (combinational)
    tx_en <= '1' when tx_fsm = TX_SEND_LO or tx_fsm = TX_SEND_HI else '0';
    txd   <= head_r(3 downto 0) when tx_fsm = TX_SEND_LO else
             head_r(7 downto 4) when tx_fsm = TX_SEND_HI else
             "0000";

    -- TX_DONE pulse: frame finished + FIFO drained (combinational)
    tx_done_pulse_r <= '1' when tx_done_hold_r > 0
                              and tx_fsm = TX_IDLE
                              and tx_fifo_rd_empty = '1' else '0';

    -- MII pins not used in this MVP are held low (PHY straps keep default config)
    mdio <= '0';
    mdc  <= '0';

    --------------------------------------------------------------------
    -- MMIO core_clk process
    --------------------------------------------------------------------
    process(clk)
        variable v_rx_cell : std_logic_vector(63 downto 0);
        variable v_status  : unsigned(63 downto 0);
        variable v_enable  : unsigned(63 downto 0);
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                mac_en_r               <= '0';
                rx_en_r                <= '0';
                tx_en_r                <= '0';
                rx_error_sticky_r      <= '0';
                rx_overflow_sticky_r   <= '0';
                tx_done_sticky_r       <= '0';
                rx_len_sticky_r        <= (others => '0');
                tx_done_prev           <= '0';
                rx_end_prev            <= '0';
                rx_burst_state         <= RX_IDLE;
                rx_burst_pc            <= 0;
                rx_burst_idle          <= 0;
                rx_cell                <= (others => '0');
                rx_fifo_rd_en          <= '0';
                prev_re                <= '0';
                prev_we                <= '0';
                tx_burst_state         <= TX_IDLE;
                tx_burst_pc            <= 0;
                tx_wdata_r             <= (others => '0');
                tx_fifo_wr_en          <= '0';
                tx_fifo_wr_data        <= (others => '0');
                ready                  <= '0';
                rdata                  <= (others => '0');
            else
                ready <= '0';
                rdata <= (others => '0');

                -- TX_DONE sticky: frame drained (2-flop synced pulse edge)
                if tx_done_sync_2 = '1' and tx_done_prev = '0' then
                    tx_done_sticky_r <= '1';
                end if;
                tx_done_prev <= tx_done_sync_2;

                -- RX end-of-frame stickies: frame-end synced pulse edge
                if rx_end_sync_2 = '1' and rx_end_prev = '0' then
                    rx_len_sticky_r <= rx_len_sync_2;
                    if end_err_sync_2 = '1' then
                        rx_error_sticky_r <= '1';
                    end if;
                    if end_ovr_sync_2 = '1' then
                        rx_overflow_sticky_r <= '1';
                    end if;
                end if;
                rx_end_prev <= rx_end_sync_2;

                -- scalar CONTROL write: enable latches + clear sticky errors (bit4)
                if we = '1' and sel_control = '1' then
                    -- bit0 is a one-shot PHY reset pulse (handled in the PHY
                    -- reset process) and must NOT overwrite the enable latches
                    if wdata(0) = '0' then
                        mac_en_r <= wdata(1);
                        rx_en_r  <= wdata(2);
                        tx_en_r  <= wdata(3);
                    end if;
                    if wdata(4) = '1' then
                        rx_error_sticky_r    <= '0';
                        rx_overflow_sticky_r <= '0';
                    end if;
                    ready <= '1';
                    rdata <= (others => '0');
                elsif re = '1' and sel_control = '1' then
                    -- scalar CONTROL read (enable bits)
                    v_enable := (others => '0');
                    if mac_en_r = '1' then v_enable(1) := '1'; end if;
                    if rx_en_r  = '1' then v_enable(2) := '1'; end if;
                    if tx_en_r  = '1' then v_enable(3) := '1'; end if;
                    ready <= '1';
                    rdata <= std_logic_vector(v_enable);
                elsif re = '1' and sel_status = '1' then
                    -- scalar STATUS read
                    v_status := (others => '0');
                    if crs_sync_2          = '1' then v_status(0) := '1'; end if;
                    if rx_fifo_rd_empty    = '0' then v_status(1) := '1'; end if;
                    if rx_error_sticky_r   = '1' then v_status(2) := '1'; end if;
                    if tx_fifo_wr_empty    = '0' then v_status(3) := '1'; end if;
                    if tx_done_sticky_r    = '1' then v_status(4) := '1'; end if;
                    if rx_overflow_sticky_r = '1' then v_status(5) := '1'; end if;
                    if col_sync_2          = '1' then v_status(6) := '1'; end if;
                    ready <= '1';
                    rdata <= std_logic_vector(v_status);
                elsif re = '1' and sel_rx_len = '1' then
                    -- scalar RX_LEN read
                    ready <= '1';
                    rdata <= std_logic_vector(to_unsigned(to_integer(unsigned(rx_len_sticky_r)), 64));
                elsif we = '1' and sel_tx_start = '1' then
                    -- scalar TX_START write (clears TX_DONE sticky)
                    tx_done_sticky_r <= '0';
                    ready <= '1';
                    rdata <= (others => '0');
                elsif re = '1' and sel_rx_data = '1' then
                    -- multi-cycle RX_DATA read (burst)
                    if rx_burst_state = RX_IDLE then
                        -- entry cycle: schedule the first pop now, so the FIFO
                        -- pops one edge later, in the very next fill cycle
                        rx_burst_state <= RX_RUNNING;
                        rx_burst_pc    <= 0;
                        rx_burst_idle  <= 0;
                        rx_cell        <= (others => '0');
                        rx_fifo_rd_en  <= '1';
                        ready          <= '0';
                        rdata          <= (others => '0');
                    elsif rx_burst_state = RX_RUNNING then
                        ready <= '0';
                        if rx_fifo_rd_empty = '0' then
                            -- pop one byte this cycle; cell position tracks
                            -- the FIFO pop stream (pc == pop count)
                            v_rx_cell := rx_cell;
                            v_rx_cell(8*rx_burst_pc + 7 downto 8*rx_burst_pc) := rx_fifo_rd_data;
                            rx_cell         <= v_rx_cell;
                            rx_burst_pc     <= rx_burst_pc + 1;
                            rx_burst_idle   <= 0;
                            -- stop the pop at the final (8th) fill so no extra
                            -- byte is consumed after the burst completes
                            if rx_burst_pc = 7 then
                                rx_fifo_rd_en    <= '0';
                                rx_burst_state  <= RX_DONE;
                                ready            <= '1';
                                rdata            <= v_rx_cell;
                            else
                                rx_fifo_rd_en    <= '1';
                            end if;
                        else
                            -- FIFO empty: count idle cycles, bail out if stuck
                            rx_burst_idle <= rx_burst_idle + 1;
                            rx_fifo_rd_en <= '0';
                            if rx_burst_idle >= 16 then
                                rx_burst_state <= RX_DONE;
                                ready          <= '1';
                                rdata          <= rx_cell;
                            end if;
                        end if;
                    else -- RX_DONE: hold ready='1' + rdata until re falls
                        ready          <= '1';
                        rdata          <= rx_cell;
                        rx_fifo_rd_en  <= '0';
                    end if;
                elsif we = '1' and sel_tx_data = '1' then
                    -- multi-cycle TX_DATA write (burst, stalls on full)
                    tx_fifo_wr_data <= "00000000";
                    if tx_burst_state = TX_IDLE then
                        tx_burst_state <= TX_RUNNING;
                        tx_burst_pc    <= 0;
                        tx_wdata_r     <= wdata;
                        tx_fifo_wr_en  <= '0';
                        ready          <= '0';
                        rdata          <= (others => '0');
                    elsif tx_burst_state = TX_RUNNING then
                        ready <= '0';
                        if tx_fifo_wr_full = '0' then
                            -- push one byte this cycle
                            tx_fifo_wr_data <= tx_wdata_r(8*tx_burst_pc + 7 downto 8*tx_burst_pc);
                            tx_fifo_wr_en   <= '1';
                            tx_burst_pc     <= tx_burst_pc + 1;
                            if tx_burst_pc = 7 then
                                tx_burst_state <= TX_DONE;
                                ready          <= '1';
                                rdata          <= (others => '0');
                            end if;
                        end if;
                        -- else: stall (retry next cycle) - retry same byte
                    else -- TX_DONE: hold ready='1' until we falls
                        ready          <= '1';
                        rdata          <= (others => '0');
                        tx_fifo_wr_en  <= '0';
                    end if;
                end if;

                -- release guard: detect the entry signal's falling edge so a
                -- fast re-entry (next burst command) can't see the stale DONE
                -- state and re-report the previous cell
                if (prev_re = '1' and re = '0') or (prev_we = '1' and we = '0') then
                    rx_burst_state   <= RX_IDLE;
                    rx_burst_pc      <= 0;
                    rx_burst_idle    <= 0;
                    rx_fifo_rd_en    <= '0';
                    tx_burst_state   <= TX_IDLE;
                    tx_burst_pc      <= 0;
                    tx_fifo_wr_en    <= '0';
                end if;
                prev_re <= re;
                prev_we <= we;
            end if;
        end if;
    end process;

end architecture rtl;

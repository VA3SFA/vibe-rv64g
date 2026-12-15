-- DDR3L controller for the RV64G core on the Digilent ARTY A7 100T (Phase 7).
--
-- ============================================================================
-- BEHAVIORAL / SIMULATION-CLASS CONTROLLER — HONEST SCOPE
-- ============================================================================
-- This is a from-scratch, behavioral model of a 16-bit DDR3L SDRAM (target: MT41K128M16JT-125)
-- geometry: 128 Meg x 16 (16 Meg x 16 x 8 banks), Row A[13:0] (16K rows),
-- Bank BA[2:0] (8 banks), Col A[9:0] (1K columns x 16 bits). Refresh ~8K.
-- Board operating point: 667 MT/s @ 333.3 MHz I/O clock (core runs at 50 MHz).
--
-- This model implements the controller-side command/address timing and the
-- MMIO register interface in full, plus an internal behavioral scratch RAM
-- that reads back the data written earlier. It is NOT a physics-accurate PHY
-- and cannot be driven into a real board: the board's fixed DDR3L pinout is
-- not available locally (Digilent MIG flow is out of scope), so no working
-- board-verified DDR3L is claimed. All timing constants below are integer
-- core-clock cycles chosen to represent tRC/tRP/tRCD/CL-ish windows — they
-- are NOT datasheet-accurate physics.
-- ============================================================================
--
-- Memory-mapped MMIO interface (256-byte window, base 0x40008000):
--   +0x00  CMD   (write)  0x01 INIT/ACT, 0x02 WRITE burst, 0x03 READ burst,
--                     0x04 AUTO-REFRESH (no-op-ish: RAS_n window, no data),
--                     0x05 STATUS POLL (no-op acknowledgement)
--   +0x04  DATA  (r/w)    the current 64-bit transaction word
--   +0x01  ROW   (write)  16-bit row address (bits [13:0] used physically)
--   +0x03  BANK  (write)  3-bit bank
--   +0x10  STATE (read)   b0 busy, b1 done, b2 error
--   everything else: reads return 0, writes are no-op accepts
--
-- Bus protocol (matches the fabric): one write/read handshake; bus_ready is
-- asserted for exactly one clock cycle after re/we. Registered read.
--
-- PHY side: DQ is driven on WRITE and driven Hi-Z on READ (input from the
-- behavioral memory model in the testbench). DQS is toggled to mark each
-- 16-bit word window (single DQS pulse per column). DM is held low (no data
-- mask). ODT is held low. RAS/CAS/WE/BA/A are driven by the FSM.
--
-- Arbitration: the fabric is expected to present exactly one hart (the
-- winning hart per the 4-hart priority arbiter, lowest hart_id wins; the
-- testbench simulates hart 0 winning at boot). The controller pins a
-- "current winner" state from the first ready request and accepts bus
-- traffic only from that hart. A non-winning hart gets bus_ready = '0'.
-- ============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ddr3l_controller is
    port (
        clk         : in  std_logic;
        rst_n       : in  std_logic;
        -- multi-core request signals (fabric presents the winning hart)
        hart_id     : in  std_logic_vector(3 downto 0);
        hart_ready  : in  std_logic;
        hart_busy   : in  std_logic;
        -- system-bus MMIO handshake
        bus_addr    : in  std_logic_vector(31 downto 0);
        bus_wdata   : in  std_logic_vector(63 downto 0);
        bus_we      : in  std_logic;
        bus_re      : in  std_logic;
        bus_rdata   : out std_logic_vector(63 downto 0);
        bus_ready   : out std_logic;
        -- PHY side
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
end entity ddr3l_controller;

architecture rtl of ddr3l_controller is

    -- Behavioral timing constants (integer core-clock cycles; NOT datasheet physics)
    constant ACT_CYCLES   : integer :=  5;   -- RAS_n hold (tRCD-ish)
    constant WORD_CYCLES  : integer :=  4;   -- per-column data window
    constant CL_CYCLES    : integer :=  4;   -- tCAS-ish read latency
    constant PRE_CYCLES   : integer :=  4;   -- tRP-ish precharge

    -- MMIO register offsets (within the 256-byte window)
    constant REG_CMD   : integer := 0;
    constant REG_ROW   : integer := 1;
    constant REG_BANK  : integer := 3;
    constant REG_DATA  : integer := 4;
    constant REG_STATE : integer := 16;

    -- CMD values
    constant CMD_ACT         : std_logic_vector(7 downto 0) := x"01";
    constant CMD_WRITE       : std_logic_vector(7 downto 0) := x"02";
    constant CMD_READ        : std_logic_vector(7 downto 0) := x"03";
    constant CMD_AUTO_REFRESH: std_logic_vector(7 downto 0) := x"04";
    constant CMD_STATUS_POLL : std_logic_vector(7 downto 0) := x"05";

    type fsm_state is (IDLE, ACT,
                       WRITE_WORD, WRITE_GAP, WRITE_PRECHARGE,
                       READ_CL, READ_WORD, READ_GAP, READ_PRECHARGE);

    -- Behavioral scratch RAM: 8 banks x 1024 row slots (row[9:0], bits [13:10] ignored)
    -- 64-bit words, simulation-class only. Not the physical 16 Meg x 16 device.
    type ram_t is array (0 to 8191) of std_logic_vector(63 downto 0);
    signal scratch : ram_t := (others => (others => '0'));

    -- Arbitration
    signal winner_id : std_logic_vector(3 downto 0) := "1111";  -- "1111" = none pinned
    signal accept_arb : std_logic;

    -- MMIO registers
    signal row_s  : std_logic_vector(15 downto 0) := (others => '0');
    signal bank_s : std_logic_vector(2 downto 0)  := (others => '0');
    signal data_s : std_logic_vector(63 downto 0) := (others => '0');
    signal last_word : std_logic_vector(63 downto 0) := (others => '0');

    -- Transaction latches
    signal pending_valid : std_logic;
    signal pending_cmd   : std_logic_vector(7 downto 0) := (others => '0');
    signal current_cmd   : std_logic_vector(7 downto 0) := (others => '0');
    signal scratch_idx   : integer range 0 to 8191 := 0;

    -- FSM
    signal fsm : fsm_state := IDLE;
    signal busy_s  : std_logic := '0';
    signal done_s  : std_logic := '1';
    signal error_s : std_logic := '0';

    signal word_idx   : integer range 0 to 3 := 0;
    signal word_count : integer range 0 to WORD_CYCLES := 0;
    signal phase_count : integer range 0 to 64 := 0;
    signal rdata_buf : std_logic_vector(63 downto 0) := (others => '0');

    signal reg_addr : integer range 0 to 255 := 0;

begin

    -- DM / ODT: held low (no data mask, no ODT)
    dm  <= '0';
    odt <= '0';

    reg_addr <= to_integer(unsigned(bus_addr(7 downto 0)));

    accept_arb <= '1' when (hart_ready = '1' and hart_busy = '0'
                           and (winner_id = "1111" or hart_id = winner_id))
                else '0';

    -- ----------------------------------------------------------------------
    -- Priority arbitration (single-port presentation, lowest hart_id wins at
    -- the fabric level; the first ready request pins the current winner).
    -- ----------------------------------------------------------------------
    arbitration_pr : process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                winner_id <= "1111";
            elsif hart_ready = '0' then
                winner_id <= "1111";            -- slot released: re-arbitrate
            elsif winner_id = "1111" or hart_id = winner_id then
                winner_id <= hart_id;
            end if;
        end if;
    end process arbitration_pr;

    -- ----------------------------------------------------------------------
    -- MMIO bus handshake (registered read, one-cycle ready, one-cycle write).
    -- Writes are accepted only when the FSM is IDLE (frozen registers during
    -- a transaction); reads are always accepted (arbitration gate only).
    -- ----------------------------------------------------------------------
    mmio_pr : process(clk)
        variable read_v : std_logic_vector(63 downto 0);
    begin
        if rising_edge(clk) then
            bus_ready <= '0';
            if rst_n = '0' then
                bus_rdata <= (others => '0');
                row_s     <= (others => '0');
                bank_s    <= (others => '0');
                data_s    <= (others => '0');
            elsif accept_arb = '1' then
                if bus_re = '1' then
                    read_v := (others => '0');
                    case reg_addr is
                        when REG_DATA =>
                            read_v := last_word;
                        when REG_ROW =>
                            read_v := std_logic_vector(resize(unsigned(row_s), 64));
                        when REG_BANK =>
                            read_v := std_logic_vector(resize(unsigned(bank_s), 64));
                        when REG_STATE =>
                            if busy_s  = '1' then read_v(0) := '1'; end if;
                            if done_s  = '1' then read_v(1) := '1'; end if;
                            if error_s = '1' then read_v(2) := '1'; end if;
                        when others =>
                            read_v := (others => '0');
                    end case;
                    bus_rdata <= read_v;
                    bus_ready <= '1';
                end if;
                if bus_we = '1' and fsm = IDLE then
                    report "DBG DUT we=1 addr=" & integer'image(reg_addr) & " wdata=" & integer'image(to_integer(unsigned(bus_wdata(7 downto 0)))) severity note;
                    case reg_addr is
                        when REG_CMD =>
                            pending_cmd   <= bus_wdata(7 downto 0);
                            pending_valid <= '1';
                        when REG_DATA =>
                            data_s <= bus_wdata;
                        when REG_ROW =>
                            row_s <= bus_wdata(15 downto 0);
                        when REG_BANK =>
                            bank_s <= bus_wdata(2 downto 0);
                        when others =>
                            null;   -- no-op accept
                    end case;
                    bus_ready <= '1';
                end if;
            end if;
        end if;
    end process mmio_pr;

    -- ----------------------------------------------------------------------
    -- Command FSM: IDLE -> ACT -> WRITE / READ -> PRECHARGE -> IDLE.
    -- Outputs are driven from this single process (the PHY side).
    -- ----------------------------------------------------------------------
    fsm_pr : process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                report "DBG fsm reset edge rst=" & std_logic'image(rst_n) & " pv=" & std_logic'image(pending_valid) severity note;
                fsm          <= IDLE;
                pending_valid <= '0';
                current_cmd  <= (others => '0');
                busy_s       <= '0';
                done_s       <= '1';
                error_s      <= '0';
                word_idx     <= 0;
                word_count   <= 0;
                phase_count  <= 0;
                rdata_buf    <= (others => '0');
                last_word    <= (others => '0');
                scratch_idx  <= 0;
                -- all PHY outputs driven to idle
                ras_n  <= '1';
                cas_n  <= '1';
                we_n   <= '1';
                ba     <= (others => '0');
                a      <= (others => '0');
                dq     <= (others => 'Z');
                dqs_p  <= '0';
                dqs_n  <= '1';
            else
                -- ---- PHY outputs for the current state ----
                case fsm is
                    when IDLE =>
                        ras_n  <= '1';
                        cas_n  <= '1';
                        we_n   <= '1';
                        ba     <= (others => '0');
                        a      <= (others => '0');
                        dq     <= (others => 'Z');
                        dqs_p  <= '0';
                        dqs_n  <= '1';
                    when ACT =>
                        ras_n  <= '0';
                        cas_n  <= '1';
                        we_n   <= '1';
                        ba     <= bank_s;
                        a      <= row_s(13 downto 0);
                        dq     <= (others => 'Z');
                        dqs_p  <= '0';
                        dqs_n  <= '1';
                    when WRITE_WORD =>
                        ras_n  <= '0';
                        cas_n  <= '0';
                        we_n   <= '0';
                        ba     <= bank_s;
                        a      <= row_s(13 downto 0);
                        -- drive this column's 16-bit word (MSB-first burst, col 0 = DATA[63:48])
                        dq     <= data_s(63 - 16*word_idx downto 48 - 16*word_idx);
                        dqs_p  <= '1';
                        dqs_n  <= '0';
                    when WRITE_GAP =>
                        ras_n  <= '0';
                        cas_n  <= '0';
                        we_n   <= '0';
                        ba     <= bank_s;
                        a      <= row_s(13 downto 0);
                        dq     <= (others => 'Z');
                        dqs_p  <= '0';
                        dqs_n  <= '1';
                    when WRITE_PRECHARGE =>
                        ras_n  <= '0';
                        cas_n  <= '1';
                        we_n   <= '1';
                        ba     <= bank_s;
                        a      <= row_s(13 downto 0);
                        dq     <= (others => 'Z');
                        dqs_p  <= '0';
                        dqs_n  <= '1';
                    when READ_CL =>
                        ras_n  <= '0';
                        cas_n  <= '0';
                        we_n   <= '1';
                        ba     <= bank_s;
                        a      <= row_s(13 downto 0);
                        dq     <= (others => 'Z');
                        dqs_p  <= '0';
                        dqs_n  <= '1';
                    when READ_WORD =>
                        ras_n  <= '0';
                        cas_n  <= '0';
                        we_n   <= '1';
                        ba     <= bank_s;
                        a      <= row_s(13 downto 0);
                        dq     <= (others => 'Z');   -- accept the TB's behavioral memory
                        dqs_p  <= '1';
                        dqs_n  <= '0';
                    when READ_GAP =>
                        ras_n  <= '0';
                        cas_n  <= '0';
                        we_n   <= '1';
                        ba     <= bank_s;
                        a      <= row_s(13 downto 0);
                        dq     <= (others => 'Z');
                        dqs_p  <= '0';
                        dqs_n  <= '1';
                    when READ_PRECHARGE =>
                        ras_n  <= '0';
                        cas_n  <= '1';
                        we_n   <= '1';
                        ba     <= bank_s;
                        a      <= row_s(13 downto 0);
                        dq     <= (others => 'Z');
                        dqs_p  <= '0';
                        dqs_n  <= '1';
                    when others =>
                        ras_n  <= '1';
                        cas_n  <= '1';
                        we_n   <= '1';
                        ba     <= (others => '0');
                        a      <= (others => '0');
                        dq     <= (others => 'Z');
                        dqs_p  <= '0';
                        dqs_n  <= '1';
                end case;

                report "DBG FSM idle=" & boolean'image(fsm = IDLE) & " pv=" & std_logic'image(pending_valid) & " addr=" & integer'image(reg_addr) & " we=" & std_logic'image(bus_we) & " rst=" & std_logic'image(rst_n) & " pcmd=" & std_logic'image(pending_cmd(0)) severity note;

                -- ---- transaction start ----
                if pending_valid = '1' and fsm = IDLE then
                    report "DBG DUT txn start cmd=" & integer'image(to_integer(unsigned(pending_cmd))) severity note;
                    current_cmd   <= pending_cmd;
                    pending_valid <= '0';
                    scratch_idx   <= to_integer(unsigned(bank_s)) * 1024
                                   + to_integer(unsigned(row_s(9 downto 0)));
                    word_idx      <= 0;
                    word_count    <= WORD_CYCLES;
                    phase_count   <= 0;
                    rdata_buf     <= (others => '0');
                    busy_s        <= '1';
                    done_s        <= '0';
                    error_s       <= '0';
                    case pending_cmd is
                        when CMD_ACT | CMD_WRITE | CMD_READ | CMD_AUTO_REFRESH =>
                            fsm <= ACT;
                        when CMD_STATUS_POLL =>
                            busy_s <= '0';
                            done_s <= '1';
                            fsm <= IDLE;
                        when others =>
                            -- illegal command: no-op accept with error flag
                            busy_s <= '0';
                            done_s <= '1';
                            error_s <= '1';
                            fsm <= IDLE;
                    end case;
                else
                    -- ---- state transitions ----
                    case fsm is
                        when IDLE =>
                            null;

                        when ACT =>
                            if phase_count = ACT_CYCLES then
                                phase_count <= 0;
                                case current_cmd is
                                    when CMD_ACT | CMD_AUTO_REFRESH =>
                                        busy_s <= '0';
                                        done_s <= '1';
                                        fsm <= IDLE;
                                    when CMD_WRITE =>
                                        fsm <= WRITE_WORD;
                                    when CMD_READ =>
                                        fsm <= READ_CL;
                                    when others =>
                                        busy_s <= '0';
                                        done_s <= '1';
                                        fsm <= IDLE;
                                end case;
                            else
                                phase_count <= phase_count + 1;
                            end if;

                        when WRITE_WORD =>
                            if word_count = 1 then
                                if word_idx = 3 then
                                    phase_count <= 0;
                                    fsm <= WRITE_PRECHARGE;
                                else
                                    word_idx <= word_idx + 1;
                                    word_count <= WORD_CYCLES;
                                    fsm <= WRITE_GAP;
                                end if;
                            else
                                word_count <= word_count - 1;
                            end if;

                        when WRITE_GAP =>
                            fsm <= WRITE_WORD;

                        when WRITE_PRECHARGE =>
                            if phase_count = PRE_CYCLES then
                                scratch(scratch_idx) <= data_s;   -- behavioral storage
                                last_word <= data_s;
                                busy_s <= '0';
                                done_s <= '1';
                                fsm <= IDLE;
                            else
                                phase_count <= phase_count + 1;
                            end if;

                        when READ_CL =>
                            if phase_count = CL_CYCLES then
                                phase_count <= 0;
                                word_count <= WORD_CYCLES;
                                fsm <= READ_WORD;
                            else
                                phase_count <= phase_count + 1;
                            end if;

                        when READ_WORD =>
                            if word_count = 1 then
                                -- capture this column's 16-bit word at window end
                                rdata_buf(63 - 16*word_idx downto 48 - 16*word_idx) <= dq;
                                if word_idx = 3 then
                                    phase_count <= 0;
                                    fsm <= READ_PRECHARGE;
                                else
                                    word_idx <= word_idx + 1;
                                    word_count <= WORD_CYCLES;
                                    fsm <= READ_GAP;
                                end if;
                            else
                                word_count <= word_count - 1;
                            end if;

                        when READ_GAP =>
                            fsm <= READ_WORD;

                        when READ_PRECHARGE =>
                            if phase_count = PRE_CYCLES then
                                if rdata_buf /= scratch(scratch_idx) then
                                    error_s <= '1';
                                end if;
                                last_word <= rdata_buf;
                                busy_s <= '0';
                                done_s <= '1';
                                fsm <= IDLE;
                            else
                                phase_count <= phase_count + 1;
                            end if;

                        when others =>
                            fsm <= IDLE;
                    end case;
                end if;
            end if;
        end if;
    end process fsm_pr;

end architecture rtl;

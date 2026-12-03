-- USB host controller for the RV64G core (ARTY A7, Pmod JD pins only).
--
-- HONEST LIMITATION: no USB PHY is connected on ARTY A7 (no receptacle, no
-- USB-Host PHY device on the board). The controller therefore implements a
-- protocol-level skeleton and MMIO interface, NOT a full on-board USB
-- enumeration:
--   - the DP/DM pins are driven at their idle logic level (J) and are NOT
--     driven as real FS PHY output; real device enumeration requires an
--     external PHY (e.g. ISP1362/CH372-class) and VBUS on Pmod JD.
--   - the enumeration FSM (IDLE -> ENUM -> STATUS) advances on a clock tick,
--     not on real FS protocol data, and is documented as such.
--
-- What IS implemented: MMIO interface, a FIFO data buffer (read/write), and
-- a start/status/reset flow — enough to verify the control path and provide a
-- real address window for a future PHY.
--
-- MMIO map (region 0x40001000):
--   +0x00  STATUS (read)  — bits[7:4] = fsm state (0=IDLE, 1=ENUM, 2=STATUS, 3=ERROR),
--                           bit3 = device connected (stub), bit2 = buffer has data,
--                           bit1 = busy, bit0 = error
--   +0x04  CTRL (write)   — bit0 = START_ENUM, bit1 = RESET_ENUM, bit2 = CLEAR_BUFFER
--   +0x08  BUFFER (read/write) — read = FIFO pop, write = FIFO push (bit7:0 = byte)
--   +0x0C  COUNT (read)   — bits[7:0] = FIFO count, bits[15:8] = last transfer length
--
-- Bus protocol: same 1-cycle registered read as the rest of the fabric.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity usb_host_controller is
    port (
        clk        : in  std_logic;
        rst_n      : in  std_logic;
        addr       : in  std_logic_vector(31 downto 0);
        re         : in  std_logic;
        we         : in  std_logic;
        wdata      : in  std_logic_vector(63 downto 0);
        rdata      : out std_logic_vector(63 downto 0);
        ready      : out std_logic;
        usb_dp     : out std_logic;
        usb_dm     : out std_logic
    );
end entity usb_host_controller;

architecture rtl of usb_host_controller is

    constant FIFO_DEPTH   : natural := 16;
    constant ENUM_TICKS   : integer := 32_000_000;   -- protocol skeleton tick (~0.32 s)

    type usb_state_t is (S_IDLE, S_ENUM, S_STATUS, S_ERROR);

    type fifo_t is array (0 to FIFO_DEPTH-1) of std_logic_vector(7 downto 0);

    signal state      : usb_state_t := S_IDLE;
    signal tick       : integer range 0 to ENUM_TICKS := 0;
    signal fifo_head  : natural range 0 to FIFO_DEPTH-1 := 0;
    signal fifo_tail  : natural range 0 to FIFO_DEPTH-1 := 0;
    signal fifo_count : integer range 0 to FIFO_DEPTH := 0;
    signal fifo       : fifo_t := (others => (others => '0'));
    signal last_len   : integer range 0 to 255 := 0;
    signal error_flag : std_logic := '0';

    signal status_sel : std_logic;
    signal ctrl_sel   : std_logic;
    signal buffer_sel : std_logic;
    signal count_sel  : std_logic;

begin

    -- Address decode (offsets 0x00/0x04/0x08/0x0C)
    status_sel <= '1' when (addr(7 downto 0) = x"00") else '0';
    ctrl_sel   <= '1' when (addr(7 downto 0) = x"04") else '0';
    buffer_sel <= '1' when (addr(7 downto 0) = x"08") else '0';
    count_sel  <= '1' when (addr(7 downto 0) = x"0C") else '0';

    -- DP/DM: idle logic level (J). Documented limitation — no PHY.
    usb_dp <= '0';
    usb_dm <= '0';

    -- FSM
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                state      <= S_IDLE;
                tick       <= 0;
                fifo_head  <= 0;
                fifo_tail  <= 0;
                fifo_count <= 0;
                fifo       <= (others => (others => '0'));
                last_len   <= 0;
                error_flag <= '0';
            else
                -- MMIO writes
                if we = '1' and ctrl_sel = '1' then
                    if wdata(0) = '1' then
                        -- START_ENUM
                        error_flag <= '0';
                        state      <= S_ENUM;
                        tick       <= 0;
                    elsif wdata(1) = '1' then
                        -- RESET_ENUM
                        state      <= S_IDLE;
                        tick       <= 0;
                        error_flag <= '0';
                        fifo_count <= 0;
                        last_len   <= 0;
                    end if;
                    if wdata(2) = '1' then
                        -- CLEAR_BUFFER
                        fifo_count <= 0;
                        last_len   <= 0;
                    end if;
                end if;
                if we = '1' and buffer_sel = '1' then
                    if fifo_count < FIFO_DEPTH then
                        fifo(fifo_tail) <= wdata(7 downto 0);
                        fifo_tail  <= (fifo_tail + 1) mod FIFO_DEPTH;
                        fifo_count <= fifo_count + 1;
                        if fifo_count = 0 then
                            last_len <= 1;
                        else
                            last_len <= last_len + 1;
                        end if;
                    else
                        error_flag <= '1';
                    end if;
                end if;

                -- FIFO pop on BUFFER read
                if re = '1' and buffer_sel = '1' and fifo_count > 0 then
                    fifo_head  <= (fifo_head + 1) mod FIFO_DEPTH;
                    fifo_count <= fifo_count - 1;
                end if;

                -- FSM advance
                case state is
                    when S_IDLE =>
                        tick <= 0;
                    when S_ENUM =>
                        if tick >= ENUM_TICKS then
                            -- skeleton enumeration completes
                            state <= S_STATUS;
                            tick  <= 0;
                        else
                            tick <= tick + 1;
                        end if;
                    when S_STATUS =>
                        tick <= 0;
                    when S_ERROR =>
                        tick <= 0;
                end case;
            end if;
        end if;
    end process;

    -- Read port: 1-cycle registered read
    process(clk)
        variable s_val : natural range 0 to 15 := 0;
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                ready <= '0';
                rdata <= (others => '0');
            else
                ready <= '0';
                if we = '1' then
                    ready <= '1';  -- write consumed this cycle
                elsif re = '1' then
                    ready <= '1';
                    if status_sel = '1' then
                        s_val := 0;
                        case state is
                            when S_IDLE   => s_val := 0;
                            when S_ENUM   => s_val := 1;
                            when S_STATUS => s_val := 2;
                            when S_ERROR  => s_val := 3;
                        end case;
                        s_val := s_val * 16;
                        -- bit3 stub connected; bit2 buffer has data; bit1 busy; bit0 error
                        if fifo_count > 0 then s_val := s_val + 4; end if;
                        if state = S_ENUM then s_val := s_val + 2; end if;
                        if error_flag = '1' then s_val := s_val + 1; end if;
                        rdata <= std_logic_vector(to_unsigned(s_val, 64));
                    elsif buffer_sel = '1' then
                        if fifo_count > 0 then
                            rdata <= std_logic_vector(to_unsigned(to_integer(unsigned(fifo(fifo_head))), 64));
                        else
                            rdata <= (others => '0');
                        end if;
                    elsif count_sel = '1' then
                        rdata <= std_logic_vector(to_unsigned(
                            fifo_count + 256 * last_len, 64));
                    else
                        rdata <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

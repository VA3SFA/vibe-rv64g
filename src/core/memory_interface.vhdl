-- Memory Interface for the RV64G CPU.
--
-- A 1-cycle-latency load/store wrapper around the system bus (driven by the
-- CPU). It:
--   - latches load/store arguments for 1 cycle,
--   - asserts the bus read/write (with byte enables for the access width),
--   - waits for the bus to report ready (1 cycle after the request),
--   - extracts the requested width from the bus-returned 8-byte window,
--   - sign/zero-extends the extracted bytes to 64 bits for the CPU.
--
-- The CPU pre-checks alignment (misaligned accesses trap before this module is
-- started); this module defensively reports `misaligned` as well.
--
-- Bus contract:
--   - for reads, the bus returns the 64-bit aligned cell containing byte addr
--     (ready='1' next cycle); this module extracts the width-requested bytes
--     at byte offset (addr & 7) from that cell
--   - for writes, byte_en[i] = '1' selects byte at (bus_addr+i) within the cell
--     (all bytes of a legal access stay in the same cell)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity memory_interface is
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        -- CPU -> MI
        start     : in  std_logic;
        addr      : in  std_logic_vector(31 downto 0);
        wdata     : in  std_logic_vector(63 downto 0);
        write_en  : in  std_logic;                        -- 1 = store, 0 = load
        width     : in  std_logic_vector(1 downto 0);     -- 00=8b, 01=16b, 10=32b, 11=64b
        sign_ext  : in  std_logic;                        -- 1 = signed (loads only)
        -- MI -> bus
        bus_addr  : out std_logic_vector(31 downto 0);
        bus_wdata : out std_logic_vector(63 downto 0);
        bus_we    : out std_logic;
        bus_byte_en : out std_logic_vector(7 downto 0);
        bus_re    : out std_logic;
        -- bus -> MI
        bus_rdata : in  std_logic_vector(63 downto 0);
        bus_ready : in  std_logic;
        -- MI -> CPU
        done      : out std_logic;
        data_out  : out std_logic_vector(63 downto 0);    -- valid when done='1'
        misaligned: out std_logic
    );
end entity memory_interface;

architecture rtl of memory_interface is

    type state_type is (IDLE, BUSY);
    signal state_reg : state_type := IDLE;

    -- latched args
    signal addr_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal wdata_r   : std_logic_vector(63 downto 0) := (others => '0');
    signal write_r   : std_logic := '0';
    signal width_r   : std_logic_vector(1 downto 0) := "00";
    signal sign_ext_r: std_logic := '0';

    -- handshake/result registers
    signal done_r    : std_logic := '0';
    signal data_r    : std_logic_vector(63 downto 0) := (others => '0');

    -- width helpers
    function width_bytes(w : std_logic_vector(1 downto 0)) return integer is
    begin
        case w is
            when "00" => return 1;
            when "01" => return 2;
            when "10" => return 4;
            when others => return 8;
        end case;
    end function;

    function byte_en_for(w : std_logic_vector(1 downto 0)) return std_logic_vector is
        variable b : std_logic_vector(7 downto 0) := (others => '0');
    begin
        case w is
            when "00" => b(0) := '1';
            when "01" => b(1 downto 0) := "11";
            when "10" => b(3 downto 0) := "1111";
            when others => b := (others => '1');
        end case;
        return b;
    end function;

    function extract(cell : std_logic_vector(63 downto 0); off : natural;
                     w : std_logic_vector(1 downto 0); se : std_logic) return std_logic_vector is
        variable result : std_logic_vector(63 downto 0) := (others => '0');
    begin
        case w is
            when "00" =>
                result(7 downto 0) := cell(8*off+7 downto 8*off);
                if se = '1' then
                    for i in 8 to 63 loop
                        result(i) := cell(8*off+7);
                    end loop;
                end if;
            when "01" =>
                result(15 downto 0) := cell(8*off+15 downto 8*off);
                if se = '1' then
                    for i in 16 to 63 loop
                        result(i) := cell(8*off+15);
                    end loop;
                end if;
            when "10" =>
                result(31 downto 0) := cell(8*off+31 downto 8*off);
                if se = '1' then
                    for i in 32 to 63 loop
                        result(i) := cell(8*off+31);
                    end loop;
                end if;
            when others =>
                result := cell;
        end case;
        return result;
    end function;

    -- misalignment: check against the access width (CPU normally traps earlier)
    function aligned(a : std_logic_vector(31 downto 0); w : std_logic_vector(1 downto 0)) return std_logic is
        variable n : integer;
    begin
        n := width_bytes(w);
        if (to_integer(unsigned(a(9 downto 0))) mod n) = 0 then
            return '1';
        else
            return '0';
        end if;
    end function;

begin

    done      <= done_r;
    data_out  <= data_r;
    misaligned <= '1' when (state_reg /= IDLE and aligned(addr_r, width_r) = '0') else '0';

    -- bus drive
    bus_addr    <= addr_r;
    bus_wdata   <= wdata_r;
    bus_we      <= write_r when write_r = '1' and state_reg = BUSY else '0';
    bus_re      <= not write_r when state_reg = BUSY else '0';
    bus_byte_en <= byte_en_for(width_r);

    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                state_reg <= IDLE;
                addr_r    <= (others => '0');
                wdata_r   <= (others => '0');
                write_r   <= '0';
                width_r   <= "00";
                sign_ext_r <= '0';
                done_r    <= '0';
                data_r    <= (others => '0');
            else
                case state_reg is
                    when IDLE =>
                        done_r <= '0';
                        if start = '1' then
                            addr_r    <= addr;
                            wdata_r   <= wdata;
                            write_r   <= write_en;
                            width_r   <= width;
                            sign_ext_r <= sign_ext;
                            state_reg <= BUSY;
                        end if;
                    when BUSY =>
                        if bus_ready = '1' then
                            -- capture the extracted data (for loads) and complete
                            data_r    <= extract(bus_rdata, to_integer(unsigned(addr_r(2 downto 0))), width_r, sign_ext_r);
                            done_r    <= '1';
                            state_reg <= IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;

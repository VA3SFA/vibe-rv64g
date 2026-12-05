-- Async FIFO (dual-clock, Gray-coded pointers).
-- All VHDL is written from scratch for this core.
--
-- Generic depth must be a power of two (>= 8).
--
-- Ports:
--   wr_clk / wr_rst_n / wr_en / wr_data / wr_full   -- write side (push)
--   rd_clk / rd_rst_n / rd_en / rd_data / rd_empty  -- read side (pop)
--
-- rd_data shows the head byte (show-ahead). wr_full is an over-estimate of
-- fullness (the synced read pointer lags the real one by ~2 wr_clk cycles),
-- so a push may be refused slightly early rather than late - that is the
-- safe direction. wr_empty is the write-domain "has data" view (same stale-lag
-- characteristics); it is used to report TX_BUSY - stale readings are a safe
-- direction (a spurious '0' just means the CPU will retry the read).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity async_fifo is
    generic (
        WIDTH : natural := 8;
        DEPTH : natural := 2048
    );
    port (
        wr_clk   : in  std_logic;
        wr_rst_n : in  std_logic;
        wr_en    : in  std_logic;
        wr_data  : in  std_logic_vector(WIDTH-1 downto 0);
        wr_full  : out std_logic;
        wr_empty : out std_logic;
        rd_clk   : in  std_logic;
        rd_rst_n : in  std_logic;
        rd_en    : in  std_logic;
        rd_data  : out std_logic_vector(WIDTH-1 downto 0);
        rd_empty : out std_logic
    );
end entity async_fifo;

architecture rtl of async_fifo is

    function clog2(n : natural) return natural is
        variable v : natural := 0;
        variable p : natural := 1;
    begin
        while p < n loop
            p := p * 2;
            v := v + 1;
        end loop;
        return v;
    end function;

    function bin2gray(b : unsigned) return unsigned is
    begin
        return b xor shift_right(b, 1);
    end function bin2gray;

    constant ADR_BITS : natural := clog2(DEPTH);
    constant CNT_BITS : natural := ADR_BITS + 1;
    subtype cnt_t is unsigned(CNT_BITS-1 downto 0);
    type mem_t is array (0 to DEPTH-1) of std_logic_vector(WIDTH-1 downto 0);

    signal mem : mem_t := (others => (others => '0'));

    -- write-domain registers
    signal wr_cnt_r : cnt_t := (others => '0');
    signal wr_gray_r : cnt_t := (others => '0');
    signal rd_gray_sync1 : cnt_t := (others => '0');
    signal rd_gray_sync2 : cnt_t := (others => '0');

    -- read-domain registers
    signal rd_cnt_r  : cnt_t := (others => '0');
    signal rd_gray_r : cnt_t := (others => '0');
    signal wr_gray_sync1 : cnt_t := (others => '0');
    signal wr_gray_sync2 : cnt_t := (others => '0');

begin

    -- write side
    process(wr_clk)
        variable next_gray : cnt_t;
    begin
        if rising_edge(wr_clk) then
            if wr_rst_n = '0' then
                wr_cnt_r      <= (others => '0');
                wr_gray_r     <= (others => '0');
                rd_gray_sync1 <= (others => '0');
                rd_gray_sync2 <= (others => '0');
                wr_full       <= '0';
                wr_empty      <= '1';
            else
                rd_gray_sync1 <= rd_gray_r;
                rd_gray_sync2 <= rd_gray_sync1;
                wr_empty <= '1' when rd_gray_sync2 = wr_gray_r else '0';

                if wr_en = '1' and wr_full = '0' then
                    mem(to_integer(wr_cnt_r(ADR_BITS-1 downto 0))) <= wr_data;
                    wr_cnt_r  <= wr_cnt_r + 1;
                    wr_gray_r <= bin2gray(wr_cnt_r + 1);
                end if;

                next_gray := bin2gray(wr_cnt_r + 1);
                wr_full   <= '1' when (next_gray(CNT_BITS-1) = not rd_gray_sync2(CNT_BITS-1)
                                       and next_gray(CNT_BITS-2 downto 0) = rd_gray_sync2(CNT_BITS-2 downto 0)) else '0';
            end if;
        end if;
    end process;

    -- read side
    process(rd_clk)
    begin
        if rising_edge(rd_clk) then
            if rd_rst_n = '0' then
                rd_cnt_r      <= (others => '0');
                rd_gray_r     <= (others => '0');
                wr_gray_sync1 <= (others => '0');
                wr_gray_sync2 <= (others => '0');
                rd_empty      <= '1';
            else
                wr_gray_sync1 <= wr_gray_r;
                wr_gray_sync2 <= wr_gray_sync1;

                if rd_en = '1' and rd_empty = '0' then
                    -- pop the head
                    rd_cnt_r  <= rd_cnt_r + 1;
                    rd_gray_r <= bin2gray(rd_cnt_r + 1);
                end if;

                rd_empty  <= '1' when rd_gray_r = wr_gray_sync2 else '0';
            end if;
        end if;
    end process;

    -- combinational show-ahead: rd_data = the head byte
    rd_data <= mem(to_integer(rd_cnt_r(ADR_BITS-1 downto 0)));

end architecture rtl;

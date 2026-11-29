-- 32 KiB byte-addressable BRAM for the RV64G core.
--
-- Physical layout: 4096 cells x 64 bits (byte address -> cell addr(14 downto 3)).
-- Bus contract (matches the rest of the fabric):
--   - re = '1'  -> latch the 64-bit aligned cell containing byte addr;
--                  rdata = that cell, ready = '1' next cycle (registered read)
--   - we = '1'  -> write bytes selected by byte_en (byte i = byte at (addr+i),
--                  all within the same 64-bit cell; misaligned accesses trap
--                  upstream); ready = '1' next cycle
--
-- The caller extracts the width-requested bytes from the cell at offset
-- (addr & 7); legal RV64 loads/stores never cross a cell boundary (misaligned
-- accesses trap in the CPU before reaching this module).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.program_pkg.all;

entity memory is
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        addr      : in  std_logic_vector(31 downto 0);
        re        : in  std_logic;
        we        : in  std_logic;
        wdata     : in  std_logic_vector(63 downto 0);
        byte_en   : in  std_logic_vector(7 downto 0);
        rdata     : out std_logic_vector(63 downto 0);
        ready     : out std_logic
    );
end entity memory;

architecture rtl of memory is

    signal bram : cell_array_t := prog_init;   -- 4096 cells (32 KiB)

begin

    process(clk)
        variable idx : natural;
        variable off : natural;
    begin
        if rising_edge(clk) then
            ready <= '0';
            if rst_n = '0' then
                rdata <= (others => '0');
            elsif re = '1' then
                idx := to_integer(unsigned(addr(14 downto 3)));
                if idx < 4096 then
                    rdata <= bram(idx);
                else
                    rdata <= (others => '0');
                end if;
                ready <= '1';
            end if;

            if we = '1' then
                -- apply byte-wise writes; all bytes of a legal access stay
                -- within the same cell (CPU traps misaligned accesses)
                idx := to_integer(unsigned(addr(14 downto 3)));
                off := to_integer(unsigned(addr(2 downto 0)));
                if idx < 4096 then
                    for i in 0 to 7 loop
                        if byte_en(i) = '1' then
                            bram(idx)(8*(off+i)+7 downto 8*(off+i))
                                <= wdata(8*i+7 downto 8*i);
                        end if;
                    end loop;
                end if;
                ready <= '1';
            end if;
        end if;
    end process;

end architecture rtl;

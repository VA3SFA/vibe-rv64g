-- program_pkg.vhdl — placeholder for the hand-assembled test program.
--
-- Phase 4 generates this file from prog/test_program.hex. For now it holds
-- zeroed content (the memory starts blank). Replace with generate step.
--
-- 32 KiB of program memory, addressed as 8-byte cells:
--   PROG_CELLS = 4096

library ieee;
use ieee.std_logic_1164.all;

package program_pkg is

    type cell_array_t is array (0 to 4095) of std_logic_vector(63 downto 0);

    -- placeholder: all-zero memory. Override by regenerating from the hex.
    constant prog_init : cell_array_t := (others => (others => '0'));

    constant PROG_SIZE : natural := 4096;

end package program_pkg;

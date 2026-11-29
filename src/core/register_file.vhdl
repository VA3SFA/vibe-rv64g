-- Register File for the RISC-V RV64G CPU.
-- 32 x 64-bit registers, 2 asynchronous read ports, 1 synchronous write port.
-- x0 always reads zero; writes to x0 are discarded.
-- On reset, all registers are cleared to zero.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity register_file is
    port (
        clk         : in  std_logic;
        rst_n       : in  std_logic;
        read_addr1  : in  std_logic_vector(4 downto 0);
        read_addr2  : in  std_logic_vector(4 downto 0);
        read_data1  : out std_logic_vector(63 downto 0);
        read_data2  : out std_logic_vector(63 downto 0);
        write_en    : in  std_logic;
        write_addr  : in  std_logic_vector(4 downto 0);
        write_data  : in  std_logic_vector(63 downto 0)
    );
end entity register_file;

architecture rtl of register_file is
    type reg_file_t is array(0 to 31) of std_logic_vector(63 downto 0);
    signal reg_file : reg_file_t := (others => (others => '0'));
begin

    write_proc: process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                reg_file <= (others => (others => '0'));
            elsif write_en = '1' and unsigned(write_addr) /= 0 then
                reg_file(to_integer(unsigned(write_addr))) <= write_data;
            end if;
        end if;
    end process;

    -- x0 reads as zero
    read_data1 <= (others => '0') when unsigned(read_addr1) = 0 else
                  reg_file(to_integer(unsigned(read_addr1)));
    read_data2 <= (others => '0') when unsigned(read_addr2) = 0 else
                  reg_file(to_integer(unsigned(read_addr2)));

end architecture rtl;

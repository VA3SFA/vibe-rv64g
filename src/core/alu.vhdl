-- ALU for the RISC-V RV64G CPU (64-bit, combinational).
-- op encoding: 0000 ADD, 0001 SUB, 0010 AND, 0011 OR, 0100 XOR,
--              0101 SLL, 0110 SRL, 0111 SRA, 1000 SLT, 1001 SLTU.
-- Shift amount is src_b(5 downto 0) (RS2 for OP, shamt for OP-IMM).
-- eq/lt/ltu compare src_a/src_b directly and are used for branch decisions.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity alu is
    port (
        src_a   : in  std_logic_vector(63 downto 0);
        src_b   : in  std_logic_vector(63 downto 0);
        alu_op  : in  std_logic_vector(3 downto 0);
        result  : out std_logic_vector(63 downto 0);
        eq      : out std_logic;
        lt      : out std_logic;
        ltu     : out std_logic
    );
end entity alu;

architecture rtl of alu is
    signal shift_amt : unsigned(5 downto 0) := (others => '0');
begin

    shift_amt <= unsigned(src_b(5 downto 0));

    process(src_a, src_b, alu_op, shift_amt)
        variable a_u : unsigned(63 downto 0);
        variable b_u : unsigned(63 downto 0);
        variable a_s : signed(63 downto 0);
        variable b_s : signed(63 downto 0);
        variable res : unsigned(63 downto 0);
    begin
        a_u := unsigned(src_a);
        b_u := unsigned(src_b);
        a_s := signed(src_a);
        b_s := signed(src_b);
        res := (others => '0');

        case alu_op is
            when "0000" => res := a_u + b_u;                          -- ADD
            when "0001" => res := a_u - b_u;                          -- SUB
            when "0010" => res := a_u and b_u;                        -- AND
            when "0011" => res := a_u or b_u;                         -- OR
            when "0100" => res := a_u xor b_u;                        -- XOR
            when "0101" => res := shift_left(a_u, to_integer(shift_amt));   -- SLL
            when "0110" => res := shift_right(a_u, to_integer(shift_amt));  -- SRL
            when "0111" => res := unsigned(shift_right(a_s, to_integer(shift_amt))); -- SRA
            when "1000" =>                                            -- SLT
                if a_s < b_s then
                    res := to_unsigned(1, 64);
                else
                    res := (others => '0');
                end if;
            when "1001" =>                                            -- SLTU
                if a_u < b_u then
                    res := to_unsigned(1, 64);
                else
                    res := (others => '0');
                end if;
            when others => res := (others => '0');
        end case;

        result <= std_logic_vector(res);
        eq     <= '1' when a_u = b_u else '0';
        lt     <= '1' when a_s < b_s else '0';
        ltu    <= '1' when a_u < b_u else '0';
    end process;

end architecture rtl;

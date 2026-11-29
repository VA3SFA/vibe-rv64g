-- Multiplier/Divider unit for the RISC-V RV64G CPU (M extension).
-- Multi-cycle: shift-add multiply (64 cycles) and restoring division (64 cycles).
-- Implements MUL/MULH/MULHSU/MULHU/DIV/DIVU/REM/REMU. Signed results are computed
-- on magnitudes with a sign fix-up, which handles the spec edge cases naturally:
--   DIV:  x/0 -> -1 (all ones),  x/0 unsigned -> all ones, overflow -> dividend
--   REM:  x%0 -> x,              x%0 unsigned -> x,       overflow -> 0
-- Handshake: hold start='1' with op/a/b stable; busy goes '1'; when busy returns
-- to '0' the result register holds the final value.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity mul_div is
    port (
        clk    : in  std_logic;
        rst_n  : in  std_logic;
        start  : in  std_logic;
        op     : in  std_logic_vector(2 downto 0);
        a_in   : in  std_logic_vector(63 downto 0);
        b_in   : in  std_logic_vector(63 downto 0);
        busy   : out std_logic;
        result : out std_logic_vector(63 downto 0)
    );
end entity mul_div;

architecture rtl of mul_div is
    -- op encodings match the M-extension funct3 order
    constant OP_MUL    : std_logic_vector(2 downto 0) := "000";
    constant OP_MULH   : std_logic_vector(2 downto 0) := "001";
    constant OP_MULHSU : std_logic_vector(2 downto 0) := "010";
    constant OP_MULHU  : std_logic_vector(2 downto 0) := "011";
    constant OP_DIV    : std_logic_vector(2 downto 0) := "100";
    constant OP_DIVU   : std_logic_vector(2 downto 0) := "101";
    constant OP_REM    : std_logic_vector(2 downto 0) := "110";
    constant OP_REMU   : std_logic_vector(2 downto 0) := "111";

    signal busy_r : std_logic := '0';
    signal op_r   : std_logic_vector(2 downto 0) := "000";
    signal a_neg  : std_logic := '0';
    signal b_neg  : std_logic := '0';
    signal a_mag  : unsigned(63 downto 0) := (others => '0');
    signal b_mag  : unsigned(63 downto 0) := (others => '0');
    signal step   : unsigned(5 downto 0) := (others => '0');
    signal prod   : unsigned(127 downto 0) := (others => '0');
    signal remr   : unsigned(64 downto 0) := (others => '0');
    signal quo    : unsigned(63 downto 0) := (others => '0');
    signal res_r  : unsigned(63 downto 0) := (others => '0');

    type state_t is (IDLE, MUL_RUN, DIV_RUN, FINAL);
    signal state : state_t := IDLE;
begin

    busy   <= busy_r;
    result <= std_logic_vector(res_r);

    process(clk)
        variable shifted : unsigned(127 downto 0);
        variable rem_nxt : unsigned(64 downto 0);
        variable neg_lo  : unsigned(63 downto 0);
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                state  <= IDLE;
                busy_r <= '0';
                res_r  <= (others => '0');
            else
                case state is

                    when IDLE =>
                        if start = '1' then
                            op_r  <= op;
                            a_neg <= a_in(63);
                            b_neg <= b_in(63);
                            -- operand magnitudes: signed ops negate negative inputs
                            if op = OP_MULHU or op = OP_DIVU or op = OP_REMU then
                                a_mag <= unsigned(a_in);
                            elsif a_in(63) = '1' then
                                a_mag <= (not unsigned(a_in)) + to_unsigned(1, 64);
                            else
                                a_mag <= unsigned(a_in);
                            end if;
                            if op = OP_MULHSU or op = OP_MULHU or
                               op = OP_DIVU or op = OP_REMU then
                                b_mag <= unsigned(b_in);
                            elsif b_in(63) = '1' then
                                b_mag <= (not unsigned(b_in)) + to_unsigned(1, 64);
                            else
                                b_mag <= unsigned(b_in);
                            end if;
                            step <= (others => '0');
                            prod <= (others => '0');
                            remr <= (others => '0');
                            quo  <= (others => '0');
                            if op = OP_MUL or op = OP_MULH or
                               op = OP_MULHSU or op = OP_MULHU then
                                state <= MUL_RUN;
                            else
                                state <= DIV_RUN;
                            end if;
                            busy_r <= '1';
                        end if;

                    when MUL_RUN =>
                        if b_mag(to_integer(step)) = '1' then
                            shifted := resize(a_mag, 128);
                            shifted := shift_left(shifted, to_integer(step));
                            prod    <= prod + shifted;
                        end if;
                        if step = to_unsigned(63, 6) then
                            state <= FINAL;
                        else
                            step <= step + 1;
                        end if;

                    when DIV_RUN =>
                        -- shift remainder left by 1 and append current dividend bit
                        rem_nxt(0)        := a_mag(63 - to_integer(step));
                        rem_nxt(64 downto 1) := remr(63 downto 0);
                        if rem_nxt >= resize(b_mag, 65) then
                            remr <= rem_nxt - resize(b_mag, 65);
                            quo(63 - to_integer(step)) <= '1';
                        else
                            remr <= rem_nxt;
                        end if;
                        if step = to_unsigned(63, 6) then
                            state <= FINAL;
                        else
                            step <= step + 1;
                        end if;

                    when FINAL =>
                        if op_r = OP_MUL then
                            -- low 64 bits of the product, sign applied
                            if (a_neg xor b_neg) = '1' then
                                neg_lo := (not prod(63 downto 0)) + to_unsigned(1, 64);
                                res_r  <= neg_lo;
                            else
                                res_r <= prod(63 downto 0);
                            end if;
                        elsif op_r = OP_MULH then
                            -- high 64 bits of signed x signed
                            if (a_neg xor b_neg) = '1' then
                                if prod(63 downto 0) = x"0000000000000000" then
                                    res_r <= (not prod(127 downto 64)) + to_unsigned(1, 64);
                                else
                                    res_r <= not prod(127 downto 64);
                                end if;
                            else
                                res_r <= prod(127 downto 64);
                            end if;
                        elsif op_r = OP_MULHSU then
                            -- high 64 bits of signed a x unsigned b
                            if a_neg = '1' then
                                if prod(63 downto 0) = x"0000000000000000" then
                                    res_r <= (not prod(127 downto 64)) + to_unsigned(1, 64);
                                else
                                    res_r <= not prod(127 downto 64);
                                end if;
                            else
                                res_r <= prod(127 downto 64);
                            end if;
                        elsif op_r = OP_MULHU then
                            res_r <= prod(127 downto 64);
                        elsif op_r = OP_DIV then
                            if b_mag = to_unsigned(0, 64) then
                                res_r <= x"FFFFFFFFFFFFFFFF";            -- x/0 -> -1
                            elsif (a_neg xor b_neg) = '1' then
                                res_r <= (not quo) + to_unsigned(1, 64);
                            else
                                res_r <= quo;
                            end if;
                        elsif op_r = OP_DIVU then
                            if b_mag = to_unsigned(0, 64) then
                                res_r <= x"FFFFFFFFFFFFFFFF";            -- x/0 -> all ones
                            else
                                res_r <= quo;
                            end if;
                        elsif op_r = OP_REM then
                            if b_mag = to_unsigned(0, 64) then
                                res_r <= unsigned(a_in);                 -- x%0 -> x
                            elsif a_neg = '1' then
                                res_r <= (not remr(63 downto 0)) + to_unsigned(1, 64);
                            else
                                res_r <= remr(63 downto 0);
                            end if;
                        else -- OP_REMU
                            if b_mag = to_unsigned(0, 64) then
                                res_r <= unsigned(a_in);                 -- x%0 -> x
                            else
                                res_r <= remr(63 downto 0);
                            end if;
                        end if;
                        state  <= IDLE;
                        busy_r <= '0';

                end case;
            end if;
        end if;
    end process;

end architecture rtl;

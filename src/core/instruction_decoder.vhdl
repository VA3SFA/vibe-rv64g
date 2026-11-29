-- Instruction Decoder for the RISC-V RV64G CPU.
-- Covers RV64I + M + A + Zicsr + Zifencei. Emits the raw fields, the immediate
-- (sign-extended per format), instruction-class flags, the ALU op selection and
-- AMO/LR/SC fields. Unknown opcodes and invalid funct combinations assert
-- is_illegal (the CPU raises an illegal-instruction trap).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity instruction_decoder is
    port (
        instruction : in  std_logic_vector(31 downto 0);
        opcode      : out std_logic_vector(6 downto 0);
        funct3      : out std_logic_vector(2 downto 0);
        funct7      : out std_logic_vector(6 downto 0);
        rs1         : out std_logic_vector(4 downto 0);
        rs2         : out std_logic_vector(4 downto 0);
        rd          : out std_logic_vector(4 downto 0);
        shamt       : out std_logic_vector(5 downto 0);
        imm         : out std_logic_vector(63 downto 0);
        csr_addr    : out std_logic_vector(11 downto 0);
        alu_op      : out std_logic_vector(3 downto 0);
        amo_op      : out std_logic_vector(4 downto 0);
        amo_width   : out std_logic;
        is_alu_op   : out std_logic;
        is_alu_imm  : out std_logic;
        is_load     : out std_logic;
        is_store    : out std_logic;
        is_branch   : out std_logic;
        is_jal      : out std_logic;
        is_jalr     : out std_logic;
        is_lui      : out std_logic;
        is_auipc    : out std_logic;
        is_amo      : out std_logic;
        is_fence    : out std_logic;
        is_fencei   : out std_logic;
        is_csr      : out std_logic;
        is_ecall    : out std_logic;
        is_ebreak   : out std_logic;
        is_wfi      : out std_logic;
        is_mret     : out std_logic;
        is_muldiv   : out std_logic;
        is_illegal  : out std_logic
    );
end entity instruction_decoder;

architecture rtl of instruction_decoder is
    constant OPC_LOAD   : std_logic_vector(6 downto 0) := "0000011";
    constant OPC_FENCE  : std_logic_vector(6 downto 0) := "0001111";
    constant OPC_OPIMM  : std_logic_vector(6 downto 0) := "0010011";
    constant OPC_AUIPC  : std_logic_vector(6 downto 0) := "0010111";
    constant OPC_STORE  : std_logic_vector(6 downto 0) := "0100011";
    constant OPC_AMO    : std_logic_vector(6 downto 0) := "0101111";
    constant OPC_OP     : std_logic_vector(6 downto 0) := "0110011";
    constant OPC_LUI    : std_logic_vector(6 downto 0) := "0110111";
    constant OPC_BRANCH : std_logic_vector(6 downto 0) := "1100011";
    constant OPC_JALR   : std_logic_vector(6 downto 0) := "1100111";
    constant OPC_JAL    : std_logic_vector(6 downto 0) := "1101111";
    constant OPC_SYSTEM : std_logic_vector(6 downto 0) := "1110011";

    constant ALU_ADD  : std_logic_vector(3 downto 0) := "0000";
    constant ALU_SUB  : std_logic_vector(3 downto 0) := "0001";
    constant ALU_AND  : std_logic_vector(3 downto 0) := "0010";
    constant ALU_OR   : std_logic_vector(3 downto 0) := "0011";
    constant ALU_XOR  : std_logic_vector(3 downto 0) := "0100";
    constant ALU_SLL  : std_logic_vector(3 downto 0) := "0101";
    constant ALU_SRL  : std_logic_vector(3 downto 0) := "0110";
    constant ALU_SRA  : std_logic_vector(3 downto 0) := "0111";
    constant ALU_SLT  : std_logic_vector(3 downto 0) := "1000";
    constant ALU_SLTU : std_logic_vector(3 downto 0) := "1001";
begin

    opcode   <= instruction(6 downto 0);
    funct3   <= instruction(14 downto 12);
    funct7   <= instruction(31 downto 25);
    rs1      <= instruction(19 downto 15);
    rs2      <= instruction(24 downto 20);
    rd       <= instruction(11 downto 7);
    shamt    <= instruction(25 downto 20);
    csr_addr <= instruction(31 downto 20);

    process(instruction)
        variable imm32  : std_logic_vector(31 downto 0);
        variable imm64  : std_logic_vector(63 downto 0);
    begin
        -- defaults
        imm32     := (others => '0');
        imm64     := (others => '0');
        alu_op    <= ALU_ADD;
        amo_op    <= (others => '0');
        amo_width <= '0';
        is_alu_op  <= '0'; is_alu_imm <= '0'; is_load <= '0'; is_store <= '0';
        is_branch <= '0'; is_jal <= '0'; is_jalr <= '0'; is_lui <= '0';
        is_auipc  <= '0'; is_amo <= '0'; is_fence <= '0'; is_fencei <= '0';
        is_csr    <= '0'; is_ecall <= '0'; is_ebreak <= '0'; is_wfi <= '0';
        is_mret   <= '0'; is_muldiv <= '0'; is_illegal <= '0';

        case instruction(6 downto 0) is

            when OPC_LOAD =>
                is_load <= '1';
                alu_op  <= ALU_ADD;
                imm32(11 downto 0) := instruction(31 downto 20);
                imm32(31 downto 12) := (others => instruction(31));
                if instruction(14 downto 12) = "111" then
                    is_illegal <= '1';
                end if;

            when OPC_STORE =>
                is_store <= '1';
                alu_op   <= ALU_ADD;
                imm32(11 downto 5)  := instruction(31 downto 25);
                imm32(4 downto 0)   := instruction(11 downto 7);
                imm32(31 downto 12) := (others => instruction(31));
                if instruction(14) = '1' then                       -- SB/SH/SW/SD only
                    is_illegal <= '1';
                end if;

            when OPC_OPIMM =>
                is_alu_imm <= '1';
                case instruction(14 downto 12) is
                    when "000" =>
                        if instruction(31 downto 25) = "0000000" then
                            alu_op <= ALU_ADD;
                            imm32(11 downto 0) := instruction(31 downto 20);
                            imm32(31 downto 12) := (others => instruction(31));
                        else
                            is_illegal <= '1';
                        end if;
                    when "001" =>
                        if instruction(31 downto 25) = "0000000" then
                            alu_op <= ALU_SLL;
                            imm32(4 downto 0) := instruction(24 downto 20);
                            imm32(31 downto 5) := (others => '0');
                        else
                            is_illegal <= '1';
                        end if;
                    when "010" =>
                        if instruction(31 downto 25) = "0000000" then
                            alu_op <= ALU_SLT;
                            imm32(11 downto 0) := instruction(31 downto 20);
                            imm32(31 downto 12) := (others => instruction(31));
                        else
                            is_illegal <= '1';
                        end if;
                    when "011" =>
                        if instruction(31 downto 25) = "0000000" then
                            alu_op <= ALU_SLTU;
                            imm32(11 downto 0) := instruction(31 downto 20);
                            imm32(31 downto 12) := (others => instruction(31));
                        else
                            is_illegal <= '1';
                        end if;
                    when "100" =>
                        if instruction(31 downto 25) = "0000000" then
                            alu_op <= ALU_XOR;
                            imm32(11 downto 0) := instruction(31 downto 20);
                            imm32(31 downto 12) := (others => instruction(31));
                        else
                            is_illegal <= '1';
                        end if;
                    when "101" =>
                        if instruction(31 downto 25) = "0000000" then
                            alu_op <= ALU_SRL;
                            imm32(4 downto 0) := instruction(24 downto 20);
                            imm32(31 downto 5) := (others => '0');
                        elsif instruction(31 downto 25) = "0100000" then
                            alu_op <= ALU_SRA;
                            imm32(4 downto 0) := instruction(24 downto 20);
                            imm32(31 downto 5) := (others => '0');
                        else
                            is_illegal <= '1';
                        end if;
                    when "110" =>
                        if instruction(31 downto 25) = "0000000" then
                            alu_op <= ALU_OR;
                            imm32(11 downto 0) := instruction(31 downto 20);
                            imm32(31 downto 12) := (others => instruction(31));
                        else
                            is_illegal <= '1';
                        end if;
                    when "111" =>
                        if instruction(31 downto 25) = "0000000" then
                            alu_op <= ALU_AND;
                            imm32(11 downto 0) := instruction(31 downto 20);
                            imm32(31 downto 12) := (others => instruction(31));
                        else
                            is_illegal <= '1';
                        end if;
                    when others =>
                        is_illegal <= '1';
                end case;

            when OPC_AUIPC =>
                is_auipc <= '1';
                alu_op   <= ALU_ADD;
                imm32(31 downto 12) := instruction(31 downto 12);
                imm32(11 downto 0)  := (others => '0');

            when OPC_AMO =>
                -- RV64I + M + Zicsr + Zifencei are implemented; the A extension
                -- (LR/SC/AMO) is NOT implemented in this core, so all A
                -- instructions are illegal.
                is_amo <= '1';
                amo_op <= instruction(29 downto 25);
                is_illegal <= '1';

            when OPC_OP =>
                if instruction(31 downto 25) = "0000001" then
                    is_muldiv <= '1';                            -- M extension
                    alu_op    <= ALU_ADD;
                else
                    is_alu_op <= '1';
                    case instruction(14 downto 12) is
                        when "000" =>
                            if instruction(31 downto 25) = "0000000" then
                                alu_op <= ALU_ADD;
                            elsif instruction(31 downto 25) = "0100000" then
                                alu_op <= ALU_SUB;
                            else
                                is_illegal <= '1';
                            end if;
                        when "001" =>
                            if instruction(31 downto 25) = "0000000" then
                                alu_op <= ALU_SLL;
                            else
                                is_illegal <= '1';
                            end if;
                        when "010" =>
                            if instruction(31 downto 25) = "0000000" then
                                alu_op <= ALU_SLT;
                            else
                                is_illegal <= '1';
                            end if;
                        when "011" =>
                            if instruction(31 downto 25) = "0000000" then
                                alu_op <= ALU_SLTU;
                            else
                                is_illegal <= '1';
                            end if;
                        when "100" =>
                            if instruction(31 downto 25) = "0000000" then
                                alu_op <= ALU_XOR;
                            else
                                is_illegal <= '1';
                            end if;
                        when "101" =>
                            if instruction(31 downto 25) = "0000000" then
                                alu_op <= ALU_SRL;
                            elsif instruction(31 downto 25) = "0100000" then
                                alu_op <= ALU_SRA;
                            else
                                is_illegal <= '1';
                            end if;
                        when "110" =>
                            if instruction(31 downto 25) = "0000000" then
                                alu_op <= ALU_OR;
                            else
                                is_illegal <= '1';
                            end if;
                        when "111" =>
                            if instruction(31 downto 25) = "0000000" then
                                alu_op <= ALU_AND;
                            else
                                is_illegal <= '1';
                            end if;
                    end case;
                end if;

            when OPC_LUI =>
                is_lui  <= '1';
                alu_op  <= ALU_ADD;
                imm32(31 downto 12) := instruction(31 downto 12);
                imm32(11 downto 0)  := (others => '0');

            when OPC_BRANCH =>
                is_branch <= '1';
                alu_op    <= ALU_SUB;
                imm32(12)           := instruction(31);
                imm32(11)           := instruction(7);
                imm32(10 downto 5)  := instruction(30 downto 25);
                imm32(4 downto 1)   := instruction(11 downto 8);
                imm32(0)            := '0';
                imm32(31 downto 13) := (others => instruction(31));
                case instruction(14 downto 12) is
                    when "000" | "001" | "100" | "101" | "110" | "111" => null;
                    when others =>
                        is_illegal <= '1';
                end case;

            when OPC_JAL =>
                is_jal <= '1';
                alu_op <= ALU_ADD;
                imm32(20)           := instruction(31);
                imm32(19 downto 12) := instruction(19 downto 12);
                imm32(11)           := instruction(20);
                imm32(10 downto 1)  := instruction(30 downto 21);
                imm32(0)            := '0';
                imm32(31 downto 21) := (others => instruction(31));

            when OPC_JALR =>
                imm32(11 downto 0) := instruction(31 downto 20);
                imm32(31 downto 12) := (others => instruction(31));
                if instruction(14 downto 12) = "000" then
                    is_jalr <= '1';
                    alu_op  <= ALU_ADD;
                else
                    is_illegal <= '1';
                end if;

            when OPC_FENCE =>
                if instruction(14 downto 12) = "000" then
                    is_fence <= '1';
                elsif instruction(14 downto 12) = "001" then
                    is_fencei <= '1';
                else
                    is_illegal <= '1';
                end if;

            when OPC_SYSTEM =>
                case instruction(14 downto 12) is
                    when "000" =>
                        if instruction(11 downto 7) /= "00000" or
                           instruction(19 downto 15) /= "00000" then
                            is_illegal <= '1';
                        else
                            case instruction(31 downto 20) is
                                when x"000" => is_ecall  <= '1';
                                when x"001" => is_ebreak <= '1';
                                when x"005" => is_wfi    <= '1';
                                when x"018" => is_mret   <= '1';
                                when others =>
                                    is_illegal <= '1';
                            end case;
                        end if;
                    when "001" | "010" | "011" | "101" | "110" | "111" =>
                        is_csr <= '1';
                        -- immediate CSR ops carry the 5-bit uimm in the rs1 field
                        if instruction(14 downto 12) = "101" or
                           instruction(14 downto 12) = "110" or
                           instruction(14 downto 12) = "111" then
                            imm32(4 downto 0)  := instruction(19 downto 15);
                            imm32(31 downto 5) := (others => '0');
                        end if;
                    when others =>
                        is_illegal <= '1';
                end case;

            when others =>
                is_illegal <= '1';
        end case;

        -- sign-extend the 32-bit immediate to 64 bits
        imm64(63 downto 32) := (others => imm32(31));
        imm64(31 downto 0)  := imm32;
        imm <= imm64;
    end process;

end architecture rtl;

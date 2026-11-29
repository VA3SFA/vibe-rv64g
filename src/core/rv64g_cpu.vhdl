-- Multi-cycle FSM CPU for the RV64G core (RV64I + M + Zicsr + Zifencei + machine-mode
-- CSRs/traps/machine-timer IRQs).
--
-- Phases (single outstanding instruction):
--   S_FETCH          interrupt pending check + issue instruction fetch (1 cycle)
--   S_FETCH_WAIT     wait for fetch bus ready
--   S_DECODE         latch decoded instruction; trap checks; pulse instr_exec
--   S_EXEC_*         issue handshake (load/store/CSR/muldiv); 1 cycle
--   S_MEM_WAIT       wait for MI/CSR/muldiv done
--   S_WRITEBACK      commit rd write; compute next pc
--   S_WFI            halt until machine-timer interrupt pending -> trap
--   S_MRET1..6       MRET: CSR reads (mepc/mstatus) + CSR write (mstatus)
--   S_TRAP           pulse CSR trap force; pc = mtvec; fall to S_FETCH
--
-- Trap causes (simplified, documented):
--   illegal instruction (cause 2), load misaligned (cause 4),
--   store misaligned (cause 6), breakpoint (cause 3), ECALL (cause 11),
--   misaligned jump target (cause 2), machine-timer interrupt (cause 0x80000007)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity rv64g_cpu is
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        bus_addr     : out std_logic_vector(31 downto 0);
        bus_wdata    : out std_logic_vector(63 downto 0);
        bus_we       : out std_logic;
        bus_byte_en  : out std_logic_vector(7 downto 0);
        bus_re       : out std_logic;
        bus_rdata    : in  std_logic_vector(63 downto 0);
        bus_ready    : in  std_logic;
        mtime        : in  std_logic_vector(63 downto 0);   -- CLINT free-running counter
        trap_pulse   : out std_logic
    );
end entity rv64g_cpu;

architecture rtl of rv64g_cpu is

    component register_file is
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
    end component;

    component alu is
        port (
            src_a  : in  std_logic_vector(63 downto 0);
            src_b  : in  std_logic_vector(63 downto 0);
            alu_op : in  std_logic_vector(3 downto 0);
            result : out std_logic_vector(63 downto 0);
            eq     : out std_logic;
            lt     : out std_logic;
            ltu    : out std_logic
        );
    end component;

    component mul_div is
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
    end component;

    component instruction_decoder is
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
    end component;

    component csr is
        port (
            clk          : in  std_logic;
            rst_n        : in  std_logic;
            start        : in  std_logic;
            csop         : in  std_logic_vector(2 downto 0);
            csr_addr     : in  std_logic_vector(11 downto 0);
            rd_nonzero   : in  std_logic;
            rs1_val      : in  std_logic_vector(63 downto 0);
            uimm         : in  std_logic_vector(4 downto 0);
            mtime        : in  std_logic_vector(63 downto 0);
            instr_exec   : in  std_logic;
            trap_en      : in  std_logic;
            trap_mepc    : in  std_logic_vector(63 downto 0);
            trap_mcause  : in  std_logic_vector(63 downto 0);
            done         : out std_logic;
            read_data    : out std_logic_vector(63 downto 0);
            unsupported  : out std_logic;
            irq_pending  : out std_logic;
            mtvec_out    : out std_logic_vector(63 downto 0)
        );
    end component;

    component memory_interface is
        port (
            clk       : in  std_logic;
            rst_n     : in  std_logic;
            start     : in  std_logic;
            addr      : in  std_logic_vector(31 downto 0);
            wdata     : in  std_logic_vector(63 downto 0);
            write_en  : in  std_logic;
            width     : in  std_logic_vector(1 downto 0);
            sign_ext  : in  std_logic;
            bus_addr     : out std_logic_vector(31 downto 0);
            bus_wdata   : out std_logic_vector(63 downto 0);
            bus_we      : out std_logic;
            bus_byte_en : out std_logic_vector(7 downto 0);
            bus_re      : out std_logic;
            bus_rdata   : in  std_logic_vector(63 downto 0);
            bus_ready   : in  std_logic;
            done      : out std_logic;
            data_out   : out std_logic_vector(63 downto 0);
            misaligned : out std_logic
        );
    end component;

    type cpu_state is (S_FETCH, S_FETCH_WAIT, S_DECODE,
                       S_EXEC_LOAD, S_EXEC_STORE, S_EXEC_CSR, S_EXEC_MULDIV,
                       S_MEM_WAIT, S_WRITEBACK, S_WFI,
                       S_MRET1, S_MRET2, S_MRET3, S_MRET4, S_MRET5, S_MRET6,
                       S_TRAP);

    signal state : cpu_state := S_FETCH;

    signal pc : std_logic_vector(63 downto 0) := (others => '0');

    -- latched instruction + decoded signals
    signal instr : std_logic_vector(31 downto 0) := (others => '0');
    signal dec_funct3 : std_logic_vector(2 downto 0) := "000";
    signal dec_shamt : std_logic_vector(5 downto 0) := (others => '0');
    signal dec_imm : std_logic_vector(63 downto 0) := (others => '0');
    signal dec_alu_op : std_logic_vector(3 downto 0) := "0000";
    signal dec_csr_addr : std_logic_vector(11 downto 0) := (others => '0');
    signal dec_rs1_addr : std_logic_vector(4 downto 0) := (others => '0');
    signal dec_rs2_addr : std_logic_vector(4 downto 0) := (others => '0');
    signal dec_rd : std_logic_vector(4 downto 0) := (others => '0');

    signal dec_is_alu_op : std_logic;
    signal dec_is_alu_imm : std_logic;
    signal dec_is_load : std_logic;
    signal dec_is_store : std_logic;
    signal dec_is_branch : std_logic;
    signal dec_is_jal : std_logic;
    signal dec_is_jalr : std_logic;
    signal dec_is_lui : std_logic;
    signal dec_is_auipc : std_logic;
    signal dec_is_csr : std_logic;
    signal dec_is_muldiv : std_logic;
    signal dec_is_fence : std_logic;
    signal dec_is_fencei : std_logic;
    signal dec_is_ecall : std_logic;
    signal dec_is_ebreak : std_logic;
    signal dec_is_wfi : std_logic;
    signal dec_is_mret : std_logic;
    signal dec_is_illegal : std_logic;

    -- register values
    signal rs1_val : std_logic_vector(63 downto 0);
    signal rs2_val : std_logic_vector(63 downto 0);

    -- ALU
    signal alu_result : std_logic_vector(63 downto 0);
    signal alu_eq : std_logic;
    signal alu_lt : std_logic;
    signal alu_ltu : std_logic;

    -- ALU src_b mux: immediate shifts -> shamt (zero-extended); other immediate -> imm
    signal alu_src_b : std_logic_vector(63 downto 0) := (others => '0');

    -- CSR handshake
    signal csr_start : std_logic := '0';
    signal csr_csop : std_logic_vector(2 downto 0) := "000";
    signal csr_addr_i : std_logic_vector(11 downto 0) := (others => '0');
    signal csr_rd_nonzero : std_logic := '0';
    signal csr_rs1_i : std_logic_vector(63 downto 0) := (others => '0');
    signal csr_uimm_i : std_logic_vector(4 downto 0) := (others => '0');

    signal csr_done : std_logic;
    signal csr_read_data : std_logic_vector(63 downto 0);
    signal csr_unsupported : std_logic;
    signal csr_irq_pending : std_logic;
    signal csr_mtvec : std_logic_vector(63 downto 0);

    -- muldiv
    signal muldiv_start : std_logic := '0';
    signal muldiv_busy : std_logic;
    signal muldiv_result : std_logic_vector(63 downto 0);

    -- instr_exec pulse (minstret) / trap force pulse
    signal instr_exec_lo : std_logic := '0';
    signal trap_en_lo : std_logic := '0';
    signal trap_mepc_latch : std_logic_vector(63 downto 0) := (others => '0');
    signal trap_cause_latch : std_logic_vector(63 downto 0) := (others => '0');

    -- memory handshake
    signal mi_start : std_logic := '0';
    signal mi_addr : std_logic_vector(31 downto 0) := (others => '0');
    signal mi_wdata : std_logic_vector(63 downto 0) := (others => '0');
    signal mi_write : std_logic := '0';
    signal mi_width : std_logic_vector(1 downto 0) := "00";
    signal mi_sign_ext : std_logic := '0';
    signal mi_done : std_logic;
    signal mi_data_out : std_logic_vector(63 downto 0);

    -- writeback
    signal wb_value : std_logic_vector(63 downto 0) := (others => '0');
    signal wb_has_rd : std_logic := '0';
    signal wb_rd_i : std_logic_vector(4 downto 0) := (others => '0');

    -- branch taken decision (combinational)
    signal branch_taken : std_logic;

    -- MRET latches
    signal mret_mepc : std_logic_vector(63 downto 0) := (others => '0');
    signal mret_mstatus : std_logic_vector(63 downto 0) := (others => '0');
    signal mret_new_mstatus : std_logic_vector(63 downto 0) := (others => '0');

    -- decode address/alignment
    signal align_addr : std_logic_vector(31 downto 0) := (others => '0');
    signal align_addr_u : unsigned(63 downto 0) := (others => '0');
    signal misaligned_load : std_logic;
    signal misaligned_store : std_logic;

    constant CAUSE_ILLEGAL : std_logic_vector(63 downto 0) := x"0000000000000002";
    constant CAUSE_LOAD_MISALIGN : std_logic_vector(63 downto 0) := x"0000000000000004";
    constant CAUSE_STORE_MISALIGN : std_logic_vector(63 downto 0) := x"0000000000000006";
    constant CAUSE_EBREAK : std_logic_vector(63 downto 0) := x"0000000000000003";
    constant CAUSE_ECALL : std_logic_vector(63 downto 0) := x"000000000000000B";
    constant CAUSE_IRQ_MT : std_logic_vector(63 downto 0) := x"8000000000000007";

    function load_width(f3 : std_logic_vector(2 downto 0)) return std_logic_vector is
    begin
        case f3 is
            when "000" | "100" => return "00";   -- LB / LBU
            when "001" | "101" => return "01";   -- LH / LHU
            when "010" | "110" => return "10";   -- LW / LWU
            when others       => return "11";    -- LD
        end case;
    end function;

    function load_sign_ext(f3 : std_logic_vector(2 downto 0)) return std_logic is
    begin
        if f3 = "000" or f3 = "001" or f3 = "010" or f3 = "011" then
            return '1';        -- LB/LH/LW/LD
        else
            return '0';        -- LBU/LHU/LWU
        end if;
    end function;

    function store_width(f3 : std_logic_vector(2 downto 0)) return std_logic_vector is
    begin
        case f3 is
            when "000" => return "00";   -- SB
            when "001" => return "01";   -- SH
            when "010" => return "10";   -- SW
            when others => return "11";  -- SD
        end case;
    end function;

    function misaligned(a : std_logic_vector(31 downto 0); w : std_logic_vector(1 downto 0)) return std_logic is
        variable n : integer;
    begin
        case w is
            when "00" => n := 1;
            when "01" => n := 2;
            when "10" => n := 4;
            when others => n := 8;
        end case;
        if (to_integer(unsigned(a(9 downto 0))) mod n) /= 0 then
            return '1';
        else
            return '0';
        end if;
    end function;

    function mstatus_mret(m : unsigned(63 downto 0)) return unsigned is
        variable n : unsigned(63 downto 0);
    begin
        n := m;
        n(3) := m(7);               -- MIE <- old MPIE
        n(7) := '0';                -- MPIE cleared
        return n;
    end function;

begin

    -- ============================================
    -- instruction decode (combinational from the latched instr)
    -- ============================================
    dec_decoder: component instruction_decoder
        port map (
            instruction => instr,
            opcode      => open,
            funct3      => dec_funct3,
            funct7      => open,
            rs1         => dec_rs1_addr,
            rs2         => dec_rs2_addr,
            rd          => dec_rd,
            shamt       => dec_shamt,
            imm         => dec_imm,
            csr_addr    => dec_csr_addr,
            alu_op      => dec_alu_op,
            amo_op      => open,
            amo_width   => open,
            is_alu_op   => dec_is_alu_op,
            is_alu_imm  => dec_is_alu_imm,
            is_load     => dec_is_load,
            is_store    => dec_is_store,
            is_branch   => dec_is_branch,
            is_jal      => dec_is_jal,
            is_jalr     => dec_is_jalr,
            is_lui      => dec_is_lui,
            is_auipc    => dec_is_auipc,
            is_amo      => open,
            is_fence    => dec_is_fence,
            is_fencei   => dec_is_fencei,
            is_csr      => dec_is_csr,
            is_ecall    => dec_is_ecall,
            is_ebreak   => dec_is_ebreak,
            is_wfi      => dec_is_wfi,
            is_mret     => dec_is_mret,
            is_muldiv   => dec_is_muldiv,
            is_illegal  => dec_is_illegal
        );

    -- ============================================
    -- register file
    -- ============================================
    register_file_inst: register_file port map (
        clk         => clk,
        rst_n       => rst_n,
        read_addr1  => dec_rs1_addr,
        read_addr2  => dec_rs2_addr,
        read_data1  => rs1_val,
        read_data2  => rs2_val,
        write_en    => wb_has_rd,
        write_addr  => wb_rd_i,
        write_data  => wb_value
    );

    -- ============================================
    -- ALU: immediate shifts -> shamt (zero-extended); other immediate -> imm; register -> rs2
    -- ============================================
    alu_src_b <= std_logic_vector(resize(unsigned(dec_shamt), 64))
                         when (dec_is_alu_imm = '1' and
                                (dec_alu_op = "0101" or dec_alu_op = "0110" or dec_alu_op = "0111")) else
                 dec_imm when dec_is_alu_imm = '1' else
                 rs2_val;

    alu_inst: alu port map (
        src_a  => rs1_val,
        src_b  => alu_src_b,
        alu_op => dec_alu_op,
        result => alu_result,
        eq     => alu_eq,
        lt     => alu_lt,
        ltu    => alu_ltu
    );

    -- ============================================
    -- address alignment
    -- ============================================
    align_addr_u <= unsigned(rs1_val) + unsigned(dec_imm);
    align_addr <= std_logic_vector(align_addr_u(31 downto 0));

    misaligned_load  <= misaligned(align_addr, load_width(dec_funct3));
    misaligned_store <= misaligned(align_addr, store_width(dec_funct3));

    -- ============================================
    -- combinational pulses (state-derived)
    -- ============================================
    mi_start <= '1' when (state = S_FETCH and csr_irq_pending = '0') or
                                 state = S_EXEC_LOAD or
                                 state = S_EXEC_STORE else '0';
    csr_start <= '1' when state = S_EXEC_CSR or state = S_MRET1 or
                                     state = S_MRET3 or state = S_MRET5 else '0';
    muldiv_start <= '1' when state = S_EXEC_MULDIV else '0';
    instr_exec_lo <= '1' when state = S_DECODE else '0';
    trap_en_lo <= '1' when state = S_TRAP else '0';
    trap_pulse <= trap_en_lo;

    -- ============================================
    -- MI signals
    -- ============================================
    mi_addr  <= pc(31 downto 0) when state = S_FETCH or state = S_FETCH_WAIT else align_addr;
    mi_width <= "10" when state = S_FETCH or state = S_FETCH_WAIT else
                load_width(dec_funct3) when dec_is_load = '1' else
                store_width(dec_funct3);
    mi_sign_ext <= load_sign_ext(dec_funct3);
    mi_wdata   <= rs2_val;
    mi_write   <= '1' when state = S_EXEC_STORE else '0';

    -- ============================================
    -- CSR arguments
    -- ============================================
    -- For MRET: mepc read (S_MRET1), mstatus read (S_MRET3), mstatus write (S_MRET5)
    csr_addr_i <= x"341" when state = S_MRET1 else
                  x"300" when state = S_MRET3 or state = S_MRET5 else
                  dec_csr_addr;
    csr_csop   <= "010" when state = S_MRET1 or state = S_MRET3 else
                  "001" when state = S_MRET5 else
                  dec_funct3;
    csr_rs1_i  <= mret_new_mstatus when state = S_MRET5 else
                  rs1_val;
    csr_uimm_i <= (others => '0') when state = S_MRET1 or state = S_MRET3 or state = S_MRET5 else
                  dec_imm(4 downto 0);
    csr_rd_nonzero <= '1';

    -- MRET new mstatus: MPIE (old bit7) -> MIE; clear MIE; clear MPIE; MPP stays
    mret_new_mstatus <= std_logic_vector(mstatus_mret(unsigned(mret_mstatus)));

    -- ============================================
    -- branch decision
    -- ============================================
    branch_taken <= '1' when dec_is_branch = '1' and (
        (dec_funct3 = "000" and alu_eq = '1') or
        (dec_funct3 = "001" and alu_eq = '0') or
        (dec_funct3 = "100" and alu_lt = '1') or
        (dec_funct3 = "101" and alu_lt = '0') or
        (dec_funct3 = "110" and alu_ltu = '1') or
        (dec_funct3 = "111" and alu_ltu = '0')) else '0';

    -- ============================================
    -- writeback
    -- ============================================
    wb_value <= mi_data_out when dec_is_load = '1' else
                csr_read_data when dec_is_csr = '1' else
                muldiv_result when dec_is_muldiv = '1' else
                std_logic_vector(unsigned(pc) + 4) when dec_is_jal = '1' or dec_is_jalr = '1' else
                std_logic_vector(unsigned(pc) + unsigned(dec_imm)) when dec_is_auipc = '1' else
                dec_imm when dec_is_lui = '1' else
                alu_result when dec_is_alu_op = '1' or dec_is_alu_imm = '1' else
                (others => '0');

    wb_rd_i <= dec_rd;
    wb_has_rd <= '1' when state = S_WRITEBACK and
                  (dec_is_load = '1' or dec_is_csr = '1' or
                   dec_is_muldiv = '1' or dec_is_jal = '1' or dec_is_jalr = '1' or
                   dec_is_auipc = '1' or dec_is_lui = '1' or
                   dec_is_alu_op = '1' or dec_is_alu_imm = '1') and
                  dec_rd /= "00000" else '0';

    -- ============================================
    -- FSM
    -- ============================================
    process(clk)
        variable next_pc : unsigned(63 downto 0);
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                state <= S_FETCH;
                pc <= (others => '0');
                instr <= (others => '0');
                trap_mepc_latch <= (others => '0');
                trap_cause_latch <= (others => '0');
                mret_mepc <= (others => '0');
                mret_mstatus <= (others => '0');
            else
                case state is
                    when S_FETCH =>
                        if csr_irq_pending = '1' then
                            trap_mepc_latch <= pc;
                            trap_cause_latch <= CAUSE_IRQ_MT;
                            state <= S_TRAP;
                        else
                            state <= S_FETCH_WAIT;
                        end if;

                    when S_FETCH_WAIT =>
                        if mi_done = '1' then
                            instr <= mi_data_out(31 downto 0);
                            state <= S_DECODE;
                        end if;

                    when S_DECODE =>
                        -- trap checks (illegal, ecall/ebreak, jump/load/store misalignment)
                        if dec_is_illegal = '1' then
                            trap_mepc_latch <= pc;
                            trap_cause_latch <= CAUSE_ILLEGAL;
                            state <= S_TRAP;
                        elsif dec_is_ecall = '1' then
                            trap_mepc_latch <= pc;
                            trap_cause_latch <= CAUSE_ECALL;
                            state <= S_TRAP;
                        elsif dec_is_ebreak = '1' then
                            trap_mepc_latch <= pc;
                            trap_cause_latch <= CAUSE_EBREAK;
                            state <= S_TRAP;
                        elsif dec_is_jalr = '1' and align_addr_u(0) = '1' then
                            trap_mepc_latch <= pc;
                            trap_cause_latch <= CAUSE_ILLEGAL;
                            state <= S_TRAP;
                        elsif dec_is_load = '1' and misaligned_load = '1' then
                            trap_mepc_latch <= pc;
                            trap_cause_latch <= CAUSE_LOAD_MISALIGN;
                            state <= S_TRAP;
                        elsif dec_is_store = '1' and misaligned_store = '1' then
                            trap_mepc_latch <= pc;
                            trap_cause_latch <= CAUSE_STORE_MISALIGN;
                            state <= S_TRAP;
                        elsif dec_is_wfi = '1' then
                            state <= S_WFI;
                        elsif dec_is_mret = '1' then
                            state <= S_MRET1;
                        elsif dec_is_csr = '1' then
                            state <= S_EXEC_CSR;
                        elsif dec_is_muldiv = '1' then
                            state <= S_EXEC_MULDIV;
                        elsif dec_is_load = '1' then
                            state <= S_EXEC_LOAD;
                        elsif dec_is_store = '1' then
                            state <= S_EXEC_STORE;
                        else
                            state <= S_WRITEBACK;
                        end if;

                    when S_EXEC_LOAD | S_EXEC_STORE | S_EXEC_CSR | S_EXEC_MULDIV =>
                        state <= S_MEM_WAIT;

                    when S_MEM_WAIT =>
                        if dec_is_load = '1' or dec_is_store = '1' then
                            if mi_done = '1' then
                                state <= S_WRITEBACK;
                            end if;
                        elsif dec_is_csr = '1' then
                            if csr_done = '1' then
                                if csr_unsupported = '1' then
                                    trap_mepc_latch <= pc;
                                    trap_cause_latch <= CAUSE_ILLEGAL;
                                    state <= S_TRAP;
                                else
                                    state <= S_WRITEBACK;
                                end if;
                            end if;
                        else
                            -- muldiv
                            if muldiv_busy = '0' then
                                state <= S_WRITEBACK;
                            end if;
                        end if;

                    when S_WRITEBACK =>
                        if dec_is_branch = '1' and branch_taken = '1' then
                            next_pc := unsigned(pc) + unsigned(dec_imm);
                        elsif dec_is_jal = '1' then
                            next_pc := unsigned(pc) + unsigned(dec_imm);
                        elsif dec_is_jalr = '1' then
                            next_pc := unsigned(rs1_val) + unsigned(dec_imm);
                        else
                            next_pc := unsigned(pc) + 4;
                        end if;
                        pc <= std_logic_vector(next_pc);
                        state <= S_FETCH;

                    when S_WFI =>
                        if csr_irq_pending = '1' then
                            trap_mepc_latch <= pc;
                            trap_cause_latch <= CAUSE_IRQ_MT;
                            state <= S_TRAP;
                        end if;

                    when S_MRET1 =>
                        -- pulse mepc read; wait handled in S_MRET2
                        state <= S_MRET2;

                    when S_MRET2 =>
                        if csr_done = '1' then
                            mret_mepc <= csr_read_data;
                            state <= S_MRET3;
                        end if;

                    when S_MRET3 =>
                        -- pulse mstatus read
                        state <= S_MRET4;

                    when S_MRET4 =>
                        if csr_done = '1' then
                            mret_mstatus <= csr_read_data;
                            state <= S_MRET5;
                        end if;

                    when S_MRET5 =>
                        -- pulse mstatus write
                        state <= S_MRET6;

                    when S_MRET6 =>
                        if csr_done = '1' then
                            pc <= mret_mepc;
                            state <= S_FETCH;
                        end if;

                    when S_TRAP =>
                        pc <= csr_mtvec;
                        state <= S_FETCH;
                end case;
            end if;
        end if;
    end process;

    -- ============================================
    -- instantiations
    -- ============================================

    mi_inst: memory_interface port map (
        clk         => clk,
        rst_n       => rst_n,
        start       => mi_start,
        addr        => mi_addr,
        wdata       => mi_wdata,
        write_en    => mi_write,
        width       => mi_width,
        sign_ext    => mi_sign_ext,
        bus_addr     => bus_addr,
        bus_wdata   => bus_wdata,
        bus_we      => bus_we,
        bus_byte_en => bus_byte_en,
        bus_re      => bus_re,
        bus_rdata   => bus_rdata,
        bus_ready   => bus_ready,
        done        => mi_done,
        data_out   => mi_data_out,
        misaligned  => open
    );

    csr_inst: csr port map (
        clk          => clk,
        rst_n        => rst_n,
        start        => csr_start,
        csop         => csr_csop,
        csr_addr     => csr_addr_i,
        rd_nonzero   => csr_rd_nonzero,
        rs1_val      => csr_rs1_i,
        uimm         => csr_uimm_i,
        mtime        => mtime,
        instr_exec   => instr_exec_lo,
        trap_en      => trap_en_lo,
        trap_mepc    => trap_mepc_latch,
        trap_mcause  => trap_cause_latch,
        done         => csr_done,
        read_data    => csr_read_data,
        unsupported  => csr_unsupported,
        irq_pending  => csr_irq_pending,
        mtvec_out    => csr_mtvec
    );

    muldiv_inst: mul_div port map (
        clk    => clk,
        rst_n  => rst_n,
        start  => muldiv_start,
        op     => dec_funct3,
        a_in   => rs1_val,
        b_in   => rs2_val,
        busy   => muldiv_busy,
        result => muldiv_result
    );

end architecture rtl;

-- Machine-mode CSR unit for the RV64G CPU (Zicsr).
--
-- Handshake:
--   - CPU drives `start`='1' for exactly one clock cycle with (csop, csr_addr,
--     rd_nonzero, rs1_val, uimm) stable.
--   - At the rising edge ending that cycle, the unit reads the CSR (old value),
--     commits any write (per Zicsr write semantics), and sets `done` for the
--     next cycle (`read_data`/`unsupported` valid the rest of the cycle).
--   - `done` is '0' in all other cycles.
--
-- Counters: mcycle increments every cycle; minstret increments when
-- `instr_exec` is pulsed.
--
-- Trap-entry force writes (mepc, mcause, mstatus MPIE/MPP masking) via
-- `trap_en` (1-cycle pulse).
--
-- Implemented CSRs (others -> unsupported -> CPU raises illegal-instruction trap):
--   0x300 mstatus : bit 3 MIE, bit 7 MPIE, bits [12:11] MPP (W/R)
--   0x301 misa    : simplified read-only, bit 0 = 1 (M extension present)
--   0x304 mie     : bit 7 MTIE, bit 3 MEIE, bit 1 MSIE (W/R)
--   0x305 mtvec    : trap vector base, mode 0 only (W/R)
--   0x340 mscratch : W/R
--   0x341 mepc     : W/R
--   0x342 mcause   : W/R (written by trap-entry force interface too)
--   0x343 mtval    : read-only, 0
--   0x344 mip      : bit 7 MTIP (computed, read-only in-unit); bit 3 MEIP,
--                    bit 1 MSIP (W/R)
--   0xB00 mcycle   : read-only cycle counter
--   0xB02 minstret : read-only instruction counter; incremented via instr_exec
--   0xBDF mtime     : read-only (fabric CLINT)
--   0x14D0 mtimecmp : W/R
--   0xF14 mhartid  : read-only, returns 0

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity csr is
    port (
        clk          : in  std_logic;
        rst_n        : in  std_logic;
        -- request (driven by CPU for exactly one clock cycle)
        start        : in  std_logic;
        csop         : in  std_logic_vector(2 downto 0);  -- 001=csrrw, 010=csrrs, 011=csrrc,
                                                        -- 101=csrrwi, 110=csrrsi, 111=csrrci
        csr_addr     : in  std_logic_vector(11 downto 0);
        rd_nonzero   : in  std_logic;
        rs1_val      : in  std_logic_vector(63 downto 0);  -- rs1 register value
        uimm         : in  std_logic_vector(4 downto 0);   -- 5-bit immediate (imm forms)
        -- fabric CLINT timer (64-bit free-running)
        mtime        : in  std_logic_vector(63 downto 0);
        -- instruction executed (increments minstret)
        instr_exec   : in  std_logic;
        -- trap-entry force interface (1-cycle pulse)
        trap_en      : in  std_logic;
        trap_mepc    : in  std_logic_vector(63 downto 0);
        trap_mcause  : in  std_logic_vector(63 downto 0);
        -- outputs
        done         : out std_logic;
        read_data    : out std_logic_vector(63 downto 0);
        unsupported  : out std_logic;
        irq_pending  : out std_logic;
        mtvec_out    : out std_logic_vector(63 downto 0)
    );
end entity csr;

architecture rtl of csr is

    -- CSR register state
    signal mstatus  : unsigned(63 downto 0) := (others => '0');
    signal misa     : unsigned(63 downto 0) := x"0000000000000001";  -- simplified M-present
    signal mie      : unsigned(63 downto 0) := (others => '0');
    signal mtvec    : unsigned(63 downto 0) := (others => '0');
    signal mscratch : unsigned(63 downto 0) := (others => '0');
    signal mepc     : unsigned(63 downto 0) := (others => '0');
    signal mcause   : unsigned(63 downto 0) := (others => '0');
    signal mip      : unsigned(63 downto 0) := (others => '0');  -- bits 3/1 stored; MTIP computed
    signal mhartid  : unsigned(63 downto 0) := (others => '0');
    signal mtimecmp : unsigned(63 downto 0) := (others => '0');
    signal mcycle   : unsigned(63 downto 0) := (others => '0');
    signal minstret : unsigned(63 downto 0) := (others => '0');

    -- handshake latch (single-cycle pulse valid the cycle after the start edge)
    signal latch_done         : std_logic := '0';
    signal latch_unsupported  : std_logic := '0';
    signal latch_read_data    : std_logic_vector(63 downto 0) := (others => '0');

    -- MTIP pending (computed from mtime vs mtimecmp)
    signal mtip_pending : std_logic;

    -- funct3 helpers
    constant CSRRW  : std_logic_vector(2 downto 0) := "001";
    constant CSRRS  : std_logic_vector(2 downto 0) := "010";
    constant CSRRC  : std_logic_vector(2 downto 0) := "011";
    constant CSRSRI : std_logic_vector(2 downto 0) := "101";  -- CSRRWI
    constant CSRRSI : std_logic_vector(2 downto 0) := "110";  -- CSRRSI
    constant CSRRCI : std_logic_vector(2 downto 0) := "111";  -- CSRRCI

begin

    mtip_pending <= '1' when unsigned(mtime) >= mtimecmp else '0';

    done        <= latch_done;
    read_data   <= latch_read_data;
    unsupported <= latch_unsupported;
    irq_pending <= mstatus(3) and mie(7) and mtip_pending;  -- MIE & MTIE & MTIP
    mtvec_out   <= std_logic_vector(mtvec);

    process(clk)
        variable wr_val    : unsigned(63 downto 0);
        variable get       : unsigned(63 downto 0);
        variable supported : std_logic;
        variable writable  : std_logic;
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                mstatus            <= (others => '0');
                misa               <= x"0000000000000001";
                mie                <= (others => '0');
                mtvec              <= (others => '0');
                mscratch           <= (others => '0');
                mepc               <= (others => '0');
                mcause             <= (others => '0');
                mip                <= (others => '0');
                mhartid            <= (others => '0');
                mtimecmp           <= (others => '0');
                mcycle             <= (others => '0');
                minstret           <= (others => '0');
                latch_done         <= '0';
                latch_unsupported  <= '0';
                latch_read_data    <= (others => '0');
            else
                mcycle <= mcycle + 1;
                if instr_exec = '1' then
                    minstret <= minstret + 1;
                end if;

                -- trap-entry force writes (atomic single cycle)
                if trap_en = '1' then
                    mepc   <= unsigned(trap_mepc);
                    mcause <= unsigned(trap_mcause);
                    -- trap entry: MPIE := old MIE, MIE := 0, MPP := 11 (M-mode)
                    if mstatus(3) = '1' then
                        mstatus <= (mstatus and not to_unsigned(8, 64)) or
                                   to_unsigned(128, 64) or to_unsigned(6144, 64);
                    else
                        mstatus <= (mstatus and not to_unsigned(8, 64)) or
                                   to_unsigned(6144, 64);
                    end if;
                end if;

                if start = '1' then
                    -- decode value operand: immediate forms use the 5-bit uimm
                    if csop = CSRSRI or csop = CSRRSI or csop = CSRRCI then
                        wr_val := resize(unsigned(uimm), 64);
                    else
                        wr_val := unsigned(rs1_val);
                    end if;

                    -- determine supported CSR + writability
                    supported := '0';
                    writable  := '0';
                    case csr_addr is
                        when x"300"  => supported := '1'; writable := '1';  -- mstatus
                        when x"304"  => supported := '1'; writable := '1';  -- mie
                        when x"305"  => supported := '1'; writable := '1';  -- mtvec
                        when x"340"  => supported := '1'; writable := '1';  -- mscratch
                        when x"341"  => supported := '1'; writable := '1';  -- mepc
                        when x"342"  => supported := '1'; writable := '1';  -- mcause
                        when x"344"  => supported := '1'; writable := '1';  -- mip
                        when x"14D0" => supported := '1'; writable := '1';  -- mtimecmp
                        -- read-only CSRs: supported for reads, NOT for writes
                        when x"301" => supported := '1'; writable := '0';
                        when x"343" => supported := '1'; writable := '0';
                        when x"B00" => supported := '1'; writable := '0';
                        when x"B02" => supported := '1'; writable := '0';
                        when x"BDF" => supported := '1'; writable := '0';
                        when x"F14" => supported := '1'; writable := '0';
                        when others =>
                            supported := '0';
                    end case;

                    -- compute read value (old value)
                    get := (others => '0');
                    case csr_addr is
                        when x"300"  => get := mstatus;
                        when x"301"  => get := misa;
                        when x"304"  => get := mie;
                        when x"305"  => get := mtvec;
                        when x"340"  => get := mscratch;
                        when x"341"  => get := mepc;
                        when x"342"  => get := mcause;
                        when x"343"  => get := (others => '0');
                        when x"344"  =>
                            -- mip: bits 3/1 stored, MTIP computed
                            if mtip_pending = '1' then
                                get := (mip and not to_unsigned(128, 64)) or to_unsigned(128, 64);
                            else
                                get := mip and not to_unsigned(128, 64);
                            end if;
                        when x"B00"  => get := mcycle;
                        when x"B02"  => get := minstret;
                        when x"BDF"  => get := unsigned(mtime);
                        when x"14D0" => get := mtimecmp;
                        when x"F14"  => get := mhartid;
                        when others  => get := (others => '0');
                    end case;

                    -- write semantics
                    if supported = '1' then
                        if writable = '1' then
                            -- always-write forms (CSRRW, CSRSRI)
                            if csop = CSRRW or csop = CSRSRI then
                                case csr_addr is
                                    when x"300"  => mstatus <= wr_val;
                                    when x"304"  => mie <= wr_val;
                                    when x"305"  => mtvec <= wr_val;
                                    when x"340"  => mscratch <= wr_val;
                                    when x"341"  => mepc <= wr_val;
                                    when x"342"  => mcause <= wr_val;
                                    when x"344"  => mip <= wr_val and not to_unsigned(128, 64);  -- MTIP preserved
                                    when x"14D0" => mtimecmp <= wr_val;
                                    when others => null;
                                end case;
                            -- conditional forms (CSRRS/CSRRC/CSRRSI/CSRRCI):
                            -- write iff value != 0 (read always happens)
                            elsif wr_val /= to_unsigned(0, 64) then
                                if csop = CSRRS or csop = CSRRSI then
                                    -- set bits
                                    case csr_addr is
                                        when x"300"  => mstatus <= mstatus or wr_val;
                                        when x"304"  => mie <= mie or wr_val;
                                        when x"305"  => mtvec <= mtvec or wr_val;
                                        when x"340"  => mscratch <= mscratch or wr_val;
                                        when x"341"  => mepc <= mepc or wr_val;
                                        when x"342"  => mcause <= mcause or wr_val;
                                        when x"344"  => mip <= (mip or wr_val) and not to_unsigned(128, 64);
                                        when x"14D0" => mtimecmp <= mtimecmp or wr_val;
                                        when others => null;
                                    end case;
                                else
                                    -- clear bits
                                    case csr_addr is
                                        when x"300"  => mstatus <= mstatus and not wr_val;
                                        when x"304"  => mie <= mie and not wr_val;
                                        when x"305"  => mtvec <= mtvec and not wr_val;
                                        when x"340"  => mscratch <= mscratch and not wr_val;
                                        when x"341"  => mepc <= mepc and not wr_val;
                                        when x"342"  => mcause <= mcause and not wr_val;
                                        when x"344"  => mip <= (mip and not wr_val) and not to_unsigned(128, 64);
                                        when x"14D0" => mtimecmp <= mtimecmp and not wr_val;
                                        when others => null;
                                    end case;
                                end if;
                            end if;
                        else
                            -- write attempt to a read-only CSR is illegal
                            -- (always-write forms) OR would-write (conditional forms
                            -- with nonzero value)
                            if csop = CSRRW or csop = CSRSRI then
                                supported := '0';
                            elsif wr_val /= to_unsigned(0, 64) then
                                supported := '0';
                            end if;
                        end if;
                    end if;

                    latch_read_data <= std_logic_vector(get);
                    latch_unsupported <= '0';
                    if supported = '0' then
                        latch_unsupported <= '1';
                    end if;
                    latch_done <= '1';
                else
                    latch_done <= '0';
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

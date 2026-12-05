-- Fabric-side USER1 boundary-scan chain (Phase 12, Option A).
--
-- This instantiates the Xilinx BSCANE2 primitive so the device's TAP controller
-- can reach into fabric logic over the dedicated FPGA JTAG pins and drive the
-- USER1 register slot of the boundary-scan chain. The host (OpenOCD, or any 1149.1
-- TAP driver) shifts data in/out of the 32-bit chain over the on-board FT2232H JTAG
-- port (the same pins used by prog/program.tcl for programming — the config chain
-- is untouched).
--
-- Chain semantics (host-driven, no CPU involvement):
--   - shifts on the DRCK rising edge, gated to the SHIFT state only (DRCK is
--     a level that pulses with TCK during SHIFT/CAPTURE and stays HIGH in
--     rest states -- it must not be trusted as a free-running clock)
--   - TDO pass-through: the primitive registers the fabric TDO on the falling edge
--     of TCK (per UG470) and gates the external TDO pin; the fabric side just
--     holds the value.
--
-- Verification status (2026-12-05, this session):
--   - OpenOCD + IDCODE (standard boundary-scan path): WORKS (drscan returns the
--     device IDCODE 0x13631093). FT2232H ch A, config chain untouched.
--   - USER1 fabric chain: VERIFIED on the board. Echo test passes: push
--     0xA5A5A5A5 / 0x00000001 / 0xDEADBEEF / 0xFFFFFFFF / 0x01234567, then
--     present zeros and read the pattern back -- all echo correctly.
--     Root cause of the earlier 0x00000000 result on the first drscan: the
--     shift was unconditional on DRCK (a level -- it pulses with TCK during
--     SHIFT/CAPTURE and stays HIGH in rest states), so the chain shifted
--     during CAPTURE/rest/IR-update transitions and corrupted it. Gating the
--     shift on SEL & SHIFT (i.e. only during the SHIFT state) fixed it.
--     Do NOT rely on it for BRAM loading yet -- it is proven only as a 32-bit
--     shift register over the wire, not for BRAM loading. See doc/planning.md,
--     Phase 12, for the full status.
--
-- The Pmod JB CPU-driven soft TAP (jtag_controller.vhdl) is kept intact as a
-- separate legacy path — it is NOT replaced by this module (Option A coexist).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity fabric_jtag is
    generic (
        -- Which USER instruction this chain represents: USER1..4 == 1..4
        JTAG_CHAIN : integer := 1
    );
end entity fabric_jtag;

architecture rtl of fabric_jtag is

    -- Xilinx BSCANE2 primitive (Verilog model from the Vivado install):
    --   outputs CAPTURE, DRCK, RESET, RUNTEST, SEL, SHIFT, TCK, TDI, TMS, UPDATE
    --   input  TDO (the fabric's data output, driven into the primitive)
    component BSCANE2
        generic (
            JTAG_CHAIN  : integer := 1;
            DISABLE_JTAG : string := "FALSE"
        );
        port (
            CAPTURE : out std_logic;
            DRCK    : out std_logic;
            RESET   : out std_logic;
            RUNTEST : out std_logic;
            SEL     : out std_logic;
            SHIFT   : out std_logic;
            TCK     : out std_logic;
            TDI     : out std_logic;
            TMS     : out std_logic;
            UPDATE  : out std_logic;
            TDO     : in  std_logic
        );
    end component;

    signal capture_s : std_logic := '0';
    signal drck_s    : std_logic := '0';
    signal reset_s   : std_logic := '0';
    signal runtest_s : std_logic := '0';
    signal sel_s     : std_logic := '0';
    signal shift_s   : std_logic := '0';
    signal tck_s     : std_logic := '0';
    signal tdi_s     : std_logic := '0';
    signal tms_s     : std_logic := '0';
    signal update_s  : std_logic := '0';

    -- 32-bit host-shiftable USER1 chain. Convention:
    --   scan(31) = entry end  (host TDI enters here, MSB-first stream)
    --   scan(0)  = exit end   (TDO comes from here — the oldest bit)
    signal scan : std_logic_vector(31 downto 0) := (others => '0');

begin

    bscane2_inst : BSCANE2
        generic map (JTAG_CHAIN => JTAG_CHAIN)
        port map (
            CAPTURE => capture_s,
            DRCK    => drck_s,
            RESET   => reset_s,
            RUNTEST => runtest_s,
            SEL     => sel_s,
            SHIFT   => shift_s,
            TCK     => tck_s,
            TDI     => tdi_s,
            TMS     => tms_s,
            UPDATE  => update_s,
            TDO     => scan(0)
        );

    -- Shift on the data-register clock (DRCK). DRCK is a level that pulses
    -- with TCK during SHIFT and CAPTURE, and is HIGH during rest states,
    -- so it must NOT be trusted as a free-running clock: gate the shift on
    -- the decoded states so the chain shifts only during the SHIFT state.
    process(drck_s)
    begin
        if rising_edge(drck_s) then
            if sel_s = '1' and shift_s = '1' then
                scan(31) <= tdi_s;
                scan(30 downto 0) <= scan(31 downto 1);
            end if;
        end if;
    end process;

    -- Unused signals (kept for future use: capture/update taps, TMS/TCK monitors).
    -- The bscane2_inst drives all ports; leave the monitors unconstrained.

end architecture rtl;

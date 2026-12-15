# DTM / Debug-Module Gap — RISC-V GDB over JTAG

**Date:** 2026-12-13
**Status:** Engineering assessment — NOT a working solution. No standard
RISC-V DTM/Debug Module is implemented. No claim is made that GDB can load code
into the board BRAM over JTAG through the standard OpenOCD path; it cannot,
for a concrete architectural reason, documented below.

This document records (a) exactly why the standard path is blocked, (b) the
bit-count math, and (c) the realistic custom path that *is* achievable with the
existing fabric, with its honest limitations.

---

## 1. What was asked

Load RISC-V code into the board's 32 KiB BRAM over USB-JTAG, driven by a real
OpenOCD-compatible RISC-V **DTM (Debug Transport Module) + Debug Module** in the
fabric, so that `riscv64 gdb` → `load` → BRAM.

OpenOCD 0.12.0's `riscv` target (`riscv013_target`) is the reference
implementation. It drives a debug DTM (dtmcs + dmi) on the standard RISC-V debug
JTAG interface. This repo's fabric, however, exposes only ONE host-driven
boundary-scan chain.

## 2. The fabric's JTAG interface (as built)

`src/peripherals/fabric_jtag.vhdl` instantiates a Xilinx `BSCANE2` primitive
(`JTAG_CHAIN = 1`, USER1) wired into `top.vhdl`. It is a **32-bit** chain:

- the fabric drives one shift register `scan[31:0]`;
- shift happens on the data-register clock (`DRCK`), gated to the SHIFT state;
- `TDO = scan[0]` (the oldest bit).

This is **verified** on the board: `irscan USER1 (0x02)` then `drscan` echo of a
known pattern returns the pattern (0xA5A5A5A5, 0x00000001, 0xDEADBEEF,
0xFFFFFFFF, 0x01234567 all echo correctly). It is deliberately **not** a BRAM
loader today — it is proven only as a 32-bit shift register.

## 3. Why the standard DTM is architecturally blocked

OpenOCD's DTM path (`src/target/riscv/riscv-013.c`, `riscv.c`, `batch.c`) works
in two ways:

### 3a. Direct path (`bscan_tunnel_ir_width == 0`)

`dmi_scan` shifts a **dmi frame** through the chain. The frame packing
(`debug_defines.h`, `riscv-013.c`):

```
op      : bits [1 : 0]          (2 bits,  DTM_DMI_OP_LENGTH = 2)
data    : bits [33: 2]          (32 bits, DTM_DMI_DATA_LENGTH = 32)
address : bits [34+abits-1 : 34](abits bits, DTM_DMI_ADDRESS_OFFSET = 34)
```

So the scan width passed to `jtag_add_dr_scan` is:

```
width = DTM_DMI_ADDRESS_OFFSET + abits
      = 34 + abits
```

For a 32-bit address space (the only sane choice for RV64G) `abits = 32`, so:

```
width = 34 + 32 = 66 bits
```

A 32-bit boundary-scan chain cannot carry 66 bits in one shift. OpenOCD does not
split a dmi frame across multiple scans — it is a single `jtag_add_dr_scan`.
The standard DTM is therefore **impossible** on this fabric, full stop.
(Even the most reduced address space, `abits = 15` for a 32 KiB window, needs
34+15 = 49 bits — still over 32.)

### 3b. Bscan-tunnel path (`bscan_tunnel_ir_width > 0`)

OpenOCD's designed option for narrow chains (`riscv.c`
`riscv_add_bscan_tunneled_scan`) wraps the dmi frame in a wide *header* and a
nested-TAP-like encoding, shifted through the same chain. The tunnel scan
layouts (`DATA_REGISTER` mode):

```
[3 bits zeros][num_bits+1 data][7 bits width header][1 bit one]
```

Total width:

```
3 + (num_bits + 1) + 7 + 1 = num_bits + 12
```

with `num_bits = abits + 34 = 66` for abits=32 → **78 bits**. (Nested-TAP mode
is the same width: `1 + 7 + (num_bits+1) + 3 = num_bits + 12`.)

That is also impossible on a 32-bit chain. The bscan tunnel is designed for a
chain that is still wider than the dmi payload it carries — the standard
`USER1` 32-bit slot here is not that. Both standard modes are blocked by the
same root cause: a 32-bit chain cannot carry a 66-bit dmi frame or its
78-bit tunneled encoding.

### 3c. The chain is also too narrow for the abstract command frame

Separately, OpenOCD's abstract-command scan (`command` type 0/2, register and
memory access) carries the `regno`/address and data in a single frame of
≥ 36 bits. It is likewise wider than 32 bits for a full 32-bit address.

## 4. What *is* achievable on this fabric

Two `BSCANE2` instances **can** coexist on the same TAP controller, each mapped
to its own USER slot (USER1 = instance `JTAG_CHAIN=1`, the verified echo chain;
USER2 = instance `JTAG_CHAIN=2`, IR 0x03), shifting independently on DRCK during
their respective SHIFT states. The existing USER1 echo chain stays untouched; a
second chain can carry a **custom serial JTAG→BRAM loader**.

The agreed design (drafted in `src/peripherals/bram_loader.vhdl` — unverified,
not yet wired into the fabric; see plan.md):

- A separate `BSCANE2` instance, `JTAG_CHAIN=2` (USER2, IR 0x03), in the fabric.
  `SEL & SHIFT` gates the shift logic (DRCK is a level, not a clock — the
  BSCANE2 gotcha). TDO carries the oldest bit of a 32-bit shift register.
- Each `drscan` (one 32-bit word, 32 clocks) shifts one word into the loader's
  shift register; a completed 32-bit word is pushed into an async FIFO (dual-
  clock: DRCK-domain write, core-clock-domain read, Gray pointers).
- Header words (opcode[31:28]):
  - opcode `1` = write BRAM cell: addr[27:16] = 12-bit cell index (0..4095);
    two 32-bit data words follow (hi = cell[63:32], lo = cell[31:0]).
  - opcode `2` = reset command (pulses the CPU reset for 1000 core cycles, ORed
    into `rst_n`); the host must send one extra **dummy word** after the reset
    word so the tail FIFO push completes.
  - opcode `0` = dummy/keepalive.
- The core-side FSM (IDLE → WAIT_HI → WAIT_LO) processes the FIFO head in-cycle
  and commits the write to BRAM (byte address = cell_index*8, full-cell 0xFF
  byte_en) once per cycle.

Honest limitations and caveats for the custom loader:

1. **It is not the RISC-V Debug Module.** It is a bespoke serial loader. It does
   not speak the `dtmcs`/`dmi`/abstract-command protocol, so **OpenOCD's
   `riscv` target and `gdb`'s `target extended-remote`-style load do not work
   against it**. The host driver is a custom OpenOCD `drscan`/`irscan` script,
   not `gdb`/`openocd`.
2. **Synchronization.** Writing BRAM while the CPU is running is racy — the CPU
   may read the cell mid-write. The draft handles this by pulsing the CPU
   reset (opcode `2`) for the duration of a write burst, ORed into `rst_n` with
   loader-wins priority, so the CPU is held in reset while the image lands and
   then boots into the new program. This requires the loader to win the reset
   path — the top-level glue must ORed it in. (A separate read-only scratch area
   that the firmware moves would be a firmware-side change instead — not a JTAG
   load guarantee.)
3. **32-bit words, one drscan at a time.** A 32 KiB 32-bit-aligned image takes
   ~4096 cells × 2 words plus one header per cell → 12,288 `drscan` commands.
   Feasible but slow (~minutes over the FT2232H at 25 MHz).

## 5. Recommendation

- Keep the existing USER1 echo chain (verified) as the fabric JTAG path.
- If a real GDB→RAM workflow is required, it needs a **widened boundary-scan
  chain** (e.g. IBO constraints for a wider 32-bit-plus chain) — a hardware
  / pin-constraint change that is out of scope for a fabric-only fix, and is
  itself a significant design.
- Short of that, the custom USER2 loader above is the honest, achievable path,
  accepting its limitations in §4.
- No claim is made here that `riscv64 gdb` → `load` works today. It does not.

## 6. What landed this session (for reference)

- SPI master MMIO wired into `system_bus.vhdl`, `constraints/arty_a7.xdc`,
  `fusesoc.core` (Phase 11).
- Firmware `prog/spi_display.s` and `prog/all_periph_test.s` assemble cleanly
  with GNU binutils.
- GNU-as assemble path verified (`as` + `objcopy` + `make_pkg.py` → hex +
  `program_pkg.vhdl`).
- `src/peripherals/bram_loader.vhdl` drafted (USER2 chain + async FIFO bridge +
  core-domain FSM + reset pulse) — bug-fixed, NOT verified, NOT wired yet.
- Pre-existing uncommitted changes left intact (see `git status`):
  `prog/assemble.py` (expression/`.equ`/`.set` support, no-op `.section`/`.end`),
  `sim/ddr3l_controller_tb.vhdl` (bounded waits), `src/peripherals/ddr3l_controller.vhdl`
  (debug `report` statements).

This engineering report does NOT claim board verification of any of the above.
Nothing in this file is a stand-in for running `make build && make program &&
make test` on the board.

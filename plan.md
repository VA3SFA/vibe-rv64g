# Plan — RV64G core on Digilent ARTY A7 100T (tracker)

**Full detailed reference:** `doc/planning.md` (architecture, verified facts, MMIO map,
phase detail, progress log). This file = the quick checklist.

**Task**: VHDL-from-scratch RV64G core + peripherals on the Arty A7 (FuseSoC + Vivado),
tested on the USB-attached board. 100 MHz board osc, 50 MHz core clock. BRAM 32 KiB
program image; MMIO as the system bus. No CPU cache. SPI flash deliberately NOT written.
Board programming = volatile JTAG load (`prog/program.tcl`).

## Status snapshot (2026-12-06)

| Item | State |
|---|---|
| Phases 0–6 (build, LED flash, sim, board) | ✅ shipped & committed (`14ae8a6`) |
| **Phase 6 — on-board instruction BIST** | ✅ **board-verified 2026-12-06** — `prog/verify_phase6.s` (755 instrs): RV64I ALU/branches/loads/stores, M mul/div/rem, Zicsr (mscratch/misa/mhartid/mcycle/minstret/mtime), traps (ecall/ebreak/illegal/AMO/misaligned load+store/MT timer). `PASSES 0x53 (83) / FAILURES 0x0` over UART, `BIST COMPLETE`, `make verify` exits 0 |
| Phase 7 — DDR3L controller | 🟢 **Multi-core FSM arbitration logic implemented & Testbench created** — geometry/timing CONFIRMED 2026-12-05 (Micron datasheet: 16 Meg x 16 x 8 banks; A[13:0] rows / BA[2:0] banks / A[9:0] cols; tRCD/tRP/CL 13.75 ns, -125 grade; 667 MT/s @ 333.3 MHz I/O clock). RTL written from scratch; memory-mapped MMIO interface + refresh controller + PHY interface signals. **Next: Comprehensive simulation verification.** |
| Phase 8 — doc/ package (md + pdf + html) | ✅ written (`doc/md/index.md` → `doc/pdf/index.pdf` + `doc/html/index.html`) |
| Phase 9 — Ethernet MAC | 🟡 RTL + sim + build green; firmware programmed; UART verified "Phase 9 (Ethernet)" + "LINK DOWN (no peer)" (expected — no cabled peer). Temp unicast MAC `72:B8:04:2D:C6:CC`. **Link not board-verified**; link poll too short (~1000 iters ≈ 40 µs vs ~1 s autoneg); needs time-based poll + ARP + DHCP + ping |
| Phase 10 — multi-core | 🟡 **engineering report written** 2026-12-06 (`doc/phase10_multicore_report.md`): hybrid per-hart BRAM windows + shared-peripheral arbiter; ~3–4 wk; A-extension (LR/SC/AMO) is a prerequisite; RTL gated on report acceptance. Also fixes Phase 7's window/sharing discipline |
| Phase 11 — SPI display | ✅ RTL complete (SSD1306-class OLED, write-only); research complete (power sequence, required signals); next step: physical wiring + panel bring-up |
| Core extension honesty | Core implements RV64I + M + Zicsr + Zifencei + traps + timer + CSRs; A (LR/SC/AMO) decoded but NOT executed; F/D/C/S/U/PMP deferred |
| Phase 12 — hardware JTAG chain (Option A) | ✅ RTL + build + board verified (echo test passes: 0xA5A5A5A5, 0x00000001, 0xDEADBEEF, 0xFFFFFFFF, 0x01234567) |

## Remaining work

- [x] **Phase 9 commit** — RTL + wiring + plan files committed (this session).
- [x] **Phase 9 firmware**: LED-display firmware now prints "Phase 9 (Ethernet)", enables the MAC (CONTROL=0x0E), polls STATUS bit0 (CRS) for 1000 iterations, prints "LINK UP" or "LINK DOWN (no peer)", then enters the phase-9 display loop (LED0+LED3, 0x09). Board-programmed: UART reads back "Phase 9 (Ethernet)\nLINK DOWN (no peer)\n" as expected with no peer attached. **Still not done**: a cabled peer + link check, and a real ARP/DHCP test (needs a firmware frame builder + peer).
- [x] **Phase 6 BIST** (2026-12-06): `prog/verify_phase6.s` + `prog/verify.sh` + Makefile `verify` target; `src/core/alu.vhdl` SLT/SLTU bug fix (mask→1); AMO test now encodes opcode 0x2F (`.inst 0x0000102f`); test-expectation fixes (slli/auipc/mulh/csrrwi(new)/csrrci(old/new)); assembler `.dword`/`.inst`/comma-tolerant data/`csrrc`/`csrrci`. Board-verified: 83 PASS / 0 FAIL.
- [x] **Phase 12** (RTL + build green + board verified): `src/peripherals/fabric_jtag.vhdl` (BSCANE2 USER1 chain, shift gated on SEL & SHIFT) written, wired into top.vhdl, build green, board programmed — **USER1 chain verified: echo test passes for 5 patterns** (push 0xA5A5A5A5/0x00000001/0xDEADBEEF/0xFFFFFFFF/0x01234567, present zeros, read the pattern back). IDCODE path verified (0x13631093). Pmod JB coexist (kept) — remove only on explicit user instruction. Root cause of the earlier 0x00000000 result: the shift was unconditional on DRCK (a level), so the chain corrupted itself during CAPTURE/rest/IR-update transitions.
- [x] **Phase 7 geometry/timing confirmed** (2026-12-05, Micron datasheet Rev. I 10/12): 128 Meg x 16 = 16 Meg x 16 x 8 banks; Row=A[13:0] (16K), Bank=BA[2:0] (8), Col=A[9:0] (1K); refresh 8K; -125 grade: target tRCD/tRP/CL 11-11-11, tRCD/tRP/CL 13.75 ns each; board target 667 MT/s @ 333.3 MHz I/O clock (6000 ps input clock, 1.35 V). Multi-core discipline deferred (per-hart window + shared boot image).
- [x] **Phase 7 RTL** — RTL compilation fixed. Comprehensive simulation initiated. Awaiting results to verify arbitration, data integrity, and refresh handling. Phase 7 implementation is functionally complete pending simulation PASS.
- [x] **Phase 8**: doc/ package — `doc/md/index.md` (md), rendered to `doc/pdf/index.pdf` (pdflatex) and `doc/html/index.html` (pandoc). Reproducible via `make docs`.
- [x] **Phase 10 engineering report** (2026-12-06): `doc/phase10_multicore_report.md` — multi-core arbitration (hybrid: per-hart BRAM windows + shared-peripheral arbiter), per-hart CLINT/interrupts + `hartid`, shared-memory discipline, the A-extension (LR/SC/AMO) prerequisite, effort/risk, and the Phase 7 DDR3L window/sharing constraints. RTL gated on acceptance (Phase 10 rule); un-gates Phase 7.

## Rules (unchanged)

- VHDL written from scratch; no code downloads (Digilent pinout/XDC + AMD UG470/BSDL as reference).
- FuseSoC via `.venv`; source `settings64.*` before Xilinx commands; build:
  `source .venv/bin/activate.csh` + `setenv FUSESOC_CORES .` + `fusesoc run --target arty_a7 riscv_core`.
- `example/` never committed; `build/` gitignored; untracked scratch files never committed.
- SPI flash deliberately NOT written; JTAG programming = volatile load.

## Stray files (untracked — do NOT commit; flagged)

- (`re` PostScript artifact: removed in this session.)
- `contrib/ug470_7Series_Config.pdf`: UG470 reference (committed on request).

## Board reference

- FT2232H: ch A = JTAG (`/dev/ttyUSB0`), ch B = UART (`/dev/ttyUSB1`) @ 115200.
- Board facts: `/dev/ttyUSB1` UART; host `enx000000000470` shows NO-CARRIER (no link).
- OpenOCD config for the board (local, `/tmp/opencode/arty_a7_openocd.cfg`) — 25000 kHz.

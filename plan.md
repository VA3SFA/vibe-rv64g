# Plan — RV64G core on Digilent ARTY A7 100T (tracker)

**Full detailed reference:** `doc/planning.md` (architecture, verified facts, MMIO map,
phase detail, progress log). This file = the quick checklist.

**Task**: VHDL-from-scratch RV64G core + peripherals on the Arty A7 (FuseSoC + Vivado),
tested on the USB-attached board. 100 MHz board osc, 50 MHz core clock. BRAM 32 KiB
program image; MMIO as the system bus. No CPU cache. SPI flash deliberately NOT written.
Board programming = volatile JTAG load (`prog/program.tcl`).

## Status snapshot (2026-12-04, ~22:00)

| Item | State |
|---|---|
| Phases 0–6 (build, LED flash, sim, board) | ✅ shipped & committed (`14ae8a6`) |
| Phase 7 — DDR3L controller | 🔴 plan-only, NOT started (needs JEDEC geometry/timing from datasheet) |
| Phase 8 — doc/package | 🔴 plan-only (needs user's explicit ask) — NOTE: `doc/planning.md` was created as the plan-detail home, NOT the full Phase 8 package |
| Phase 9 — Ethernet MAC | 🟡 RTL + sim + build green; **NOT committed / not board-verified**. Temp unicast MAC `72:B8:04:2D:C6:CC`. Link NOT verified — no peer attached. |
| Phase 10/11 — multi-core / SPI display | 🔴 plan-only (study) |
| Phase 12 — hardware JTAG chain (Option A) | 🟢 RTL written, build green, programmed; IDCODE works; USER1 chain VERIFIED (echo test passes: 0xA5A5A5A5, 0x00000001, 0xDEADBEEF, 0xFFFFFFFF, 0x01234567 all echo back on the board) |

## Remaining work

- [x] **Phase 9 commit** — RTL + wiring + plan files committed (this session).
- [ ] **Phase 9 done**: firmware that polls STATUS/CRS/COL (link-status reporting over UART) + real cable + link check. A real ARP/DHCP test still needs a firmware frame builder + a cabled peer.
- [x] **Phase 12** (RTL + build green + board verified): `src/peripherals/fabric_jtag.vhdl` (BSCANE2 USER1 chain, shift gated on SEL & SHIFT) written, wired into top.vhdl, build green, board programmed — **USER1 chain verified: echo test passes for 5 patterns** (push 0xA5A5A5A5/0x00000001/0xDEADBEEF/0xFFFFFFFF/0x01234567, present zeros, read the pattern back). IDCODE path verified (0x13631093). Pmod JB coexist (kept) — remove only on explicit user instruction. Root cause of the earlier 0x00000000 result: the shift was unconditional on DRCK (a level), so the chain corrupted itself during CAPTURE/rest/IR-update transitions.
- [ ] **Phase 7 DDR3L**: confirm exact JEDEC geometry/timing from the datasheet before any RTL — then implement, verify, board-test.
- [ ] **Phase 8**: doc/ package (only when the user explicitly asks).

## Rules (unchanged)

- VHDL written from scratch; no code downloads (Digilent pinout/XDC + AMD UG470/BSDL as reference).
- FuseSoC via `.venv`; source `settings64.*` before Xilinx commands; build:
  `source .venv/bin/activate.csh` + `setenv FUSESOC_CORES .` + `fusesoc run --target arty_a7 riscv_core`.
- `example/` never committed; `build/` gitignored; untracked scratch files never committed.
- SPI flash deliberately NOT written; JTAG programming = volatile load.

## Stray files (untracked — do NOT commit; flagged)

- `1` (87 bytes): leftover redirect junk.
- `re` (~11.8 MB PostScript): accidental artifact — flagged to user.
- `contrib/ug470_7Series_Config.pdf`: UG470 reference (committed on request).

## Board reference

- FT2232H: ch A = JTAG (`/dev/ttyUSB0`), ch B = UART (`/dev/ttyUSB1`) @ 115200.
- Board facts: `/dev/ttyUSB1` UART; host `enx000000000470` shows NO-CARRIER (no link).
- OpenOCD config for the board (local, `/tmp/opencode/arty_a7_openocd.cfg`) — 25000 kHz.

# Project Overview: RV64G Core on Digilent ARTY A7 100T

## Objective
Develop a full RV64G core and its peripherals (DDR3L controller, Ethernet MAC, SPI display) on the Arty A7, tested via JTAG and board verification.

## Current State Snapshot (2026-12-XX)
- **Phases 0–6 (BIST):** [DONE] Board-verified (`prog/verify_phase6.s` PASSES 83/0).
- **Phase 7 — DDR3L Controller:** [IN PROGRESS] **RTL Complete.** Multi-core FSM arbitration logic implemented. Memtest86 assembly (`prog/memtest.s`) and VHDL testbench (`sim/ddr3l_controller_tb.vhdl`) created. **Next:** Comprehensive simulation verification (blocked by VHDL compiler errors) and full RTL finalization. DDR3L geometry/timing confirmed (Micron datasheet, 16M x 16 x 8 banks; tRCD/tRP/CL 13.75 ns; 667 MT/s @ 333.3 MHz I/O clock).
- **Phase 8 — Documentation:** [PENDING] In Progress. Generating artifacts (`doc/md/index.md`, etc.).
- **Phase 9 — Ethernet MAC:** [PENDING] RTL + sim green; firmware partially verified on board (LINK DOWN expected without peer). Needs cabled peer/ARP/DHCP test.
- **Phase 10 — Multi-core Engineering Report:** [DONE] Report written (`doc/phase10_multicore_report.md`) detailing hybrid arbitration and Phase 7 constraints.
- **Phase 11 — SPI Display:** [DONE] RTL complete; awaiting physical wiring/panel bring-up.
- **Phase 12 — Hardware JTAG Chain:** [DONE] RTL + build + board verified (5 pattern echo test passes).

## Reference
* Detailed plan and architecture: `doc/planning.md`
* Quick checklist: `plan.md`

## Rules
- VHDL written from scratch; no code downloads.
- FuseSoC via `.venv`; build: `source settings64.*` + `fusesoc run --target arty_a7 riscv_core`.
- JTAG programming = volatile load (`prog/program.tcl`).

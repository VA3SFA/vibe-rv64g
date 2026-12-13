# Plan — RV64G core on Digilent ARTY A7 100T (tracker)

**Full detailed reference:** `doc/planning.md` (architecture, verified facts, MMIO map,
phase detail, progress log). This file = the quick checklist.

**Task**: VHDL-from-scratch RV64G core + peripherals on the Arty A7 (FuseSoC + Vivado),
tested on the USB-attached board. 100 MHz board osc, 50 MHz core clock. BRAM 32 KiB
program image; MMIO as the system bus. No CPU cache. SPI flash deliberately NOT written.
Board programming = volatile JTAG load (`prog/program.tcl`).

## Status snapshot (2026-12-12, session active — assembler byte-identity sweep)

| Item | State |
|---|---|
| Phases 0–6 (build, LED flash, sim, board) | ✅ shipped & committed (`14ae8a6`) |
| **Phase 6 — on-board instruction BIST** | ✅ **board-verified 2026-12-06** — `prog/verify_phase6.s` (755 instrs): RV64I ALU/branches/loads/stores, M mul/div/rem, Zicsr (mscratch/misa/mhartid/mcycle/minstret/mtime), traps (ecall/ebreak/illegal/AMO/misaligned load+store/MT timer). `PASSES 0x53 (83) / FAILURES 0x0` over UART, `BIST COMPLETE`, `make verify` exits 0 |
| Phase 7 — DDR3L controller | 🟡 RTL rewritten from scratch (behavioural/simulation-class, honest scope documented: NOT physics-accurate, NOT board-ready); entity/ports intact. TB rewritten (self-checking `DDR3L TB: PASS/FAIL`). **Sim NOT run to PASS** — the TB's `wait until` statements lack timeouts (one xsim run hung 4.5 h, killed); bounded-wait fix pending. **RTL not wired into `fusesoc.core`**; no DDR3L XDC lines (deliberate). RTL + TB committed as a WIP snapshot 2026-12-12 (loss protection). Geometry/timing CONFIRMED 2026-12-05 (Micron: 16 Meg x 16 x 8 banks; A[13:0]/BA[2:0]/A[9:0]; -125 grade; 667 MT/s). |
| Phase 8 — doc/ package (md + pdf + html) | ✅ written (`doc/md/index.md` → `doc/pdf/index.pdf` + `doc/html/index.html`) |
| Phase 9 — Ethernet MAC | 🟡 RTL + sim + build green. Firmware: `prog/eth_net.s` (ARP/DHCP/ping) + `eth_test.s` rewritten for GNU-as (`mv/li/la` conversion, numeric CSRs 0xBDF/0x4D0, TX_START offset fix) — **9/9 programs assemble clean with GNU-as** (`memtest.s` fixed, commit `bcd87c5`); byte-identity sweep (GNU-as vs `assemble.py`) in progress. UART verified "Phase 9 (Ethernet)" + "LINK DOWN (no peer)" (expected — no cabled peer). **Link not board-verified**; ARP/DHCP/ping needs a cabled peer + a build with the fixed firmware. Committed `.hex` files are STALE (pre-fix) — regenerate before use. |
| Phase 10 — multi-core | 🟡 **engineering report written** 2026-12-06 (`doc/phase10_multicore_report.md`): hybrid per-hart BRAM windows + shared-peripheral arbiter; ~3–4 wk; A-extension (LR/SC/AMO) is a prerequisite; RTL gated on report acceptance. Also fixes Phase 7's window/sharing discipline |
| Phase 11 — SPI display | 🟡 RTL complete + **self-checking sim PASS** (`SPI MASTER TB: PASS`); **wiring NOT done**: `system_bus.vhdl`/`top.vhdl` have no SPI ports/window, `fusesoc.core` omits `spi_master.vhdl`, XDC still has 5 wrong SPI pin lines (ChipKit G1/H1/F1/C1/C15 + stray `usb_dp`/`usb_dm` D4/D3) instead of the Pmod JD pins (sclk=F4, mosi=F3, miso=E2, cs_n=D2, dc=H2, res_n=G2). No `prog/spi_display.s` yet; `prog/all_periph_test.s` is a stub. |
| Core extension honesty | Core implements RV64I + M + Zicsr + Zifencei + traps + timer + CSRs; A (LR/SC/AMO) decoded but NOT executed; F/D/C/S/U/PMP deferred |
| Phase 12 — hardware JTAG chain (Option A) | ✅ RTL + build + board verified (echo test passes: 0xA5A5A5A5, 0x00000001, 0xDEADBEEF, 0xFFFFFFFF, 0x01234567) |

## Remaining work (2026-12-12 state)

- [x] **memtest.s rewrite** — done & committed `bcd87c5` (2026-12-11): the 12 out-of-range `addi` immediates replaced (li/lui); assembles clean with GNU-as rv64g.
- [ ] **assemble.py mv/la/li** — IN PROGRESS (2026-12-12): `mv`/`la` (auipc+addi PC-relative), `li` (addi / single lui / lui+addiw, hi=(v+0x800)>>12, 64-bit rejected like gas), branch pseudos (beqz/bnez/blez/bgez/bltz/bgtz) implemented + range asserts on loads/stores; byte-identity VERIFIED on `gtest2.s` and `eth_test.s` vs the GNU-as pipeline. Still needed: gas-identical `.asciz` end-padding (odd gap → `0x00` byte, 2-byte gap → `c.nop` = `01 00`), `-0x100` literals, `j $`, `.section/.global/.end` no-ops, `.equ`.
- [ ] **byte-identity sweep** — GNU-as vs `assemble.py` over the 8 gas-clean `prog/*.s` (all_periph_test, ddr3l_eth_test, eth_net, eth_test ✓, led_flash, mmu_test, test_program, verify_phase6) to IDENT; fix `mmu_test.s` source (undefined `walk_fail`; `j $`) first; regenerate stale `.hex` baselines only once byte-identical.
- [ ] **all_periph_test.s** — currently an 81-line non-functional stub; complete it (UART self-test, GPIO/switch readback, XADC per `xadc_controller.vhdl` contract, Ethernet link poll, `ALL PERIPH TEST DONE` marker).
- [ ] **spi_display.s** — does not exist; write it (OLED SSD1306 init + microSD CMD0/CMD8 probe; SPI MMIO 0x40007000: CTRL/STATUS/TXDAT/RXDATA/DIV @0x00/0x04/0x08/0x0C/0x10). Verify with BOTH assemblers.
- [ ] **XDC fix** — replace the 5 wrong SPI pin lines (G1/H1/F1/C1/C15) with 6 Pmod JD lines (sclk=F4 jd[2], mosi=F3 jd[3], miso=E2 jd[4], cs_n=D2 jd[5], dc=H2 jd[6], res_n=G2 jd[7]); remove the stray `usb_dp`/`usb_dm` D4/D3 lines; keep `jtag_tdo` C15. Do NOT add DDR3L lines. Do NOT add ports.
- [ ] **SPI wiring** — `system_bus.vhdl` (spi ports + instantiate `spi_master` + 0x40007000 window + rdata/ready mux), `top.vhdl` (add sclk/mosi/miso/cs_n/dc/res_n ports, wire into bus_inst, keep usb_dp/usb_dm unconstrained), `fusesoc.core` fileset (add `spi_master.vhdl` + `ddr3l_controller.vhdl`). Do NOT edit `spi_master.vhdl`.
- [ ] **DDR3L finish** — add bounded timeouts to every `wait until` in `sim/ddr3l_controller_tb.vhdl`, rerun `sim/run_ddr3l_sim.sh` to `DDR3L TB: PASS`; RTL + TB committed as a WIP snapshot 2026-12-12. Wiring into `fusesoc.core` deliberately deferred (Phase 10 report); no XDC lines (deliberate).
- [ ] **Regenerate stale .hex** — committed `.hex` files predate the GNU-as fixes (`eth_net.hex`, `eth_test.hex`, `ddr3l_eth_test.hex`, `verify_phase6.hex`, `test_program.hex`, `led_flash.hex`); regenerate ONLY after `assemble.py` supports mv/la/li, and keep byte-identity with GNU-as output.
- [ ] **Build + program + verify** — `make build`; program board (volatile JTAG load only, SPI flash deliberately NOT written); UART verify (greeting, BIST PASS 0x53, link up/down, SPI init); commit major changes; update `plan.md` + `doc/planning.md`; `make verify`.
- [x] **Phase 9 commit** — RTL + wiring + plan files committed (this session).
- [x] **Phase 9 firmware**: LED-display firmware now prints "Phase 9 (Ethernet)", enables the MAC (CONTROL=0x0E), polls STATUS bit0 (CRS) for 1000 iterations, prints "LINK UP" or "LINK DOWN (no peer)", then enters the phase-9 display loop (LED0+LED3, 0x09). Board-programmed: UART reads back "Phase 9 (Ethernet)\nLINK DOWN (no peer)\n" as expected with no peer attached. **Still not done**: a cabled peer + link check, and a real ARP/DHCP test (needs a firmware frame builder + peer).
- [x] **Phase 6 BIST** (2026-12-06): `prog/verify_phase6.s` + `prog/verify.sh` + Makefile `verify` target; `src/core/alu.vhdl` SLT/SLTU bug fix (mask→1); AMO test now encodes opcode 0x2F (`.inst 0x0000102f`); test-expectation fixes (slli/auipc/mulh/csrrwi(new)/csrrci(old/new)); assembler `.dword`/`.inst`/comma-tolerant data/`csrrc`/`csrrci`. Board-verified: 83 PASS / 0 FAIL.
- [x] **Phase 12** (RTL + build green + board verified): `src/peripherals/fabric_jtag.vhdl` (BSCANE2 USER1 chain, shift gated on SEL & SHIFT) written, wired into top.vhdl, build green, board programmed — **USER1 chain verified: echo test passes for 5 patterns** (push 0xA5A5A5A5/0x00000001/0xDEADBEEF/0xFFFFFFFF/0x01234567, present zeros, read the pattern back). IDCODE path verified (0x13631093). Pmod JB coexist (kept) — remove only on explicit user instruction. Root cause of the earlier 0x00000000 result: the shift was unconditional on DRCK (a level), so the chain corrupted itself during CAPTURE/rest/IR-update transitions.
- [x] **Phase 7 geometry/timing confirmed** (2026-12-05, Micron datasheet Rev. I 10/12): 128 Meg x 16 = 16 Meg x 16 x 8 banks; Row=A[13:0] (16K), Bank=BA[2:0] (8), Col=A[9:0] (1K); refresh 8K; -125 grade: target tRCD/tRP/CL 11-11-11, tRCD/tRP/CL 13.75 ns each; board target 667 MT/s @ 333.3 MHz I/O clock (6000 ps input clock, 1.35 V). Multi-core discipline deferred (per-hart window + shared boot image).
- [x] **Phase 7 RTL** — rewritten from scratch 2026-12-10 by a subagent (later CANCELLED mid-loop): behavioral/simulation-class controller + multi-core arbiter + MMIO slave + honest scope note (NOT physics-accurate, NOT board-ready). TB rewritten with `DDR3L TB: PASS/FAIL` markers. Sim NOT run to PASS; RTL not yet wired into `fusesoc.core`.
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

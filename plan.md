# Plan — RV64G core on Digilent ARTY A7 100T (tracker)

**Full detailed reference:** `doc/planning.md` (architecture, verified facts, MMIO map,
phase detail, progress log). This file = the quick checklist.

**Task**: VHDL-from-scratch RV64G core + peripherals on the Arty A7 (FuseSoC + Vivado),
tested on the USB-attached board. 100 MHz board osc, 50 MHz core clock. BRAM 32 KiB
program image; MMIO as the system bus. No CPU cache. SPI flash deliberately NOT written.
Board programming = volatile JTAG load (`prog/program.tcl`).

## Status snapshot (2026-12-15, session active — A1 board-verified; GDB loader next)

| Item | State |
|---|---|
| Phases 0–6 (build, LED flash, sim, board) | ✅ shipped & committed (`14ae8a6`) |
| **Phase 6 — on-board instruction BIST** | ✅ **board-verified 2026-12-06** — `prog/verify_phase6.s` (755 instrs): RV64I ALU/branches/loads/stores, M mul/div/rem, Zicsr (mscratch/misa/mhartid/mcycle/minstret/mtime), traps (ecall/ebreak/illegal/AMO/misaligned load+store/MT timer). `PASSES 0x53 (83) / FAILURES 0x0` over UART, `BIST COMPLETE`, `make verify` exits 0 |
| Phase 7 — DDR3L controller | 🟡 RTL rewritten from scratch (behavioural/simulation-class, honest scope documented: NOT physics-accurate, NOT board-ready); entity/ports intact. TB rewritten (self-checking `DDR3L TB: PASS/FAIL`). **Sim NOT run to PASS** — the TB's `wait until` statements lack timeouts (one xsim run hung 4.5 h, killed); bounded-wait fix pending. **RTL not wired into `fusesoc.core`**; no DDR3L XDC lines (deliberate). RTL + TB committed as a WIP snapshot 2026-12-12 (loss protection). Geometry/timing CONFIRMED 2026-12-05 (Micron: 16 Meg x 16 x 8 banks; A[13:0]/BA[2:0]/A[9:0]; -125 grade; 667 MT/s). |
| Phase 8 — doc/ package (md + pdf + html) | ✅ written (`doc/md/index.md` → `doc/pdf/index.pdf` + `doc/html/index.html`) |
| Phase 9 — Ethernet MAC | 🟡 RTL + sim + build green. Firmware: `prog/eth_net.s` (ARP/DHCP/ping) + `eth_test.s` rewritten for GNU-as (`mv/li/la` conversion, numeric CSRs 0xBDF/0x4D0, TX_START offset fix) — **9/9 programs assemble clean with GNU-as** (`memtest.s` fixed, commit `bcd87c5`); byte-identity sweep (GNU-as vs `assemble.py`) in progress. UART VERIFIED 2026-12-15: "Phase 9 (Ethernet)" + "LINK DOWN (no peer)" (expected — no cabled peer). **Link not board-verified**; ARP/DHCP/ping needs a cabled peer + a build with the fixed firmware. Committed `.hex` files are STALE (pre-fix) — regenerate before use. |
| Phase 10 — multi-core | 🟡 **engineering report written** 2026-12-06 (`doc/phase10_multicore_report.md`): hybrid per-hart BRAM windows + shared-peripheral arbiter; ~3–4 wk; A-extension (LR/SC/AMO) is a prerequisite; RTL gated on report acceptance. Also fixes Phase 7's window/sharing discipline |
| Phase 11 — SPI display | 🟡 RTL + self-checking sim PASS. **Wiring DONE (2026-12-13)**: `system_bus.vhdl` (window 0x40007000 + mux + `spi_master` instantiation), `top.vhdl` (sclk/mosi/miso/cs_n/dc/res_n ports), `constraints/arty_a7.xdc` (Pmod JD pins), `fusesoc.core` fileset. Firmware `prog/spi_display.s` + `prog/all_periph_test.s` exist and **assemble clean with GNU-as** (verified 2026-12-13). **Build DONE (2026-12-14, green).** 2026-12-14 board: LEDs show `1011` but **UART silent — 0 bytes captured**. 2026-12-15: root cause found (pipeline missing link step); fixed + committed `fc4414b`; rebuilt + programmed + UART VERIFIED (`Phase 9 (Ethernet)` greeting seen). LEDs show the Phase-9 code (expected — no SPI peer connected). (SPI sim PASS; not board-verified.) |
| Core extension honesty | Core implements RV64I + M + Zicsr + Zifencei + traps + timer + CSRs; A (LR/SC/AMO) decoded but NOT executed; F/D/C/S/U/PMP deferred |
| Phase 12 — hardware JTAG chain (Option A) | ✅ RTL + build + board verified (echo test passes: 0xA5A5A5A5, 0x00000001, 0xDEADBEEF, 0xFFFFFFFF, 0x01234567) |

## Board status scheme (NEW, 2026-12-14 — replaces flat phase number)

Old scheme: mono LEDs = 4-bit phase number (LED0 = bit0 … LED3 = bit3), e.g.
0x0B = phase 11 (SPI). New scheme ("board health nibble"): the firmware writes a
4-bit **subsystem status word** and the LEDs render it live, lowest level first:

| LED | Bit | Meaning (set = verified) |
|---|---|---|
| LED0 | bit 0 | CPU alive — firmware reached the main loop |
| LED1 | bit 1 | BRAM/core verified — first string read + puts entered |
| LED2 | bit 2 | UART OK — greeting transmitted |
| LED3 | bit 3 | Peripherals OK — GPIO LED write + SPI/other self-test done |

Expected ramp: 0x00 (reset) → 0x01 (CPU alive) → 0x03 (BRAM read) → 0x07 (UART
greeting sent) → 0x0F (all verified). A stuck board (no handshake) reads as 0x01/
0x03 with the missing bits dark — the first missing bit is where it stopped.

Note: the currently-loaded firmware still shows the OLD phase-number encoding
(0x0B = phase 11 SPI) until a status-aware firmware is built and programmed
(atomic step A1/A3 below).

## Atomic steps (2026-12-14, ordered — checked off as completed)

- [x] **A1. Board diagnosis** ✅ board-verified 2026-12-15 — ROOT CAUSE FOUND (2026-12-15): the assemble
  pipeline was `as + objcopy -O binary` with **no link step**, so
  PCREL_HI20/LO12_I (`la`), CALL_PLT (`call`) and JAL/BRANCH relocations were
  never applied. LEDs worked (lui+li only) but the puts loop jumped to garbage
  → silent UART. Fixed in `fc4414b` (add `riscv64-elf-ld -Ttext=0`; add
  `.global _start` to 9 programs; regenerate `led_flash.hex` +
  `program_pkg.vhdl`). All 9 relocatable programs assemble+link cleanly
  (`mmu_test.s` pre-existing broken source — see Remaining work). Board
  rebuilt + programmed + UART verified 2026-12-15: `Phase 9 (Ethernet)` +
  `LINK DOWN (no peer)` captured; `make test` exits 0. Board is programmed
  (SPI flash never written).
- [ ] **A2. Commit the WIP honestly** — `prog/assemble.py` (deprecated path,
  not to be committed as new work) and DDR3L WIP (`src/peripherals/ddr3l_controller.vhdl`
  + `sim/ddr3l_controller_tb.vhdl`, sim NOT PASS) remain uncommitted; verify
  the tree state is honest (no overstated claims). Do NOT regenerate/commit
  `prog/spi_display.hex` or `program_pkg.vhdl` (generated) before A1 passes.
- [ ] **A3. Status-nibble firmware** — implement the LED status word (A-table
  above) in the firmware (`prog/led_flash.s` / `prog/spi_display.s`); rebuild;
  verify on the board (ramp 0x00→0x01→0x03→0x07→0x0F).
- [ ] **A4. bram_loader wiring** — `src/peripherals/bram_loader.vhdl` (draft,
  NOT verified, NOT wired; FSM pop bug fixed 2026-12-15): add to `fusesoc.core`
  rtl fileset; wire in `src/top.vhdl` (loader `reset_pulse` ORed into `rst_n` for
  the CPU+memory only — the loader's own `rst_n` port must be the btn-debounced
  reset only, else its reset window aborts itself and the FIFO read pointer
  resets); wire in `src/fabric/system_bus.vhdl` (loader `we/addr/wdata/byte_en`
  ORed into `u_mem`, loader wins). Rebuild green.
- [ ] **A5. GDB/JTAG loader** — host shim (Python, `prog/`): OpenOCD `irscan`/
  `drscan` over TCP (USER2, IR 0x03); per-cell writes (header → hi → lo), reset
  word + dummy word; then `riscv64-elf-gdb` client `load`. Verify on board.
- [ ] **A6. Full verify pass** — rebuild; `make program` + UART greeting
  (`make test`); commit firmware artifacts; sync `plan.md` + `doc/planning.md`.
- [ ] **A7. Docs sync + final commits** — AGENTS.md/MEMORY.md/plan.md/`doc/planning.md`
  in sync; `make docs`; final atomic commits.

## Remaining work (2026-12-12 state)

- [x] **memtest.s rewrite** — done & committed `bcd87c5` (2026-12-11): the 12 out-of-range `addi` immediates replaced (li/lui); assembles clean with GNU-as rv64g.
- [~] **assemble.py** — WIP (2026-12-13/14): expression/`.equ`/`.set` support, no-op `.section`/`.global`/`.end`, `_imm_value` falls back to `eval_expr`, signed-hex `.equ` support. `prog/assemble.py` is DEPRECATED (GNU-as is the primary pipeline); the WIP is NOT committed (intentional — kept in the tree as loss protection per git history). Byte-identity sweep still pending.
- [ ] **byte-identity sweep** — GNU-as vs `assemble.py` over the 8 gas-clean `prog/*.s` (all_periph_test, ddr3l_eth_test, eth_net, eth_test ✓, led_flash, mmu_test, test_program, verify_phase6) to IDENT; fix `mmu_test.s` source (undefined `walk_fail`; `j $`) first; regenerate stale `.hex` baselines only once byte-identical.
- [x] **all_periph_test.s** — rewritten 2026-12-13 (working MMIO sweep), committed `2ae09fb`. Assembles clean with GNU-as.
- [x] **spi_display.s** — written 2026-12-13 (SSD1306 init + microSD probe), committed `2ae09fb`. Assembles clean with GNU-as; NOT board-verified yet.
- [x] **XDC fix** — done 2026-12-12 (`ffa320e` + `2ae09fb`): 6 Pmod JD lines replacing the 5 wrong ChipKit lines; stray `usb_dp`/`usb_dm` lines removed; UART pins D10/A9 restored.
- [x] **SPI wiring** — done 2026-12-13 (`e88328c`): `system_bus.vhdl` (window 0x40007000 + mux + `spi_master` instantiation), `top.vhdl` (ports), `fusesoc.core` fileset.
- [ ] **DDR3L finish** — bounded `wait until` timeouts in `sim/ddr3l_controller_tb.vhdl` (uncommitted, 2026-12-14 WIP), rerun `sim/run_ddr3l_sim.sh` to `DDR3L TB: PASS`; RTL + TB committed as a WIP snapshot `1d45d75` 2026-12-12. Wiring into `fusesoc.core` deliberately deferred (Phase 10 report); no XDC lines (deliberate).
- [ ] **Regenerate stale .hex** — committed `.hex` files predate the GNU-as fixes (`eth_net.hex`, `eth_test.hex`, `ddr3l_eth_test.hex`, `verify_phase6.hex`, `test_program.hex`, `led_flash.hex`); regenerate ONLY after byte-identity sweep, and keep byte-identity with GNU-as output.
- [ ] **Build + program + verify** — `make build`; program board (volatile JTAG load only, SPI flash deliberately NOT written); UART verify (greeting, BIST PASS 0x53, link up/down, SPI init); commit major changes; update `plan.md` + `doc/planning.md`; `make verify`. — see atomic step A1 (board verify).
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

## Untracked scratch (do NOT commit until verified)

- `src/peripherals/bram_loader.vhdl` — draft (USER2 chain + async FIFO + core FSM + reset pulse), NOT verified, NOT wired. FSM pop bug (registered `fifo_rd_en` drifting the head/hi/lo assembly by one word) fixed 2026-12-15. Committed once A4 lands and it is verified.
- `prog/spi_display.hex` — generated (from `spi_display.s`); commit only after SPI verification passes on the board.
- `prog/assemble.py` (modified) — DEPRECATED tool, WIP left uncommitted intentionally (loss protection only).
- `sim/ddr3l_controller_tb.vhdl` + `src/peripherals/ddr3l_controller.vhdl` (modified) — DDR3L WIP (bounded waits / debug report statements), sim NOT PASS, NOT wired; WIP snapshot `1d45d75` is committed; do not commit the extra WIP until the sim passes.
- `build/`, `/tmp/*` artifacts — gitignored / outside repo.
- `contrib/ug470_7Series_Config.pdf`: UG470 reference (committed on request).

## Board reference

- FT2232H: ch A = JTAG (`/dev/ttyUSB0`), ch B = UART (`/dev/ttyUSB1`) @ 115200.
- Board facts: `/dev/ttyUSB1` UART; host `enx000000000470` shows NO-CARRIER (no link).
- OpenOCD config for the board (local, `/tmp/opencode/arty_a7_openocd.cfg`) — 25000 kHz.

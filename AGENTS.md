# AGENTS.md — instructions for AI agents working in this repository

> Read this file first. It encodes the project's rules, build commands and
> verified environment facts so a fresh session does not re-derive them or
> violate the project's constraints. `MEMORY.md` (same repo root) holds the
> session-by-session state and gotchas. `plan.md` is the quick tracker;
> `doc/planning.md` is the detailed authoritative reference.

## Project

VHDL RISC-V **RV64G** core + peripherals on a **Digilent ARTY A7 100T**
(`xc7a100tcsg324-1`), built with **FuseSoC 2.4.7** driving **Vivado 2021.1**
at `/opt/Xilinx`. 100 MHz board osc → 50 MHz core clock. 32 KiB BRAM boot
image. MMIO system bus (no cache). All VHDL written from scratch — **no code
downloads** (Digilent pinout/XDC + AMD UG470/BSDL are the only allowed
reference docs, in `contrib/`).

## Build & test commands (Makefile targets)

| Command | Effect |
|---|---|
| `make assemble SRC=prog/xxx.s` | assembles `SRC` → `prog/xxx.hex` + `src/fabric/program_pkg.vhdl` (BRAM init image) |
| `make build` (optionally `SRC=`) | assemble + `fusesoc run --target arty_a7 riscv_core` → `build/riscv_core_0/arty_a7-vivado/riscv_core_0.runs/impl_1/top.bit` (several minutes) |
| `make program` | programs the board over USB-JTAG with the existing bitstream (**volatile load**) via `prog/program.tcl` |
| `make load` | build + program |
| `make test` | build + program + UART greeting check (`prog/test.sh`) |
| `make verify` | build (defaults to BIST firmware `VERIFY_SRC=prog/verify_phase6.s`) + program + BIST summary check (`prog/verify.sh`; greps `FAILURES: 0x...0000` → exit 0) |
| `make docs` | renders `doc/md/index.md` → `doc/pdf/index.pdf` + `doc/html/index.html` (pandoc + pdflatex) |
| `make clean` | removes `build/` |

Simulation runners live in `sim/` (`run_spi_sim.sh`, `run_uart_sim.sh`,
`run_ddr3l_sim.sh`) and print self-checking `... TB: PASS` / `... TB: FAIL`
markers. Testbench sources are `sim/*_tb.vhdl` (xsim).

## Environment (verified — do not re-derive)

- FuseSoC 2.4.7 + Edalize 0.6.8 in `.venv` (`source .venv/bin/activate.csh`
  in a tcsh shell, or run `.venv/bin/fusesoc` directly with
  `FUSESOC_CORES=. ./venv/bin/fusesoc run --target arty_a7 riscv_core`).
- Vivado 2021.1 at `/opt/Xilinx/Vivado/2021.1`. **Always source
  `settings64.csh` (tcsh) / `settings64.sh` (bash) before any vivado/xsct
  command.** A `libtinfo.so.5` symlink into Vivado's lib dir is required
  (system only ships libtinfo.so.6) — already in place; if it disappears,
  re-create it in `/opt/Xilinx/Vivado/2021.1/lib` pointing at libtinfo.so.6.
- Shell in this harness is **tcsh**.
- Board attached over USB: Digilent **FT2232H**. Channel A = JTAG
  (`/dev/ttyUSB0`, used by Vivado hw manager + `prog/program.tcl`);
  channel B = UART (`/dev/ttyUSB1`, 115200 8N1).
- OpenOCD 0.12.0 installed (local config `/tmp/opencode/arty_a7_openocd.cfg`,
  25000 kHz) for the Phase-12 fabric USER1 chain smoke tests.
- No RISC-V toolchain on the host → test programs are assembled either with
  GNU-as (`rv64g` syntax, where available) or the custom assembler
  `prog/assemble.py`. **Every `prog/*.s` test program must assemble cleanly
  with BOTH assemblers** (see Testing conventions below).

## Hard rules

1. **VHDL from scratch; no downloads.** Do not fetch or copy RTL. Reference
   docs only: `contrib/` (Digilent reference manual + master XDC), AMD UG470,
   device BSDL.
2. **`example/` is never committed** (sample FuseSoC config lives there).
3. **`build/` is gitignored; untracked scratch files are never committed.**
   Keep Vivado byproducts under `build/` (`build/logs/` for .jou/.log/.pb).
4. **SPI flash is deliberately NOT written.** Board programming is always a
   **volatile JTAG load** (`prog/program.tcl`). Never write the flash.
5. **Commit major changes** and keep `plan.md` + `doc/planning.md` in sync
   with reality (status snapshots + progress log with dates).
6. Do not overwrite committed `.hex` baselines blindly; regenerate them only
   when the assembler output is verified (byte-identity with GNU-as output).
7. `plan.md`/`doc/planning.md` checkboxes must reflect verified reality —
   no overstated claims (this repo had that problem once; audited 2026-11-26).
8. A phase's RTL stays **gated on acceptance** when the plan says so
   (Phase 10 rule: no multi-hart RTL before the report is accepted).

## Repo layout

```
plan.md                     quick tracker (status snapshot + remaining work)
doc/planning.md             detailed authoritative plan + progress log
prompt.txt                  original task statement
fusesoc.core                FuseSoC core file (filesets: rtl, arty_a7_xdc)
constraints/arty_a7.xdc     pin constraints (real Digilent pins)
src/core/                   RV64G CPU core (RV64I + M + Zicsr + traps + timer)
src/fabric/                 system_bus.vhdl (MMIO mux), memory.vhdl (32 KiB BRAM),
                            program_pkg.vhdl (generated BRAM init), async_fifo.vhdl
src/peripherals/            uart/gpio/jtag/fabric_jtag/usb_host/xadc/ethernet_mac/
                            spi_master/ddr3l_controller
src/top.vhdl                integration top
prog/                       test programs (.s), assembler (assemble.py), board
                            scripts (program.tcl, test.sh, verify.sh, uart_check.py)
sim/                        xsim testbenches + runners
doc/md|pdf|html/            documentation package (make docs)
example/                    sample FuseSoC config — NEVER committed
build/                      gitignored build tree
```

## MMIO map (system_bus.vhdl, 256-byte windows)

| Base | Peripheral |
|---|---|
| 0x40000000 | UART: TXDATA +0x00, RXDATA +0x04, STATUS +0x08 (b0 tx_ready, b1 rx_valid, b2 rx_overrun), CTRL +0x0C |
| 0x40001000 | USB host: STATUS +0x00, CTRL +0x04, buffer data +0x08, count +0x0C |
| 0x40002000 | GPIO: LED_OUT +0x00, SW_IN +0x04, BTN_IN +0x08 |
| 0x40003000 | Soft JTAG (Pmod JB): STATUS +0x00, CTRL +0x04 |
| 0x40004000 | XADC: FIFO data +0x00 (pop; {sample[11:0], channel[3:0]}), STATUS +0x04, CTRL +0x08 |
| 0x40005000 | CLINT: MTIME_LO +0x00, MTIME_HI +0x04, MTIMECMP_LO +0x08, MTIMECMP_HI +0x0C, MSIP +0x10 |
| 0x40006000–0x40006Fxx | Ethernet: CONTROL +0x00 (b0 PHY reset, b1 MAC_EN, b2 RX_EN, b3 TX_EN, b4 clear errors), STATUS +0x04 (b0 CRS, b1 RX_VALID, b2 RX_ERROR sticky, b3 TX_BUSY, b4 TX_DONE sticky, b5 RX_OVERFLOW sticky, b6 COL), RX_LEN +0x08, RX_DATA +0x10 (burst 8 B/cell), TX_DATA +0x6600 (burst), TX_START +0x6F00 |
| 0x40007000 (planned, not yet wired) | SPI master: CTRL +0x00, STATUS +0x04, TXDATA +0x08, RXDATA +0x0C, DIV +0x10 |

Bus protocol (UART/GPIO style): `re/we/wdata/rdata/ready`; reads are
one-cycle registered; peripherals return the value zero-extended at byte 0
and `system_bus` shifts it into the `(addr & 7)` byte slot (`shift_cell`).
Burst windows hold `ready` until the entry signal (`re`/`we`/`start`) falls.

## Testing conventions

- Every `prog/*.s` program must assemble with **GNU-as** (rv64g syntax:
  `mv`/`li`/`la`, no bare `mov` immediates; numeric CSRs where the name may
  not exist, e.g. `0x4D0` for mtimecmp) **and** with `prog/assemble.py`
  (`python3 prog/assemble.py SRC.s HEX PKG`). GNU-as is the byte-identity
  reference for the custom assembler.
- Immediates: never emit `addi`/loads/stores with an immediate outside
  −2048..2047 — use `li`/`lui`+`addi` (the custom assembler asserts this).
- `assemble.py` supports `.org`, `.asciz`, `.byte/.word/.dword`, `.inst`
  (raw 32-bit) and label arithmetic; it emits both the `.hex` image and the
  BRAM init `program_pkg.vhdl` used by the build.
- Board test procedure: **start the UART reader BEFORE programming** — the
  board boots at the end of programming and prints its greeting once. Use
  `prog/uart_check.py` / `prog/test.sh` / `prog/verify.sh` patterns.
- Simulations are self-checking (`... TB: PASS` / `... TB: FAIL`) and must be
  run to PASS before a phase is marked done.

## Known gotchas (do not rediscover these)

- **BSCANE2 (Phase 12)**: `drck` is a level, not a clock — gate the fabric
  shift on `SEL & SHIFT` only, or the chain corrupts itself during
  CAPTURE/rest/IR-update transitions.
- Peripheral MMIO `ready` must assert `'1'` together with `re` on writes, or
  the CPU stalls forever (fixed once in 2026-12-03; keep the pattern).
- CLINT MMIO window is read-only; writes must be silently accepted (no stall).
- `mtimecmp` CSR address is **0x4D0** (0x14D0 overflows the 12-bit CSR field).
- The Arty A7 has **no USB host receptacle**; USB host is routed to Pmod JD
  and bus-powered devices need external VBUS (documented limitation).
- Phase 12 fabric JTAG and the Pmod JB soft TAP **coexist**; remove the Pmod
  JB path only on explicit user instruction.
- Phase 9 Ethernet MAC is an **MMIO slot** (not Wishbone B4) by decision.
- Temporary Ethernet MAC address (user-specified, software constant only —
  the RTL has no MAC register): **72:B8:04:2D:C6:CC** (locally administered,
  unicast). Flag the user if a different address is wanted.

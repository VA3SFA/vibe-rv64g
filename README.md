# RV64G Core on Digilent ARTY A7 100T

A from-scratch VHDL RV64G RISC-V core with peripherals, built and tested on a
Digilent ARTY A7 100T board. No code was downloaded — every RTL file was
written by hand — and the design is verified on the board, not just in simulation.

## What this is

An RV64G CPU (RV64I + M + Zicsr + Zifencei + traps + MT timer) at 50 MHz, on
`xc7a100tcsg324-1`. 100 MHz board oscillator, 50 MHz core clock. 32 KiB of
BRAM holds the program image. A 256-byte-window MMIO system bus connects the
core to UART, USB host, GPIO, soft JTAG, XADC, Ethernet MAC, and SPI master.
No CPU cache, no MMU, no DRAM controller.

## Verified status (as of 2026-12-15)

| Subsystem | State |
|---|---|
| RV64G core (RV64I + M + Zicsr + traps + timer) | ✅ board-verified (Phase 6 BIST: 83 PASS / 0 FAIL) |
| 32 KiB BRAM image | ✅ board-verified (`led_flash.s` boots, greeting over UART) |
| UART | ✅ board-verified (`Phase 9 (Ethernet)` greeting) |
| USB host | 🟡 RTL + wiring (Pmod JD) — not board-verified |
| GPIO (LEDs/SW/BTN) | ✅ board-verified |
| XADC | 🟡 RTL + wiring — not board-verified |
| Soft JTAG (Pmod JB) | 🟡 RTL + wiring — not board-verified |
| Ethernet MAC | 🟡 RTL + build green; firmware prints `Phase 9 (Ethernet)` + `LINK DOWN (no peer)` (expected — no cabled peer) |
| SPI master (Pmod JD) | 🟡 RTL + wiring + self-checking sim PASS; **not board-verified** |
| USER1 echo chain (JTAG) | ✅ board-verified (5 pattern echo test) |
| Phase 6 BIST | ✅ board-verified 2026-12-06 |
| DDR3L controller | 🟡 WIP — behavioral RTL + TB written, sim NOT passing, not wired |
| GDB/JTAG loader | ❌ draft only — `bram_loader.vhdl` designed + written (committed), not wired, not verified |
| Pipelining / MMU / multicore | ❌ not implemented (see "Nice-to-haves") |

The board boots at the end of every programming (volatile JTAG load; SPI flash
is deliberately never written).

## Repository layout

```
src/core/         RV64G CPU core (ALU, decoder, register file, CSR, memory iface)
src/fabric/       system_bus.vhdl (MMIO mux), memory.vhdl (32 KiB BRAM),
                  program_pkg.vhdl (generated BRAM init), async_fifo.vhdl
src/peripherals/  uart_controller, gpio_controller, jtag_controller,
                  fabric_jtag (USER1 echo chain), usb_host_controller,
                  xadc_controller, ethernet_mac, spi_master,
                  ddr3l_controller (WIP), bram_loader (draft)
src/top.vhdl      integration top
prog/             test firmware (.s), GNU binutils pipeline, board scripts
                 (program.tcl, test.sh, verify.sh, uart_check.py, make_pkg.py,
                 assemble.py — deprecated custom assembler)
sim/              xsim testbenches + runners (SPI, UART, DDR3L — WIP)
doc/              documentation (md → pdf/html), plan, phase reports
constraints/      arty_a7.xdc (real Digilent pins)
```

## Building and using the board

Requirements: FuseSoC 2.4.x (`.venv`), Vivado 2021.1 at `/opt/Xilinx`,
GNU binutils (`riscv64-elf-*`) at `/opt/toolchain/riscv64/bin`.

```bash
source .venv/bin/activate.csh           # or use .venv/bin/fusesoc directly
make build                              # assemble + fusesoc + Vivado → top.bit
make program                            # volatile JTAG load (do NOT write SPI flash)
make test                               # build + program + UART greeting check
make verify                             # build (BIST firmware) + program + BIST summary check
make docs                               # render doc/md/index.md → pdf + html
```

Board access (FT2232H USB adapter):

- Channel A — JTAG: `/dev/ttyUSB0`
- Channel B — UART: `/dev/ttyUSB1` (115200 8N1)

The firmware prints `Phase N (<name>)` to UART at boot, then runs the phase
self-test. LEDs render the phase/status word (LED0 = bit 0, …, LED3 = bit 3).

## Architecture

```
        ┌────────────────────────────────────────────────────┐
        │              100 MHz board oscillator              │
        └────────────────────────────────────────────────────┘
                                  │
                                  ▼
        ┌────────────────────────────────────────────────────┐
        │               50 MHz core clock (÷2)               │
        └────────────────────────────────────────────────────┘
                                  │
                                  ▼
        ┌────────────────────────────────────────────────────┐
        │                   RV64G CPU core                   │
        │            RV64I + M + Zicsr + Zifencei            │
        │          machine mode + traps + MT timer           │
        │      rst_n (active-low) from btn[0] debounce       │
        └────────────────────────────────────────────────────┘
                                  │  re/we/wdata/rdata/ready
                                  ▼
        ┌────────────────────────────────────────────────────┐
        │                  system_bus.vhdl                   │
        │   ┌──────────────────────────────────────────────┐ │
        │   │   BRAM  0x00000000  32 KiB program + stack   │ │
        │   │      UART  0x40000000  FTDI 115200 8N1       │ │
        │   │          USB   0x40001000  Pmod JD           │ │
        │   │      GPIO  0x40002000  LEDs / SW / BTN       │ │
        │   │          JTAG  0x40003000  Pmod JB           │ │
        │   │      XADC  0x40004000  ChipKit headers       │ │
        │   │       CLINT 0x40005000  mtime counter        │ │
        │   │          ETH   0x40006000  MII PHY           │ │
        │   │          SPI   0x40007000  Pmod JD           │ │
        │   └──────────────────────────────────────────────┘ │
        └────────────────────────────────────────────────────┘
```

Read/write protocol (UART/GPIO style): `re/we/wdata/rdata/ready`; reads are
one-cycle registered; burst windows (e.g. Ethernet RX/TX) hold `ready` until a
burst entry signal falls. Everything is single-clock, synchronous, reset is
generated synchronously by the btn[0] debounce counter (active-low `rst_n`).

## Nice-to-haves (documented, not implemented)

These were discussed and recorded here — all intentionally out of scope for the
current release:

1. **Full JTAG/GDB debugging** — wire the USER2 chain + host shim to load
   binaries over JTAG, then a full RISC-V Debug Module so GDB (`info
   registers`, `load`, `continue`, `x`, `p`, `break`, `run`) actually works.
   See `doc/dtm-gap-report.md`. Draft: `src/peripherals/bram_loader.vhdl`.
2. **A pipelined CPU core** — today's core is a single-clock, simple-issue,
   non-pipelined implementation.
3. **A full MMU** — no MMU exists. Needed for Linux, for the DDR3L controller
   work, and for anything beyond bare-metal single-image loading.
4. **Multicore support** — per-hart BRAM windows + shared-peripheral arbiter
   (engineering report at `doc/phase10_multicore_report.md`; RTL gated on
   report acceptance).

## Rules and constraints

- VHDL written from scratch; no code downloads (reference docs only).
- `example/` never committed; `build/` gitignored; untracked scratch files
  never committed.
- SPI flash is deliberately NOT written — board programming is a volatile JTAG
  load only.

## Documentation

- `plan.md` — quick status tracker
- `doc/planning.md` — detailed authoritative plan + progress log
- `doc/md/index.md` (→ `doc/pdf/index.pdf`, `doc/html/index.html`) — architecture & board use
- `doc/upload-code.txt` — how to upload code to the board
- `doc/dtm-gap-report.md` — GDB/JTAG gap analysis
- `doc/phase10_multicore_report.md` — multicore engineering report
- `doc/diagnosis_report.md` — board diagnosis notes

## Known limitations

- Committed `.hex` baselines predate the GNU-as pipeline fix (2026-12-15);
  `prog/led_flash.hex` is current, others are stale. Regenerate before use.
- `prog/assemble.py` is deprecated (GNU-as is the primary pipeline) and
  byte-identity vs gas is incomplete.
- `mmu_test.s` is broken upstream (undefined `walk_fail`, `j $`).
- DDR3L RTL is simulation-class and not board-ready.

# RV64G Core on Digilent ARTY A7 100T — Architecture & Board Use

## Objective

A from-scratch VHDL RV64G RISC-V core (RV64I + M + Zicsr + Zifencei + traps +
MT timer) with peripherals — UART, USB host, GPIO, soft JTAG, XADC, Ethernet
MAC, and SPI master — built and verified on a Digilent ARTY A7 100T. 100 MHz
board oscillator, 50 MHz core clock. 32 KiB on-chip BRAM holds the program
image and the CPU executes entirely from it. MMIO system bus (no cache).

## What this board is

- **Device:** `xc7a100tcsg324-1` (100-pin-class Artix-7, 100K LUT-class).
- **Board:** Digilent ARTY A7 100T with FT2232H USB-JTAG/UART adapter:
  - Channel A (`/dev/ttyUSB0`) — JTAG (volatile config-memory load)
  - Channel B (`/dev/ttyUSB1`) — UART, 115200 8N1, one-shot greeting at boot
- **FPGA clock:** 100 MHz board oscillator; core runs at 50 MHz.
- **Memory:** 32 KiB on-chip BRAM — `src/fabric/memory.vhdl`, init image
  from the generated `src/fabric/program_pkg.vhdl` (built by
  `make assemble`). 256 MB DDR3L exists on the board but is NOT wired in yet
  (Phase 7, WIP).
- **Reset:** button-debounced, async assert / sync release.

## Architecture

```
  100 MHz osc → reset/debounce → 50 MHz core clock
                                       │
                                       ▼
                              RV64G core (src/core/)
                              register file · decode · ALU · mul/div
                              · Zicsr · memory interface
                                       │
                                       ▼
                              system_bus.vhdl  (MMIO mux, 256-byte windows)
                                       │
              ┌──────┬───────┬────────┼────────┬────────┬─────────┐
              ▼      ▼       ▼        ▼        ▼        ▼         ▼
            UART   USB    GPIO    JTAG     XADC     CLINT     Ethernet
          0x4000  0x4000 0x4000  0x4000 0x4000 0x4000 0x4000
            0000   1000   2000   3000   4000   5000   6000
                                                                 SPI (0x40007000)
```

Key blocks:

- **RV64G core** (`src/core/rv64g_cpu.vhdl` + siblings): RV64I + M (mul/div/rem)
  + Zicsr (mscratch/misa/mhartid/mcycle/minstret/mtime/mtimecmp) + Zifencei +
  traps (ecall/ebreak/illegal/misaligned/AMO) + MT timer. No pipeline:
  simple multi-cycle FSM, single-issue. The A extension (LR/SC/AMO) is
  decoded but not executed.
- **Memory** (`src/fabric/memory.vhdl`): 4096 × 64-bit cells (32 KiB).
  Write contract: `we=1` + cell index `addr(14:3)`, byte `addr(2:0)` for the
  byte lane, `wdata` byte i → cell byte i. Reads are one-cycle.
- **system_bus** (`src/fabric/system_bus.vhdl`): decodes 256-byte windows
  into the peripherals + memory, shifts the registered read value into the
  `(addr & 7)` byte slot. Burst windows hold `ready` until the entry signal
  (`re`/`we`/`start`) falls.
- **Fabric JTAG** (`src/peripherals/fabric_jtag.vhdl`): USER1 boundary-scan
  echo chain (JTAG_CHAIN=1, IR 0x02, 32-bit). Shift gated on `SEL & SHIFT`
  (the BSCANE2 drck-is-a-level gotcha). Verification via OpenOCD
  `irscan`/`drscan`.
- **Async FIFO** (`src/fabric/async_fifo.vhdl`): dual-clock (JTAG DRCK →
  core) Gray-coded pointers; used by the (draft) bram_loader.
- **GPIO** (`src/peripherals/gpio_controller.vhdl`): LEDs mirror a 4-bit
  status word; switches read back; BTN is the reset input.

## Peripherals (MMIO map)

| Window | Peripheral |
|---|---|
| 0x40000000 | UART: TXDATA +0x00, RXDATA +0x04, STATUS +0x08, CTRL +0x0C |
| 0x40001000 | USB host: STATUS +0x00, CTRL +0x04, data +0x08, count +0x0C |
| 0x40002000 | GPIO: LED_OUT +0x00, SW_IN +0x04, BTN_IN +0x08 |
| 0x40003000 | Soft JTAG (Pmod JB): STATUS +0x00, CTRL +0x04 |
| 0x40004000 | XADC: FIFO data +0x00, STATUS +0x04, CTRL +0x08 |
| 0x40005000 | CLINT: MTIME_LO +0x00, MTIME_HI +0x04, MTIMECMP_LO +0x08, MTIMECMP_HI +0x0C, MSIP +0x10 |
| 0x40006000–0x40006Fxx | Ethernet: CONTROL +0x00, STATUS +0x04, RX_LEN +0x08, RX_DATA +0x10 (burst), TX_DATA +0x6600 (burst), TX_START +0x6F00 |
| 0x40007000 | SPI master: CTRL +0x00, STATUS +0x04, TXDATA +0x08, RXDATA +0x0C, DIV +0x10 |

## Board use

Build, program, verify — all from the repository root:

```bash
make build      # assemble + fusesoc + Vivado → build/.../top.bit
make program    # volatile JTAG load (never writes SPI flash)
make test       # build + program + UART greeting check
make verify     # build (BIST firmware) + program + BIST summary check
make docs       # render this doc → doc/pdf/index.pdf + doc/html/index.html
```

The firmware prints `Phase N (<name>)\n` over UART at boot. LEDs render the
result: 2026-12-15 firmware shows 0x09 (phase 9) with no cabled peer — the
"Phase 9 (Ethernet)" greeting and `LINK DOWN (no peer)` line confirm the
pipeline end to end.

LED "board health nibble" (planned, not yet implemented — atomic step A3):
bit0 CPU alive, bit1 BRAM read, bit2 UART OK, bit3 peripherals OK. Expected
ramp 0x00→0x01→0x03→0x07→0x0F.

Firmware lives in `prog/*.s` (hand-assembled, RV64IM; GNU-as pipeline).
See `doc/upload-code.txt` for the full upload flow.

## Implementation status

- **Board-verified:** RV64G core (BIST 83/0), BRAM boot, UART greeting,
  GPIO LEDs/switches, USER1 JTAG echo chain, Ethernet firmware boot line.
- **Build green, not board-verified:** USB host, XADC, soft JTAG (Pmod JB),
  SPI master (sim PASS), Ethernet link (no cabled peer), Phase 11 firmware.
- **WIP:** DDR3L controller (behavioral RTL + TB, sim NOT passing, not wired).
- **Draft (not wired, not verified):** bram_loader (USER2 chain + FIFO
  bridge + core FSM) for JTAG-side code loading.

## Nice-to-haves (documented, not implemented)

1. **Full JTAG/GDB debugging** — USER2 chain wired + host shim for BRAM load,
   then the full RISC-V Debug Module (dtmcs/dmi) so GDB actually works
   (`info registers`, `load`, `continue`, `x`, `p`, `break`, `run`).
   Analysis: `doc/dtm-gap-report.md`. Draft: `src/peripherals/bram_loader.vhdl`.
2. **Pipelined CPU core** — today's core is simple-issue single-cycle-ish.
3. **Full MMU** — no MMU exists; needed for Linux and for the DDR3L work.
4. **Multicore support** — per-hart BRAM windows + shared-peripheral arbiter;
   report at `doc/phase10_multicore_report.md` (RTL gated on acceptance).

## Constraints

- VHDL written from scratch; no code downloads (Digilent pinout/XDC + AMD UG470
  reference only).
- `example/` never committed; `build/` gitignored; untracked scratch never
  committed.
- SPI flash is deliberately NOT written — JTAG load is volatile only.
MDEOF
wc -l doc/md/index.md

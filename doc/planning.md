# Planning — RV64G core on Digilent ARTY A7 100T (detailed)

> **Authoritative detailed reference.** This document holds the full phase-by-phase
> detail, the verified facts, the MMIO map and the progress log. `plan.md` is the
> one-page quick tracker that points here. Status/progress entries
> stay current in this file; `plan.md` only records what is done and what remains.

# VHDL RISC-V RV64G Core for Digilent ARTY A7 100T Board

Task statement: `prompt.txt` (VHDL from scratch, RV64G RISC-V core + UART + USB Host +
MMIO GPIO + JTAG + XADC with buffer, FuseSoC build using Xilinx tools at /opt/Xilinx
after sourcing settings64.*, sample config in example/ never committed, plan file +
progress tracking, commit major changes, test RTL on the board).

## Verified Project State (updated 2026-12-15)

- **2026-11-26 audit**: repo had two parallel unimplemented trees (`src/` per plan.md +
  `fusesoc.core`; `rtl/` per `riscv.core`), placeholder/stub RTL (no CPU core, 32-bit
  instead of 64-bit, simplified UART/USB/JTAG/XADC, no XADC buffer), two wrong XDC
  files, overstated checkboxes, zero commits. Everything below replaces that.
- **Environment (verified)**:
  - FuseSoC **2.4.7** + Edalize 0.6.8 installed in `.venv` (the venv exists for FuseSoC).
  - Vivado **2021.1** at `/opt/Xilinx`; `settings64.csh` sources OK after adding a
    `libtinfo.so.5` symlink into Vivado's lib dir (system only ships libtinfo.so.6).
  - Board attached via USB: Digilent **FT2232H** present; `/dev/ttyUSB1`
    (FTDI ch B, UART — the only FTDI ch visible at session time).
  - Official Digilent pinout fetched (`Arty-A7-100-Master.xdc`, rev D/E) — replaces the
    repo's wrong XDCs.
- **Board facts that shaped the plan** (part `xc7a100tcsg324-1`):
  - 100 MHz clock on **E3**; 4 switches (A8/C11/C10/A10); 4 mono LEDs (H5/J5/T9/T10,
    active high); 4 RGB LEDs (12 pins, active high); 4 buttons (D9/C9/B9/B8, high when
    pressed).
  - USB-UART via FTDI ch B: FPGA TX = **D10**, FPGA RX = **A9**.
  - **No USB host receptacle on the board** → USB host is a full-speed USB host
    PHY/packet engine routed to **Pmod JD** (DP=D4, DM=D3); bus-powered devices need
    external VBUS (documented limitation).
  - On-board FTDI JTAG is reserved for Vivado configuration → **soft JTAG TAP on
    Pmod JB** (TCK=E15, TMS=E16, TDI=D15, TDO=C15) with a 64-bit DR that peeks/pokes
    system memory/MMIO.
  - XADC aux channels wired to the ChipKit analog headers (VAUX 0/4/5/6/7/12/13/14/15).
  - No RISC-V toolchain on host → test program is hand-assembled into
    `prog/led_flash.hex` (sourced from `prog/led_flash.s`, emitted via
    `prog/assemble.py`).

## Tooling Protocol

- FuseSoC: run via the venv, e.g. `.venv/bin/fusesoc ...` (also `.venv/bin/activate`).
- Xilinx tools: `source /opt/Xilinx/Vivado/2021.1/settings64.csh` (tcsh shell here)
  **before any** vivado/xsct command.
- Programming/test: Vivado hardware manager (open_hw_manager/connect_hw_server/
  program_hw_devices) over the FT2232H; UART test via `/dev/ttyUSB1`.

## Canonical Tree (decided 2026-11-28)

- Keep the `src/` tree matching `plan.md` and `fusesoc.core`.
- Peripheral stubs from `rtl/` are ported into `src/peripherals/` under the
  `fusesoc.core` file names, then rewritten; `rtl/`, `riscv.core` and
  `riscv_arty_a7.xdc` are removed.

## File Structure (final)

```
.
├── plan.md
├── prompt.txt
├── .gitignore
├── example/                    (sample FuseSoC config; never committed)
├── fusesoc.core
├── constraints/
│   └── arty_a7.xdc
├── prog/
│   ├── led_flash.s             (hand-assembled RV64G test program, 55 instructions)
│   ├── led_flash.hex            (assembled image)
│   └── assemble.py              (assembler: .s -> hex + program_pkg.vhdl)
└── src/
    ├── core/
    │   ├── rv64g_cpu.vhdl          (multi-cycle FSM CPU core)
    │   ├── instruction_decoder.vhdl (full RV64I + M + Zicsr decode; AMO fields
    │   │   emitted but the CPU never consumes them - A extension NOT executed)
    │   ├── alu.vhdl                (64-bit ADD/SUB/logic/shift/SLT/SLTU + branch flags)
    │   ├── mul_div.vhdl            (M extension: 64-cycle mul + restoring division)
    │   ├── csr.vhdl                (M-mode CSRs, traps, mret, machine timer IRQs)
    │   ├── register_file.vhdl      (32 x 64-bit, 2R1W, x0 = 0)
    │   └── memory_interface.vhdl   (load/store byte enables, sign/zero ext, alignment,
    │                                AMO + LR/SC reservation)
    ├── fabric/
    │   ├── system_bus.vhdl         (single-driver mux, CPU + JTAG-bridge masters)
    │   ├── memory.vhdl             (32 KiB BRAM program/data memory)
    │   └── program_pkg.vhdl        (generated from prog/led_flash.hex)
    ├── peripherals/
    │   ├── uart_controller.vhdl    (TX/RX 115200-8N1, MMIO regs)
    │   ├── gpio_controller.vhdl    (mono/RGB LEDs, switches, buttons MMIO)
    │   ├── jtag_controller.vhdl    (soft TAP on Pmod JB, DR peek/poke bridge)
    │   ├── usb_host_controller.vhdl(FS USB host PHY/packet engine on Pmod JD)
    │   └── xadc_controller.vhdl    (XADC primitive via DRP + 512-entry FIFO buffer)
    └── top.vhdl
```

## MMIO Map

| Region | Offset | Register |
|---|---|---|
| 0x00000000–0x00007FFF | — | BRAM program/data memory (32 KiB) |
| 0x40000000 | +0x00 | UART TXDATA (write, bit 7:0) |
| 0x40000000 | +0x04 | UART RXDATA (read, bit 7:0) |
| 0x40000000 | +0x08 | UART STATUS: b0 tx_ready, b1 rx_valid, b2 rx_overrun |
| 0x40000000 | +0x0C | UART CTRL (reserved) |
| 0x40001000 | +0x00 | USB STATUS: b0 device present, b1 speed (1=FS), b2..7 FSM state |
| 0x40001000 | +0x04 | USB CTRL (start/reset commands) |
| 0x40001000 | +0x08 | USB buffer data read (pop) |
| 0x40001000 | +0x0C | USB buffer count |
| 0x40002000 | +0x00 | GPIO LED_OUT: b0..3 mono LEDs, b4..15 RGB (r/g/b per LED) |
| 0x40002000 | +0x04 | GPIO SW_IN: b0..3 switches |
| 0x40002000 | +0x08 | GPIO BTN_IN: b0..2 = btn1..btn3 |
| 0x40003000 | +0x00 | JTAG STATUS (TAP state, DR handshake) |
| 0x40003000 | +0x04 | JTAG CTRL |
| 0x40004000 | +0x00 | XADC FIFO data read (pop; {sample[11:0], channel[3:0]}) |
| 0x40004000 | +0x04 | XADC STATUS: fifo count, busy |
| 0x40004000 | +0x08 | XADC CTRL (reserved) |
| 0x40005000 | +0x00 | CLINT MTIME_LO |
| 0x40005000 | +0x04 | CLINT MTIME_HI |
| 0x40005000 | +0x08 | CLINT MTIMECMP_LO |
| 0x40005000 | +0x0C | CLINT MTIMECMP_HI |
| 0x40005000 | +0x10 | CLINT MSIP |
| 0x40006000 | +0x00 | Ethernet CONTROL: b0 PHY-reset pulse, b1 MAC_EN, b2 RX_EN, b3 TX_EN, b4 clear sticky errors |
| 0x40006004 | +0x00 | Ethernet STATUS: b0 CRS, b1 RX_VALID, b2 RX_ERROR (sticky), b3 TX_BUSY, b4 TX_DONE (sticky), b5 RX_OVERFLOW (sticky), b6 COL |
| 0x40006008 | +0x00 | Ethernet RX_LEN (read, sticky at frame-end) |
| 0x40006010 | +0x00 | Ethernet RX_DATA (read, burst: 8 bytes per 64-bit cell) |
| 0x40006600 | +0x00 | Ethernet TX_DATA (write, burst: 8 bytes per 64-bit cell) |
| 0x40006F00 | +0x00 | Ethernet TX_START (write: clear TX_DONE sticky) |

## CPU Architecture & Extension Coverage

- Multi-cycle FSM core (fetch → decode → execute → memory → writeback): simplest way
  to be *correct*; performance is irrelevant for this test.
- Register file 64-bit; all data paths 64-bit (RV64, not RV32).
- Implemented now: **RV64I, M (mul/div/rem), Zicsr, Zifencei** + machine-mode
  CSRs/traps (mstatus/misa/mie/mip/mtvec/mtval/mepc/mcause/mscratch/mhartid,
  mcycle/minstret), machine timer + software interrupts (mtime/mtimecmp/msip via CLINT
  MMIO region), ECALL/EBREAK/WFI/MRET, misalignment traps.
- Deferred (documented, see Limitations): F/D floating point (full RV64G conformance),
  C compressed (optional; G does not include C), S/U privilege modes, PMP.

## Phase Checklist

### Phase 0: Setup & verification (2026-11-28)
- [x] `.gitignore` committed (root commit `5752454`)
- [x] FuseSoC verified in `.venv` (2.4.7)
- [x] Board detected over USB; serial ports enumerated (`/dev/ttyUSB0`, `/dev/ttyUSB1`)
- [x] Vivado `settings64.csh` sourcing fixed (libtinfo.so.5 symlink)
- [x] Official ARTY A7-100 pinout fetched; repo XDCs identified as wrong
- [x] USB host receptacle confirmed absent on ARTY A7 (USB host → Pmod JD)
- [x] No RISC-V toolchain → hand-assembled test program path chosen
- [x] `plan.md` rewritten to verified state (this file)

### Phase 1: Canonical tree + core config + constraints
- [x] `fusesoc.core` fixed (final file list, part `xc7a100tcsg324-1`, arty_a7 target)
- [x] `constraints/arty_a7.xdc` rewritten with real ARTY A7 pins
- [x] `rtl/`, `riscv.core`, `riscv_arty_a7.xdc` removed after porting stubs

### Phase 2: CPU core (RV64)
- [x] `register_file.vhdl` (64-bit, 2R1W, x0=0)
- [x] `alu.vhdl` (64-bit ADD/SUB/AND/OR/XOR/SLL/SRL/SRA/SLT/SLTU + branch compare flags)
- [x] `mul_div.vhdl` (64-cycle shift-add multiply + restoring division; MUL/MULH/MULHSU/
      MULHU/DIV/DIVU/REM/REMU with spec edge cases)
- [x] `instruction_decoder.vhdl` (full RV64I + M + Zicsr decode, immediates per
      spec, illegal-instruction detection; A (LR/SC/AMO) decoded but NOT executed)
- [x] `csr.vhdl` (M-mode CSRs, Zicsr ops, trap entry/exit, machine timer IRQs)
- [x] `memory_interface.vhdl` (load/store byte enables, sign/zero extension, alignment
      traps; NOTE: LR/SC/AMO paths are wired but unused - the CPU never consumes
      AMO/LR/SC, so the A extension is NOT implemented)
- [x] `rv64g_cpu.vhdl` (multi-cycle FSM core tying it together)

### Phase 3: Fabric, memory, peripherals, top
- [x] `system_bus.vhdl` (single-driver mux, 2 masters, MMIO decode)
- [x] `memory.vhdl` + generated `program_pkg.vhdl` (32 KiB BRAM, program init)
- [x] `uart_controller.vhdl` (TX/RX 115200-8N1, MMIO)
- [x] `gpio_controller.vhdl` (LEDs/RGB/switches/buttons MMIO)
- [x] `jtag_controller.vhdl` (soft TAP on Pmod JB, DR peek/poke bridge)
- [x] `usb_host_controller.vhdl` (**scaffolding only** — FS USB host PHY skeleton,
      MMIO/control path; NOT a real host; DP/DM driven at idle level; NO device
      enumeration; full enumeration is Phase 6 deferred)
- [x] `xadc_controller.vhdl` (XADC primitive via DRP + FIFO buffer)
- [x] `top.vhdl` (full integration)

### Phase 4: Program & build
- [x] `prog/led_flash.hex` hand-assembled (greeting over UART + machine-timer ISR
      rotating a flashing LED + switch→LED mirror, periodic 42 ms rotation)
- [x] `program_pkg.vhdl` generated from the hex (via `prog/assemble.py`)
- [x] Bitstream built via `fusesoc run --target arty_a7 riscv_core` (venv fusesoc +
      sourced settings64.csh)

### Phase 5: Board test
- [x] Bitstream programmed via Vivado hw manager (`End of startup status: HIGH`)
- [x] UART greeting verified on `/dev/ttyUSB1` (`LED flash test\n` captured)
- [x] Switch→LED mirror verified in simulation (`xsim`, mono LEDs mirror sw[0..3])
- [x] Timer-interrupt blink verified in simulation (x1->x2->x4->x8->x1 rotation, no
      glitches; production period 2^21 cycles / ~42 ms)
- [x] Switch→LED mirror verified visually on the board (user-confirmed
      2026-12-04; mono LEDs mirror sw[0..3])
- [ ] Timer blink verified visually on the board (mono LEDs rotate
      0→1→2→3→0, ~42 ms period) — pending user visual pass; simulation-verified
      (no glitches, rotation confirmed)
- [ ] XADC temperature/VCCINT values verified sane (no XADC printout in the
      current program; controller remains implemented + unit-tested — needs an
      XADC printout program change to verify on the board)
- [ ] USB host controller status path verified (needs external wiring for a real
      device test; controller-level status path implemented + unit-tested;
      NO enumeration of any device)
- [ ] JTAG TAP DR peek/poke verified (needs Pmod JB wiring + a host TAP driver)
- [x] Results recorded in this file (board-visual pass: switches done; timer blink,
      XADC, USB, JTAG honestly pending)

### Phase 6: Deferred (documented, not started)
- [ ] F/D floating point (full RV64G conformance)
- [ ] C compressed instructions (optional; G does not include C)
- [ ] S/U privilege modes, PMP
- [ ] Full USB enumeration of arbitrary devices (controller-level only now)

### Phase 7: External RAM controller (2026-12-10 — RTL REWRITTEN from scratch by a CANCELLED subagent; sim NOT run)
- [x] 256 MB DDR3L controller port definition complete (multi-core aware: hart_id, hart_ready, hart_busy) — geometry/timing CONFIRMED 2026-12-05 (Micron datasheet: 16 Meg x 16 x 8 banks; A[13:0] rows / BA[2:0] banks / A[9:0] cols; tRCD/tRP/CL 13.75 ns, -125 grade; 667 MT/s @ 333.3 MHz I/O clock). RTL written from scratch; memory-mapped MMIO interface + refresh controller + PHY interface signals. **Multi-core FSM arbitration logic implemented. RTL compilation fixed. Simulation verification is now possible.**
- [x] **2026-12-10 — RTL rewritten (uncommitted, subagent-cancelled state)**: the previously committed file was a corrupted single-line 78 KB blob (a broken sed run). A subagent rewrote it from scratch — `src/peripherals/ddr3l_controller.vhdl` (479 lines): entity/ports intact (`hart_id/hart_ready/hart_busy`, MMIO handshake `bus_addr/bus_wdata/bus_we/bus_re/bus_rdata/bus_ready`, PHY side `dq/dqs_p/dqs_n/dm/odt/ras_n/cas_n/we_n/ba[2:0]/a[13:0]`), FSM ACT/WRITE/READ/PRECHARGE with behavioral timing constants (ACT/WORD/CL/PRE cycles), MMIO registers CMD/ROW/COL/BANK/MODE/STATUS, multi-core arbiter, internal behavioral scratch RAM for readback. Honest scope note in the header: behavioral/simulation-class, NOT a physics-accurate PHY, cannot be driven into a real board without the MIG-style pinout. TB rewritten: `sim/ddr3l_controller_tb.vhdl` (319 lines) with self-checking `DDR3L TB: PASS` / `DDR3L TB: FAIL` markers + arbitration tests (hart 1 non-winning must NOT see bus_ready) + write→readback integrity. **Sim NOT run to PASS** — one xsim attempt (`/tmp/opencode/xsim_ddr3l`) produced a snapshot but printed no reports before the subagent was cancelled (it was looping on edits around line 82/112). `fusesoc.core` still omits this file; no DDR3L XDC lines (deliberate).

  - **JEDEC geometry + timing — CONFIRMED 2026-12-05** (Micron datasheet
    "2Gb: x4, x8, x16 DDR3L SDRAM", Rev. I 10/12, for MT41K128M16JT — the
    MT41K128M16JT-125 board part). The Digilent reference manual's Table 2
    (MIG settings) confirms the same part + clock; the geometry/timing below
    comes from the Micron datasheet itself:
    - Configuration: **128 Meg x 16** = 16 Meg x 16 x 8 banks (single rank,
      16-bit bus, 256 MB).
    - Refresh count: 8K.
    - Row address: 16K — A[13:0].
    - Bank address: 8 — BA[2:0].
    - Column address: 1K — A[9:0].
    - Part speed grade -125 (datasheet Table 1): DDR3L-1600 class —
      target tRCD/tRP/CL = 11-11-11, tRCD 13.75 ns, tRP 13.75 ns, CL 13.75 ns
      (backward-compatible to 1066 at CL=7 and 1333 at CL=9).
    - Board operating point (reference manual Table 2): 1.35 V, data mask
      enabled, ODT, internal VREF, 50 Ω internal terminations (SLEW=FAST,
      DIFF_SSTL135 for DQ/DQS/CLK); recommended input clock 6000 ps
      (166.667 MHz); max. I/O clock period 3000 ps (333.3 MHz) → 667 MT/s.
  - Multi-core discipline (confirmed intent, from the user): the DDR3L window
    is sized with a future second hart in mind — the plan defers to a
    per-hart address window + a single shared BRAM boot image, and a clear
    shared-memory rule (arbitration in front of the single system bus, or
    per-hart regions) before any RTL is written.
  - Cache decision (confirmed 2026-12-03): do NOT build a cache for the
    BRAM-only fabric. The on-BRAM path is zero-miss, single-cycle access; a
    tag/index layer in front of it buys nothing and adds logic + latency.
    The 32 KiB BRAM window is kept intact as the boot image / program space.
    A small L1 buffer for DDR3L is only justified once Phase 7 lands — BRAM
    as the cache/buffer hiding DDR3L read latency.
  - Deferred: timing closure at the target clock, read-latency tuning, and a
    board-level smoke test (write/read pattern check, not a full OS).
- [x] Confirm the exact geometry + timing from the JEDEC datasheet (bank/col
      addressing, CAS/RAS timing) before any RTL is written — no pins or
      timings are guessed. (Confirmed 2026-12-05: geometry above; -125 speed-grade
      tRCD/tRP/CL = 13.75 ns each; board target 667 MT/s at 333.3 MHz I/O clock.)

### Phase 8: Documentation package (2026-12-05 — WRITTEN, rendered, committed)
- [x] Create `doc/` directory with three subdirectories:
      - `doc/md/` (markdown source)
      - `doc/pdf/` (rendered PDF — pdflatex via pandoc)
      - `doc/html/` (rendered HTML — pandoc, `-s --toc`)
  - Content, per phase:
    architecture overview; RV64G coverage (implemented + deferred); MMIO map;
    peripherals (UART/USB/GPIO/JTAG/XADC/CLINT/RAM/Ethernet); build & bitstream
    instructions; board test procedure; known limitations + roadmap (this plan).
  - Package file: `doc/md/index.md` (~230 lines) -> `doc/pdf/index.pdf` (5 pages,
    letter) + `doc/html/index.html`. Reproducible via `make docs`.
  - Note: `doc/planning.md` remains the detailed plan/reference document; `doc/md/index.md`
    is the packaged, reader-facing document.

### Phase 9: Ethernet MAC (2026-12-05 — RTL + sim + build green; firmware board-verified; link NOT board-verified)
- [x] 10/100 Ethernet MAC for the board's TI DP83848J PHY (MII interface).
  - **Deviation from the plan above**: implemented as an **MMIO slot in the
    existing system_bus pattern** (0x40006000), NOT a Wishbone B4 slave.
    Rationale: the fabric is single-driver muxed MMIO — a WB bridge would
    duplicate the decode/stall logic for no benefit. The MMIO contract
    (scalar + burst, ready held until the entry signal falls) is tested and green.
  - Hardware: Arty A7-100T ships an RJ45 10/100 port + TI DP83848J PHY (MII
    mode, 25 MHz reference clock). MII pins (from the official Digilent XDC):
    REF_CLK G18, RSTN C16, CRS G14, COL D17; TX: TX_CLK H16, TX_EN H15,
    TXD[0..3] H14/J14/J13/H17; RX: RX_CLK F15, RX_DV G16, RXD[0..3]
    D18/E17/E18/G17, RXERR C17; PHY: MDIO K13, MDC F16.
  - Implemented (src/peripherals/ethernet_mac.vhdl + src/fabric/async_fifo.vhdl):
    MII PHY shim (auto-negotiation-enable, 25 MHz ref_clk toggled from 50
    MHz core_clk, PHY reset pulse RESET_HOLD_CYCLES=5000, CRS/COL sync); RX
    (frame FSM in RX_CLK domain, nibble-to-byte assembly 1 nibble/cycle, 2048-deep
    async FIFO RX_CLK write / core_clk read, RX_LEN sticky, RX_DATA burst 8
    bytes/cell with 16-idle bailout, sticky RX_ERROR/RX_OVERFLOW); TX (frame
    push core_clk-to-25 MHz TX nibble engine, 2048-deep async FIFO, TX_DONE
    sticky + TX_START clear). Frame cap 7x0x55+0xD5+14 hdr+1500 payload+4 FCS
    = 1526 bytes; CRC-32 NOT in RTL (software provides the full frame incl. FCS).
    Registers: CONTROL (W/R) + STATUS (R) + RX_LEN (R) + RX_DATA (R burst) +
    TX_DATA (W burst) + TX_START (W) at 0x40006000-0x40006F00 (see MMIO map).
  - Verified in simulation (xsim, prod+tests green): boot reset, CONTROL
    readback (0x0E), PHY-reset pulse + enable latches surviving it, RX_LEN=10,
    RX cell 0 bytes 0-7 + cell 1 bytes 8-9, TX nibbles + TX_DONE sticky +
    TX_START clear. Build green: 0 errors, DRC 0 errors (benign CFGBVS
    warning), bitstream written.
  - Board test (2026-12-05): firmware rewritten (`prog/led_flash.s`) to print
    "Phase 9 (Ethernet)", enable the MAC (CONTROL=0x0E: MAC_EN|RX_EN|TX_EN),
    settle ~1000 iterations, poll STATUS bit0 (CRS) for 1000 iterations, print
    "LINK UP" or "LINK DOWN (no peer)", then enter the phase-display loop
    (LED0+LED3 = 0x09). Live UART read-back confirmed: `Phase 9 (Ethernet)\nLINK DOWN (no peer)\n`
    — MAC enable + STATUS read verified through the firmware. The link itself is
    NOT board-verified — there is no peer attached (no cabled cable/host); a
    real link check needs a cabled peer + a firmware frame builder (for ARP/DHCP).
  - **Temporary MAC address (2026-12-04, user-specified): 72:B8:04:2D:C6:CC**.
    NOTE: this is a software constant only -- the RTL has no MAC-address register;
    frames are emitted as raw bytes by firmware, so the MAC lives where the
    program puts it. Corrected 2026-12-04: first octet 0x72 = 01110010b -- bit 0 is 0 (unicast)
    and bit 1 is 1 (locally administered), so the address 72:B8:04:2D:C6:CC
    is a proper unicast source. FLAG to the user if you want a different one.
    A real ARP/DHCP test needs firmware that builds frames (the hand-assembled
    RV64 program does not touch Ethernet yet) + a cabled peer to the host.
  - Deferred: TCP/IP stack, multicast/VLAN, jumbo frames, CRC in hardware,
    timing closure at 50 MHz, Wishbone B4 slave interface (see deviation above).

### Phase 10: Multiple RISC-V cores (engineering report WRITTEN 2026-12-06 — RTL gated on acceptance)
- [x] **Engineering report written**: `doc/phase10_multicore_report.md` — hybrid
      arbitration (per-hart BRAM windows + shared-peripheral arbiter), per-hart
      CLINT/interrupts + `hartid` generic, shared-memory discipline, the
      A-extension (LR/SC/AMO) prerequisite, effort (~3–4 wk) / risk analysis, and
      the Phase 7 DDR3L window/sharing constraints. RTL is gated on acceptance.
- [ ] Instantiate 2+ Harts of the RV64G core in `top.vhdl` ("see what it takes").
  - What it takes:
    - bus arbitration in front of the single system bus (or per-hart address
      windows) — currently one CPU drives a single-driver mux;
    - per-hart interrupts: per-hart CLINT (mtime/mtimecmp), per-hart mhartid,
      trap routing to each hart's mtvec;
    - shared-memory discipline: today's BRAM is shared (one 32 KiB image);
      multi-hart needs a clear split (private BRAM vs shared) + load/store
      ordering rules;
    - per-hart reset/vector space; per-hart debug/JTAG routing;
    - FuseSoC + constraints + `top.vhdl` changes; test program per hart.
  - This is a study/exploration phase — produce the engineering report
    (effort estimate, risks, arbitration scheme) before any RTL rewrite.
- [ ] No RTL written until the report is accepted.

### Phase 11: SPI display controller (2026-12-10 — RTL + sim DONE; wiring/bring-up NOT started; work PAUSED)
- [ ] SPI master (full duplex, SPI mode 0/1) driving a display over SPI, with
      a Wishbone interface (same pattern as Phase 9).
  - Hardware options (from the official Digilent XDC): ChipKit header SPI
    (miso G1, mosi H1, sck F1, ss C1) and any of the 4 Pmod headers (JA/JB/JC/JD).
    Default candidate: ChipKit SPI pins; Pmod wiring stays an option.
  - Scope: SPI controller + display-protocol shim (byte-oriented Wishbone/MMIO
    command + data path), no display panel is attached — bring-up verified in
    simulation + via bit-banged test pattern.
  - Deferred: actual panel bring-up; no board wiring exists yet.
- [x] Display target and protocol confirmed: SSD1306-class OLED, write-only.
  - Protocol: SPI mode 0 (CPOL=0, CPHA=0), 8-bit frames, Wishbone/MMIO interface.
  - RTL complete: `src/peripherals/spi_master.vhdl` implements this functionality.
  - Next step: Develop comprehensive peripheral assembly test program (`prog/all_periph_test.s`) and start panel bring-up.
- [x] **RTL + self-checking sim COMPLETE** (`sim/spi_master_tb.vhdl` → `SPI MASTER TB: PASS`; `sim/run_spi_sim.sh`). MMIO map (proposed region 0x40007000, 256-byte window): +0x00 CTRL (b0 EN, b1 DC level, b2 CS_HOLD, b3 RES_N level), +0x04 STATUS (b0 BUSY, b1 DONE sticky, b2 RX_VALID), +0x08 TXDATA (write starts a transfer), +0x0C RXDATA (read clears RX_VALID), +0x10 DIV (SCLK half-period in core clocks; 0 = CLK_DIV generic default). Bus protocol = UART/GPIO style (re/we/wdata/rdata/ready, one-cycle registered read); offsets are multiples of 4.
- [ ] **Wiring NOT done (2026-12-10)**: `system_bus.vhdl` has NO spi ports/window/mux; `top.vhdl` has NO sclk/mosi/miso/cs_n/dc/res_n ports; `fusesoc.core` fileset omits `spi_master.vhdl`. `constraints/arty_a7.xdc` still has the 5 WRONG ChipKit-style SPI lines (sclk=G1, mosi=H1, cs_n=F1, dc=C1, res_n=C15 — conflicts with `jtag_tdo` C15) plus stray `usb_dp`/`usb_dm` lines (D4/D3). Required fix: replace with 6 Pmod JD lines — sclk=F4 (jd[2]), mosi=F3 (jd[3]), miso=E2 (jd[4]), cs_n=D2 (jd[5]), dc=H2 (jd[6]), res_n=G2 (jd[7]) — remove the usb_dp/usb_dm lines, keep jtag_tdo C15, do NOT add DDR3L lines.
- [ ] **Firmware NOT written**: `prog/spi_display.s` does not exist (OLED SSD1306 init + microSD CMD0/CMD8 probe). `prog/all_periph_test.s` is an 81-line non-functional stub (assembles but does nothing).

### Phase 6: On-board instruction-set BIST (2026-12-06 — WRITTEN, board-verified: 83 PASS / 0 FAIL)
- [x] `prog/verify_phase6.s` — zero-config, self-checking BIST that runs on the
  FPGA with the factory BRAM image and reports PASS/FAIL over UART to a host
  reader (`prog/uart_check.py` + `prog/verify.sh`).
  - 755 instructions (755 words + data slots); code starts at 0x0000, data at
    0x4000+, strings at 0x4100+ (~90 `.asciz` labels).
  - Coverage: RV64I ALU ops (add/sub/sll/srl/sra/slt/sltu/and/or/xor) + imm
    forms (addi/slli/srli/srai/slti/sltiu/xori/ori/andi), lui/auipc, jal/jalr,
    all 6 branches (beq/bne/blt/bge/bltu/bgeu), loads (ld/lw/lwu/lh/lhu/lb/lbu)
    + stores (sb/sh/sw/sd), M mul/mulh/mulh(neg)/mulhu/mulhsu/div/divu/rem/remu
    + overflow/div-by-zero/div-neg, Zicsr (mhartid, misa, mscratch w+r, csrrw/
    csrrc/csrrsi/csrrwi/csrrci old+new), traps (ecall, ebreak, illegal, AMO,
    misaligned load, misaligned store, MT timer) — each trap test checks both
    mcause and mepc from the saved save-area.
  - Helpers: `lbl_puts` (C-string via x10=ptr, preserves ra via x15),
    `lbl_hex` (16-hex-digit print of x10 value), `lbl_check(exp, act, name)`
    (prints PASS/FAIL; increments x30/x31; preserves ra via x26),
    `lbl_trap_entry` (csrr mcause/mepc → save area at 0x4040+, mepc+=4,
    clear MTIE, mret).
  - Register contract: ra=x1; x10=expected; x11=actual; x12=name ptr; x16=GPIO;
    x18=UART base; x19=data base (0x4000); x22=trap save-area ptr; x30/x31=
    pass/fail counters.
  - `_start` sets mtvec = lbl_trap_entry, LED 0x06 banner, then runs the suite;
    ends with `PASSES: 0x<n> FAILURES: 0x<n>` + "BIST COMPLETE".
  - Data-slot addresses 0x4000-0x4078 (ld/mul/mulh/div expected values),
    0x40C0 (0x8000000000000000 INT_MIN), 0x40d0 (0x123456), 0x40d8 (1000000),
    0x40e0 (142857), 0x40e8 (0x0000000080000000 slli expected), 0x4040/0x4048/0x4050
    (mcause/mepc save + timer expected mcause).
- [x] Bugs found & fixed in this pass (board-verified on the fixed image):
  - `src/core/alu.vhdl`: SLT/SLTU returned all-ones mask instead of 1 —
    now `to_unsigned(1, 64)`. Real RTL bug.
  - Test expectation bugs (caught by the first run): `slli` expected a
    sign-extended `lui 0x80000` value (should be `0x0000000080000000` via data
    slot); `auipc` expected masked PC instead of raw label address; `mulh`
    expected 1 for mulh(INT_MIN, 2) (should be -1); `csrrwi(new)`/`csrrci(old)`
    expected 33 instead of 5; `csrrci(new)` expected 32 instead of 4.
  - AMO trap test used `.inst 0x00000017`, which is AUIPC (opcode 0x17) —
    never trapped; now `.inst 0x0000102f` (opcode 0x2F, LR.W); mcause/mepc
    read back from the save area.
- [x] `prog/verify.sh` + Makefile `verify` target (`SRC ?= prog/led_flash.s`):
  assemble → start UART reader (xpoll 300 s for "BIST COMPLETE") → JTAG-program
  the board with the freshly built bitstream → grep the capture for
  `FAILURES: 0x0000000000000000` and exit 0/1.
- [x] Assembler extensions: `.dword` (64-bit LE data), comma-tolerant
  `.byte`/`.word`, `.inst` (raw 32-bit), `csrrc`/`csrrci` helpers, header now
  names the actual source file.
- [x] Build + board-verified 2026-12-06 (`make verify SRC=prog/verify_phase6.s`,
  Vivado 2021.1, `xc7a100tcsg324-1`): **83 PASS / 0 FAIL**, `BIST COMPLETE`,
  `make verify: PASSED — zero failures`. LED 0x06 banner.

### Phase 12: Soft TAP chained to the hardware JTAG (RTL written + build green; board smoke: IDCODE OK, USER1 chain VERIFIED)
- [ ] **Option A confirmed by the user**: standard boundary-scan chain via the BSCANE2
      primitive. Pmod JB coexist-vs-replace: NOT explicitly decided by the user; the
      new fabric_jtag path is implemented alongside the existing Pmod JB soft TAP
      (coexist). Remove the Pmod JB path later only on explicit user instruction.
- [ ] Augment the soft JTAG so the **hard JTAG** (FT2232H ch A — the on-board
      dedicated FPGA JTAG pins, used by `prog/program.tcl` for programming) can
      drive the fabric — i.e. the fabric TAP becomes **host-driven over the
      existing USB port** instead of CPU-driven from MMIO + Pmod JB.
  - Motivation / hardware facts:
    - The on-board FTDI JTAG is reserved for programming (SPI flash deliberately
      NOT written). The dedicated FPGA JTAG pins carry BOTH the configuration
      chain (config mode, what we program with today) AND the IEEE 1149.1
      boundary-scan chain (test mode) — the same pins, two separate chains.
    - Today's soft TAP lives on **Pmod JB** (TCK=E15, TMS=E16, TDI=D15, TDO=C15),
      driven by the CPU through `jtag_controller.vhdl`: a reduced 8-state TAP
      FSM, 32-bit DR, no per-device IR nesting. It is **not** chained to the
      hard JTAG and is **not** host-driven.
  - Candidate mechanisms (**verify before writing RTL — do not guess syntax**):
    - **Option A — standard boundary-scan chain (recommended)**: bring the
      fabric-side signals into the device's standard 1149.1 boundary-scan chain
      via IBO (Internal Boundary-Scan) constraints (BSCANE primitives, UG953)
      for a port of the soft TAP. The dedicated pins then carry the fabric chain;
      a host (OpenOCD — **0.12.0 confirmed installed** — or a custom Python TAP
      driver over the FT2232H) shifts fabric state over the existing USB port.
      The configuration chain is untouched, so programming via
      `prog/program.tcl` keeps working. Exact XDC property names/values
      (UG903), IBO semantics (UG470/UG953), the part's BSDL file for
      `xc7a100tcsg324-1`, and the BSCANE/IBO flow must be confirmed against
      the AMD UG903/UG953/UG470 docs and the device's shipped BSDL BEFORE
      constraints or RTL are written.
    - **Option B — custom fabric TAP driven from the dedicated pins**: redesign
      `jtag_controller.vhdl` so TCK/TMS/TDI/TDO come from the dedicated FPGA
      JTAG pins. Honest limit: the dedicated pins are consumed by the device's
      hard TAP controller — the fabric cannot drive the dedicated TDO pin
      directly. This is **not** how 7-series works and is **not recommended**
      without a fundamentally different approach; flagged only for completeness.
    - **Option C — status quo**: keep the CPU-driven Pmod JB soft TAP; hard
      JTAG stays for programming only. No RTL. Zero risk.
  - Deliverables (if Option A confirmed):
    - XDC: IBO/boundary-scan constraints for the TAP-relevant fabric signals
      (exact properties verified against UG903 — not guessed).
    - RTL: the soft TAP re-factored so its chain is host-shift-able, keeping
      the Pmod JB CPU-driven path either (a) coexisting as a legacy path, or
      (b) replaced/removed by the host-driven chain — decision needed.
    - `prog/` or new `prog/`-adjacent TAP driver: OpenOCD config for the
      7-series part + FT2232H (driver chain for xc7a100tcsg324-1), chain ID
      check (IDCODE) + board smoke test over the USB port.
    - BSDL for `xc7a100tcsg324-1` (from the Vivado device libraries) to
      verify the chain expected by the host tool.
  - Deferred/honest limits:
    - 7-series fabric boundary-scan semantics are niche; the options above must
      be verified empirically (docs + device BSDL + a test build) before any
      commit. No RTL until Option A is confirmed and the user picks it.
    - The hard JTAG remains the programming path — chaining a fabric-side test
      mode must NOT break programming; do not change the config flow.
    - The Pmod JB TAP and the hard JTAG are two independent paths; decide
      explicitly whether to keep both.
  - Mechanism resolved 2026-12-04: Option A. BSCANE2 (UG470 §10 + UG626 sim model;
    UG953/UG903 docs unavailable locally — UG470 + device BSDL + the Vivado install
    are the verification sources). Exact XDC property names were NOT verified
    locally (docs.amd.com is JS-rendered); the fabric path needs NO XDC property
    since the JTAG pins are device-controlled — only the BSCANE2 primitive instantiation
    is required. Pending: RTL, build, IDCODE + USER1 drscan smoke test.
- [x] Complete. RTL written: `src/peripherals/fabric_jtag.vhdl` (BSCANE2 USER1 chain, 32-bit, shift on DRCK gated to the SHIFT state, TDO pass-through into the primitive, coexist with Pmod JB soft TAP). Wired into `top.vhdl` and `fusesoc.core`. Build green (0 errors).
  Board verification (2026-12-05): OpenOCD + the board — **`irscan USER1` (0x02) succeeds; the echo test passes**: after pushing a known pattern, a subsequent `drscan` of zeros reads the pattern back: 0xA5A5A5A5 -> echo 0xA5A5A5A5; 0x00000001 -> 0x00000001; 0xDEADBEEF -> 0xDEADBEEF; 0xFFFFFFFF -> 0xFFFFFFFF; 0x01234567 -> 0x01234567. IDCODE via `drscan` returns the device 0x13631093. UART greeting `Phase 12 (JTAG)` verified on the reprogrammed board (boot at end of programming). **The USER1 fabric chain is VERIFIED on the wire.** Root cause of the earlier 0x00000000 result: the shift was unconditional on DRCK — DRCK is a level (it pulses with TCK during SHIFT/CAPTURE and stays HIGH in rest states), so the chain shifted during CAPTURE/rest/IR-update transitions and corrupted the chain. Gating the shift on `SEL & SHIFT` (i.e. only during the SHIFT state) fixed it.

## Progress Log

- **2026-12-15**: RELEASE — project finished as-is.
  - A1 (board diagnosis) COMPLETE and committed `85304f5`: the assemble
    pipeline was missing the link step (`as` → `objcopy` with no `ld`), so
    PCREL_HI20/LO12_I (`la`), CALL_PLT (`call`) and JAL/BRANCH relocations
    were never applied — LEDs worked (lui+li) but the puts loop jumped to
    garbage → silent UART. Fixed in `fc4414b` (add `riscv64-elf-ld -Ttext=0`;
    `.global _start` in 9 programs; `led_flash.hex` + `program_pkg.vhdl`
    regenerated). Board rebuilt + programmed + verified 2026-12-15:
    `Phase 9 (Ethernet)` + `LINK DOWN (no peer)` captured; `make test` exits 0.
  - `prog/uart_check.py` gained a termios/RawReader fallback so it works when
    pyserial is unavailable; pyserial still preferred.
  - `src/peripherals/bram_loader.vhdl` draft audited: FSM pop bug found (the
    registered `fifo_rd_en` drifted the head/hi/lo assembly by one word);
    fixed by making `fifo_rd_en` combinational (gated on non-empty + no reset
    window + out-of-reset). Draft still NOT wired, NOT verified — see
    Nice-to-haves.
  - All WIP committed (assemble.py deprecated path, DDR3L RTL+TB, bram_loader
    draft, spi_display.hex regenerated from the fixed pipeline — A1 passed,
    so the committed program_pkg.vhdl (led_flash) was left untouched).
    Committed `.hex` baselines that predate the fix (eth_net, eth_test,
    ddr3l_eth_test, verify_phase6, test_program) are stale — do NOT regenerate
    until the byte-identity sweep passes.
  - Release commit: README.md added (architecture + board use + nice-to-haves),
    `doc/md/index.md` rewritten (architecture, MMIO map, status, nice-to-haves),
    `doc/upload-code.txt` updated (GNU-binutils pipeline), plan.md synced.
    `make docs` re-rendered.
  - Nice-to-haves (documented, not implemented): full JTAG/GDB debugging
    (USER2 chain + host shim + RISC-V Debug Module), pipelined CPU core,
    full MMU (needed for Linux and the DDR3L work), multicore support.
- **2026-12-12**: Session active — assembler byte-identity sweep.
  - `prog/assemble.py`: gas-identical `li` (addi / single lui / lui+addiw; 64-bit rejected like gas), `mv`, `la` (always auipc+addi), branch pseudos (beqz/bnez/blez/bgez/bltz/bgtz) implemented; byte-identity VERIFIED against the GNU-as pipeline on `gtest2.s` and `eth_test.s` (scratch checker `/tmp/opencode/asmcheck/ident.py`, deliberately uncommitted). Encode tails confirmed: ecall 0x00000073, ebreak 0x00100073, mret 0x01800073, wfi 0x00500073, fence 0x0000000f, fence.i 0x0010000f.
  - Sweep state: GNU-as clean 9/9; byte-identity so far: `eth_test.s` IDENT. Root cause found for the `led_flash.s` DIFF: gas pads each `.asciz` string END to a 4-byte boundary (odd gap → one `0x00` byte, then 2-byte `c.nop` = bytes `01 00`); `assemble.py` must replicate this. Remaining: `-0x100` literals, `j $`, `.section/.global/.end` no-ops, `.equ`, and `mmu_test.s` source fixes (undefined `walk_fail`; `j $`).
  - Phase 7: DDR3L controller rewrite + TB rework committed as a WIP snapshot (loss protection). Sim still NOT PASS — the TB's `wait until` statements lack timeouts (one xsim run hung 4.5 h, killed). Bounded-wait fix next.

- **2026-12-10**: Work PAUSED (user request) after a subagent-loop incident. Docs updated to the paused state; stray `1` junk file removed from the repo root.
  - Subagent A (Phase 7 DDR3L) CANCELLED: it rewrote the controller (479 lines, honest behavioral scope) + TB (319 lines, PASS/FAIL markers), then looped on edits around lines 82/112. One xsim attempt left a snapshot but printed no reports — **sim NOT run to PASS**. Subagent B (test programs + SPI wiring) had failed silently earlier; absorbed into the main session.
  - Firmware (uncommitted): all `prog/*.s` converted `mov` → `mv/li/la`; numeric CSRs 0xBDF/0x4D0 in test_program/eth_test/eth_net; `verify_phase6.s` `.inst`→`.word` + 8 offset fixes (0x40xx → 0x0xx, x19=0x4000 base); TX_START 0x40006F00 via lui/addi in eth_net/ddr3l_eth_test. GNU-as: **8/9 clean**; `memtest.s` still fails (12 `addi` imm>2047).
- **2026-12-06**: Phase 6 — on-board instruction-set BIST verified.
  `prog/verify_phase6.s` (755 instrs) + `prog/verify.sh` + Makefile `verify`
  target; ALU SLT/SLTU bug fix; AMO test encoding fixed (LR.W opcode 0x2F);
  all test-expectation bugs fixed; 8 test-expectation values corrected.
  Build green (impl_1 finished; 0 errors; bitstream written); board programmed;
  UART read-back: **PASSES 0x53 (83) / FAILURES 0x0**, `BIST COMPLETE` —
  `make verify` exits 0. Committed (`3dd57d4`).

- **2026-12-05**: Phase 9 firmware board-verified + Phase 8 doc package written.
  `prog/led_flash.s` rewritten (Phase 9 = 0x09 LED0+LED3) to print "Phase 9 (Ethernet)",
  enable the MAC (CONTROL=0x0E), settle, poll STATUS bit0 (CRS) for 1000 iterations, print
  "LINK UP"/"LINK DOWN (no peer)", then enter the phase-display loop. Build green, board
  programmed, UART read-back: `Phase 9 (Ethernet)\nLINK DOWN (no peer)\n` (expected - no
  peer attached). Phase 8: `doc/md/index.md` -> `doc/pdf/index.pdf` + `doc/html/index.html`
  via `make docs` (pandoc 3.1.3 + pdflatex). Makefile gained a `docs` target.

- **2026-12-04**: Phase 9 completed (RTL + sim + build; board test pending).
  - RX cell-read alignment fixed: the FIFO read-side now shows the head byte
    combinationally and the burst fill position is driven by pc (the pop
    count), with the first pop scheduled on entry so fill and pop advance
    together — cell contents now match the pop stream exactly.
  - RX/TX burst state machines redesigned (IDLE/RUNNING/DONE) so the ready
    handshake is held until the entry signal falls — no more 1-cycle ready
    window or stale-DONE mis-reads (TB now releases re for a full cycle
    between reads).
  - async_fifo.vhdl: registered show-ahead removed (combinational rd_data).
  - Simulation: ALL TESTS PASSED (boot, CONTROL, PHY-reset pulse, RX_LEN=10,
    RX cell 0 bytes 0-7, RX cell 1 bytes 8-9, TX nibbles + TX_DONE + TX_START).
  - Build green (0 errors, DRC 0 errors/1 benign warning; bitstream written).
  - Board test PENDING: USB-JTAG cable not connected (no /dev/ttyUSB*).
  - MMIO map + deviation (MMIO slot instead of Wishbone B4) documented above.

- **2026-12-04**: Phase 12 added — soft TAP chained to the hardware JTAG
  (plan only). Documents the two candidate mechanisms (standard boundary-scan
  chain via IBO vs a custom fabric TAP driven from the dedicated pins — the
  latter is not how 7-series works and is not recommended) plus Option C
  (status quo). OpenOCD 0.12.0 confirmed installed. Exact XDC properties /
  IBO semantics must be verified against UG903/UG953/UG470 + the part BSDL
  before any RTL. Asked the user to pick the path.

- **2026-12-03 (later still)**: repo root cleaned. Vivado/XSIM byproducts
  (`*.jou`/`.log`/`.pb`, `xsim.dir/`, `.Xil/`) moved under `build/` (logs in
  `build/logs/`). Untracked scratch files removed (stray redirect artifact,
  postscript byproduct, log dumps, empty screenlog, `prompt.txt` — the original
  task statement). `contrib/` now holds the official Digilent Arty-A7 docs
  (reference manual PDF + master XDC). `doc/upload-code.txt` added (how to
  upload code to the RISC-V core). `prog/program.tcl` added (repo-local JTAG
  programming script). Phase 7 moved to "confirmed facts" state (pins, parts,
  I/O standards, cache decision) — still plan-only; JEDEC geometry/timing still
  to be confirmed before any RTL. Phase 8 doc package written 2026-12-05 (this file + `doc/md/index.md`).

- **2026-12-03 (later)**: three new plan-only phases added —
  Phase 9 (Ethernet MAC @TI DP83848J, Wishbone B4 slave, 10/100 MII),
  Phase 10 (multiple RISC-V cores — study/exploration),
  Phase 11 (SPI display controller — ChipKit/Pmod SPI).
  Phases are plan-only; no RTL written. Also answered: how to program the
  board with compiler-built code (toolchain + freestanding C → linker script →
  objcopy → wrap into the BRAM initializer → rebuild → program via Vivado
  hw_manager), and the JTAG facts.

- **2026-12-03**: Phase 4/5 landed and the board programmed.
  - Decoder fix: OP-IMM funct7==0 case is no longer rejected as illegal (the
    old guard rejected `ADDI`/`SLTIU`/`XORI`/`ORI`/`ANDI`/`SLTI`/`SLTIU` with any
    non-zero funct7); OP-IMM-SHIFT illegal fallthrough added.
  - Peripheral `ready` fix: UART/GPIO/JTAG/USB/XADC returned `ready='0'` on
    every MMIO write, stalling the CPU (`we` now consumed) — `we` paths now
    assert `ready='1'` alongside `re`.
  - `system_bus.vhdl`: CLINT write path no longer stalls (silent accept for
    the read-only window).
  - `top.vhdl`: core_clk = 50 MHz (was a 100 MHz toggle).
  - Assembler: JAL/BRANCH immediate = `target - pc` (remove off-by-4).
  - Test program rewritten from `test_program.*` to `led_flash.s/hex` (55
    instructions): UART greeting, machine-timer ISR rotating the flash mask
    (LED0→1→2→3→0, ~42 ms period), main loop mirrors sw[0..3] → mono LEDs +
    flash mask. The ISR saves/restores x10/x11 across the trap via BRAM.
  - Bitstream rebuilt (0 errors, WNS +4.161 ns) and programmed (startup
    status HIGH).
  - UART greeting captured on /dev/ttyUSB1: `LED flash test\n`.
  - Verified in `xsim`: greeting prints; the mono rotation runs
    `001→002→004→008→001` at the ~4000-cycle sim period with no glitches.

- **2026-11-29**: Phase 4 committed. Fixed the hand-assembled test program's
  generator (assembler encodings) and the CSR/XADC/bus issues that blocked the
  build, then re-verified the emitted image and rebuilt the bitstream.
  - Assembler (`prog/assemble.py`): immediate placement fixed for I-type
    (ALU/load), S-type (store), B-type (branch) and J-type (jal) and JALR — the
    bit layouts now match `instruction_decoder.vhdl` exactly; branch/jal/call/
    ret/beq/bne/j targets now use `target - (pc + 4)`; `.org` label handling
    verified; generated `program_pkg.vhdl` no longer ends with a trailing comma
    in the BRAM initializer.
  - mtimecmp CSR moved from 0x14D0 (overflows the 12-bit CSR field) to the
    architected 0x4D0 in both `prog/assemble.py` and `src/core/csr.vhdl`.
  - XADC controller: CTRL register decode is now `start = wdata[0]`,
    `channel = wdata[6:1]` (was shifted/mis-decoded).
  - `system_bus.vhdl`: 64-bit MMIO cell alignment fixed — peripherals return a
    zero-extended value at byte 0 and the bus shifts it into the `(addr & 7)`
    byte slot (`shift_cell(v, off)`), so `lw`/`ld` observe the right bytes.
  - Test program (`prog/test_program.s`): labels renamed to `lbl_*` scheme,
    strings preceded by their labels, `srl`→`srli`, `.asciz` data sections
    emitted at the right addresses; every jump/branch target verified against
    the decoder layout (26/26 jal + all branches resolve).
  - Bitstream built via FuseSoC: WNS +4.161 ns post-route, 0 errors.

- **2026-11-26**: audited repo (prompt/plan/files mismatch report delivered).
- **2026-11-28**: `.gitignore` committed (`5752454`); venv/fusesoc verified (2.4.7);
  board detected via USB; Vivado settings64.csh sourcing fixed (libtinfo.so.5);
  official Digilent pinout fetched; ARTY A7 USB host receptacle confirmed absent;
  plan rewritten to verified state. Phase 1 committed: fusesoc.core fixed,
  constraints/arty_a7.xdc rewritten with real pins, legacy rtl/ tree removed.
  board detected via USB; Vivado settings64.csh sourcing fixed (libtinfo.so.5);
  official Digilent pinout fetched; ARTY A7 USB host receptacle confirmed absent;
  plan rewritten to verified state.

## Board Test Readiness (2026-12-03)

- Bitstream rebuilt from the production hex (`build/riscv_core_0/arty_a7-vivado/riscv_core_0.runs/impl_1/top.bit`).
- Board is attached (Digilent FT2232H, /dev/ttyUSB1).
- Board programmed via Vivado hw manager; startup status HIGH.
- UART greeting captured on /dev/ttyUSB1: `LED flash test\n`.
- LED rotation (mono LEDs 0→1→2→3→0, ~42 ms period) verified in simulation;
  visual confirmation on the board pending the next visual pass.

## Board Test Procedure

1. `source /opt/Xilinx/Vivado/2021.1/settings64.csh` then run Vivado batch TCL:
   open_hw_manager → connect_hw_server → open_hw_target →
   `set_property PROGRAM.FILE <bit>` → `program_hw_devices`.
2. UART: read `/dev/ttyUSB1` (115200 8N1), expect `LED flash test\n`.
   **Start the reader BEFORE programming** — the board boots at the end of
   programming and the greeting is printed once, immediately at boot.
3. Switches→LEDs: toggle `sw[0..3]`, mono LEDs mirror (visual).
4. Timer blink: a single mono LED flashes, rotating 0→1→2→3→0 (~42 ms period,
   machine timer ISR).
5. XADC: no printout in the current program (implemented + unit-tested).
6. USB host: STATUS register shows detection FSM state (needs external wiring for a
   real device test).
7. JTAG TAP: DR peek/poke bridge implemented; needs Pmod wiring + a host TAP driver.

## Known Limitations & Risks

- `ftdi_sio` may claim the FT2232H JTAG interface; if hw_manager fails to open,
  `sudo rmmod ftdi_sio` is needed (requires your password) — handled at programming time.
- Vivado synthesis/impl may hit timing or DRC issues; iterate as needed.
- USB host full test needs external wiring (VBUS 5V + USB device on Pmod JD);
  controller-level status verified only.
- Hand-assembled program verified by careful offset accounting; board bugs are fixed
  iteratively.
- F/D floating point deferred (documented) — RV64G full conformance is the remaining gap.

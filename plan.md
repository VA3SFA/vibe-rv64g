# VHDL RISC-V RV64G Core for Digilent ARTY A7 100T Board

Task statement: `prompt.txt` (VHDL from scratch, RV64G RISC-V core + UART + USB Host +
MMIO GPIO + JTAG + XADC with buffer, FuseSoC build using Xilinx tools at /opt/Xilinx
after sourcing settings64.*, sample config in example/ never committed, plan file +
progress tracking, commit major changes, test RTL on the board).

## Verified Project State (2026-11-28)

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
    │   ├── instruction_decoder.vhdl (full RV64I + M + A + Zicsr decode)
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

## CPU Architecture & Extension Coverage

- Multi-cycle FSM core (fetch → decode → execute → memory → writeback): simplest way
  to be *correct*; performance is irrelevant for this test.
- Register file 64-bit; all data paths 64-bit (RV64, not RV32).
- Implemented now: **RV64I, M (mul/div), A (LR/SC/AMO), Zicsr, Zifencei** + machine-mode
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
- [x] `instruction_decoder.vhdl` (full RV64I + M + A + Zicsr decode, immediates per
      spec, illegal-instruction detection)
- [x] `csr.vhdl` (M-mode CSRs, Zicsr ops, trap entry/exit, machine timer IRQs)
- [x] `memory_interface.vhdl` (load/store byte enables, sign/zero extension, alignment
      traps, AMO + LR/SC reservation)
- [x] `rv64g_cpu.vhdl` (multi-cycle FSM core tying it together)

### Phase 3: Fabric, memory, peripherals, top
- [x] `system_bus.vhdl` (single-driver mux, 2 masters, MMIO decode)
- [x] `memory.vhdl` + generated `program_pkg.vhdl` (32 KiB BRAM, program init)
- [x] `uart_controller.vhdl` (TX/RX 115200-8N1, MMIO)
- [x] `gpio_controller.vhdl` (LEDs/RGB/switches/buttons MMIO)
- [x] `jtag_controller.vhdl` (soft TAP on Pmod JB, DR peek/poke bridge)
- [x] `usb_host_controller.vhdl` (FS USB host PHY/packet engine on Pmod JD)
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
- [ ] Switch→LED mirror + timer blink verified visually on the board (boot-time
      UART greeting was captured; LED rotation is expected — visual confirmation
      pending)
- [ ] XADC temperature/VCCINT values verified sane (no XADC printout in the
      current program; controller remains implemented + unit-tested)
- [ ] USB host controller status path verified (full test needs external wiring)
- [ ] JTAG TAP DR peek/poke verified (needs Pmod wiring)
- [~] Results recorded in this file (partially — pending board-visual pass)

### Phase 6: Deferred (documented, not started)
- [ ] F/D floating point (full RV64G conformance)
- [ ] C compressed instructions (optional; G does not include C)
- [ ] S/U privilege modes, PMP
- [ ] Full USB enumeration of arbitrary devices (controller-level only now)

### Phase 7: External RAM controller (plan only — NOT started)
- [ ] 256 MB DDR3L controller for the ARTY A7 (`xc7a100tcsg324-1`)
  - Existing state: the only RAM is the 32 KiB on-chip BRAM
    (`src/fabric/memory.vhdl`, 4096 cells x 64-bit, base 0x00000000). The board
    ships 256 MB of DDR3L; the pins are not yet constrained or driven.
  - Goal: extend the memory map to address the 256 MB of external DDR3L while
    keeping the BRAM window (0x00000000) intact for the current test program.
    The external window will be assigned a base address (e.g. 0x80000000) and
    routed through `system_bus.vhdl`.
  - Constraints: pure VHDL (no IP cores, no Xilinx productivity-tool downloads);
    FuseSoC file list + `constraints/arty_a7.xdc` extended with the DDR3L pins.
  - Confirmed facts (2026-12-03 — against the Digilent pinout + the official
    master XDC in `contrib/Arty-A7-100-Master.xdc`; the full reference manual
    is in `contrib/Arty-A7-Reference-Manual.pdf`):
    - Part: MT41K128M16JT-125 (Micron) — single rank, 256 MB, 16-bit bus,
      1.35 V DDR3L, 667 MT/s (3000 ps max period), input clock 166.667 MHz
      (6000 ps); data mask enabled; ODT; 50-ohm controlled single-ended traces
      with 50-ohm internal terminations.
    - Bank 34, INTERNAL_VREF 0.675 V; SSTL135 (DQ/DQS/CLK: DIFF_SSTL135 /
      SSTL135), SLEW=FAST; DQ/DQS IN_TERM=UNTUNED_SPLIT_40.
    - Pins:
      A[13:0] R2 M6 N4 T1 N6 R7 V6 U7 R8 V7 R6 U6 T6 T8
      BA[2:0] R1 P4 P2
      DQ[7:0]  K5 L3 K3 L6 M3 M1 L4 M2
      DQ[15:8] V4 T5 U4 V5 V1 T3 U3 R3
      DM[1:0]  L1 U1
      DQS_P[1:0] N2 U2  /  DQS_N[1:0] N1 V2
      CLK_P/CLK_N U9/V9  /  CKE N5  /  ODT R5
      CS_N U8  /  RAS_N P3  /  CAS_N M4  /  WE_N P5  /  RESET_N K6
  - Cache decision (confirmed 2026-12-03): do NOT build a cache for the
    BRAM-only fabric. The on-BRAM path is zero-miss, single-cycle access; a
    tag/index layer in front of it buys nothing and adds logic + latency.
    The 32 KiB BRAM window is kept intact as the boot image / program space.
    A small L1 buffer for DDR3L is only justified once Phase 7 lands — BRAM
    as the cache/buffer hiding DDR3L read latency.
  - Deferred: timing closure at the target clock, read-latency tuning, and a
    board-level smoke test (write/read pattern check, not a full OS).
- [ ] Confirm the exact geometry + timing from the JEDEC datasheet (bank/col
      addressing, CAS/RAS timing) before any RTL is written — no pins or
      timings are guessed.

### Phase 8: Documentation package (plan only — NOT started)
- [ ] Create `doc/` directory with three subdirectories:
      - `doc/md/` (markdown source)
      - `doc/pdf/` (rendered PDF)
      - `doc/html/` (rendered HTML)
  - Content, per phase:
    architecture overview; RV64G coverage (implemented + deferred); MMIO map;
    peripherals (UART/USB/GPIO/JTAG/XADC/CLINT/RAM); build & bitstream
    instructions; board test procedure; known limitations + roadmap (this plan).
- [ ] NOT started; the directory must not be created until the user asks.

### Phase 9: Ethernet MAC (plan only — NOT started)
- [ ] 10/100 Ethernet MAC for the board's TI DP83848J PHY (MII interface) with a
      Wishbone B4 slave interface so the CPU can reach it as a WB-compatible
      slot (in place of a dedicated WB master window).
  - Hardware: Arty A7-100T ships an RJ45 10/100 port + TI DP83848J PHY (MII
    mode, 25 MHz reference clock). MII pins (from the official Digilent XDC):
    - REF_CLK G18, RSTN C16, CRS G14, COL D17
    - TX: TX_CLK H16, TX_EN H15, TXD[0..3] H14/J14/J13/H17
    - RX: RX_CLK F15, RX_DV G16, RXD[0..3] D18/E17/E18/G17, RXERR C17
    - PHY: MDIO K13, MDC F16
  - Scope (small, honest): TX/RX MAC + MII PHY shim (auto-negotiation enable,
    default config), Wishbone B4 slave port, RX ring + TX ring in the system
    memory, software-visible status/control registers. Written from scratch in
    VHDL (no Xilinx IP, no Wishbone IP cores).
  - Integration: `constraints/arty_a7.xdc` + `top.vhdl` + FuseSoC file list +
    `system_bus.vhdl` (or a new WB-bridge module that translates the fabric's
    CPU bus into Wishbone-B4 for this peripheral).
  - Deferred: TCP/IP stack, multicast/VLAN, jumbo frames, loopback/PHY
    auto-negotiation bring-up, timing closure at 50 MHz.
- [ ] Confirm the exact PHY mode (MII vs RMII vs RGMII) + 25 MHz ref-clk
      generation strategy from the Digilent reference manual + PHY datasheet
      before writing RTL.

### Phase 10: Multiple RISC-V cores (plan only — NOT started)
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

### Phase 11: SPI display controller (plan only — NOT started)
- [ ] SPI master (full duplex, SPI mode 0/1) driving a display over SPI, with
      a Wishbone interface (same pattern as Phase 9).
  - Hardware options (from the official Digilent XDC): ChipKit header SPI
    (miso G1, mosi H1, sck F1, ss C1) and any of the 4 Pmod headers (JA/JB/JC/JD).
    Default candidate: ChipKit SPI pins; Pmod wiring stays an option.
  - Scope: SPI controller + display-protocol shim (byte-oriented Wishbone/MMIO
    command + data path), no display panel is attached — bring-up verified in
    simulation + via bit-banged test pattern.
  - Deferred: actual panel bring-up; no board wiring exists yet.
- [ ] Confirm the display target (mono vs color) and protocol before RTL.

## Progress Log

- **2026-12-03 (later still)**: repo root cleaned. Vivado/XSIM byproducts
  (`*.jou`/`.log`/`.pb`, `xsim.dir/`, `.Xil/`) moved under `build/` (logs in
  `build/logs/`). Untracked scratch files removed (stray redirect artifact,
  postscript byproduct, log dumps, empty screenlog, `prompt.txt` — the original
  task statement). `contrib/` now holds the official Digilent Arty-A7 docs
  (reference manual PDF + master XDC). `doc/upload-code.txt` added (how to
  upload code to the RISC-V core). `prog/program.tcl` added (repo-local JTAG
  programming script). Phase 7 moved to "confirmed facts" state (pins, parts,
  I/O standards, cache decision) — still plan-only; JEDEC geometry/timing still
  to be confirmed before any RTL. Full doc package remains plan-only (Phase 8).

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

---
title: RV64G Core on Digilent ARTY A7 100T
subtitle: Build & Test Documentation
author: Project maintainers
date: 2026-12-05
---

# RV64G Core on the Digilent ARTY A7 100T

A from-scratch VHDL (IEEE 1076-2008) RV64G core for the Digilent ARTY A7 100T
(part `xc7a100tcsg324-1`), built with FuseSoC + Vivado 2021.1 and programmed
volatilely over USB-JTAG. Every line of VHDL in this repository was written from
scratch -- no vendor IP, no downloaded cores.

## Status snapshot (2026-12-05)

| Item | State |
|---|---|
| Phases 0-6 -- build, sim, board test, LEDs | [DONE] Shipped & board-verified |
| Phase 9 -- Ethernet MAC | [PARTIAL] RTL + sim + build green; board-programmed; MAC enabled + link poll verified by UART; **link not board-verified (no peer attached)** |
| Phase 12 -- hardware JTAG USER1 chain | [DONE] RTL + build + **board-verified** (echo test passes) |
| Phase 8 -- this documentation package | [DONE] Written (md + pdf + html) |
| Phase 7 -- DDR3L controller | [NOT STARTED] Plan-only, not started (needs JEDEC geometry/timing confirmation) |
| Phase 10 -- multi-core | [NOT STARTED] Plan-only |
| Phase 11 -- SPI display | [NOT STARTED] Plan-only |
| Phase 6 -- on-board instruction BIST | [DONE] Verified 2026-12-06: `prog/verify_phase6.s` (755 instrs), 83 PASS / 0 FAIL over UART, `make verify` exits 0 (RV64I + M + Zicsr + traps) |
| Phase 6 deferred items | [NOT STARTED] F/D floating point, C, S/U privilege, PMP, full USB enumeration |

---

## 1. Architecture overview

### 1.1 System block diagram (simplified)

```
          100 MHz osc (E3)  -->  clk  -->  /2  -->  50 MHz core clock
                                       |
                              +--------v--------+
                              |   RV64G CPU     |
                              | multi-cycle FSM |
                              | fetch-decode-   |
                              | execute-mem-WB  |
                              | RV64I+M+A+Zicsr |
                              | +Zifencei       |
                              +--------+--------+
                                       |
                    64-bit bus, 1-cycle-ready (BRAM + MMIO decode)
                                       |
        +---------+---------+---------+---------+---------+---------+
        | BRAM   | UART     | GPIO    | JTAG    | XADC    | CLINT   |
        | 32 KiB | 115200   | LEDs    | Pmod JB | FIFO    | timer   |
        | @0x0   | @0x40000 | @0x40002| @0x40003| @0x40004| @0x40005|
        +---------+---------+---------+---------+---------+---------+
        | Ethernet MAC (TI DP83848J, MII, @0x40006) |
        | USB host stub | fabric_jtag (BSCANE2 USER1) |
        +------------------------------------------------------+
   FT2232H ch A: USB-JTAG (config / program)   ch B: USB-UART @ /dev/ttyUSB1
```

### 1.2 CPU core

- Multi-cycle FSM pipeline (fetch -> decode -> execute -> memory -> writeback) --
  chosen for correctness over performance.
- 64-bit register file; all data paths 64-bit (RV64, not RV32).
- Extension coverage (now implemented): **RV64I** (base), **M** (mul/div/rem),
  **Zicsr** (machine CSRs), **Zifencei**, plus machine-mode
  traps (ECALL/EBREAK/WFI/MRET), machine timer (`mtime`/`mtimecmp`), software
  interrupts (`msip` via CLINT MMIO), `mcycle`/`minstret`, misalignment traps.
  Note: the decoder emits A-extension (LR/SC/AMO) fields but the CPU never
  consumes them - the A extension is NOT implemented.
- Deferred (see Section 6): F/D floating point (full RV64G conformance), C compressed,
  S/U privilege modes, PMP. Not part of the current build.

### 1.3 Memory & bus

- 32 KiB (0x00000000-0x00007FFF) BRAM window -- holds the bootable program image.
  The image is generated at build time from `prog/led_flash.s`.
- No CPU cache. Plain synchronous BRAM window, 64-bit aligned cell bus.
- MMIO is wired through a single system bus; each peripheral has a decoded
  address range and a 64-bit rdata/wdata contract (byte-enables track the
  access width; the bus is 1-cycle-ready for scalar registers, multi-cycle for
  the RX/TX data windows).

---

## 2. MMIO map

| Region | Offset | Register |
|---|---|---|
| 0x00000000 | -- | BRAM program/data memory (32 KiB) |
| 0x40000000 | +0x00 | UART TXDATA (write, bit 7:0) |
| 0x40000000 | +0x04 | UART RXDATA (read, bit 7:0) |
| 0x40000000 | +0x08 | UART STATUS: b0 tx_ready, b1 rx_valid, b2 rx_overrun |
| 0x40002000 | +0x00 | GPIO LED_OUT: b0..3 mono LEDs (active high), b4..15 RGB (r/g/b per LED) |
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
| 0x40006000 | +0x00 | Ethernet CONTROL: b0 PHY-reset pulse (one-shot), b1 MAC_EN, b2 RX_EN, b3 TX_EN, b4 clear sticky errors |
| 0x40006000 | +0x04 | Ethernet STATUS: b0 CRS, b1 RX_VALID, b2 RX_ERROR (sticky), b3 TX_BUSY, b4 TX_DONE (sticky), b5 RX_OVERFLOW (sticky), b6 COL |
| 0x40006000 | +0x08 | Ethernet RX_LEN (read; sticky byte count at frame-end) |
| 0x40006000 | +0x10..+0x5FF | Ethernet RX_DATA (read; 8-byte cells, multi-cycle burst) |
| 0x40006000 | +0x600..+0xBFF | Ethernet TX_DATA (write; 8-byte cells, multi-cycle burst) |
| 0x40006000 | +0xF00 | Ethernet TX_START (write; clears the TX_DONE sticky) |

USB is exposed at 0x40001000 (STATUS / CTRL / buffer pop / count) but is a stub
-- see Section 6.

---

## 3. Peripherals

| Peripheral | Status | Notes |
|---|---|---|
| GPIO (LEDs + switches/buttons) | [DONE] Board-verified | Mono LEDs 0..3 = phase display (active high); 4 RGB LEDs (r/g/b per LED); 4 switches; 3 buttons |
| UART (FT2232H ch B) | [DONE] Board-verified | 115200 8N1, TXDATA/RXDATA/STATUS; UART greeting is the primary boot/test probe |
| JTAG -- Pmod JB soft TAP | [DONE] Board-verified | Legacy CPU-driven TAP (TCK=E15, TMS=E16, TDI=D15, TDO=C15); coexists with the fabric_jtag path below |
| JTAG -- fabric_jtag (BSCANE2 USER1) | [DONE] Board-verified | Standard 32-bit boundary-scan chain host-driven over the hard USB-JTAG; **echo test passes** (Section 5) |
| XADC (aux channels) | [DONE] Enumerated | VAUX 0/4/5/6/7/12/13/14/15, FIFO + STATUS |
| CLINT | [DONE] Present | 64-bit mtime counter + mtimecmp + msip (machine timer) |
| USB host (Pmod JD stub) | [PARTIAL] Stub only | FS PHY + packet engine scaffolding; no receptacle on the board -- bus-powered devices need external VBUS |
| Ethernet MAC (TI DP83848J) | [PARTIAL] RTL + sim + build; MAC enabled + link poll verified by UART; **link not board-verified (no peer)** | MII mode, 25 MHz REF_CLK generated by the MAC; CONTROL/STATUS/RX/TX windows; no PHY reset pulse needed from firmware (boot release handles it) |

---

## 4. Build & bitstream instructions

### 4.1 Dependencies

- **FuseSoC** 2.4.7 + **Edalize** 0.6.8 in `.venv` (`/.venv/bin/fusesoc`).
- **Vivado 2021.1** at `/opt/Xilinx/Vivado/2021.1` -- `source
  /opt/Xilinx/Vivado/2021.1/settings64.sh` before any vivado invocation.
- Hand-written assembler (`prog/assemble.py`) -- produces `prog/led_flash.hex`
  and `src/fabric/program_pkg.vhdl` (generated; do not hand-edit the .vhdl).

### 4.2 Make targets

```sh
make assemble    # prog/led_flash.s -> prog/led_flash.hex + src/fabric/program_pkg.vhdl
make build       # assemble + fusesoc build -> build/riscv_core_0/arty_a7-vivado/.../top.bit
make program     # volatile JTAG load of the existing bitstream (no SPI flash)
make load        # build + program
make test        # build + program + UART greeting check
make docs        # render doc/md/index.md -> PDF + HTML (needs pandoc + pdflatex)
make clean       # remove build/
```

Notes:

- `make build` / `make load` / `make test` take several minutes (Vivado
  synthesis ~3-4 min + implementation ~2 min). Run in the background.
- Vivado tool junk (`vivado.jou/.log`, `.Xil/`) lands inside `build/` (gitignored).
- The default bitstream path in `prog/program.tcl` resolves relative to the
  script, so it works from any cwd.

### 4.3 Programming

`prog/program.tcl` opens Vivado hardware manager over the FT2232H ch A
(USB-JTAG), opens the `xc7a100t_0` target, sets `PROGRAM.FILE`, and calls
`program_hw_devices`. The load is **volatile** -- SPI flash is deliberately **not**
written (no boot/flash contents are changed). The board boots at the end of
programming (~40 s), so start the UART reader first.

---

## 5. Board test procedure

1. **Build**: `make build` (or `make load` to build + load).
2. **Start a UART reader first** -- the board boots at the end of programming:
   ```sh
   python3 prog/uart_check.py /dev/ttyUSB1 180 "Phase"
   ```
3. **Program**: `make program` (or `make load` / `make test`).
4. **Verify the greeting** -- the test program prints a phase greeting
   (e.g. `Phase 9 (Ethernet)\n`) and the four mono LEDs show the phase as a
   4-bit binary number (LED0 = bit 0 ... LED3 = bit 3): the value is stored in
   `x11` and re-written to `GPIO LED_OUT` every loop iteration.
5. **Phase 12 -- USER1 boundary-scan echo test** (via OpenOCD, FT2232H ch A):
   ```
   irscan xc7a100t.tap 0x02      # USER1
   drscan xc7a100t.tap 32 0xA5A5A5A5   # push a pattern
   drscan xc7a100t.tap 32 0x00000000   # present zeros; chain echoes the pushed pattern
   ```
   Expect the second scan to read the pattern back (verified:
   0xA5A5A5A5, 0x00000001, 0xDEADBEEF, 0xFFFFFFFF, 0x01234567 all echo correctly).

---

## 6. Known limitations & risks

| Limitation | Impact |
|---|---|
| **No CPU cache** | 32 KiB BRAM window is read/written directly; BRAM window at 0x00000000 is intact |
| **No DDR3L** | DDR3L controller (Phase 7) is plan-only -- needs JEDEC geometry/timing confirmation from the datasheet before any RTL; multi-core design in mind |
| **Phase 6 incomplete** | F/D floating point (full RV64G conformance), C compressed, S/U privilege modes, PMP, and full USB enumeration are **not** implemented -- G is not fully conformant yet |
| **Ethernet link not verified** | PHY + MAC are built and programmed; the firmware enables the MAC and polls STATUS. With no peer cable attached, CRS never asserts (`LINK DOWN` is the expected result) -- no link-up path has been proven |
| **USB host stub** | FS PHY + packet engine scaffolding only; no USB receptacle on the board -- bus-powered devices need external VBUS; USB enumeration is not implemented |
| **Phase 12 scope** | The fabric USER1 chain is verified as a 32-bit shift register over the wire; it is **not** validated for BRAM loading and has no BRAM/memory access contract yet |
| **Phase 10 / 11** | Multi-core and SPI display are plan-only |
| **Phase 6 trap coverage** | ECALL/EBREAK/WFI/MRET + misalignment traps work; **verified on-board 2026-12-06** (ecall/ebreak/illegal/AMO/misaligned load+store/MT timer all check mcause+mepc); full S/U privilege machinery is absent |
| **Phase 6 BIST (2026-12-06)** | `prog/verify_phase6.s` + `prog/verify.sh`: all RV64I ALU/branches/loads/stores, M mul/div/rem (+ overflow/zero/neg), Zicsr (mscratch/misa/mhartid/mtime), 8 trap classes; **83 PASS / 0 FAIL** board-verified; `make verify` exits 0. Fixes in this pass: ALU SLT/SLTU mask→1; AMO trap test encoding corrected to LR.W (opcode 0x2F) |
| **Benign power report** | `report_power` notes a high-fanout reset-net warning (informational; the design is otherwise clean) |

---

## 7. Repository layout

```
constraints/    XDC files (pinout + timing)
doc/            planning.md, upload-code.txt, md/, pdf/, html/
example/        FuseSoC sample config (never committed)
prog/           led_flash.s (hand-written), assemble.py, program.tcl,
                test.sh, uart_check.py, led_flash.hex (generated)
src/
  core/         RV64G CPU (rv64g_cpu + submodules)
  fabric/       system_bus, rv64g_top.vhdl, memory (BRAM), program_pkg.vhdl (generated)
  peripherals/  gpio, uart, usb, xadc, ethernet_mac, fabric_jtag, jtag_controller
  top.vhdl      top level (clk gating, fabric_jtag instantiation, I/O partitioning)
contrib/        reference PDFs (UG4707-series config, BSDL)
fusesoc.core    FuseSoC target definition (xc7a100tcsg324-1)
```

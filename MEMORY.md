# MEMORY.md — cross-session memory (state, facts, gotchas)

> Companion to `AGENTS.md` (rules/build/env). This file records the
> session-by-session verified state so a later session does not repeat
> discovery work. Update it whenever the state changes materially, and keep
> `plan.md`/`doc/planning.md` consistent.

## Session timeline (most recent first)

- **2026-12-11 (session A, commits `2a17747`→`bcd87c5`)**: GNU-as rv64g syntax
  cleanup of all `prog/*.s` (`mv`/`li`/`la` conversion, lui+addi for large
  immediates, numeric CSRs 0x4D0/0xBDF, EOF newlines) → 8/9 assemble clean;
  then `memtest.s` fixed (12 out-of-range `addi` immediates → `li`/`lui`) →
  **9/9 assemble clean with GNU-as** (commit `bcd87c5`). Also added a
  self-checking UART testbench + runner (`sim/uart_controller_tb.vhdl`,
  `sim/run_uart_sim.sh`, commit `7496367`). Earlier commit `fb5d5ad`: Phase 7
  RTL fixed + Phase 9/11 firmware + XDC constraints + doc packages;
  `8e352a2` reverted `system_bus.vhdl` to the `c25e837` working state after a
  bad edit (system_bus currently has UART/USB/GPIO/JTAG/XADC/CLINT/ETH
  windows and NO SPI window).
- **2026-12-10 (session PAUSED mid-work)**: subagent A (Phase 7 DDR3L) was
  CANCELLED while looping on edits around lines 82/112 — its rewrite of
  `src/peripherals/ddr3l_controller.vhdl` (479 lines) + TB rewrite
  (`sim/ddr3l_controller_tb.vhdl`, 319 lines, self-checking) was left
  **uncommitted** in the working tree; one xsim attempt produced a snapshot
  but no reports (sim NOT run to PASS). Docs updated to the paused state but
  never committed. Subagent B (test programs + SPI wiring) failed silently;
  its work was absorbed into the main session.
- **2026-12-06**: Phase 6 on-board BIST board-verified (83 PASS / 0 FAIL,
  commit `3dd57d4`/`21e9ec6`); Phase 10 multi-core engineering report
  committed (`701840a`); Phase 11 SPI master RTL + TB sim-verified PASS
  (`5e27a28`).
- **2026-12-05**: Phase 9 firmware board-verified (link poll prints
  `LINK DOWN (no peer)` with no peer attached); Phase 8 doc package
  committed; Phase 7 DDR3L geometry/timing confirmed from the Micron
  datasheet (`1379924`).
- **2026-12-04**: Phase 9 Ethernet MAC RTL+sim+build green (MMIO slot,
  commit `c25e837`); Phase 12 BSCANE2 fabric chain RTL committed (`a23b88e`)
  and board-verified (USER1 echo test passes for 5 patterns; IDCODE
  0x13631093) (`b8d2953`). Root cause of an early 0x00000000 read: DRCK is a
  level — shift must be gated on `SEL & SHIFT`.
- **2026-12-03**: Phases 4/5 landed (build + board + UART greeting);
  `program.tcl` added; plan-only phases 9/10/11 added; repo cleaned
  (Vivado byproducts under `build/`).
- **2026-11-26→11-29**: audit (two parallel stub trees found and replaced),
  FuseSoC verified (2.4.7), Vivado settings sourcing fixed (libtinfo.so.5
  symlink), official Digilent pinout fetched, plan rewritten to verified
  state, Phase 1 committed (real XDC, canonical src/ tree).

## Uncommitted state as of 2026-12-11 (check `git status` before trusting)

- `src/peripherals/ddr3l_controller.vhdl` — 479-line rewrite (subagent
  cancelled mid-loop). Honest scope: behavioral/simulation-class, NOT
  physics-accurate, NOT board-ready. Entity/ports intact; FSM ACT/WRITE/
  READ/PRECHARGE with behavioral timing constants; MMIO registers
  CMD/ROW/COL/BANK/MODE/STATUS; multi-core arbiter (hart_id/hart_ready/
  hart_busy); internal behavioral scratch RAM for readback. Sim NOT yet run
  to PASS.
- `sim/ddr3l_controller_tb.vhdl` — 319-line self-checking TB for the above
  (PASS/FAIL markers + arbitration tests + write→readback integrity).
- `prog/assemble.py` — mv/la/li support added (uncommitted): `mv` → addi
  (alias of `mov`), `li` → addi if −2048..2047 else lui+addi, `la` →
  auipc+addi PC-relative (label only); load/store/jalr immediate range
  asserts added (previously silently truncated with `imm & 0xfff`).
- `plan.md` + `doc/planning.md` — paused-state docs (2026-12-10) not yet
  committed; they are stale w.r.t. the 2026-12-11 commits (they still list
  memtest.s as failing — it is fixed and committed in `bcd87c5`).

## Verified facts (do not re-derive)

- **Board**: Digilent ARTY A7-100T, part `xc7a100tcsg324-1`. 100 MHz osc E3;
  4 switches A8/C11/C10/A10; 4 mono LEDs H5/J5/T9/T10 (active high); 4 RGB
  LEDs (12 pins); 4 buttons D9/C9/B9/B8. UART: FPGA TX D10, RX A9 (FTDI ch
  B, `/dev/ttyUSB1` @ 115200). No USB host receptacle (USB host → Pmod JD,
  DP=D4/DM=D3, needs external VBUS). Soft TAP on Pmod JB
  (TCK=E15/TMS=E16/TDI=D15/TDO=C15). XADC aux on ChipKit analog headers.
  Ethernet: TI DP83848J PHY, MII @ 25 MHz; pins: REF_CLK G18, RSTN C16,
  CRS G14, COL D17, TX_CLK H16, TX_EN H15, TXD H14/J14/J13/H17, RX_CLK F15,
  RX_DV G16, RXD D18/E17/E18/G17, RXERR C17, MDIO K13, MDC F16.
  DDR3L: MT41K128M16JT-125 (16 Meg x16 x8 banks, A[13:0] rows / BA[2:0]
  banks / A[9:0] cols, 8K refresh; tRCD/tRP/CL 13.75 ns @ 667 MT/s, 1.35 V).
- **Pmod JD pinout** (from the official Digilent master XDC): JD1=D4,
  JD2=F4, JD3=F3, JD4=E2, JD5=D2, JD6=H2, JD7=G2, JD8=C1 (verify against
  `contrib/` master XDC before writing constraints).
- **MMIO windows** live in `src/fabric/system_bus.vhdl` (see AGENTS.md map).
  As of 2026-12-11: UART/USB/GPIO/JTAG/XADC/CLINT/ETH wired; SPI 0x40007000
  window NOT wired yet; DDR3L not wired (no XDC lines, deliberate).
- **Core coverage**: RV64I + M + Zicsr + Zifencei + traps + machine timer +
  CLINT. A-extension decoded but NOT executed; F/D/C/S/U/PMP deferred.
- **BIST** (`prog/verify_phase6.s`): 755 instructions, `PASSES 0x53 (83) /
  FAILURES 0x0`, `BIST COMPLETE` over UART; `make verify` exits 0.
- **Phase 12 fabric JTAG**: BSCANE2 USER1 chain echo-verified on the board
  (patterns 0xA5A5A5A5/0x00000001/0xDEADBEEF/0xFFFFFFFF/0x01234567); IDCODE
  0x13631093 via drscan. OpenOCD 0.12.0 + FT2232H ch A.
- **Ethernet firmware**: `prog/eth_net.s` = ARP/DHCP/ping (31 KB source);
  `prog/eth_test.s` = link-poll/frame-builder test (3.5 KB); MAC address
  software constant 72:B8:04:2D:C6:CC. Committed `.hex` files are STALE
  (pre-fix) — regenerate before use (eth_test.hex 351 B, eth_net.hex 6.4 KB,
  ddr3l_eth_test.hex 1.2 KB, verify_phase6.hex 6.8 KB, test_program.hex
  1.3 KB, led_flash.hex 369 B).
- **Assemblers**: GNU-as (rv64g) is the byte-identity reference;
  `prog/assemble.py` is the build path (emits hex + program_pkg.vhdl).
  After the 2026-12-11 commits GNU-as assembles all 9 `prog/*.s` cleanly.

## Gotchas (learned the hard way)

- `drck` (BSCANE2) is a **level** — gate shifts on `SEL & SHIFT` only.
- Peripheral `ready` must assert with `re` on writes or the CPU stalls.
- CLINT window is read-only — writes must not stall the CPU.
- mtimecmp CSR = 0x4D0 (not 0x14D0 — overflows the 12-bit CSR field).
- `system_bus` shifts peripheral data into the `(addr & 7)` byte slot via
  `shift_cell` — peripherals return data zero-extended at byte 0.
- Burst windows (ETH RX/TX) hold `ready` until the entry signal falls.
- Vivado needs the `libtinfo.so.5` symlink (→ libtinfo.so.6) in its lib dir.
- Start the UART reader BEFORE programming; the greeting prints at boot.
- A bad `system_bus.vhdl` edit once had to be reverted (`8e352a2`) — when
  wiring a new peripheral, edit incrementally and keep the existing windows
  byte-compatible.

## Session notes (2026-12-11 evening, resumed session)

- **GNU-as found**: `/opt/toolchain/riscv64/bin/riscv64-elf-as` (+objdump/objcopy).
  Previous "GNU-as clean" checks (`/tmp/opencode/aschk.py`) used
  `-march=rv64g` and only verified accept/no-error — NOT byte identity.
- **Committed `.hex` files are stale** vs current `.s` sources: custom
  assembler on `led_flash.s` gives different bytes than the committed
  `led_flash.hex` (expected — the .s was rewritten to mv/li/la AFTER the
  hex was made). Regenerate hexes only after identity is defined.
- **assemble.py mv/la/li diff is complete** (encoder + pass-1 sizing +
  pass-2 emit all present and consistent).
- **Byte-identity vs GNU-as caveat**: gas `call label` expands to
  auipc+jalr (2 instr) at object level (ld relaxes it to jal); gas `la` may
  relax to `addi` for nearby symbols. Our assembler emits `call`→`jal`
  (1 instr) and `la`→auipc+addi always. Decide in-session what
  "byte-identity" means (probably: gas accept + linked-object equivalence).
- **assemble.py gap**: `bnez x5, phy_stabilize` (eth_net.s:88) unsupported —
  add branch pseudos (beqz/bnez/blez/bgez/bltz/bgtz…).
- **Harness gotcha**: tcsh heredocs do NOT terminate (`cat <<'EOF'` swallows
  the terminator and the following command into the file) — write scratch
  files with the write tool or printf, never heredocs.

## Where the work stands (2026-12-11)

See `plan.md` "Remaining work". Quick tasks: assemble.py verification +
stale .hex regeneration; XDC SPI pin fix; SPI wiring (system_bus/top/
fusesoc.core); DDR3L sim to PASS + fusesoc.core integration;
`prog/all_periph_test.s` + `prog/spi_display.s`; then build + program the
board with the **Ethernet test firmware** and verify UART; commit majors;
update both plan files.

# Phase 10 Engineering Report — Multi-CORE (2+ Hart) RV64G Fabric

**Status:** PROPOSAL — pending acceptance before any RTL (Phase 10 gate: "No RTL
written until the report is accepted").
**Date:** 2026-12-06
**Purpose:** Establish what it takes to run 2+ harts of the existing `rv64g_cpu`
on the ARTY A7 fabric, with effort/risk analysis and a recommended arbitration +
memory discipline. This report also fixes the multi-core constraints that
Phase 7 (DDR3L controller) must honor, so the two phases are designed together.

---

## 1. Current architecture (baseline)

Single hart. `src/top.vhdl` instantiates one `rv64g_cpu` (`cpu_inst`) and one
`system_bus` (`bus_inst`). The CPU drives a **single-driver address mux**:

| Region | Base | Window | Module |
|---|---|---|---|
| BRAM (program + data) | `0x00000000` | 32 KiB | `fabric/memory.vhdl` |
| UART | `0x40000000` | 512 B | `peripherals/uart_controller.vhdl` |
| USB host | `0x40001000` | 512 B | `peripherals/usb_host_controller.vhdl` |
| GPIO | `0x40002000` | 512 B | `peripherals/gpio_controller.vhdl` |
| JTAG | `0x40003000` | 512 B | `peripherals/jtag_controller.vhdl` |
| XADC | `0x40004000` | 512 B | `peripherals/xadc_controller.vhdl` |
| CLINT (free-running `mtime`) | `0x40005000` | 512 B | inside `fabric/system_bus.vhdl` |
| Ethernet MAC | `0x40006000` | 4 KiB | `peripherals/ethernet_mac.vhdl` |

Properties that matter for multi-core:

- **Single-master bus mux.** `system_bus.vhdl` decodes `cpu_addr` into gated
  per-region requests (`is_bram`, `is_uart`, `is_clint`, …) and forwards
  `re`/`we` only to the decoded region. There is exactly one master; a second
  master needs either arbitration or address-space partitioning.
- **Shared CLINT.** One 64-bit free-running `mtime` counter is broadcast to the
  CPU (`bus_mtime`). There is **no per-hart `mtimecmp`** and a single
  `trap_pulse` signal — no per-hart timer interrupt source today.
- **Shared BRAM.** One 32 KiB image (`fabric/program_pkg.vhdl`) at `0x0`. Both
  harts would fetch the same image unless the space is partitioned.
- **No hart identity.** `rv64g_cpu` has no `hartid` generic/parameter; the
  `mhartid` CSR (0xf14) is not driven to a per-hart constant, so harts are
  indistinguishable to software.
- **Per-CPU trap vector.** `mtvec` is a per-instance CSR, so a second CPU
  instance naturally gets its own trap vector (good). Reset (`rst_n`) is global.
- **Single debug chain.** `peripherals/fabric_jtag.vhdl` is one BSCANE2 USER1
  chain; per-hart debug is not routed.

---

## 2. What multi-core requires

### 2.1 Bus access — the central problem

The fabric is single-master with a single-driver mux. Three schemes:

**Option A — Per-hart address windows (static partitioning).**
Each hart gets a private BRAM window (hart0 `0x00000000`, hart1 `0x00008000`,
…); shared peripherals stay single-instance and are reached through a small
arbiter (or replicated).
- *Pros:* fetch/execute path stays **arbitration-free** (best latency + easiest
  timing closure); deterministic; directly provides Phase 7's "per-hart address
  window"; least verification risk.
- *Cons:* address space is consumed linearly; a hart idles its private window;
  shared I/O still needs an arbiter.

**Option B — Central bus arbiter (dynamic sharing).**
A request/grant arbiter (round-robin or fixed-priority) sits in front of
`system_bus`; the granted master's `addr/wdata/we/re` are muxed to the bus and
`rdata/ready` routed back.
- *Pros:* full sharing, no address waste, scales to N harts.
- *Cons:* arbitration latency or a default-master bypass; more logic; the
  single-driver mux becomes multi-master; verification of starvation/deadlock/
  backpressure is the dominant cost.

**Option C — Time-division multiplexing.** Fixed slots per hart. *Rejected:*
wastes bandwidth, adds complexity, no advantage over B.

**Recommendation — hybrid A + B:** private per-hart BRAM windows for
code/data (arbitration-free fetch) **plus** a small arbiter only for shared
peripherals (UART, Ethernet, CLINT-adjacent, and later DDR3L). This is the
simplest correct 2-hart system and doubles as Phase 7's window scheme.

### 2.2 Per-hart interrupts and CLINT

- Add per-hart CLINT slices: `mtimecmp[hart]` + per-hart machine-timer interrupt
  and `trap_pulse`. The free-running `mtime` can stay broadcast (common
  timebase) with per-hart compare registers.
- Add a `hartid` generic to `rv64g_cpu`; drive `mhartid` (0xf14) from it
  (hart0 = 0, hart1 = 1).
- Trap routing is already per-hart (per-instance `mtvec`); only `trap_pulse`
  must be split per hart.

### 2.3 Shared-memory discipline

- **Private windows (recommended):** each hart boots from its own BRAM region,
  avoiding code-fetch coherence issues.
- **Shared data region:** a designated shared window for inter-hart
  communication with explicit ordering rules.
- **Blocker:** the **A extension (LR/SC/AMO) is decoded but NOT executed** (see
  plan.md "Core extension honesty"). Without hardware atomics there are no
  locks/semaphores, so robust inter-hart synchronization is impossible — either
  implement A first, or rely on fragile software handshakes (mailbox + polling).
  Implementing A is a self-contained, well-scoped core change and is a
  prerequisite for multi-core.

### 2.4 Per-hart reset / vector space

- Per-hart boot release: hart0 is the **boot hart**; hart1 is held in reset and
  released by hart0 via a shared register/CLINT slice (clean asymmetric
  bring-up), or both start simultaneously from their private windows.
- With private windows, each hart's boot vector is its window base.

### 2.5 Per-hart debug / JTAG

- The single BSCANE2 USER1 chain cannot easily serve two harts (ARTY has limited
  USER chains). **Defer per-hart JTAG**; bring up with a shared (arbitrated)
  UART or a per-hart GPIO sideband. Revisit a debug mux over the one chain later.

### 2.6 Build / integration

- Parameterize `rv64g_cpu` (`hartid`, optionally `reset_vector`).
- `top.vhdl`: instantiate 2 CPUs + arbiter (or window decode); duplicate or
  arbitrate peripherals.
- `system_bus.vhdl`: add hart1 BRAM window decode, the shared-peripheral
  arbiter, and per-hart CLINT.
- FuseSoC core file: add the arbiter module (Option B); reuse everything else.
- Constraints: multi-core itself needs **no new pins** (a second UART would;
  prefer arbitrating the existing UART or a GPIO sideband).
- Test programs: two images (or one image with `mhartid`-conditional code);
  private windows imply two program packages.

---

## 3. Effort estimate (2 harts, hybrid A+B)

| Work item | Size | Estimate | Notes |
|---|---|---|---|
| `hartid` generic + `mhartid` wiring | S | 0.5 d | CSR exists; trivial |
| Per-hart CLINT (`mtimecmp`, `trap_pulse`) | M | 1–2 d | Modify `system_bus` CLINT |
| Private BRAM windows (Option A) | S–M | 1 d | Decode + second BRAM / split |
| Shared-peripheral arbiter (Option B) | L | 3–5 d | Request/grant + backpressure |
| `top.vhdl` 2-hart integration | M | 1–2 d | Instantiation + wiring |
| **A extension (LR/SC/AMO) execution** | M | 2–3 d | Prerequisite for sync; decoded already |
| Shared-memory discipline + SW handshake | M | 1–2 d | Design + test |
| Per-hart debug (shared UART) | M | 1–2 d | Arbiter or sideband |
| Testbenches + 2-hart co-sim | L | 3–5 d | **Dominant cost** |
| Board bring-up (two programs) | M | 1–2 d | |
| **Total** | | **~3–4 weeks** | verification-dominated |

Scaling to N>2: the arbiter (B) scales ~linearly; private windows (A) consume
address space linearly.

---

## 4. Risks

1. **Verification complexity (HIGH).** 2-hart co-simulation on a shared bus
   introduces interleaving, starvation, and deadlock cases that are hard to
   reproduce. This is the dominant cost and schedule risk.
2. **No hardware atomics (HIGH).** A extension decoded-but-not-executed means no
   locks/semaphores. Implement A before multi-core, or accept fragile handshakes.
3. **Timing closure (MEDIUM).** An arbiter in the bus path adds latency; 50 MHz
   core clock has margin, but keep the fetch path arbitration-free (hybrid).
4. **Resource usage (LOW–MED).** Two RV64G cores + second BRAM + arbiter fit
   comfortably in the ARTY A7-100T (current design is small); DDR3L (Phase 7)
   adds pressure but not a blocker.
5. **Debug observability (MEDIUM).** One JTAG chain makes per-hart debugging
   hard; plan per-hart UART or a debug mux early.
6. **Boot ordering (LOW).** Asymmetric boot (hart0 releases hart1) is simple but
   is a boot protocol to design and test.

---

## 5. Recommendation

1. **Hybrid scheme:** per-hart private BRAM windows (arbitration-free fetch) +
   a small arbiter for shared peripherals. Simplest correct 2-hart system; also
   provides Phase 7's per-hart window.
2. **Implement the A extension (LR/SC/AMO) before or alongside multi-core** —
   prerequisite for robust inter-hart sync; self-contained and already decoded.
3. **Defer per-hart JTAG;** use a shared/arbitrated UART or GPIO sideband.
4. **Boot policy:** hart0 = boot hart; hart1 released by hart0 via a shared
   CLINT/window register.
5. **Stage the work:** (a) `hartid` + per-hart CLINT → (b) private BRAM windows
   → (c) peripheral arbiter → (d) A extension → (e) integration + verification.

---

## 6. Impact on Phase 7 (DDR3L)

Phase 7 must honor the discipline confirmed here:

- The DDR3L window (proposed base `0x80000000`) is **shared** and sits behind
  the **same arbiter** as other shared resources (too large for a private
  per-hart window, but per-hart sub-windows/regions can be assigned to avoid
  false sharing).
- The **single shared BRAM boot image** at `0x00000000` is retained; DDR3L is
  data/scratch, not boot space.
- Shared-memory rule: the Option-B arbiter in front of the single system bus
  governs DDR3L access; per-hart regions can be assigned for isolation.
- The "no cache for BRAM-only fabric" decision stands; a small L1 buffer for
  DDR3L read latency is only justified once Phase 7 lands.
- **Conclusion:** Phase 7 RTL must not start until this arbiter/window scheme is
  accepted, because the DDR3L window's placement and sharing depend on it.

---

## 7. Acceptance criteria (to un-gate RTL)

- [ ] Arbitration scheme selected (hybrid A+B recommended).
- [ ] A-extension decision (implement before multi-core, or accept SW handshakes).
- [ ] Boot policy confirmed (hart0 boot, hart1 release).
- [ ] Per-hart debug approach confirmed (shared UART vs deferred JTAG).
- [ ] Memory map for hart1 windows + DDR3L sharing confirmed.
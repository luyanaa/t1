# Small SoC interrupt, error-register, and fail-stop policy (round 37)

This document defines the system-level policy requested by the post-R32
review for the minimal SoC (`t1_soc_top` + `t1_iob` + `t1_axi_mem`):
what raises an interrupt, where errors are recorded, and which conditions
are recoverable versus explicit halt/reset (fail-stop) events.

## 1. Interrupt sources and CPX delivery

Interrupts are delivered to the core as CPX `INT_RET` packets
(type `0111`, hardware-interrupt type `00`), target thread 0, with the
interrupt vector in packet bits `[5:0]`, `{cpuid[2:0],tid[1:0]}` in
`[12:8]` (T1 `lsu_tlu_intpkt` layout: `INT_VEC=5:0`, `INT_THR=12:8`,
`INT_TYPE=17:16`).

| source | IRQ_STATUS bit | enable bit | CPX vector | level source | software clear |
|---|---|---|---|---|---|
| Timer match pending | 0 | 0 | 16 | `t1_timer.pending_r` | write TIMER STATUS bit0=1 |
| UART RX byte valid | 1 | 1 | 17 | `t1_uart.rx_valid` | LOAD UART RXDATA (clears `rx_valid`) |
| Error status masked | 2 | 2 | 18 | `|(ERR_STATUS & ERR_MASK)` | W1C ERR_CLEAR (and clear/ack source) |

Rules:

* `IRQ_STATUS` reports the three source levels (status is readable with
  interrupts masked; `ERR_STATUS` exposes the detailed error bits).
* `IRQ_ENABLE` masks each source independently; reset value is 0.
* A source assertion delivers **one** CPX hardware-interrupt packet when
  the CPX responder is idle and no reset packet is pending.  A per-source
  `IRQ_SENT` latch suppresses re-delivery until the source is cleared;
  it clears automatically when `source & enable` is deasserted.
* The interrupt handler must clear the peripheral/error source and clear
  the T1 interrupt receive register (INRR, ASI `0x72`: write zeros, e.g.
  `stxa %g0, [%g0] 0x72`).  The minimal boot does this in `proc_hwint_trap`
  (trap type 0x60) and retries the interrupted instruction.
* `IRQ_TARGET` (MMIO word 6, `0xfff0023030`) selects the target tid for
  CPX hardware-interrupt packets (reset default 0, preserving the
  round-37 thread-0 behaviour); round-39 `THREAD_CTL` provides reset /
  wake / nuke CPX commands for threads 0..3.  The SMT1 board image has
  only thread 0; multithread testing uses the SMT4 simulation core.

## 2. IRQ / error MMIO block

PA base `0xfff0023000` (page decoded by `t1_iob`, word offsets 8 bytes):

| word | offset | name | access | contents |
|---|---|---|---|---|
| 0 | 0x00 | IRQ_STATUS | R | `[2]` error request, `[1]` UART, `[0]` timer |
| 1 | 0x08 | IRQ_ENABLE | RW | `[2:0]` per-source interrupt enables |
| 2 | 0x10 | IRQ_SENT | R | `[2:0]` one-shot delivery latches |
| 3 | 0x18 | ERR_STATUS | R | `[7:0]` sticky error bits (below) |
| 4 | 0x20 | ERR_MASK | RW | `[7:0]` error bits that raise error IRQ |
| 5 | 0x28 | ERR_CLEAR | W1C | write 1s to clear matching ERR_STATUS bits |
| 6 | 0x30 | IRQ_TARGET | RW | `[1:0]` hardware-interrupt target tid (reset 0) |

`ERR_STATUS` bits:

| bit | event | severity / action |
|---|---|---|
| 0 | DRAM read correctable (SECC) seen on fill | architectural CPX error bit 137 + sticky status + optional IRQ; RMW/CAS operate on SECDED-corrected data; no fatal |
| 1 | DRAM read uncorrectable (MECC) seen on fill | CPX error bit 138; atomic/LOAD trap; plain RMW abort + fail-stop (below) |
| 2 | AXI write retry event (BRESP non-OKAY retry) | sticky status + optional IRQ; master re-issues retained line |
| 3 | AXI write fatal / wr_err (retries exhausted) | sticky status; **fail-stop** (`soc_fatal`, no auto-reset) |
| 4 | AXI address error | sticky status + optional IRQ; adapter remains operational |
| 5 | AXI protocol error (FBID/write-pending violation) | sticky status + optional IRQ; adapter remains operational |
| 6 | IOB fail-stop (`R_FATAL`: RMW UE abort, unmapped RED store, unsupported PCX RQ, atomic to RED) | sticky status; **fail-stop** (`soc_fatal`, IOB responder wedged, no auto-reset) |
| 7 | Unmapped RED load/IMISS | CPX error bit 138 (not silent zero) + sticky status + optional IRQ; no fatal |

## 3. Halt / reset policy

* **Recoverable/architecturally reportable errors** are always visible in
  `ERR_STATUS` and (where applicable) in the CPX error field; enabling
  `ERR_MASK` optionally turns them into error interrupts (vector 18).
  Correctable DRAM reads are flagged (bit 137); ordinary LOAD/IFILL
  responses still return the raw line plus the CPX error field, and
  on-the-fly correction of the memory line is not done as a side effect.
  For store RMW and atomic CAS/SWAP, however, `t1_l2mem_axi_ch` now
  exports the `zzecc_sctag_ecc39`-corrected beat data alongside the raw
  data, and `t1_iob` uses the corrected line for merge/compare/writeback.
  Thus a CE in an untouched byte is written back with fresh clean ECC
  instead of being permanently baked into the line, and CAS compares
  corrected data.  In non-stored ECC policies the corrected output is
  bypassed to raw data (local CE decode is disabled).
  The atomic `LOAD_RET` old-value return still follows the existing
  contract: `R_ATOM_LD` returns the raw `line_buf` old word with the CPX
  CE flag (`err[0]=1`), while compare/merge/writeback use
  `line_corr_buf`.  The real-core fault-injection diag
  `soc_ecc_atomic.s` (`make -C port soc-ecc-atomic`, also with
  `MEM_IMPL=fpga`) locks down the observed architectural behavior under
  a single-bit stored-sideband CE on CAS:
  * exactly one Correctable Error Trap (tt 0x63) is delivered; the
    handler clears core `ceen` (ASI 0x4B) and returns with `retry`;
  * CAS `rd` receives the raw old word with the injected bit flipped
    (`0x1122334555667788` for preloaded `0x1122334455667788`), matching
    the CPX error contract, while the corrected compare matched and
    committed `0x0123456789abcdef`;
  * final memory is the committed new value with exactly one AXI write
    transaction to the victim line (`AW_WATCH count=1 expected=1`) and
    no duplicate atomic read after recovery (`AR_WATCH count=2
    expected=2` = the original atomic read + the diag's final `ldx`).
  This core-level diag is a gate for a complete stored-sideband RAS
  configuration; it does not block the `ECC_NONE` FPGA bring-up image.
  Any future change to raw-vs-corrected atomic old-value policy must
  keep this diag and its documented expected values in sync.
* **Uncorrectable atomic RMW** aborts the write and returns an error
  `LOAD_RET` plus atomic `ST_ACK` so the core can take its architectural
  trap (tested in `tb_iob_err`).  Correctable atomic RMW proceeds on
  corrected data while still reporting the CE flag in its response.
* **Unsuppressible corruption / protocol violations** (`R_FATAL`, AXI
  write retry exhaustion) assert `soc_fatal` and wedge the offending
  responder/master; `soc_fatal` is explicitly a **halt/reset request**.
  There is no autonomous reset: the system integrator must reset the SoC
  (`reset_l`) or power-cycle it.  `soc_fatal` is the OR of the IOB fatal
  condition and channel AXI `wr_fatal`/`wr_err`; `t1_soc_top` exports it
  alongside the per-channel `m0_*` error pins.

## 4. AXI ECC backend policy (`ECC_POLICY`)

`t1_axi_mem` and `t1_soc_top` take `parameter integer ECC_POLICY`:

| policy | value | WUSER on write | RUSER on read | local ECC decode | `ecc_r2` output | DRAM RAS capability |
|---|---|---|---|---|---|---|
| `ECC_STORED_SIDEBAND` | 0 (default) | per-beat stored 28b ECC (`wecc`) | decoded by `zzecc_sctag_ecc39` | enabled (SECC/MECC flags) | stored RUSER forwarded | full stored-sideband contract; backend must preserve WUSER/RUSER verbatim |
| `ECC_CONTROLLER` | 1 | 0 | ignored | disabled (local flags 0) | locally computed `ecc28(data)` | DDR controller native ECC; RRESP non-OKAY still forces mecc |
| `ECC_NONE` | 2 | 0 | ignored | disabled (local flags 0) | locally computed `ecc28(data)` | DRAM ECC/RAS explicitly disabled (low-cost bring-up) |

In all policies an AXI non-OKAY `RRESP` forces `mecc` on the affected
beats (the adapter never reports a bus error as clean), and bounded write
retry/fatal behaviour in `t1_axi_line_master` is unchanged.  `RUSER` is
never tied off at the `t1_axi_mem` boundary; the policy parameter selects
whether the boundary consumes it.

## 5. Validation anchors

* `port/tb/tb_iob_err.v`: CE/UE LOAD + IMISS CPX error bits, CE-corrected
  RMW merge and CAS compare/writeback (`CE RMW corrected merge`,
  `CE CAS corrected compare/write`), unmapped RED load/store,
  atomic/plain RMW UE abort, `ERR_STATUS`/`ERR_CLEAR`/`ERR_MASK`, error
  IRQ vector 18 delivery, unsupported RQ fail-stop.
* `port/diag/soc_ecc_atomic.s` + `make -C port soc-ecc-atomic`: real-core
  stored-sideband ECC fault injection around atomic CAS, with testbench
  `mem_flip`, CPX CE -> tt 0x63 handler, AXI AW/AR line watches, and
  scratch dumps of trap count, CAS `rd`, and final victim memory.
* `port/tb/tb_axi_ecc_policy.v`: all three ECC policies exercised for
  WUSER, RUSER ignore/decode, local flags, `ecc_r2`, and RRESP forced mecc.
* `port/tb/tb_uart_cdc.v`: 2FF `rxd` synchronizer under asynchronous phase
  frames, start-glitch rejection, `irq` assert/clear.
* `port/scripts/soc_boot.s`: timer vector 16 and UART vector 17 hardware
  interrupts through the real core trap handler (`tt 0x60`), INRR clear
  via ASI 0x72, and error-register MMIO read/write.
* `make -C port soc-sim` / `soc-synth` / `regress-unit`.

# Post-roadmap-D program (from the R14 closeout review)

Recorded verbatim-in-substance from the review of the R6-R14 campaign.
Items are executed one per round, in house style: one focused commit,
evidence-pinned before/after, frozen lanes revalidated when shared
sources change.  Status column updated as items close.

Legend: [ ] open  [~] in progress  [x] closed (commit referenced)

## 3. Bugs confirmable from source (P0)

### [ ] P0-1: protocol responder core1 ST_ACK missing CPUID
R14 fixed the legacy responder (q_push2 stamps pkt[120:118]), but
tb_lsu_protocol.v build_resp (STORE_RQ/STQ_RQ, ~lines 150-201) still
leaves the packet CPUID zero.  lsu_qctl2.v:2110 requires
const_cpuid == cpx cpuid for cpx_local_st_ack_type.  Dual-core tests
still pass today because the bench records thread PASS at the verdict
store without requiring the store to retire from that core's STB.
- fix: stamp full PCX_CP into the protocol ST_ACK (all response types)
- test: core1 back-to-back MMIO store + load-back + membar #Sync
- check: both cores' STB empty at end
- extend tb_proto_unit CPUID / dual-destination matrix

### [ ] P0-2: MMIO shadow subword store semantics wrong
cmp_top_env.v mmio_shadow_write (~1103-1112) ignores PCX size and byte
enables: byte/halfword/word stores overwrite the entire 64-bit
doubleword.  Affects future UART/MMIO devices AND the current runtime
trap-vector patch (32-bit branch instruction writes).  Also the whole
0xfffxxxxxxxx range indexes one 128 KiB shadow via pa[16:3] -
unintended aliasing.
- implement: request decode -> range check -> size/alignment ->
  big-endian byte mask -> device write -> CPX completion
- tests: 1/2/4/8-byte stores at all legal offsets, unmodified bytes
  preserved, illegal addresses, cross-core access

### [ ] P0-3: legacy FIFO overflow not a hard regression failure
q_push2 only prints an ERROR line when the 32-entry FIFO is full.
- make overflow a mandatory regression failure (feed the verdict path)
- longer term (user direction): stop maintaining the legacy responder
  as a second transport - both responders already use the real CCX
  arbiter post-R13; share one credit/FIFO engine, keep separate
  memory/device backends only

### [ ] P0-4: MMU implicit-net should be fixed in RTL, not bench force
lsu.v uses lsu_dtlb_cam_real_e at module scope while it is only
connected inside a generate scope (no explicit wire declaration) -
an elaboration portability bug.  Currently bridged by bench forces
(sparc0 + sparc1).
- declare `wire lsu_dtlb_cam_real_e;` in lsu.v, delete the bench bridge
- verify Icarus + Verilator + Yosys elaboration
- note: user direction overrides the "frozen silicon RTL" rule for this
  class - original RTL stays the golden reference, the modernized
  branch fixes portability bugs

### [ ] P0-5: drain detector is not a real full-system quiescence detector
Current coverage: PCX bus active, PCX commit, IOB FIFO/outstanding,
writeback commit event, legacy CPX outstanding, partial L2 ST_ACK
activity.  Missing: 4-bank miss buffer occupancy, fill queue
occupancy, write collector busy, core STB/LMQ outstanding, full CCX
source queue occupancy, AXI outstanding (future).
Consequence: a transaction that was ACKed but wedges internally can be
judged complete once the external bus is quiet (exactly what masks
P0-1 today).
- direction: each real RTL module should export idle/pending_count/
  fatal_error rather than inferring completion from bus activity

## 4. Observed but unfixed architectural issues

### [ ] 4.1 atomic CAS may deadlock under miss-buffer saturation
R8 evidence: 16 same-set aliases + CASXA wedged intermittently; 13
aliases + membar passed 3x.  CAS2 wakeup relies on fixed pipeline
delay of the miss-buffer insertion pointer; atomics bypass parts of
the mbfull admission gate.  Do NOT accept "original silicon behavior"
without proof - real software cannot guarantee a quiet bank.
- build tb_sctag_atomic_pressure: MB occupancy sweep, CAS pair
  ownership, same-bank contention, cross-core contention, backend
  latency sweep, writeback pressure
- capture the exact deadlock microstate before any SCTAG rewrite;
  consider atomic pair reservation

### [ ] 4.2 back-to-back L2 CSR ldxa may wedge (R14 leftover)
Confirmed: first ESR ldxa succeeds; second CSR read is granted on PCX
but its response is never consumed; cacheable-ops padding does not
help.  Suspect lsu_dctl.v:5390-5456 load-bypass state.  Must not be
dismissed as a pure simulator artifact without evidence.
- build csr_ldxa_seq.s standalone (not the slow RAS diag):
  A same-CSR twice, B bank0->bank1, C bank1->bank0, D CSR->load->CSR,
  E CSR->membar->CSR, F two threads parallel, G two cores parallel
- trace PCX grant, sctag CSR request, CPX LOAD_RET, DFQ/LMQ,
  ldbyp_vld, register writeback: does the L2 fail to generate the
  response or does the LSU fail to retire it
- HIGH priority: firmware/system diagnostics depend on this path

### [ ] 4.3 RAS acceptance gaps remaining after R14
Closed: CE trap 0x63, UE traps 0x32/0x78, CE corrected-data reread,
bank0 ESR ERR_VEC.  Open: ESR syndrome/address/error-type fields,
multi-bank ESR read (blocked by 4.2), core ESR exact semantics,
ECC scrub (currently tied off), poison propagation, error recovery
and isolation.  Two validation gaps inside ras_ceue.s itself:
- the core ESR saved to 0xf0000520 after CE is never compared
- the first (demand) CE load's data is saved but the final compare
  uses the later reread - the original error-triggering load's data
  correctness is unproven
- keep UE dual-delivery (0x32+0x78) as an architectural-compatibility
  investigation: spec vs implementation vs OS handling

## 5. Per-module validation gaps

### [ ] 5.1 MMU beyond basic translation
P1: read-only page write protection, user/supervisor privilege,
invalid TTE / NFO / access exceptions, primary/secondary context,
context-switch TLB isolation, 8K/64K/512K/4M page sizes, SMT TLB
contention, cross-core TLB shootdown, sun4v real-address/partition
semantics.  P2: locked TLB entries, TSB refill acceleration.
(DTLB generator equivalent refactor may start; no hardware TSB walker
yet.)

### [ ] 5.2 SMP beyond coherence smoke
R11 P1/P2/P3 enabled L1 caches but real coherence traffic still comes
from two active threads.  Needed: L2-eviction L1 back-invalidation,
two cores writing the same line, 16B-subline false sharing, 8-thread
concurrent CAS/load/store/IPI, I$ invalidate+refill concurrency,
4-bank directory replacement pressure.  Back-invalidation is critical
for future L2 geometry changes.

### [ ] 5.3 memory ordering needs stronger stimulus
R9 honest negative: removing MEMBAR still passes - the TSO store-
buffer bypass window is never actually opened.
- dual-core store buffering litmus: core0 ST X;MEMBAR;LD Y / core1
  ST Y;MEMBAR;LD X - with fence r0=r1=0 forbidden
- vary banks, backend latency, writeback pressure
- prove MEMBAR drain conditions via transaction assertions or
  mutation tests rather than requiring observable relaxed outcomes

### [ ] 5.4 FPU on the real CMP path
R4/R5 signoff used the stripped tb_diag.v environment, not
core->PCX->CCX->shared FPU->CPX->FRF.  Port the FP tests to the real
CMP environment: dual-core shared FPU, FP+integer memory traffic
concurrency, long division latency, NaN/Inf/subnormal, rounding
modes, FSR and FP exceptions.  Prerequisite for any T2-style FPU
clustering.

## 6. Generator issues

### [ ] 6.1 parameter legality incomplete
CORES is not range-checked the way SMT/FPU are (CORES=4 silently
generates a single-core system).  Support matrix: CORES 1/2,
SMT 1/2/4, FPU 0/1, L2 banks fixed 4 for now.  Every combination
should emit a configuration manifest and verify actual elaborated
instance counts, not just trust Makefile parameters.  Note SMT=2 is
a thread-disable configuration of the SMT4 datapath, not a real
SMT2 area optimization.

### [ ] 6.2 regression entry points don't cover completed work
regress-modern lacks smp/intr/ipi/ras; regress-system exits 1;
regress-axi unimplemented.  Reorganize into layered profiles:
regress-unit (ECC/L2MEM/IOB/FPU/FIFO), regress-core (ISA/LSU/trap/
FPU), regress-memory (IFILL/eviction/atomics/ordering), regress-mmu,
regress-smp, regress-system (MMU+SMP+interrupt+RAS), regress-axi,
regress-generator (config matrix/elaboration/synthesis),
regress-legacy.  Three layers (unit / directed integration / full)
to cut per-change cost.

## 7. Largest project gap: synthesizable uncore

### [ ] 7.1 memory adapter / AXI4 master
dram_l2mem.v (fixed RAM window, simulation arrays, backdoor tasks,
write timeout, dummy fills, ECC injection) is a functional reference,
not the final memory controller.  Target architecture: per-bank
adapter -> line transaction fabric (FBID, RAW/WAW, arbitration,
error) -> AXI4 master (synthesizable) -> AXI SRAM / DDR.  v1 scope:
40-bit PA, 128-bit AXI data, 64B line, 4-beat INCR burst, one dirty
write slot per bank.  Hard requirements: no dirty-data loss after
WR_ACK, correct same-address RAW/WAW, write data retained until
BRESP, RRESP/BRESP errors must not masquerade as success, no fixed
32-cycle writeback timeout, exactly-once completion per accepted
FBID, no deadlock under AXI stall for CAS/MMU/coherence paths.

### [ ] 7.2 reset & SRAM/CAM generators
The initialization problems found across MMU/SMP/interrupt/RAS are
currently bridged by bench init/force/tie-off/diag-software
workarounds: I$ valid X, D$ valid X, CTU clock/reset forces, cluster
clock enable force, TICK counter X (diag-initialized), UCB undriven
tie-offs, DTLB implicit net (P0-4), L2 error-recording X (masked
fields), SRAM pipeline/output init fixes.  These are bring-up aids,
not an ASIC reset strategy.
- build t1_reset_ctl + t1_cache_init: reset only control state;
  initialize/scrub valid, dirty, directory, TLB state; do NOT reset
  cache data SRAMs wholesale
- abstract Sun SRAM/CAM modules by logical type: L1/L2 data SRAM,
  tag SRAM, valid/dirty arrays, TLB CAM, integer/FP RF, directory -
  with FPGA (BRAM/LUTRAM/FF) and ASIC (SRAM macro/RF/CAM) targets.
  This stage determines the generator's PPA ceiling.

# FPGA memory mapping report (round 29, TODO 7.3 round 29)

Round 29 deliverable: FPGA mapping of the 18 converted SRAM/CAM types
with auto-diff verification and a resource report.  The collision-
reachability analysis that licenses these mappings is in
`port/COLLISION_REACHABILITY.md`; this document covers the mapping
methodology, the auto-diff evidence, and the resource numbers.

## 1. Methodology

### 1.1 What is being mapped

The rounds 18-23 conversion extracted behavioral logical primitives
(`design/sys/iop/srams/rtl/t1mem_*_core.v`) behind thin wrappers.  Those
cores are written for 4-state simulation fidelity: combinational
read/write processes, deliberate X-injection, `$display` error
instrumentation, level-sensitive write blocks, negedge array access,
clock-as-data reset artifacts.  Synthesized as-is they do NOT map to
FPGA memory primitives — the reference measurement (xilinx target):

| type | array bits | behavioral-core synthesis (xilinx xc7) |
|---|---|---|
| rf32x108 | 3456 | **3456 LDCE latches** + 3519 LUTs, 0 RAM cells |

i.e. one LUT per bit of storage plus the entire array as latches —
the "unmappable as-is" evidence the review predicted.

### 1.2 The inference models

`port/fpga/mem/t1mem_<name>_core_fpga.v` are alternative implementations
of the same module interfaces, written for FPGA memory-primitive
inference:

- synchronous single-`always @(posedge)` write templates;
- asynchronous-read (LUTRAM/FF) or synchronous-read (BRAM) structure
  per type geometry;
- bit-interleaved slice organization where write-enable granularity is
  bit-interleaved (rf32x108: bit p written iff word_wen[p%4]; the array
  is four 27-bit sub-arrays each with a single write enable);
- FF arrays + parallel comparator fabric for CAMs (cm16x40*, scm, dcm,
  tlb tag ram) — CAMs cannot be BRAM because every entry is compared
  every cycle;
- initial-zero of pipeline/control registers ONLY — legitimate FPGA
  configuration-initialized state (Xilinx/Gowin/ECP5 all support it);
  array contents are NEVER initial-initialized: architectural array
  initialization is owned by the t1_cache_init scrub engines +
  t1_reset_ctl init_done barrier in system integration;
- no `$display`, no X-instrumentation on the write/control paths;
  X-assignments on outputs are retained only where they reproduce
  documented pipeline don't-care cycles (l2d read-access cycle;
  rf16x128d zero-wordline cases) — synthesis treats them as don't-care;
- scan chain ports (`si/so/se`) stubbed: scan is out of scope for the
  inference models, `so` tied off.

**NEVER compile an `_fpga` file together with its behavioral core —
same module names, alternative implementations.**  Simulation
regression continues to use the behavioral cores; FPGA synthesis
flists substitute the inference models.

### 1.3 Dual-edge restructuring

Every behavioral core uses posedge capture + (partially) negedge array
access, modeling PH1/PH2 SRAM timing.  In FPGA fabric this is neither
necessary nor desirable: all controller inputs are flop-launched at
posedge and quasi-static within the cycle, so capture-and-execute can
merge into posedge-synchronous operations with identical cycle-visible
results.  The auto-diff harness verifies this equivalence per type
against the golden benches, which exercise worst-case mid-cycle
combinations far beyond what hardware traffic produces.

### 1.4 The auto-diff harness

`port/fpga/mem/run_autodiff.sh` compiles each golden unit testbench
(`port/tb/t1mem/tb_t1mem_<n>.v`) twice — once against the behavioral
core, once against the inference model — and `autodiff_cmp.py` compares
the keyed output lines (`@<cycle> <TAG> <fields>`):

- the key sequence must be identical (structural);
- keyed lines must be byte-identical, EXCEPT keys listed in the
  per-type spec file `spec_<n>.txt` with directional regexes (ref-side
  pattern AND fpga-side pattern) and a justification string;
- non-keyed lines (behavioral `$display` noise) must be identical
  modulo IGN patterns.

Harness soundness: the ref-variant runs reproduce the committed
goldens in `port/tb/t1mem/golden/` byte-exactly (verified on all
completed types), so behavioral-vs-fpga differences are attributable
to the model alone.

Exceptions fall into exactly three justified classes:

1. **process-order artifacts** — behavioral collision outcome depends
   on Icarus process scheduling (rf32x108 M07/M31 read NEW where the
   documented hardware contract is OLD);
2. **unreachable-collision X-injection** — behavioral drives X for
   collisions the controller structurally excludes; the FPGA model
   implements the resolved outcome (OLD/NEW/zero per
   COLLISION_REACHABILITY.md);
3. **sim-only pessimism on undefined cases** (frf zero-resolution).

Every exception is directional and per-key: the spec cannot mask
unrelated drift.

## 2. Auto-diff results

All 18 types PASS, every one with **0 unexpected differences**.  Total
126 documented exceptions across 14 spec files; 4 types (scm, rf32x152b,
rf16x160, rf16x128d) are byte-identical with zero exceptions.  (Round 36
reduced the count from 127 to 126: the IRF back-to-back same-thread
global-swap X injection is now reproduced exactly, so its spec rule was
removed; the resource numbers in section 3 are the round-29 baseline and
the current IRF/TLB/FRF numbers are in section 7.)  Harness
soundness: all 18 ref-variant runs reproduce the committed goldens in
`port/tb/t1mem/golden/` byte-exactly (verified).

| type | auto-diff | exceptions | class of exceptions |
|---|---|---|---|
| rf32x108 | PASS | 2 | process-order (M07/M31 behavioral-NEW vs hardware-OLD contract) |
| rf16x160 | PASS | 0 | — (byte-identical including all collision cases) |
| rf16x128d | PASS | 0 | — (byte-identical incl. X outputs, which are reproduced) |
| rf32x80 | PASS | 15 | unreachable/unproven-collision X-injection resolved to OLD; reset-event sim artifacts |
| rf32x152b | PASS | 0 | — (NEW-data write-through contract reproduced exactly) |
| rf16x32 | PASS | 15 | X-resolution to OLD (old0/new1 X cases, old1/new0 invalidate-visibility) |
| frf | PASS | 3 | unreachable ren&wen coincidence, zero-resolution |
| cm16x40 | PASS | 2 | valid-masked collision X-mask removed; no-POR array init |
| cm16x40b | PASS | 1 | no-POR array init |
| scm | PASS | 0 | — (byte-identical) |
| dcm | PASS | 2 | mid-cycle TB probes of behavioral negedge placement |
| tlb | PASS | 7 | mid-cycle TB probes + live-write-data changes hardware never produces |
| dcd | PASS | 2 | process-order alternation of the unreachable collision |
| icd | PASS | 10 | unreachable-collision all-X resolved to natural OLD |
| idct | PASS | 23 | unreachable/unproven-collision all-X resolved to natural OLD |
| l2t | PASS | 25 | no-POR array init (dominant), config-init pipeline t0 transient, mid-cycle probes |
| l2d | PASS | 11 | no-POR array init (digest/never-written reads), config-init t0 transient, RMW probe timing |
| irf | PASS | 8 | high-phase X artifact, bypassed-collision don't-care, W2-collision X-injection |

Exception-class census across the round-29 127 (126 after round 36):

| class | count | types |
|---|---|---|
| no-POR array init (RTL_L2_POR_INIT sim-only zeroing) | ~45 | l2t, l2d, cm16x40, cm16x40b |
| unreachable/unproven collision X-injection → OLD/zero resolution | ~50 | rf32x80, rf16x32, icd, idct, dcd, frf, cm16x40, irf |
| mid-cycle/live-write TB probes never produced by hardware | ~16 | tlb, dcm, l2t, l2d |
| config-init pipeline register t0 transients | ~4 | l2t, l2d |
| process-order artifacts | 2 | rf32x108 |
| reset-event sim artifacts | ~2 | rf32x80 |
| high-phase X phase artifact / controller-violation X | ~8 | irf |

## 3. Resource report

Method: `bash port/fpga/mem/synth_mem.sh` synthesizes both variants
(ref behavioral / fpga inference) of all 18 types with yosys
0.70+221 for xilinx-xc7 and gowin-gw5a; `memmap_report.py` aggregates
the final stat sections and scales by instance counts for two
configurations:

- **CORE1** — the iop_fpga FPGA wrapper content: 1 sparc (no FPU, no
  L2 — the existing `fpga-*` make flow target);
- **CHIP_C2** — full 2-core chip: 2 sparc + 1 fpu + 4 sctag + 4 scbuf.

All fpga-variant models: **zero latch cells everywhere, both targets**.
LUTRAM/BRAM memory primitives infer for every type whose geometry
permits it; CAMs and multi-port register files are fabric by nature.

### 3.1 Per-type synthesis, xilinx xc7 (final yosys stat)

| type | variant | BRAM cells | LUTRAM cells | LUT | FF | LATCH |
|---|---|---|---|---|---|---|
| rf32x108 | ref | 0 | 0 | 3519 | 124 | **3456** |
| rf32x108 | fpga | 0 | 20 RAM32M | 117 | 124 | 0 |
| rf16x160 | ref | 0 | 0 | 3646 | 194 | **2720** |
| rf16x160 | fpga | 0 | 80 RAM32M | 240 | 354 | 0 |
| rf16x128d | ref | 0 | 0 | 200 | 163 | **264** |
| rf16x128d | fpga | 0 | 22 RAM32M | 189 | 291 | 0 |
| rf32x80 | ref | 0 | 0 | **0 — collapses entirely** | 0 | 0 |
| rf32x80 | fpga | 0 | 20 RAM32M | 524 | 193 | 0 |
| rf32x152b | ref | 0 | 0 | **0 — collapses entirely** | 0 | 0 |
| rf32x152b | fpga | 0 | 26 RAM32M | 321 | 316 | 0 |
| rf16x32 | ref | 0 | 0 | 858 | 31 | 4 |
| rf16x32 | fpga | 0 | 0 (bit-granular wen) | 833 | 543 | 0 |
| frf | ref | 0 | 0 | 335 | 166 | 0 |
| frf | fpga | 0 | 0 | 3 | 167 | 0 |
| cm16x40 | ref | 0 | 0 | 928 | 107 | **680** |
| cm16x40 | fpga | 0 | 0 | 1001 | 787 | 0 |
| cm16x40b | ref | **DOES NOT SYNTHESIZE** (non-synthesizable event list, core:124) | | | | |
| cm16x40b | fpga | 0 | 0 | 1453 | 818 | 0 |
| scm | ref | 0 | 0 | 6172 | 208 | 0 |
| scm | fpga | 0 | 0 | 5544 | 1583 | 0 |
| dcm | ref | 0 | 0 | 12596 | 298 | 0 |
| dcm | fpga | 0 | 0 | 13768 | 8518 | 0 |
| tlb | ref | 0 | 0 | 13401 | 297 | 0 |
| tlb | fpga | 0 | 0 | 17159 | 7182 | 0 |
| icd | ref | 0 | 0 | **106407** | 570 | 272 |
| icd | fpga | **144 RAMB18E1** | 0 | 628 | 570 | 0 |
| dcd | ref | 0 | 0 | **154857** | 504 | 128 |
| dcd | fpga | 0 | 576 RAM128X1S | 1392 | 1080 | 0 |
| idct | ref | 0 | 0 | 12 | 13 | 132 |
| idct | fpga | 4 RAMB18E1 | 0 | 12 | 13 | 0 |
| l2t | ref | **DOES NOT SYNTHESIZE** (non-synthesizable event list, core:805) | | | | |
| l2t | fpga | **12 RAMB36E1** | 0 | 992 | 896 | 0 |
| l2d | fpga | **36 RAMB18E1** | 0 | 1004 | 880 | 0 |
| irf | ref | 0 | 0 | 124586 | 53925 | 0 |
| irf | fpga | 0 | 0 | 118138 | 53925 | 0 |

Reading the table:

1. **The latch sea is real**: rf32x108 behavioral synthesizes as 3456
   LDCE latches + 3519 LUTs for 3456 array bits — one LUT per bit plus
   the entire array as latches.  Same story at rf16x160 (2720 LDCE),
   cm16x40 (680), rf16x128d (264).  The fpga variants: zero latches,
   memory primitives.
2. **Two behavioral cores cannot be synthesized at all** (cm16x40b,
   l2t: non-synthesizable event lists) and **two collapse to literally
   zero logic cells** (rf32x80, rf32x152b: the legacy reset-event
   structure constant-folds the entire array away).  The
   truth-in-labeling verdict "logical extraction, not a hardware
   contract" is quantitatively confirmed.
3. **Combinational-read arrays are LUT catastrophes**: icd ref needs
   106K LUTs (fpga: 628 LUT + BRAMs, a 170x reduction); dcd ref 155K
   LUTs (fpga: 1392, a 111x reduction).
4. **icd BRAM packing is inefficient**: 144 RAMB18E1 for 139Kb (~2.4%
   capacity utilization per BRAM — 16 banks x 256x34 at one BRAM18 per
   bank-half).  Correct but wasteful; repacking is a round-32
   optimization item, not a correctness issue.
5. **irf is a fabric monster BY NATURE**: 118K LUTs + 54K FFs per
   instance.  A 4-read-port (incl. rs3h odd-partner) 2-write-port
   windowed register file with 8-entry-per-cycle save/restore cannot
   map to simple dual-port BRAM; the behavioral ref costs the same
   (125K LUT) because both are fabric.  This is the single largest
   memory-macro cost in the core (72% of the CORE1 memory-macro LUT
   budget) and is inherent to the T1 register file architecture.
6. **CAMs are fabric**: tlb 17K LUT, dcm 13.8K LUT+8.5K FF per
   instance (x8 per sctag!), scm 5.5K LUT.  CMOS CAMs have no FPGA
   primitive; parallel-compare fabric is the correct implementation.

### 3.2 Gowin gw5a (final yosys stat, fpga variants)

Same structure, vendor primitives: RAM16SDP4/DPX9B LUTRAM/BSRAM.
Notable: rf32x108 56 RAM16SDP4, rf16x160 80, icd 144 BSRAM, l2d 36
DPX9B, l2t 24 DPX9B, dcd 1152 LUTRAM cells; irf 248K LUT (gowin
synthesis is less effective at mux optimization); zero latches
everywhere.

### 3.3 Config totals (fpga variant, xilinx target)

| config | memory-macro LUT | dominant contributors |
|---|---|---|
| CORE1 (1 sparc) | **164,142 LUT** | irf 118K (72%), tlb x2 34K, scm 5.5K |
| CHIP_C2 (full chip) | **864,384 LUT** | dcm x32 440K (51%), irf x2 236K, tlb x4 69K |

BRAM demand (fpga variant):

| config | RAMB36-equivalents | composition |
|---|---|---|
| CORE1 | **~80** | icd 72 + idct 6 + small |
| CHIP_C2 | **~960+** | l2d 864 (48 inst x 36 RAMB18 / 2) + l2t 48 + core |

### 3.4 The verdict for round 32

1. **Full-chip L2 fits NO available FPGA**: l2d alone demands 864
   RAMB36-equivalents (the largest artix7, xc7a200t, has 730; the
   GW5AST-138 has ~6.1Mb BSRAM total vs 32Mb demand).  Round-32
   configurations are therefore core-only (existing iop_fpga flow) or
   a reduced/rationalized L2 — decision belongs to round 32.
2. **CORE1 memory-macro cost is LUT-dominated, not BRAM**: the 164K
   LUT memory-macro budget (irf/TLB/CAMs in fabric) plus the core's
   ordinary logic makes mid-size artix (xc7a100t: 63K LUT) infeasible;
   xc7a200t-class (134K LUT) is tight and requires either FPU-less
   iop_fpga as-is or irf/TLB re-architecture (round-32+ optimization
   items: TLB banking, dcm valid-bit externalization, irf replication
   trade-offs).  NOTE: standalone-type LUT numbers are no-sharing
   upper bounds; the integrated core synthesis shares logic.
3. **Whole-core proof of path**: the full iop_fpga core (sparc, all
   18 inference models substituted) synthesizes end-to-end with
   `make fpga-synth` — 384,495 cells, **0 errors**, yosys infers
   1444 RAM16SDP4 LUTRAM cells + 152 SDPX9B BSRAM cells + 3 SPX9
   automatically (build/sparc-smt4-fpu1/fpga/synth.log).  The
   pre-conversion `FPGA_SYN` ifdef farm is fully replaced.

## 4. P&R proof of path

Two independent proofs, both reproducible:

1. **Whole-core synthesis** (`make fpga-synth`, Gowin target): the
   full iop_fpga core with all 18 inference models substituted via
   `gen_fpga_ys.py` (which now automatically picks up every
   `port/fpga/mem/t1mem_*_core_fpga.v` in place of the behavioral
   cores) completes end-to-end: 384,495 cells, 0 errors, automatic
   inference of 1444 RAM16SDP4 LUTRAM + 152 SDPX9B BSRAM cells
   (`port/build/sparc-smt4-fpu1/fpga/synth.log`, `t1_fpga.json`).
   This is the round-29 integration proof: the memory system drops
   into the real core netlist with zero behavioral dependencies.
2. **nextpnr-xilinx place-and-route** (regymm/openxc7 docker, nextpnr
   0.8.2, xc7a35t chipdb built from the in-image prjxray-db — chipdb
   generation takes ~1 minute, cached in /tmp/opencode/chipdb):
   the pin-compressed rf32x108 inference-model harness routes end to
   end (794 SLICE_LUTX + 262 SLICE_FFX placed, RAM32M cells present
   pre-PNR, zero errors).  Vivado-free bitstream generation
   (fasm2frames + xc7frames2bit) exists in the image but was not
   exercised this round.

Toolchain note: the committed Makefile `OSS_CAD_SUITE` default now
auto-detects `/opt/oss-cad-suite/bin` (the `/shared/oss-cad-suite`
path never existed on the development machine; both remain
overrideable).

## 5. Residual risks and open items

1. rf32x80 TSA/scpd and idct SPU-MAMEM same-entry reachability UNPROVEN
   (see COLLISION_REACHABILITY.md); conservative OLD resolution;
   directed same-address tests recommended as follow-up.
2. Write-enable granularity vs LUTRAM: types with bit-granular write
   enables (rf16x32) do not infer LUTRAM — they map to FF+LUT fabric,
   which is correct but costs ~1 FF + ~1.5 LUT per bit.  At 512 bits
   per instance this is cheap; the same effect on larger types would
   matter (none have bit-granular enables).
3. iop_fpga wrapper lacks the scrub handshake ports added in rounds
   24-28 (sparc cluster_init_done/ctl_scrub_*) — integration tie-off is
   a round-31 item (P1 inventory already carried in TODO).
4. FRF arrays are never scrubbed (no scrub engine): architectural
   correctness rests on software never reading unwritten FRF state;
   first-write-before-read is guaranteed by the ISA-visible register
   model.  Documented here as an explicit assumption.

## 6. Reproduction commands

```
bash port/tb/t1mem/run_golden.sh                 # golden baseline (unit)
bash port/fpga/mem/run_autodiff.sh               # auto-diff all 18 models + golden check
bash port/fpga/mem/synth_mem.sh                  # batch synthesis xilinx+gowin
python3 port/fpga/mem/memmap_report.py           # aggregate resource tables
python3 port/fpga/mem/audit_frf.py               # FRF storage-retention netlist audit
make -C port frf-audit                           # same via Make target
make -C port frf-full-unit                       # 128-entry pair/even/odd full coverage + collision/hold
make -C port frf-post-synth-unit                 # mapped Gowin FRF netlist simulation + reduced SDPX9B model
```

## 7. Round 36 PPA optimization round 1 (IRF/TLB + FRF re-audit)

The resource numbers in section 3 are the round-29 baseline.  Round 36
optimized the two largest core memory costs and re-audited the FRF
report.  All cycle-visible contracts were re-verified with the
auto-diff harness and the full-system Boot ROM scoreboard.

### 7.1 IRF: active-window cache + wide backing memories + SMT sizing

`port/fpga/mem/t1mem_irf_core_fpga.v` now keeps only the active window
as a fabric register-file cache and stores the four backing arrays
(locals/odds/evens/globals) as wide 8 x 72 = 576-bit words in simple
dual-port memories: one synchronous save-write port and one synchronous
restore-prefetch read port, with per-array bypass registers for the
same-slot (old==new) read-after-write case.  The window swap pipeline
already moves a whole 8-register group per edge, so this matches the
behavior exactly, including the global-swap back-to-back X injection
(which the old FPGA model had left as an exception).  Storage depth is
sized by the configured thread count (`IRF_NTHREADS` = 1/2/4 from
`SPARC_1THREAD` / `SPARC_2THREAD`, default 4; the golden TB and standalone
model synthesis use 4 threads).

| target | variant | LUT | FF | LUTRAM cells | BRAM |
|---|---|---|---|---|---|
| xilinx | round 29 | 118,138 | 54,086 | 0 | 0 |
| xilinx | round 36 | **32,608** (-72.4%) | **14,058** (-74.0%) | 384 RAM32M | 0 |
| gowin | round 29 | 248,546 | 54,166 | 0 | 0 |
| gowin | round 36 | **78,807** (-68.3%) | **13,722** (-74.7%) | 706 RAM16SDP4 | 0 |

FF counts include FDRE+FDRE_1 (the old table's 53,925 omitted FDRE_1).
The active-window cache still dominates the remaining LUTs (four read
muxes and multiple same-cycle writes); backing storage is now memory
primitives (384 RAM32M on xilinx, 706 RAM16SDP4 on gowin; the 4 x 576-bit
prefetch and bypass registers account for 4,608 fabric FFs).

Xilinx SMT sizing check (same model, `-DSPARC_1THREAD` / `-DSPARC_2THREAD`)
and full-system boot with `MEM_IMPL=fpga`:

| SMT | LUT | FF | Boot status cycles |
|---|---|---|---|
| 1 | 10,728 | 7,136 | 4388 / 4409 PASS |
| 2 | 18,994 | 9,445 | 4388 / 4409 PASS |
| 4 | 32,608 | 14,058 | 4388 / 4409 PASS |

### 7.2 TLB: shared compare + direct read, no priority loops

`port/fpga/mem/t1mem_tlb_core_fpga.v` now shares one 64-entry CAM
compare network between the pre-edge execution compare and the
post-edge `cam_hit`/`demap_hit` output (recomputing only the one written
tag entry), replaces the 64-step indexed read/write priority loops with
direct indexing and a single write port, selects CAM-hit data with a
one-hot OR tree, and detects exactly-one-hit with a bit-clear test
instead of a 64-entry popcount chain.  The 64-entry parallel CAM and
fabric tag/data arrays remain (no BRAM/LUTRAM yet); banked CAM,
candidate pre-filter and depth parameterization stay follow-ups.

| target | variant | LUT | FF |
|---|---|---|---|
| xilinx | round 29 | 17,159 | 7,182 |
| xilinx | round 36 | **9,244** (-46.1%) | 7,252 (+70) |
| gowin | round 29 | 32,992 | 7,182 |
| gowin | round 36 | **19,442** (-41.1%) | 7,252 (+70) |

The +70 FFs are the registered post-edge mismatch vector (64 b) and
replacement index (6 b); LUTRAM/BRAM remain zero.

### 7.3 FRF synthesis report re-audit

The round-29 report's "3 LUT / 167 FF / 0 RAM" line was a reporting bug:
the Xilinx classifier in `memmap_report.py` did not recognise the
`RAM128X1S` distributed-RAM primitive.  The classifier now includes
`RAM16/32/64/128X1S` variants (with LUTRAM bit counts) and `FDRE_1`.
Re-running the report gives xilinx FRF = **78 RAM128X1S LUTRAM = 9,984
bits**, 3 LUT, 167 FF, 0 latch; gowin FRF = 3 SPX9 BSRAM (36-bit PORT
width; table capacity 55,296 bits is primitive capacity, not used bits),
5 LUT, 89 FF.

`port/fpga/mem/audit_frf.py` (with `--skip-synth`/re-synthesis) parses
the synthesized JSON netlists and proves the storage is actually
retained and readable, not optimized away:

* xilinx: 78 RAM128X1S cells, 78 x 128 = 9,984 bits; 78 distinct D and
  78 distinct O nets; shared 7-bit address bus, one write clock, two
  write-enable nets (low/high 39-bit halves); every one of the 78 RAM
  outputs reaches `frf_dp_data` (via the output pipeline) -> PASS.
* gowin: 3 SPX9 blocks, each 36-bit PORT width; CLK/CE/WRE/RESET/AD/DI/DO
  connected, AD/DI nonconstant; all 78 `frf_dp_data` bits reachable from
  the BSRAM outputs -> PASS.

Round-38 follow-up: the FRF is now the banked synchronous-read model
(2 x 128 x 39), mapped to **2 RAMB36E1** on Xilinx and **4 SDPX9B** on
Gowin (73,728 physical bits each, >= 9,984 logical bits).  The audit
script was generalized to check known RAM primitive capacity, valid
synchronous read/write mode parameters, nonconstant clock/address/
write-control/data connections, and 78/78 `frf_dp_data` output
reachability instead of hard-coding a single primitive/count.  Fresh
re-run: xilinx 2 RAMB36E1 / 78 outputs PASS; gowin 4 SDPX9B / 78
outputs PASS.  Functional equivalence remains guarded by the committed
FRF auto-diff (3 expected ren&wen collision diffs, 0 unexpected).

Post-R41 verification additions (no FRF redesign):

* `port/tb/tb_frf_full.v` + `make -C port frf-full-unit` drive every
  one of the 128 address pairs, both even and odd 39-bit halves, with
  address-dependent patterns, then overwrite even-only and odd-only
  halves on all 128 entries and read every entry back.  It also checks
  the documented collision (ren&wen output zero + write suppressed),
  `sehold` read/write freeze, `rst_tri_en` write gating with reads still
  working, write-only/idle output zero, and scan output tie-off.
* `make -C port frf-post-synth-unit` synthesizes the FRF with
  `synth_gowin -family gw5a`, writes the mapped netlist, and runs the
  same full bench against that netlist with the reduced SDPX9B
  behavioral simulation model in `port/tb/sdpx9b_sim_model.v`
  (`BIT_WIDTH=36`, `BLK_SEL=000`, `READ_MODE=0`; simulation abstraction,
  not vendor timing/signoff).  This catches mapping/control changes that
  the connectivity audit alone cannot prove, including read/write
  collision gating and hold/freeze behavior at the mapped boundary.
* The 18-type SRAM auto-diff (including FRF golden and the 3 expected
  unreachable-collision diffs) remains mandatory; `regress-unit` now
  includes `frf-full-unit` and `frf-post-synth-unit` alongside
  `sram-autodiff`.

### 7.4 Round 36 validation evidence

```
make -C port sram-autodiff        # 18/18 PASS, 126 exceptions, 0 unexpected
make -C port soc-sim-memimpl      # behavioral vs fpga identical Boot/scoreboard
make -C port soc-diags MEM_IMPL=fpga SOC_DIAGS="mem_rw soc_mem_sub soc_atomic_l2"
make -C port soc-sim MEM_IMPL=fpga SMT=1   # 4388/4409 PASS
make -C port soc-sim MEM_IMPL=fpga SMT=2   # 4388/4409 PASS
python3 port/fpga/mem/audit_frf.py
python3 port/fpga/mem/memmap_report.py --targets xilinx,gowin
```

Config-total effect (fpga variant, xilinx target, all 18 types):
CORE1 memory-macro LUT total 164,142 -> **62,782** (-61.8%); CHIP_C2
864,384 -> **661,664** (-23.5%).  The remaining CORE1 LUT total is
dominated by the IRF active-window fabric cache (32.6K) and two TLB
CAMs (2 x 9.2K); TLB BRAM/LUTRAM conversion or CAM banking and IRF
active-window pair/read-port packing are the next PPA round candidates.

## 8. Round 38: TLB depth parameterization and board BSRAM conversions

`port/fpga/mem/t1mem_tlb_core_fpga.v` now parameterizes storage, CAM
compare/replacement vectors and index width by `FPGA_SYN_16TLB`
(`TLB_ENTRIES=16, TLB_IDX_W=4`) versus the default full 64-entry
contract (`64, 6`).  The define is already part of the Sun/FPGA
default define list in `port/scripts/flist_common.py`; previously the
converted TLB model ignored it.  Auto-diff (no define) still passes
18/18 types with the full 64-entry model (TLB: 7 expected diffs,
0 unexpected).  Fresh Gowin synthesis of the isolated TLB with
`-DFPGA_SYN_16TLB` gives 5,091 LUT1-4 cells (904 LUT1 + 459 LUT2 +
1,026 LUT3 + 2,702 LUT4) / 2,160 FF (477 DFF + 16 DFFCE + 1,662 DFFRE +
5 DFFSE) versus the round-36 64-entry Gowin result of 15,780 LUT1-4 /
7,252 FF.  This is the depth-parameterization item listed as a round-36
TLB follow-up; banked CAM/pre-filter and BRAM/LUTRAM tag/data storage
remain open for the full 64-entry configuration.  The board image uses
the 16-entry configuration and documents the reduced software TLB
capacity; the behavioural/64-entry default is unchanged.

The board image also moves the largest distributed-RAM users to block
RAM (so nextpnr's Gowin `RAM16SDP4` clusters, each reserving a full
8-LUT + 8-FF CLS in the strict legaliser, do not dominate placement)
and removes the last negedge-clock array model that created a LUT
inverter on the global clock:

* `t1mem_dcd_core_fpga.v` now stores each 144-bit word as 16 x 9-bit
  `{data byte k, parity bit k}` lanes so `byteen_n[k]` is a native
  BRAM byte enable; it is marked `ram_style = "block"` with
  `no_rw_check` (same-set read/write collision is functionally
  unreachable and the RTL simulation model still returns pre-write data
  via nonblocking ordering).  Standalone Gowin `-nowidelut` synthesis:
  LUT1-4 5,862 -> 998, FF 1,080 -> 504, `RAM16SDP4` 1,152 -> 0,
  `SDPX9B` 16.  Auto-diff: PASS (2 expected collision spec diffs,
  0 unexpected).
* `t1mem_irf_core_fpga.v` marks the four 576-bit backing window
  memories `ram_style = "block"` with `no_rw_check` (the model's
  explicit same-slot bypass registers already cover forwarding).
  Standalone Gowin `-nowidelut`: LUT1-4 17,378 -> 17,397, FF 6,920 ->
  4,692 (the read output registers are absorbed into the BSRAM read
  port and the 161 negedge staging bits map to native `DFFNE`),
  `RAM16SDP4` 558 -> 0, `SDPX9B` 62.  Auto-diff: PASS (8 expected spec
  diffs, 0 unexpected).

* `t1mem_frf_core_fpga.v` (round-38 follow-up hold closure) splits the
  256 x 39b FP register file into explicit even/odd 128 x 39 banks with
  synchronous registered reads (write-control gating registered in the
  same cycle; the exact two-edge capture/write and one-cycle output
  contract, sehold freeze and collision zero-out are preserved).  This
  maps to 4 `SDPX9B` instead of 3 `SPX9` 36-bit cells; the old `SPX9`
  packing duplicated A/B BSRAM ports (`CLK->CLKB`, `AD->ADB`) and
  triggered 100 nextpnr hold/min warnings on `ADB` address paths, while
  the `SDPX9B` mapping has no such duplicated-port hold paths.  A
  simulation-only `regfile[255:0]` mirror under `ifndef FPGA_SYN_GOWIN`
  preserves the auto-diff testbench hierarchical probes; auto-diff is
  PASS (3 expected collision diffs, 0 unexpected) and full
  `soc-sim-memimpl` is byte-identical.
* `t1mem_idct_core_fpga.v` removes the last negedge-clock array access
  (I$/D$ tag + SPU MAMEM array: 2 instances x 4 x 128 x 33).  The tag
  arrays are positive-edge `(* ram_style = "block", no_rw_check *)`
  BSRAMs; write address/ways/data are captured at negedge by native
  Gowin `DFFNE` helper cells, the array write lands at the next rising
  edge, and the `rdtag_sa_y` low-phase output latch is a 132-bit
  negative-edge `DFFNE` register with a same-address write bypass.  The
  same helper is behavioral `always @(negedge clk)` in simulation, so
  the cycle contract (high-phase hold, negedge write-data sampling,
  pre-write OLD collision) is unchanged: auto-diff PASS (23 expected
  spec diffs, 0 unexpected; includes the high-phase hold and negedge
  write-data tests).  Standalone Gowin: 4 `SDPX9B`, 276 `DFFNE`,
  136 LUT4, 7 DFF + 6 DFFRE.  Together with the IRF/DTag staging
  change this removes the generated LUT clock inverter from `soc.gclk`;
  the packed board netlist has only CLK loads on the global clock.

These changes are functionally transparent at the memory-model
boundary: full `soc-sim-memimpl` (behavioral vs FPGA memory models)
remains byte-identical and full `run_autodiff.sh` is 18/18 PASS
(0 unexpected).  The full SoC board synthesis drops from 1,951
`RAM16SDP4` / 170 BSRAM to 223 `RAM16SDP4` / 123 BSRAM, with LUT1-4
76,113 -> 73,507 and FF 35,299 -> 33,206 (see FPGA_SOC_BUILD.md;
final tree includes R39 Boot ROM/thread control, the FRF bank split,
and the review-fix reset/ECC plumbing, with 123 SDPX9B and 0 SPX9
BSRAM cells; the board `ECC_NONE` build folds the corrected-data path
to raw data).  The `--sync-reset` pass
(`port/scripts/adff_sync.v`) converts async-reset/preset flops to
DFFRE/DFFSE with no DFFCE/DFFPE and lets the 16 ICD banks pack to
16 x 1 SDPX9B (the intermediate pre-sync-reset netlist used 250
BSRAM: 72,717 LUT1-4 / 32,799 FF including 4,981 DFFCE + 12 DFFPE).

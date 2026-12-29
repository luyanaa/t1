# Full-SoC FPGA synthesis, P&R, and bitstream (round 38; post-R40 review rebuild)

This round upgrades the small-SoC FPSoC flow (`t1_soc_top` + `t1_iob`
+ `t1_axi_mem`) from the round-32 hierarchy/lint gate to a real Gowin
technology-mapping, place-and-route, and bitstream flow on the Tang
Mega 138K board target.

## 1. Flow targets

All targets accept `FPGA_TARGET=gowin` (the only supported board target,
validated in the Makefile) and default to the Tang Mega 138K device and
pin constraint file (`port/fpga/tang_mega_138k.cst`):

| target | purpose |
|---|---|
| `make -C port soc-lint` | fast hierarchy check + IOB/AXI `proc/opt/check` (former `soc-synth` gate) |
| `make -C port soc-flist` | regenerate the full-SoC Gowin Yosys script (sparc.flist + SoC RTL + 18 FPGA memory models + wrapper) |
| `make -C port soc-synth FPGA_TARGET=gowin` | full `synth_gowin` technology mapping to `soc_fpga.json` (`-nowidelut`, `--sync-reset`) |
| `make -C port soc-pnr` | `nextpnr-himbaechel` timing-driven place-and-route + timing analysis (SDC 40 ns `core_clk`) |
| `make -C port soc-bitstream` | `gowin_pack` `t1_soc.fs` bitstream |
| `make -C port soc-fpga` | alias for `soc-bitstream` |
| `make -C port soc-fpga-sim` | simulate board wrapper + on-chip AXI stub through boot/reset/GPIO pin checks |
| `make -C port soc-fpga-board-io` | one-boot external UART banner/prompt + `status` command and GPIO mirror simulation |
| `make -C port soc-fpga-gl-reset-sim` | post-synthesis mapped-netlist smoke test: cold/hot/repeated reset with `core_clk` continuity check |
| `make -C port frf-audit` | FRF Xilinx/Gowin synthesis + storage/control/read-reachability audit |

The SoC FPGA build configuration is controlled by `SOC_FPGA_SMT ?= 1`
(isolated in `port/build/sparc-smt1-fpu1/soc_fpga/`); `SOC_FPGA_SMT=2`
or `=4` is accepted for resource comparison.  Global `SMT` still
defaults to 4 for the behavioural regression builds; the board image
uses the real SMT1-sized core and IRF model (round 36 sizing) unless
overridden.  `soc-fpga-sim` uses a dedicated behavioural filelist with
the same `SOC_FPGA_SMT` configuration.

## 2. Board wrapper (`port/fpga/t1_soc_fpga_top.v`)

`t1_soc_fpga_top` instantiates the real small SoC (`t1_soc_top` with
`ECC_POLICY=ECC_NONE` for the low-cost FPGA bring-up path) and attaches
a small synthesizable AXI4 line-RAM stub (`t1_soc_axi_ram`, 32 x 64B
direct-mapped lines, 4-beat INCR bursts, OKAY responses) to the exported
channel-0 AXI4 master.  Channel 1 is tied off.  The wrapper exposes the
board external UART pins (`uart_rxd` P15, `uart_txd` N16) and GPIO
interfaces (`gpio_in[2:0]` from buttons G15/F15/G16, `gpio_out[2:0]` on
PMOD0 T24/R17/L24); UART RX is internally looped to TX during the boot
self-test and switches to the external RX pin after firmware PASS, while
TX always drives the external pin.  The board UART uses
`UART_BIT_CLKS=217` (115207 baud at 25 MHz, 0.006% from 115200).

The board P16 input is 50 MHz.  A toggle flop `clk_div_r` divides it
by two and a second flop `core_clk_r` resamples it to drive the kept
`core_clk` net at 25 MHz for the SoC, AXI line stub and heartbeat.  The
base 50 MHz input clocks only these two divider/resample flops; the
generated `core_clk` net has only clock-pin loads (no feedback data
load), so it can be routed entirely on the BUFG global spine.  The
timing constraint is `create_clock -period 40 [get_nets core_clk]`, and
the constraint file pins the generated clock onto the single available
BUFG (`CLOCK_LOC "core_clk" BUFG`).  A first timing-driven run that
used the toggle flop Q directly as the clock (one BUFG, clock net also
feeding the divider feedback LUT) still reported setup closure but
left the feedback LUT sink on fabric routing and large hold/min skew;
the two-flop split removes that feedback load from the BUFG clock net.

The divider/resample flops are intentionally **free-running** (no
`reset_l` term): the board synthesis flow uses `--sync-reset`, so the
SoC synchronous-reset tree must keep receiving `core_clk` edges while
`reset_l` is low to assert reset and after release to synchronize
reset release.  Gowin configuration/GSR supplies the divider's 0
power-up state; the simulation `initial` block supplies the same 0
start.  The `reset_l` input remains a synchronous-reset data input to
the t1_soc_top reset synchronizer (`arst_sync`), so board reset should
be held low for at least two `core_clk` edges (>80 ns).  The wrapper
simulation (`tb_soc_fpga_top.v`) tests cold start, three during-boot
reset pulses with different hold lengths/phases, and two hot resets
*after* the firmware has fully booted (phase and hold length varied).
Each reset requires `core_clk` continuity, synchronous assertion of
`arst_sync[0]/arst_sync[1]`, `cmp_arst_l`, `init_done_all` and status-LED
clearing, followed by a fresh `init_done_all` release and a complete
firmware boot PASS.

The post-synthesis mapped-netlist smoke test (`soc-fpga-gl-reset-sim`)
writes the mapped Gowin netlist from `soc_fpga.json`, drives cold reset
plus three hot resets with varied phase/hold, and requires `core_clk` to
keep toggling, `arst_sync[0]` and the downstream reset stage
`arst_sync[1]` to assert/release, and the mapped `init_done_all` reset
initialization-complete signal to clear and reassert while the divider
flops have no reset pin.

### Board hardware acceptance checklist (requires the physical board)

These checks are intentionally listed for the real-board bring-up and
are not claimed as executed in this environment:

1. Power-on cold boot from unprogrammed/configured flash: confirm `clk`
   P16 is 50 MHz, `core_clk` 25 MHz, GSR/initial state gives a running
   divider, and LED heartbeat toggles.
2. External UART (P15 RXD / N16 TX, 115207 baud 8N1): after boot PASS
   observe `T1FW` banner and `> ` prompt, send `version` → `fw v0.1`,
   `status` → `selftest=PASS`, `help`, and unknown-command response;
   verify reset re-prints the banner after every reset.
3. Reset button K16 / external reset input: pulse at different phases
   relative to the 50 MHz clock, hold short and long pulses (>=80 ns
   synchronous assertion requirement), reset during boot and after
   firmware PASS, and confirm LEDs/UART recover each time.
4. GPIO: press each button G15/F15/G16 (active low) and observe the
   corresponding `gpio_out[0..2]` on PMOD0 pins T24/R17/L24 mirror the
   input; release and verify return high.
5. Repeated reset + UART console after PASS: confirm PASS LED relights
   and the console responds again without reprogramming the FPGA.
6. Optional manual watchdog/scope check: verify no X/glitch on reset
   release and that thermal/power behavior is nominal (not a substitute
   for vendor timing/PVT signoff).

* `led[0]` heartbeat ~1.3 s toggle (active-low, 25 MHz core_clk)
* `led[1]` `soc_fatal` fail-stop indicator lit
* `led[2]` sticky `dram_read_err` lit
* `led[3]` boot status PASS latch lit (`status_word == 64'h1`, core_clk)
* `led[4]` boot status FAIL latch lit (any other status word, core_clk)
* `led[5]` faster ~6 Hz blink (25 MHz core_clk)

This wrapper is a bring-up target, not a DDR controller: it proves the
full SoC netlist maps, routes, and produces a bitstream on the board
part, and lets the on-chip AXI stub run the boot firmware's single DRAM
line test without an external memory PHY.  A production board build
would replace `t1_soc_axi_ram` with a real DDR controller/AXI slave and
use the appropriate `ECC_POLICY` (`ECC_CONTROLLER` or stored-sideband).

## 3. Configuration and results

### 3.1 Board configuration, memory/BSRAM inference, TLB depth and wide-LUT mapping

The Tang Mega 138K device has 138,240 LUT4 sites, 69,120 MUX2_LUT5,
34,560 MUX2_LUT6, 17,280 MUX2_LUT7/8, 138,240 DFF, 17,280 RAM16SDP4,
340 BSRAM and 298 DSP units (nextpnr-himbaechel device report).

The configuration/flow changes required to make the full SoC fit,
place and route on GW5AST-138:

* `t1mem_tlb_core_fpga.v` now honours the existing Sun FPGA define
  `FPGA_SYN_16TLB` (enabled by `gen_fpga_ys.py` default defines):
  `TLB_ENTRIES=16, TLB_IDX_W=4` instead of 64/6.  The default build
  without the define keeps the full 64-entry TLB contract (auto-diff
  revalidated 7 expected diffs / 0 unexpected).  The board image is a
  16-entry TLB bring-up configuration; the upper two `tlb_rw_index`
  bits are ignored in that mode.
* `t1_soc_fpga_top.v`'s 32 x 64B AXI line stub uses a single
  simple-dual-port `(* ram_style = "block" *)` memory read/write port
  instead of a combinational FF array read (previously Yosys replaced
  the memory with ~17K registers and a wide mux).  The 512-bit line
  storage maps to 15 Gowin BSRAM blocks; the AXI beat timing remains
  cycle-compatible (wrapper boot simulation PASS).
* To eliminate the Gowin `RAM16SDP4` cluster explosion (each distributed
  RAM primitive reserves a full 8-LUT + 8-FF CLS in nextpnr's strict
  legaliser) and the generated inverted-clock LUT on the global clock,
  the board memory models use block RAM and native negative-edge FFs:
  * `t1mem_dcd_core_fpga.v` packs its 16 byte lanes as 16 x 9-bit
    `{data byte, parity bit}` BRAM bytes (144 bits/word) and writes per
    lane with `byteen_n`, using `(* ram_style = "block", no_rw_check *)`
    (the same-set collision is functionally unreachable; the RTL model
    still returns pre-write data in simulation).  Standalone Gowin:
    LUT1-4 5,862 -> 998, FF 1,080 -> 504, `RAM16SDP4` 1,152 -> 0,
    16 `SDPX9B`.
  * `t1mem_irf_core_fpga.v` marks the four 576-bit backing window
    memories `(* ram_style = "block", no_rw_check *)`; same-slot
    forwarding is already handled by the explicit bypass registers.
    Standalone Gowin: LUT1-4 17,378 -> 17,397, FF 6,920 -> 4,692
    (read output registers absorbed into BSRAM, 161 staging FFs mapped
    to native negative-edge `DFFNE`), `RAM16SDP4` 558 -> 0, 62
    `SDPX9B`.
  * `t1mem_idct_core_fpga.v` (I$/D$ tag + SPU MAMEM arrays) now keeps
    its BSRAM 4 x 128 x 33 arrays on the positive clock and implements
    the half-cycle contract with explicit Gowin `DFFNE` negative-edge
    cells for the write staging and `rdtag_sa_y` output latch (simulation
    uses equivalent behavioral `always @(negedge clk)` helpers).  This
    removes the 248-load inverted clock net/LUT on `soc.gclk` that the
    Gowin global router could not route (dedicated-routing warning and
    router2 `archfail` stall).  Standalone Gowin: 4 `SDPX9B`, 276
    `DFFNE`, 136 LUT4; auto-diff PASS (23 expected collision spec
    diffs, 0 unexpected; high-phase hold and negedge write-data tests
    preserved).
  * `t1mem_frf_core_fpga.v` splits the 256 x 39b FP register file into
    explicit even/odd 128 x 39 banks with synchronous registered reads;
    write-gating controls are registered in the same cycle so the
    original two-edge write/capture and one-cycle output contract
    (including sehold freeze and collision zero-out) is preserved.
    Yosys now maps the storage to 4 `SDPX9B` instead of 3 `SPX9`
    36-bit cells.  The old `SPX9` packing duplicated A/B BSRAM ports
    (`CLK->CLKB`, `AD->ADB`), and nextpnr reported 100 hold/min
    violations on the duplicated `ADB` address paths; the `SDPX9B`
    mapping has no such duplicated-port hold paths.  A simulation-only
    `regfile[255:0]` mirror under `ifndef FPGA_SYN_GOWIN` keeps the
    existing auto-diff testbench hierarchical probes valid; synthesis
    excludes the mirror.  Auto-diff PASS (FRF 3 expected collision
    diffs, 0 unexpected), full `soc-sim-memimpl` byte-identical, and the
    final routed design has 0 hold/min violations.
  Both the memory-model RTL and the post-synthesis netlist were
  revalidated: `run_autodiff.sh` is 18/18 PASS (0 unexpected), full
  `soc-sim-memimpl` behavioral-vs-FPGA is byte-identical, and the
  packed board netlist has no LUT load on `soc.gclk` (the clock net
  drives only CLK pins of slices/BRAMs).
* `port/scripts/adff_sync.v` + `gen_fpga_ys.py --sync-reset`: coarse
  mapping splits `synth_gowin` at `begin:map_ram`, maps `$adff/$adffe`
  to ordinary clocked synchronous-reset semantics (`adff_sync.v`),
  then runs `opt_dff; opt -full` before resuming `map_ram:`.  The small
  SoC reset tree is already synchronized to `gclk` (raw `reset_l` ->
  2FF `arst_sync` -> `cmp_arst_l` -> `t1_reset_ctl` -> `cmp_grst_l`),
  so synchronous reset preserves the board reset contract without
  Yosys `async2sync`'s combinational output-bypass gates (which turned
  the reset tree into a large reset-to-data timing cone).  The final
  netlist has zero DFFCE/DFFPE: all 4,993 async-reset/preset flops map
  to native Gowin DFFRE/DFFSE, and the 16 ICD banks pack to 16 x 1
  SDPX9B (BSRAM 250 -> 122).  Board `reset_l` must be held low for at
  least 2 `core_clk` edges (>80 ns) because assertion is now sampled
  synchronously by the reset synchronizer.
* The board synthesis script passes `synth_gowin -nowidelut`
  (`gen_fpga_ys.py --nowidelut`, used by `soc-flist`/`soc-synth` only;
  the same script reads the Gowin primitive library for hierarchy
  `-check` and defines `FPGA_SYN_GOWIN` for native negative-edge
  cells).  Without `-nowidelut`, ABC9 maps wide functions to Gowin
  LUT5-8 `LUT4 + MUX2_LUT5/6/7/8` trees: the SMT1 netlist had 15,110
  `MUX2_LUT5/6/7/8` cells and 94,123 LUT1-4 cells; nextpnr's Gowin
  packer then reassembled strict placement clusters and the HeAP strict
  legaliser failed at 83% LUT4 site utilisation (`Unable to find legal
  placement for all cells`).  Rewriting the wide muxes to LUT4
  post-synthesis was tried and still failed the legaliser at 83%
  utilisation, so the flow instead synthesizes LUT4-only.  With
  `-nowidelut`, the logic functions are unchanged and wide mux cells are
  zero (the IRF model alone shrinks from 39.2K to 17.4K LUT4 cells).
* `port/rtl/t1_iob.v` registers the Boot ROM/MMIO read address and
  data (`rd_waddr0_q/1_q`, `rd_data0_q/1_q`) and prefetches the low
  16 bytes in `R_IDLY/R_LDLY` and the high 16 bytes in
  `R_ILOW/R_IGAP0`.  This splits the address adder, Boot ROM/MMIO read
  mux and CPX response mux into separate register-to-register paths
  while preserving the exact CPX response cycle counts (`soc-sim`
  status cyc=8715/PASS 8736 before and after).
* Correctable-error RMW/CAS correctness: `t1_l2mem_axi_ch` now exports
  `data_corr_r2` from the existing `zzecc_sctag_ecc39.dout` SECDED
  correction outputs (aligned with `data_r2`; raw `data_r2`/stored-ECC
  contract unchanged), `t1_axi_mem`/`t1_soc_top` route it to
  `t1_iob.dram_scbuf_data_corr_r2`, and `t1_iob` captures a parallel
  `line_corr_buf`.  Store RMW merge and atomic CAS/SWAP compare/write
  use `line_corr_buf`, while ordinary LOAD/IFILL responses keep the raw
  line plus the CPX error bits.  This prevents a correctable bit error
  in an untouched byte from being merged into a new line with freshly
  computed "clean" ECC, and makes CAS compare corrected data.  In the
  board `ECC_POLICY=ECC_NONE` image `stored_ecc` is constant 0 so the
  corrected path folds to raw data (no extra registers in the board
  netlist); stored-sideband mode uses the correction path and is
  covered by CE RMW/CAS tests in `tb_iob_err`.

Fresh SMT1 Gowin synthesis (`make -C port soc-synth` on the final tree
with R39 Boot ROM/thread-control, TLB16, the AXI BSRAM stub, dcd/IRF/
idct/FRF memory conversions, `-nowidelut` and `--sync-reset`) reports:

| item | count |
|---|---|
| LUT1 / LUT2 / LUT3 / LUT4 | 121 / 8,425 / 32,364 / 32,666 (73,576 total) |
| ALU | 5,809 |
| MUX2_LUT5 / LUT6 / LUT7 / LUT8 | 0 / 0 / 0 / 0 |
| DFF family | 33,206 (8,722 DFF + 2 DFFN + 684 DFFNE + 23,657 DFFRE + 141 DFFSE; 0 DFFCE / 0 DFFPE) |
| RAM16SDP4 | 223 |
| SDPX9B / SPX9 BSRAM | 123 / 0 (123 total of 340) |
| JSON top cells | 116,416 |

Compared with the pre-fix SMT1 synthesis (111,194 LUT1-4 cells +
20,435 wide mux cells, 61,153 FF, 1,951 `RAM16SDP4`, 155 BSRAM), the
final board configuration uses ~34% fewer LUT1-4 cells, ~46% fewer
flip-flops, zero wide-mux cells, 89% fewer distributed-RAM primitives
and 123 BSRAM blocks.  The intermediate memory-conversion pass without
sync-reset mapped 72,717 LUT1-4 / 32,799 DFF / 250 BSRAM; the
sync-reset pass removes the 4,981 DFFCE and 12 DFFPE flops (replacing
them with DFFRE/DFFSE) and halves BSRAM use via the 16 ICD bank
packing.  The final tree adds LUT logic for the R39 838-word Boot
ROM/thread-control plus the FRF 2-bank synchronous-read remap (3 SPX9
-> 4 SDPX9B + 1 BSRAM), the free-running divider reset fix, and the
ECC CE correction plumbing; the board `ECC_NONE` build folds the
corrected-data path to raw data, so DFF count stays 33,206.  The
external UART/GPIO pin support and RX mux add +69 LUTs / +9 ALU and 8
extra IOBs (P15/N16 UART, G15/F15/G16 buttons, T24/R17/L24 PMOD) while
DFF and BSRAM counts remain unchanged.  An SMT4 synthesis was previously
measured over the 138K LUT budget; the board
flow pins `SOC_FPGA_SMT=1` (the real round-36 SMT1 IRF sizing), while
SMT1/SMT4 behavioural regressions remain separate.

### 3.2 Full Gowin synthesis + P&R + bitstream

The initial round-38 P&R used the pre-R39 two-flop wrapper netlist and
reported setup closure at 25 MHz but 100 hold/min violations on the
FRF `regfile` SPX9 `ADB` paths.  The round-38 follow-up replaced the
FRF memory inference with the even/odd `SDPX9B` bank model.  The final
post-R42 board-tree rebuild uses the current tree (including R39 Boot
ROM/thread-control, the free-running divider reset fix, the ECC CE
correction plumbing and the external UART/GPIO board pins; the board
`ECC_NONE` build folds the corrected path to raw data).  It uses the
fresh `make -C port soc-synth` netlist copied to
`/tmp/opencode/r42_pnr/soc_fpga.json` and the exact Makefile
`nextpnr-himbaechel` recipe:

```
nextpnr-himbaechel --device GW5AST-LV138FPG676AC1/I0 \
  --vopt family=GW5AST-138C --vopt disable_gp_clock_routing \
  --json /tmp/opencode/r42_pnr/soc_fpga.json \
  --vopt cst=/home/yanlu/t1/port/fpga/tang_mega_138k.cst \
  --sdc=/home/yanlu/t1/port/fpga/tang_mega_138k.sdc \
  --write /tmp/opencode/r42_pnr/soc_fpga.pnr.json \
  --log /tmp/opencode/r42_pnr/pnr.log --threads 16 \
  --report /tmp/opencode/r42_pnr/soc_fpga.report.json \
  --placer heap --placer-heap-beta 0.5 --placer-heap-no-ctrl-set \
  --freq 50 --timing-allow-fail --router router2 \
  --placer-heap-cell-placement-timeout 130000 --parallel-refine
```

`SOC_FPGA_PNR_FLAGS` in `port/Makefile` carries the same placer/router
flags.  `port/fpga/tang_mega_138k.cst` appends
`CLOCK_LOC "core_clk" BUFG` and `port/fpga/tang_mega_138k.sdc`
constrains `core_clk` to 25 MHz (40 ns); `--freq 50` constrains the
input clock (`clk_IBUF_I_O`) to 50 MHz.

Final post-R42 board-tree P&R results
(`/tmp/opencode/r42_pnr/pnr.out`, exit 0):
* HeAP placer 549.47 s (strict legalisation 322.50 s), parallel
  refinement 251.43 s, Router2 666.49 s (31 iterations) with 0 overused
  arcs, overuse=0, archfail=0, 0 warnings and 0 errors; 1 BUFG used and
  generated clock routed on the global clock spine.
* Packed utilisation (`soc_fpga.report.json`): LUT4 90,309 / 138,240
  (65.3%), ALU 6,194 / 103,680, DFF 33,206 / 138,240, IOB 16 / 324,
  RAM16SDP4 223 / 17,280, BSRAM 123 / 340, MUX2_LUT5/6/7/8 = 0,
  BUFG 1/1.
* Timing analysis after routing:
  * `core_clk` (25 MHz / 40 ns): 35.65 MHz (PASS at 25.00 MHz).
  * `clk_IBUF_I_O` (50 MHz input): 1018.33 MHz (PASS at 50.00 MHz).
  * Hold/min analysis: 0 violations (no min-delay warnings; the previous
    100 FRF `ADB` warnings are eliminated by the `SDPX9B` bank remap).
* Bitstream: `gowin_pack -d GW5AST-138C -o t1_soc.fs
  soc_fpga.pnr.json` (the `make -C port soc-bitstream` recipe), exit 0
  (`/tmp/opencode/r42_bitstream.log`): `t1_soc.fs` is 40,675,585 bytes.
* External UART/GPIO simulation (`make -C port soc-fpga-board-io`,
  `/tmp/opencode/r42_soc_fpga_board_io.log`): one cold boot with
  `UART_BIT_CLKS` overridden to 8 for RTL speed (the synthesized board
  default is 217), GPIO mirror check, external UART banner/prompt
  (`tx_n=12`), an external-RX `status` command echoed and answered with
  `selftest=PASS` + prompt (`tx_n=37`); exit 0,
  `SOC FPGA BOARD IO PASS`.
* Wrapper reset/boot simulation (`make -C port soc-fpga-sim`, behavioral
  core + FPGA module wrappers + on-chip AXI stub, UART bit clocks
  overridden to 8 for RTL speed): exit 0
  (`/tmp/opencode/r42_soc_fpga_sim.log`): cold start + three
  during-boot resets + two post-boot hot resets at different phases/hold
  lengths all passed with `init_done_all` reassertion and complete boot
  PASS after each hot reset; final
  `SOC FPGA TOP PASS: ... final boot LED lit led=110111` at
  528,765,000 ps (TB stimulus clock `#5`; functional/reset check, not a
  board timing simulation).
* Post-synthesis mapped-netlist reset smoke test
  (`make -C port soc-fpga-gl-reset-sim`, log
  `/tmp/opencode/r42_gl_reset.log`): exit 0,
  `GL RESET PASS: mapped netlist cold/hot/repeated reset
  arst_sync0/1+init_done edges=206`.  The test checks mapped
  `arst_sync[0]`, downstream `arst_sync[1]`, `init_done_all`, and
  `core_clk` toggling through cold release plus three hot reset pulses
  at different phases.

## 4. Scope and honest limits

* The board wrapper exposes the Tang Mega 138K Pro Dock pins: `clk`
  50 MHz on P16, reset K16, LEDs R26/J14/L20/M25/N21/N23, external
  UART RX/TX on P15/N16, onboard user buttons G15/F15/G16 as
  `gpio_in[2:0]`, and PMOD0 outputs T24/R17/L24 as `gpio_out[2:0]`
  (mirrors `gpio_in`).  UART TX always drives the external pin; RX uses
  the internal loopback during the boot self-test and switches to the
  external P15 pin after firmware PASS (`pass_seen`).  The board UART
  uses `UART_BIT_CLKS=217`, i.e. 115207 baud at the 25 MHz core clock
  (0.006% from 115200).  AXI memory is still the on-chip 32-line stub,
  not an external DDR controller/PHY.  The bitstream and timing are
  verified at the netlist/bitstream file level; no physical board
  programming or on-board UART console capture was performed here.
* Timing closure is for the 25 MHz generated `core_clk` (50 MHz board
  input divided by 2), not for a 50 MHz SoC clock.  In the final
  post-R42 board-tree rebuild nextpnr reports setup PASS on both clocks
  (`core_clk` 35.65 MHz >= 25 MHz, input 1018.33 MHz >= 50 MHz) and
  0 hold/min violations; this is still a single-corner GW5AST-138C
  nextpnr timing model, not vendor timing signoff or PVT-corner closure.
  The new UART/GPIO pins are constrained in the CST and included in the
  rebuilt bitstream (IOB 16/324).
* `--sync-reset` matches this board SoC's reset-synchronized contract
  and is not a change to the compiled behavioral reset semantics.
  Board `reset_l` must be held low for at least 2 `core_clk` edges
  (>80 ns) to guarantee synchronous assertion.
* Board-level reset acceptance still requires hardware: on the physical
  board validate power-on initialization (cold POR with slow/Vcc ramp),
  external reset button/input on K16 across different assertion/release
  phases relative to P16 CLK, repeated reset pulses at boot and after
  firmware PASS, and confirm GPIO/LED reset release plus UART console
  re-banner after every reset.  The simulation benches cover these
  phases functionally, not board electrical/analog behavior.
* `ECC_POLICY=ECC_NONE` is used for this low-cost bring-up bitstream;
  stored-sideband RAS or controller-native ECC require a real memory
  backend and the corresponding `ECC_POLICY`.
* `FPGA_SYN_NO_SPU` removes the SPU from the FPGA core image; the boot
  firmware uses integer loads/stores/atomics/UART/timer/IRQ only.

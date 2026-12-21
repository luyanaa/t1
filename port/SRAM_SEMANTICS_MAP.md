# SRAM/CAM Wrapper Branch & Semantics Map
Analysis input for TODO 7.2 SRAM/CAM logical-type abstraction. Line references pinned to working tree at capture time (round 17, post-7.1-closeout). Active-symbol analysis reflects the cmp_top_env full-chip build.

## 0. Definitive active preprocessor symbols

**Full-chip simulation build (`cmp-env-build` → `$(BUILD)/cmp_top_env.vvp`, `port/Makefile:1449-1459`)**

Command line (in order): `-DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT -DRTL_L2MEM_DRAM -DRTL_AXI_DRAM` (i.e. `-DRTL_L2MEM_DRAM` twice via `L2MEM_DEF` + `AXI_MEM_DEFS`; `DIMM_DEFS`/`IOBDG_DEFS`/`EXTRA_DEFS` default empty), then `-f core1_rtl.f`, then `-DIVPORT_NO_MON` (placed **after** the core filelist, so effectively does not reach core files per the Makefile's own ordering note).
`core1_rtl.f` +define list (44 symbols): `MODEL_CMP, RTL_FLOP_RPTRS, RTL_CMP, RTL_MEM, RTL_JBI_BUF, RTL_CCX, RTL_DRAM02, RTL_DRAM13, RTL_FPU, RTL_SPARC0, RTL_SCBUF0..3, RTL_SCTAG0..3, RTL_SCDATA0..3, RTL_PADS, RTL_PAD_DDR0..3, RTL_JBI, RTL_PAD_JBUSR, RTL_PAD_JBUSL, RTL_PAD_JBUS_COMMON, RTL_PAD_DBG, RTL_PAD_MISC, RTL_CTU, RTL_PAD_CTU, RTL_EFC, RTL_PAD_EFC, STACK_DIMM, RANK_DIMM, MICRO_ON, INCLUDE_SAS_TASKS, RTL, NO_VERA, FSDB_OFF`. Note `.cmp_env.args` confirms `extradefs=`, `l2mem=-DRTL_L2MEM_DRAM`, `axi_defs=-DRTL_L2MEM_DRAM -DRTL_AXI_DRAM`.

**Active for the SRAM wrappers in the full-chip simulation:**

| Symbol | State |
|---|---|
| `RTL_L2_POR_INIT` | **DEFINED** |
| `RTL_ANY_POR_INIT` | **DEFINED** |
| `RTL_FF_POR_INIT` | **NOT defined** in `cmp_top_env`! `SIM_DEFS` is only used by core-level targets (`Makefile:165,219,243,1136,1178,1218,1340`). |
| `FPGA_SYN` / all `FPGA_SYN_*` | **NOT defined** (sim builds). (Only FPGA synthesis flow `flist_common.DEFAULT_DEFINES` sets these.) |
| `DEFINE_0IN` | **NOT defined** in any current build |
| `INNO_MUXEX` | **NOT defined** in Icarus builds (only Verilator smoke target, `Makefile:178`) |
| `MODELSIM` | NOT defined |
| `DO_MEM_INIT` | NOT defined |

**Core-level simulation builds** (`smoke`, `diag`, `playback`, `cmp_top`, etc.): `-DRTL_FF_POR_INIT` via `SIM_DEFS`, and **no** `RTL_L2_POR_INIT` / `RTL_ANY_POR_INIT`. So `bw_r_frf` has two materially different active behaviors (see frf block); all other wrappers’ active simulation branch is the same except the `RTL_L2_POR_INIT` initial blocks are absent in core-level sims. `bw_r_frf` in the full-chip build has **no** POR clear and returns X on read-during-write; with `RTL_FF_POR_INIT` (core-level) it is zero-initialized and returns 0 on read-during-write.

All `FPGA_SYN*`, `DEFINE_0IN`, `DO_MEM_INIT` branches are dead in simulation; `DEFINE_0IN`/`DO_MEM_INIT` appear dead in every current build. `RTL_FF_POR_INIT` is dead in the full-chip sim; `RTL_L2_POR_INIT`/`RTL_ANY_POR_INIT` dead in core-level sims. `RTL_ANY_POR_INIT` initializes all `*_por0` flops (q=0) in the full-chip build (`swrvr_clib.v:79-96,386-402`), including the control flops in rf32x80, rf32x152b, frf, irf, icd.

---

## Per-wrapper maps

Notation: all line numbers are `design/sys/iop/srams/rtl/<file>`.

### 1. `bw_r_rf16x32.v` — 1R1W 512-bit valid array (128 sets × 4 ways × 1b, packed as `idcv_ary[511:0]`)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_IDCT` (splits array into 16×32b regs, adds FPGA initial clear); active = default `reg [511:0] idcv_ary` (`:138`). `INNO_MUXEX` only gates diagnostic monitor; `DEFINE_0IN` only comments out `$error` in that monitor. No POR macro.
2. **Collision (active):** read data is `vbit`; write merge is an explicit truth table in the SA latch (`:288-295`):
   ```
   always @ (/*AUTOSENSE*/clk or din_d1 or vbit or wr_data)
     begin
       if (clk)
         begin
           vbit_sa <= (~wr_data & vbit |
                        wr_data & {4{din_d1}} & (vbit | 4'bxxxx));
         end
     end
   ```
   `wr_data` (`:268-280`) is `bit_wen_d1[...] & {4{wrreq_d1 & ~rst_all}}` only when read/write share set (`rd_index_d1[6:2] == wr_index_d1[6:2]`), selecting the line slice by `rd_index_d1[1:0]`; else 0. Contract: write always succeeds (`:317-390`); read returns for colliding bit(s): old0/new0→0, old0/new1→**X**, old1/new0→0, old1/new1→1 (i.e. old & new, with 0→1 = X). Read of non-colliding bits returns old array data.
3. **Timing:** inputs (rdreq/wrreq/rd_index/wr_index/bit_wen/din) register on `posedge clk` (`:165-176`, held by `~sehold`); read is combinational from d1 into `vbit` (`:189-235`); `vbit_sa` is a **level-sensitive high-phase latch** `if (clk)` (`:288-295`); array write is on **`negedge clk`** (`:317`). Output gating: `assign dout[3:0] = (~reset_l | ~rdreq_d1) ? 4'b0000 : vbit_sa[3:0];` (`:304`). No-read sets `vbit` to 4'bx (`:231-234`) but dout is masked to 0. `negedge` used for write.
4. **Write enables:** `wr_en` captured, `bit_wen[15:0]` selects 16 bits = 4 lines (`rd/wr_index[1:0]` line) × 4 ways; write address `wr_adr[6:2]` = set. Per-bit conditional writes at `:328-386`.
5. **Reset/POR:** `rst_all = rst_tri_en | ~reset_l` (`:159`) gates write entry and zeroes `wr_data`; `reset_l` also masks `dout` to 0. Array not cleared. No POR init in default branch (FPGA branch has initial clear only).
6. **Parameterization:** Hardcoded 128×4×1; no params/generate.
7. **Interface quirks:** `se,si,so,sehold` mostly inert (`sehold` holds input flops; no scan chain); `rst_tri_en` combined into `rst_all` for writes; two read addresses with mux `rd_adr1_sel ? rd_adr1 : rd_adr2`; `dout` active-high. `FPGA_SYN_IDCT` macro name is shared with `bw_r_idct.v`.

### 2. `bw_r_rf32x108.v` — 32×108 1R1W RF (L2 VUAD)

1. **Branches:** `DEFINE_0IN` → macro instance `rf32x108` (dead); active = behavioral array `inq_ary[31:0]` (`:72`) with nested `RTL_L2_POR_INIT` (**active**, `:73-95`). `INNO_MUXEX/MODELSIM` only diagnostics.
2. **Collision (active):** read block `:286-311`:
   ```
   tmp_dout = inq_ary[rdptr_d1] ;
   for(i=0; i< 108; i=i+4) begin
     if((rdptr_d1 == wrptr_d1)) begin
       // R14: collision returns OLD data, not X ...
       dout[i] =   tmp_dout[i] ; ...
     end else begin
       dout[i+...] = tmp_dout[...] ; ...
     end
   end
   ```
   Both branches are textually identical; contract is **old data** (read samples before write lands). Note both read and write are separate combinational `always` blocks triggered by the same registered inputs, so exact old/new outcome depends on Verilog process ordering if both fire in the same delta — a latent race; the comment/intent (R14) is old-data. No X injection. No-read/reset zeroes dout: `else dout = 108'b0 ;` (`:328`), `else dout = 108'b0 ;` on `~reset_l` (`:333`).
3. **Timing:** all inputs capture on `posedge rclk` (`:243-252`, `sehold` holds all except `rst_tri_en_d1`; `rst_tri_en_d1` is a dummy trigger flop). Array read and write are combinational after capture (blocking); no other edge. Outputs combinational dout. No negedge.
4. **Write enables:** `word_wen[3:0]` × `wr_en_d1 & ~rst_tri_en`. Loop `i=0..107 step 4`: bits `i,i+1,i+2,i+3` select `word_wen_d1[0..3]` — **interleaved mod-4 word lanes**, not contiguous 27-bit words. Write RMW: `temp=inq_ary[wrptr]`, per bit `word_wen_d1[m] ? wrdata_d1[i+m] : temp[i+m]`, `inq_ary[wrptr]=data_in` (`:372-383`).
5. **Reset/POR:** `reset_l` live combinational gate on read (dout=0) and write (`:268,343`); `rst_tri_en` live on write only (reads not gated); no array clear. `RTL_L2_POR_INIT` initial clears `inq_ary` AND pipeline regs `dout, rdptr_d1, wrptr_d1, ren_d1, wr_en_d1, wrdata_d1, word_wen_d1, rst_tri_en_d1` to 0 (`:77-94`).
6. **Parameterization:** none (hardcoded 32×108); no generate.
7. **Interface quirks:** two read addresses `rd_adr1/rd_adr2` muxed by `sel_rdaddr1`; `rst_tri_en_d1` only trigger; `se/si/so` unused/no scan; `dout` zeroed when idle.

### 3. `bw_r_rf16x160.v` — 16×160 1R1W RF (L2 IQ/OQ, FPU inq, SCBUF arrays)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_16x160` (20× `bw_r_rf16x2` helper); default branch nested `DEFINE_0IN` macro `rf16x160` (dead) vs behavioral active; nested `RTL_L2_POR_INIT` (**active**, `:79-101`).
2. **Collision (active):** read block `:583-618`:
   ```
   tmp_dout = inq_ary[rdptr_d1] ;
   ...
   if (rdptr_d1 == wrptr_d1) begin
     // R14: collision returns OLD data, not X ...
     dout[i] = tmp_dout[i] ; ...
   end else begin
     dout[i] = tmp_dout[i] ; ...
   end
   ```
   Again identical branches; intended old-data, same process-ordering race caveat. Collision test is only `rdptr_d1 == wrptr_d1` (not conditioned on `wr_en`; harmless since same data). No X. No read/reset → dout=0 (`:621`).
3. **Timing:** separate clocks: write-side inputs (wrdata, wr_en, word_wen, word_wen_d2, byte_wen, wrptr, rst_tri_en_d1) capture on `posedge wr_clk` (`:117-128`); read-side `ren_d1, rdptr_d1` capture on `posedge rd_clk` (`:300-304`). Array read/write are combinational after capture; `sehold` holds captured fields. No negedge. Output combinational.
4. **Write enables:** `word_wen[3:0]` and `byte_wen[19:0]`; within each byte `j`, bits `i..i+7` use `word_wen_d1[0..3]` repeating (bit offset mod 4), masked by `byte_wen_d1[j]`, `wr_en_d1`, `~rst_tri_en` (`:675-696`). RMW then `inq_ary[wrptr_d1]=data_in`.
5. **Reset/POR:** `reset_l` combinational gate on read (`:565`, else dout=0) and write (`:632`); `rst_tri_en` live on write only; no array clear otherwise. `RTL_L2_POR_INIT` clears `inq_ary` and pipeline/output regs (`dout`, ptrs, ren/wr_en, wrdata, word_wen, byte_wen, rst_tri_en_d1) (`:83-101`).
6. **Parameterization:** none (16×160); no generate.
7. **Interface quirks:** separate `rd_clk`/`wr_clk`; `si_r/si_w/so_r/so_w` scan unused; `sehold` on both capture blocks; `word_wen_d2` captured but unused in active branch (only used by dead FPGA helper); `rst_tri_en` live (not `_d1`).

### 4. `bw_r_rf16x128d.v` — 16×128 1R1W RF with decoded wordlines (L2 miss-buffer)

1. **Branches:** no FPGA branch; nested `RTL_L2_POR_INIT` (**active**, `:56-63`); `INNO_MUXEX/MODELSIM` diagnostics.
2. **Collision (active):** read block `:138-149`:
   ```
   if(rst_tri_en_d1) begin
       dout[127:0] = 128'hFFFF_... ;
   end
   else if ((( wr_en_d1 & ~rst_tri_en ) && (rd_wl_d1 == wr_wl_d1))||
            ((rd_wl_d1 & {16{~rst_tri_en}}) == 16'b0 )) begin
       dout[127:0] = 128'bx ;
   end
   else dout = inq_ary[rdptr_d1];
   ```
   Collision is **X** whenever write-enable and equal decoded wordlines (even if wordline zero/read disabled), or when masked read wordline is all-zero; under registered `rst_tri_en_d1` returns all-1s. No old-data/write-priority. Write still succeeds (combinational write block `:181-220`; `inq_ary[wrptr_d1] = wrdata_d1` when `wr_wl_d1 != 0`, noting invalid nonzero `wr_wl_d1` decodes `wrptr_d1=4'bxxxx` and writes to X index).
3. **Timing:** inputs capture `posedge rclk` (`:78-87`, `sehold` holds all except `rst_tri_en_d1`). Read and write are combinational from d1 (blocking `dout = ...`, `inq_ary[...] = ...`). No negedge. Reset low → `dout = 128'b0` (`:154`).
4. **Write enables:** whole 128b word; enable `wr_en_d1 & ~rst_tri_en` plus one-hot 16-bit `wr_wl` decode (`case(wr_wl_d1)` → `wrptr_d1`, `:183-202`); write guarded by `wr_wl_d1 != 16'b0`.
5. **Reset/POR:** `reset_l` gates read/write and zeroes `dout`; no array clear. `RTL_L2_POR_INIT` clears only `inq_ary[0..15]` (`:60-62`); read pipeline/output not POR-cleared.
6. **Parameterization:** none; no generate.
7. **Interface quirks:** decoded one-hot `rd_wl[15:0]`/`wr_wl[15:0]` (valid one-hot only; zero means no wordline => read X, write ignored); `rst_tri_en_d1` return-all-ones special case; `se/si/so/sehold` mostly inert except capture hold; no scan chain.

### 5. `bw_r_rf32x80.v` — 32×80 dual-port (trap stack / STB data / TLU SCPD)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_32x80` (uses `dp_mux2es`/`dff_s_por0`, simple posedge write + posedge read); default active = `else` (`:273-549`) with **legacy reset-as-clock** blocks.
2. **Collision (active):**
   - Normal read `:528-543`:
     ```
     always @ ( posedge clk ) begin
       if (sehold_rd_en & reset_l) begin
         if (wr_vld & (sehold_wr_adr[4:0] == sehold_rd_adr[4:0]) )
           local_dout[79:0] <= 80'hx;
         else for (j=0;j<NUM_ENTRIES;j=j+1)
           if (sehold_rd_adr[4:0] == j) local_dout[79:0] <= tsa_mem[j];
       end
     end
     ```
   - Legacy `posedge reset_l` block `:475-488` same logic with `rd_en_d1/wr_vld_d1/rd_adr_d1/wr_adr_d1`.
   So same-address read/write → **X** on output; write always succeeds via RMW (`:511-526`): `tsa_mem[...] = (temp & ~write_mask) | (sehold_din & write_mask)`; writes to different address read returns old data.
3. **Timing:** active branch is unusual: control/data are captured by `dp_mux2es`+`dff_s_por0` on `posedge clk` (`:357-400`); normal write and read at `posedge clk` (`:511,528`), `local_dout` cleared asynchronously on `negedge reset_l` (`:470-473`) to `80'h0`; **additional** read/write blocks on `posedge reset_l` (`:475-508`) replay registered controls if `clk` high when reset rises. `rst_tri_en` gates `wr_vld = sehold_wr_en & ~rst_tri_en`, `wr_vld_d1 = wr_en_d1 & ~rst_tri_en`. No negedge clk.
4. **Write enables:** `nib_wr_en[19:0]` expanded 4× per bit to `write_mask[79:0]` (`:424-445`; each bit controls 4 bits, 20×4=80). Also `write_mask_d1` from captured `nib_wr_en_d1`.
5. **Reset/POR:** `negedge reset_l` clears `local_dout` to 0; `posedge reset_l` acts as extra clock edge for read/write; `reset_l` also gates normal read/write (inner condition). Arrays not cleared; no POR macro. `dff_s_por0` control regs get initial 0 under active `RTL_ANY_POR_INIT`.
6. **Parameterization:** `NUM_TPL=6` (unused), `NUM_ENTRIES=32` (used in read loop; write addresses are 5-bit hardcoded). No generate.
7. **Interface quirks:** `sehold` muxes stored vs live signals and is fed back into capture (`sehold ? d1 : live`); `rst_tri_en` gates write only; `si/se/so` unused; collision X independent of write mask; `posedge reset_l` is a genuine behavioral requirement in active branch.

### 6. `bw_r_rf32x152b.v` — 32×152 DFQ

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_32x152` (simple posedge write/read, no reset-to-X, no bypass); active = default (`:86-300`); `DEFINE_0IN/INNO_MUXEX/MODELSIM` diagnostics only.
2. **Collision (active):** read block `:220-248`:
   ```
   if (sehold_rd_en) begin
     if (wr_vld & (sehold_wr_adr[4:0] == sehold_rd_adr[4:0]) )
       local_dout[151:0] <= sehold_din[151:0] ;
     else
       for (j=0;j<NUMENTRIES;j=j+1)
         if (sehold_rd_adr[4:0] == j)
            local_dout[151:0] <= dfq_mem[j] ;
   end
   ```
   Collision **bypasses NEW data** (write-through on read output), deterministic. Write `:214-218`: `if (wr_vld) dfq_mem[sehold_wr_adr] = sehold_din[151:0];`. Reset output to X:
   ```
   always @ ( ~reset_l ) begin
       local_dout[151:0] <= 152'hx_xxxx_...
   end
   ```
   (`:250-254`).
3. **Timing:** inputs captured on `posedge clk` through `dp_mux2es`+`dff_s_por0` (`:144-192`); `sehold` is the mux select (hold = recirculate d1). Write and read (and bypass) at `posedge clk`; no negedge clk. `rst_tri_en` gates write (`wr_vld = sehold_wr_en & ~rst_tri_en & reset_l`). Output registered `local_dout`, combinational dout assign.
4. **Write enables:** full 152b only (`wr_en`/`wr_adr`), no byte/word mask.
5. **Reset/POR:** `wr_vld` gated by `reset_l`; async `always @(~reset_l)` drives `local_dout` to all-X (level-sensitive on reset_l transitions); no array clear/POR. No reset on read-enable (read can update `local_dout` even while reset_l low after reset event). `dff_s_por0` controls get initial 0 under `RTL_ANY_POR_INIT`.
6. **Parameterization:** `NUMENTRIES=32` parameter (declaration and read loop; address ports hardcoded `[4:0]`). No generate.
7. **Interface quirks:** `se/si/so` unused; `sehold` recirculates controls/data; collision new-data bypass; output reset is X (not 0); no read-output hold clear.

### 7. `bw_r_rf32x80` (covered above). Next: `bw_r_cm16x40.v` — 16×40 CAM (L2 miss-buffer CAM)

1. **Branches:** no FPGA branch; `RTL_L2_POR_INIT` (**active**, `:45-53`); `DEFINE_0IN/INNO_MUXEX/MODELSIM` diagnostics only.
2. **Collision (active):**
   - Match: per entry `match_p[i] = ( mb_wen_d1 & adr_w_d1[i] ) ? 1'bx : ( tmp_addr_i[39:8] == key_d1[39:8] ) ;` and similarly `match_idx_p[i]` with `[17:8]` (`:128-222`). A concurrent write to entry i makes that match bit X.
   - Read `:324-347`:
     ```
     if (mb_ren_d1 & rclk & ~rst_tri_en) begin
       if ((mb_wen_d1) && (adr_r_d1 == adr_w_d1) && (adr_r_d1)) begin
         dout = 40'bx ;
       end else begin
         case(adr_r_d1)
           16'b0: dout = 40'hff_ffff_ffff ;
           ... dout = mb_cam_data[k] ...
     ```
     Same non-zero read/write address → **X**; read address 0 (no wordline) → all-1s; read when `rst_tri_en` → all-1s (`:321-323`); `~rst_l` → dout=0 & match=0 (`:318-320,119-122`).
3. **Timing:** all inputs (adr_w, adr_r, din, write_en, read_en, lookup_en, key) capture on `posedge rclk` (`:95-107`; `sehold` holds, except `rst_l_d1`/`rst_tri_en_d1` dummy triggers). CAM lookup and write are combinational from d1 (`:114-304`); read/write access is **gated by `rclk` high** (`mb_ren_d1 & rclk`), matching PH1. No negedge. Outputs combinational `match`/`dout` (no output register).
4. **Write enables:** one-hot 16-bit write wordline `adr_w[15:0]` (0 = no write); writes full 40b. `write_en & ~rst_tri_en & rst_l` effective enable. Invalid nonzero wordline prints error/no write.
5. **Reset/POR:** `rst_l` low clears `match/match_idx` and `dout` (combinational); gates write and read; does not clear `mb_cam_data`. `RTL_L2_POR_INIT` clears `mb_cam_data[0..15]` (`:49-52`).
6. **Parameterization:** none (16×40 hardcoded); no generate.
7. **Interface quirks:** decoded one-hot wordlines; `lookup_en/key` inputs captured posedge (comment says set up to -ve edge but code captures posedge); `rst_tri_en_d1`/`rst_l_d1` only sensitivity triggers; `se/si/so/sehold` unused/inert; `match_idx` compares only key[17:8].

### 8. `bw_r_cm16x40b.v` — 16×40 dual-ported CAM (fill/wb/RDMA tag CAM)

1. **Branches:** no FPGA branch; `RTL_L2_POR_INIT` (**active**, `:52-60`); `DEFINE_0IN` changes lookup sensitivity (active uses `always @(negedge rclk or rst_l)`; dead DEFINE_0IN omits `rst_l`); diagnostics.
2. **Collision (active):** read block `:301-338` identical shape to cm16x40:
     ```
     else if (mb_ren_d1 & rclk & ~rst_tri_en) begin
       if ((mb_wen_d1) && (adr_r_d1 == adr_w_d1) && (adr_r_d1) )
         begin dout = 40'bx ; ... end
       else begin
         case(adr_r_d1)
           16'b0: dout = 40'hff_ffff_ffff ;
           ... mb_cam_data[k] ...
     ```
   Same non-zero addr → X; addr 0 → all-1s; `~rst_l` → 0. **Difference:** CAM lookup compare has **no write-conflict X masking** (`:137-142`: `match_p[i] = ( tmp_addr_i[39:8] == key_d1[39:8] ) ;`).
3. **Timing:** inputs capture `posedge rclk` (`:102-116`, `sehold` holds). **Lookup runs on `negedge rclk`** (`:122-208` when DEFINE_0IN off): `lookup_en_d1 = lookup_en; key_d1 = key;` blocking, computes `match_p/match_idx_p`; `match <= match_p; match_idx <= match_idx_p;` registered on `posedge rclk` (`:104-105`) — so match output is delayed one cycle from lookup. Write/read blocks combinational from d1, read gated by `rclk` high like cm16x40. No negedge array write; write happens combinational after posedge capture.
4. **Write enables:** one-hot `adr_w[15:0]`, full 40b, same as cm16x40 (`:225-240`); `~rst_tri_en & rst_l`.
5. **Reset/POR:** `rst_l` clears `match_p/match_idx_p` asynchronously in negedge/rst_l block (match output clears at next posedge) and gates read/write/dout; no array clear. `RTL_L2_POR_INIT` clears`mb_cam_data` only (`:56-58`).
6. **Parameterization:** none; no generate.
7. **Interface quirks:** `match`/`match_idx` are **registered** outputs (change on posedge, one cycle after negedge lookup); `rst_tri_en` not latched; `se/si/so/sehold` inert; lookup uses negedge while read uses high-phase rclk.

### 9. `bw_r_dcm.v` — 4-panel directory CAM/array (`dcm_panel_pair` ×2, `dcm_panel` ×4)

1. **Branches:** no FPGA branch. `DEFINE_0IN` active=false selects the behavioral write-through branch in the negedge read/write block; active = `:765-811` (`if(wr_en_d & ~rst_tri_en)` write-through included). `DEFINE_0IN` also affects reset in valid logic/diagnostics only. No POR macro.
2. **Collision (active):** single `always @(negedge rclk)` block does read then write-through (`dcm_panel`, `:763-812`):
   ```
   if(rd_en_d & ~rst_tri_en) begin
       rd_data = { addr_array[rw_addr_d], parity[rw_addr_d], valid_bit[rw_addr_d] };
   ...
   if(wr_en_d & ~rst_tri_en ) begin
       // ---- \/ modelling write though behaviour \/-------
       rd_data = { wr_data[32:3], wr_data[1] , wr_data[0] };
       parity[rw_addr_d]  =  wr_data[1] ;
       valid[rw_addr_d]  =  wr_data[0] ;
       addr_array[rw_addr_d] =  wr_data[32:3] ;
   ```
   So simultaneous read+write same set → **new write data** on `rd_data` (write wins via write-through); no X. Write is unconditional if `wr_en_d & ~rst_tri_en` (read optional). `~rst_l`? The CAM/valid always block has latch-like valid update (`:384-754`):
   ```
   if( !rst_l | (rst_warm & ~(rst_tri_en | rst_tri_en_d1)) ) begin
       valid = 64'b0;
   end else if(cam_out) begin
       valid = valid_bit & ~reset_valid;
   end
   // else valid = valid ( implicit latch )
   ```
   `reset_l`/`rst_warm` clear valid bits (not addr/parity arrays). CAM `cam_hit` uses `valid_bit` (registered `valid` from posedge `valid_bit <= valid`, `:372-374`) and gates `cam_out = cam_en_d & ~(rst_tri_en|rst_tri_en_d1)`.
3. **Timing:** inputs `rd_en, wr_en, rw_addr, cam_en, inv_mask` register on `posedge rclk` (`:356-365`, sehold holds); `rst_warm` registered in pair `:224-227`; `valid_bit` registered posedge. **Array read/write/CAM-compute lags on `negedge rclk`** (`:763`), while CAM match/valid logic is combinational/latch (`:384`) on posedge-captured inputs. `rd_data` holds its last negedge value otherwise (no output register beyond itself); no reset of `rd_data`.
4. **Write enables:** per-panel 1-bit `wr_en[3:0]`; `wr_data[32:0]` word = `{addr<39:10>, addr<8>, parity, valid}`; full 30b addr + 1b parity + 1b valid per entry, 64 entries. No byte mask.
5. **Reset/POR:** `rst_l`/`rst_warm` (per pair `rst_l_0/1`, `rst_warm_0/1`) clear only `valid` array (`valid=64'b0`, combinational/latch); `rst_tri_en` blocks CAM and read/write; arrays not cleared, no POR init. `arst`/POR none.
6. **Parameterization:** none (64 entries, 30b addr, 4 panels/2 pairs hardcoded); no generate.
7. **Interface quirks:** 4 panels × (32b `rd_data`, 32b `row_hit` OR of pairs, `inv_mask[7:0]` per panel, `rd_en[3:0]`, `wr_en[3:0]`, `rw_addr[5:0]`×4, `wr_data[32:0]`×4); `se/si` unused on pair (`so` unconnected); `rst_tri_en_d1` dummy trigger; write-through semantics; `valid` updated as latch with `~rst_l`/`rst_warm` asynchronous clear and `reset_valid` invalidation on CAM hit; `rst_warm_d` registered.

### 10. `bw_r_tlb.v` — parameterized CAM + RAM TLB (64 entries default; allocate/demap/replacement)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_TLB` with `FPGA_SYN_8TLB/16TLB/32TLB` selecting `TLB_ENTRIES` 8/16/32/64 macros and instantiating `bw_r_tlb_tag_ram`/`bw_r_tlb_data_ram` (dead in sim, used only FPGA); active = default module `:946-1895` with hardcoded `[63:0]` arrays. No POR macro.
2. **Collision (active):**
   - Tag/data RAM write + read in one `always @(negedge clk)` (`:1373-1422`), writes fired by `((rw_index_vld & rw_wdline[j]) | (~rw_index_vld & tlb_entry_replace_d2[j])) & wr_vld_tmp & ~rw_disable`. When `~rst_tri_en`: write array (`tte_tag_ram[j] <= ...; tte_data_ram[j] <= ...; tlb_entry_used[j]<=...;`) and write-through `rd_tte_tag <= wr_tte_tag; rd_tte_data <= wr_tte_data;`. When `rst_tri_en`: "INNO - read wins" writes old array snapshot to `rd_tte_*` (no array write). Separate read loop later in same block `if (rw_wdline[m] & (rd_tag|rd_data) & ~rw_disable)` assigns `rd_tte_tag/data <=` old array values; both nonblocking to same regs → if simultaneous read+write, read (old) assignment is later and wins on outputs, array gets new data (NBAs land after). So same-cycle read+write → read outputs **old data**, array updated new; with `rst_tri_en=1` write is suppressed and read old is returned.
   - CAM multi-hit/zero-hit: `if (cam_vld & ~rw_disable) ... if (sat==1) read hit data; else begin for k if(cam_hit[k]) tte_data_ram[k] <= 43'bx; rd_tte_data <= 43'bx; end` (`:1424-1457`). So non-unique match (0 or >1) returns all-X on data **and corrupts every hit entry's data RAM to X**.
   - Valid vector: `tlb_entry_vld` write-or-clear at negedge (`:1626-1640`): write dominates (`wr_tte_tag[V]`), else autodemap clears if `wr_vld`, non-auto demap or `sync_reset = ~rst_soft_l & ~rst_tri_en` clears. Async reset: `always @(async_reset)` with `async_reset = ~arst_l` clears all `tlb_entry_vld` (also fires on arst_l rise) (`:1644-1650`).
3. **Timing:** inputs capture `posedge clk` with `hold` mux (`:1304-1335`); `va_tag_plus` and output pipeline `pgnum_g/cache_*_g` posedge (`:1659-1702`); `tlb_rd_tte_*` registered posedge (`:1484-1488`); main TLB read/write/valid/used/CAM-update on **`negedge clk`** (`:1373,1501,1626`); CAM mismatch/hit combinational (`:1519-1594`); `rst_tri_en_lat` is a level latch `always @(clk) rst_tri_en_lat = rst_tri_en;` (`:1340-1341`); `cam_vld = cam_vld_tmp & ~rst_tri_en_lat`, `demap_other/wr_vld` use live `~rst_tri_en`, `rw_disable = ~arst_l | rst_tri_en`.
4. **Write enables:** indexed write via `rw_index[5:0]` + `rw_index_vld`, or algorithmically via `tlb_entry_replace_d2` priority encoder; `wr_vld` gates; writes both 59b tag and 43b data; `tlb_entry_used` set on cam hit; replacement `used = used & vld`, priority encoder `tlb_entry_replace_d1/d2` (`:1852-1878`).
5. **Reset/POR:** `arst_l` asynchronous clears `tlb_entry_vld` (via `async_reset` sensitivity), also included in `rw_disable`; `rst_soft_l` (sync via `sync_reset`) clears valid at negedge; arrays `tte_tag_ram`/`tte_data_ram` and `tlb_entry_locked/used` are not reset by reset_l (lock/used cleared by logic/autodemap); no POR init. `arst_l` comment says unused but is used.
6. **Parameterization:** default branch hardcoded 64 entries (`tte_tag_ram[63:0]`, index `[5:0]`, valid `[63:0]`), no params/generate; `TLB_ENTRIES`/`TLB_INDEX_WIDTH` only in dead FPGA branch.
7. **Interface quirks:** CAM+allocate+demap+replacement logic is integral, not a plain RAM wrapper: outputs `tlb_rd_tte_tag/data`, `tlb_pgnum` (registered) + `tlb_pgnum_crit` (same-cycle), `tlb_cam_hit`, `cache_way_hit/cache_hit`; `hold` scan hold; `rst_tri_en` latched/live mix; `se/si/so/adj` unused; multi-hit destructive X; write-through; `tlb_entry_locked` blocking + valid/used mixed assignments; `rst_soft_l` software invalidation; `tlb_bypass_va/bypass` muxing.

### 11. `bw_r_icd.v` — I$ data array (4096×34? 4 ways × 16B lines)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_ICD` (16-bank split, `FPGA_SYN_ALTERA` sub-branches) dead; default active = `:408-942` with nested `DEFINE_0IN` macro `ic_data` (dead) vs behavioral `icdata_ary[4095:0]` (active). No POR macro.
2. **Collision (active):** read block `:627-660`:
   ```
   if (rdreq_f) begin
     if (wrreq_f) // rd-wr contention
       begin
         fetdata_f = 136'bx;
         topdata_f = 136'bx;
       end
     else begin
       fetdata_f[33:0] = icdata_ary[{index_f,2'b00}]; ...
       topdata_f[...] = icdata_ary[{top_index,2'b00}]; ...
     end
   end else begin
     fetdata_f = 136'b0;
     topdata_f = 136'b0;
   end
   ```
   **Any** simultaneous `rdreq_f & wrreq_f` (no address compare) → all-X on both 136b read buses. No-read → 0. Write still succeeds at negedge (`:698-712`).
3. **Timing:** inputs capture `posedge clk` under `~sehold` (`rdreq_f, wrreq_f, index_f, wrway_f, worden_f` `:543-553`), write data `wrdata_f` via `dffe_s_por0` enabled `~sehold` (`:578-582`); read combinational from array; SA latch transparent when **`~clk`**: `always @(clk or fetdata_f or topdata_f) if (~clk) fetdata_sa <= fetdata_f;` (`:664-671`); output registers `fetdata_s1/topdata_s1 <= fetdata_sa` every `posedge clk` (`:555-556`, not held by sehold); array write on **`negedge clk`** (`:698-712`). Scan `rst_tri_en` gates write only.
4. **Write enables:** `worden_f[3:0]` (4 words of 34b? data layout) + 2-bit `wrway_f` (way), writes `wr_index0..3 = {index_f[11:4], word[1:0], wrway_f}` each `icdata_ary` 34b word; 136b write data split four 34b words (note word/way indexing: `wrdata_f[135:102]` for word0 ... `[33:0]` for word3, reversed order).
5. **Reset/POR:** `reset_l` is **not** used for the data array or control reset — only as async reset (`posedge efc_spc_fuse_clk1 or negedge reset_l`) for redundancy registers `red*` (`:826-940`). No array clear/POR init. `rst_tri_en` gates array write; read unaffected.
6. **Parameterization:** none (4096×34 hardcoded; 4 ways); no generate.
7. **Interface quirks:** dual fetch/top outputs (136b each, `top_index={index_f[11:3],1'b1}`), BIST data mux (`ifq_icd_data_sel_*`), redundancy fuse ports (`fuse_icd_*` 4×4 ids, `icd_fuse_repair_value/en`), `adj` unused, `so` undriven (no scan chain modeled), `se/si` only to `wrdata_reg` scan pins with no si/so; `rst_tri_en` write-only; output register always updates even during sehold.

### 12. `bw_r_dcd.v` — D$ data array (8KB, 4-way, 128 sets × 144b incl parity)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_DCD` (posedge read `temp_wXa_reg <= wX[raddr_e]`, negedge simple write) dead; active = default (`:124-299,315-630`) with nested `DEFINE_0IN` macro `dc_data` (dead) vs behavioral `w0..w3 [127:0]` (active). No POR macro.
2. **Collision (active):** no explicit collision clause. Read `always @(negedge clk)` (`:315-327`) captures `temp_wXa_reg <= wX[i]` when `rw_wdline[i] & dcache_rvld_m`; write `always @(negedge clk)` (`:571-632`) does RMW blocking `wX[j] = (temp_wX & way_mask_inv) | (dcache_wdata_m & way_mask)`. Same-set simultaneous read/write depends on always-block scheduling (read NBA captures old or new array depending order) — **no X, no deterministic bypass**; inherent race. Output gated: `assign temp_wXa = dcache_rvld_m ? temp_wXa_reg : 144'b0;` (`:331-334`).
3. **Timing:** all inputs staged on `posedge clk` (`:212-242`, `sehold` holds); `rw_wdline` one-hot generated combinationally while `clk` high (`always @(clk or ... ) if (clk) ...` `:285-297`); read and write both on **`negedge clk`**; way read mux (`:342-345`) and parity select (`:422-425`) combinational from `dcache_rwaddr_m`; W-stage registers (`:439-456`) posedge. `rst_tri_en` gates write via `dcache_wvld_m = wvld_m & ~rst_tri_en` (read unaffected).
4. **Write enables:** 4-way `dcache_wr_rway_m[3:0]` × 16 byte enables `byte_wr_enable[15:0]` expanded in `way_mask[143:0]` (`:560-566`): each byte enable fans to 8 data bits plus its parity bit (last 16 bits map parity per byte); RMW per way.
5. **Reset/POR:** no `reset_l` port at all; `arst_l` declared but unused (comment says redundancy); fuse ports `fuse_dcd_*`, `dcd_fuse_*`, `efc_spc_fuse_clk1` declared but unused in file. No array clear/POR. Output zero when no read via `dcache_rvld_m` gate.
6. **Parameterization:** none (128×144×4); no generate.
7. **Interface quirks:** `arst_l`/fuse/D-CAM ports are stubs; `dcd_fuse_repair_value/en` outputs undriven; parity XOR check outputs and way-select output mux (`dcache_rd_sel_way_wb`, alt/BIST read path `dcache_alt_*`); `dcache_alt_data_w0_m` bypass mux; `sehold` holds input flops; `se/si/so` unused.

### 13. `bw_r_idct.v` — I$/D$ tag (512×33, four 33b way segments) / SPU MAMEM (1RW)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_IDCT` (array module `bw_r_idct_array`, initial with `DO_MEM_INIT` readmem) dead; default active = `:174-415` with nested `DEFINE_0IN` macro `l1_tag` (dead) vs behavioral `ictag_ary[511:0]` (active). No POR macro.
2. **Collision (active):** read `:284-307`:
   ```
   if (rdreq_y & reset_l) begin
     if (wrreq_y) begin
       rdtag_bl_y = {132{1'bx}};
     end else begin
       rdtag_bl_y[32:0] = ictag_ary[{index_y,2'b00}]; ...
     end
   end else begin
     rdtag_bl_y = {132{1'bx}};
   end
   ```
   **Any** simultaneous `rdreq_y & wrreq_y` → all-X (no address compare). No read → `rdtag_bl_y` X, but output holds because SA latch only updates when `rdreq_y & ~clk & reset_l` (`:311-317`). Write always succeeds if `wrreq_y & reset_l & ~rst_tri_en` (`:338-351`).
3. **Timing:** inputs `rdreq_x, wrreq_x, index_x, dec_wrway_x` capture on `posedge clk` under `~sehold` (`:260-269`; `index_x = index_sel_x ? index1_x : index0_x`); read combinational; SA latch transparent when **`~clk`** and `rdreq_y & reset_l`; array write on **`negedge clk`**; outputs `rdtag_w0..3_y = rdtag_sa_y` combinational (held between reads). Reset_l gates read latch and write; no array reset.
4. **Write enables:** `dec_wrway_x[3:0]` → registered `dec_wrway_y`, ANDed with `wrreq_y & reset_l & ~rst_tri_en`; per-way 33b write at address `{index_y,way}` using `wrtag_wX_y` (132b input split, data not flopped, same-cycle Y).
5. **Reset/POR:** `reset_l` gates read req/latch and write (`we = wrreq_y & reset_l & ~rst_tri_en`; in active write if condition same); no array clear/POR init. `rst_tri_en` gates write; no reset of output (holds stale).
6. **Parameterization:** none (512×33×4 hardcoded); no generate.
7. **Interface quirks:** `adj[3:0]` unused; `se/si/so/sehold` (sehold only holds input flops; no scan chain); outputs held when no read; all-X on any concurrent read+write; `DO_MEM_INIT` path dead.

### 14. `bw_r_irf.v` — integer register file (3R/2W, 4 threads × 32 / windowed)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_IRF` (with `FPGA_SYN_1THREAD` sub-branch and non-1thread `bw_r_irf_register` instances, `FPGA_SYN_SAVE_BRAM`, `FPGA_SYN_ALTERA` in helper) dead in sim; active = `else` at `:2133-2630` (flat arrays `active_window[127:0], locals[255:0], evens[127:0], odds[127:0], globals[127:0]` all 72b). No POR macro.
2. **Collision (active):**
   - Read ports 1/2/3/3h (`:2323-2405`): latch-style `always @ (clk)`:
     ```
     if (clk) irf_byp_rs1_data_d <= {72{1'bx}};
     else begin
       if (ifu_exu_ren1_d) begin
         if (thr_rs1[4:0] == 5'b0) irf_byp_rs1_data_d <= {72{1'b0}};
         else begin
           if ((ecl_irf_wen_w && (thr_rs1 == thr_rd_w)) ||
               (ecl_irf_wen_w2 && (thr_rs1 == thr_rd_w2))) begin
             irf_byp_rs1_data_d <= {72{1'bx}};  // rw conflict gives x
           end else begin
             irf_byp_rs1_data_d <= active_window[thr_rs1[6:0]];
           end
         end
       end else begin
         irf_byp_rs1_data_d <= {72{1'bx}};
       end
     end
     ```
     Any read of the destination register being written (either port, same thread+reg key) → **X**, regardless of whether address would coincide beyond compare; r0 read forced 0; read-disabled/clk-high → X. Outputs are active-low (`irf_byp_*_d_l = ~irf_byp_*_d`, so 0→all-1s, X stays X).
   - Write ports (`:2412-2440`): on `negedge clk`, capture into `_neg` staging. If both write enables and same `thr_rd_w == thr_rd_w2`, stages X for w1, disables w2. Otherwise each port with `wen & (reg != 0)` stages data/addr/enable. Array update on `posedge clk` (`:2503-2510`) with `if (active_win_thr_rd_w_neg_wr_en & (~rst_tri_en | ~rst_tri_en_neg)) active_window[thr_rd_w_neg] = ...;`. So two-port same-dest collision writes **X**; write to r0 dropped; simultaneous read/write → read **X**.
   - Window swap logic (`:2512-2625`) saves/restores globals/locals/evens/odds between active_window and backing arrays using blocking assignments at posedge; back-to-back swap same thread writes X to both active and backing; `kill_restore_w` suppresses restore.
3. **Timing:** `clk = rclk & reset_l` (`:2258`) — **reset_l gates the clock** (no edges when reset_l low). Read ports are level-sensitive on `clk` (`always @(clk) if(clk) X else ...`), i.e., transparent when clock low, X when clock high; write capture on `negedge clk`; array write and all control/window logic on `posedge clk`; input control flops via `dff_s_por0` at posedge. `sehold` muxes input control then holds regs. No read output register other than the latch-like read always blocks; window control pipeline `_m`→`_w` posedge.
4. **Write enables:** two full 72b write ports (`ecl_irf_wen_w`, `ecl_irf_wen_w2`) with per-port destination `{tid,reg}`; no per-bit mask; write enable qualified `thr_rd_w[4:0] != 0`; window save/restore loops over 8 entries each for globals/locals/evens/odds.
5. **Reset/POR:** `reset_l` only ANDed into `clk` (`:2258`); arrays not cleared; no POR init. Read outputs gated by clock state and read enable, not directly reset_l (when reset_l low clk=0 so latches transparent and can read array with ren? read control flops also clocked by clk=0 no edges; so stale d values). r0 behavior handled by read check and write-address check (comment says R0 init moved to env).
6. **Parameterization:** none; hardcoded 128/256 arrays, 72b, 4 threads; no generate.
7. **Interface quirks:** 3 read ports + `rs3h` (half), 2 write ports, huge window-management/swap interface (`rml_irf_*`), active-low read data outputs, `sehold` control hold, `rst_tri_en` gates writes/swaps only (`wr_en = ... & (~rst_tri_en | ~rst_tri_en_neg)`), `se/si/so` unused (dff_s_por0 scan pins not chained: `.si(),.so()`), `reset_l` as clock gate.

### 15. `bw_r_frf.v` — floating-point register file (256×39b pairs = 128×78b; 1R1W even/odd halves)

1. **Branches:** `FPGA_SYN`→`FPGA_SYN_FRF` (with `FPGA_SYN_1THREAD` arrays 32×39 high/low, else 128×39) dead in sim; default array `regfile[255:0]` 39b. `RTL_FF_POR_INIT` nested inside both: **in active full-chip env build this is NOT defined**, so array is not initially cleared and read logic uses `ifdef` else path; in core-level builds (`SIM_DEFS`) it IS defined, adding initial clear and `f_def_bit` X-to-0 + read-during-write returns 0.
2. **Collision (active):**
   - Full-chip branch (`RTL_FF_POR_INIT` undefined, `:173-183`):
     ```
     assign read_data[77:0] = (~ren_d1)?             78'b0: 
                              (wen_d1[1]|wen_d1[0])? {78{1'bx}}:
                                 {regfile[regfile_index_high],regfile[regfile_index_low]};
     ```
     Read-during-write (any address; `wen` blocks read globally) → **all-X**; write is **suppressed** when `ren_d1` high (`:204-209`: `if (wen_d1[0] & ~ren_d1 & ~rst_tri_en_negedge) regfile[...] <= ...`). So read wins/return X, write blocked.
   - If `RTL_FF_POR_INIT` defined (`:146-172`): same gates but `read_data` returns 78'b0 when `wen_s` (write during read → 0, not X), and input controls X-def'd to 0; same write suppression `~ren_d1`.
3. **Timing:** all inputs go through `dff_s_por0` at `posedge rclk` (`:136-143`, `real_se = se & ~sehold`, `sehold` muxes inputs); read is combinational from captured `ren_d1/wen_d1/addr_d1`; output `frf_dp_data` registered in `dff_s_por0` at **next `posedge rclk`** (`:186-190`) → 1-cycle latency; write at `posedge rclk` using `wen_d1` and `addr_d1`. `rst_tri_en_negedge` sampled on `negedge rclk` (`:212-215`) and gates write. No other negedge.
4. **Write enables:** two 39b halves enabled by `ctl_frf_wen[1]` (high/odd? `regfile_index_high = {addr_d1,1'b1}`) and `ctl_frf_wen[0]` (`low = {addr_d1,1'b0}`), each writes its 39b half; no finer byte enable. Address `ctl_frf_addr[6:0]` + half bit gives 256 entries.
5. **Reset/POR:** **no `reset_l` port.** `rst_tri_en` sampled negedge gates writes. Under full-chip build no initial state (all X until written). Under `RTL_FF_POR_INIT` (core-level sim only) array cleared to 0 and `f_def_bit` converts X reads to 0. `dff_s_por0` regs get initial 0 under `RTL_ANY_POR_INIT` (full-chip) / scan. No hardware reset of array.
6. **Parameterization:** none; geometry via branches (default 256×39; FPGA 1thread 32×39); no generate. `FRF_RD_HI/LO` macros select address bits in FPGA branch; default uses `regfile_index_high/low` = `{addr_d1,1}`/`{addr_d1,0}`.
7. **Interface quirks:** no reset port; separate even/odd half write enables with single 7-bit address; `sehold` muxes all inputs and suppresses real_se; `rst_tri_en` captured at negedge (one-half-cycle delayed); read-during-write behavior depends on `RTL_FF_POR_INIT`; `so` scan chain only from read/write data flops; comment says 78b (64 data+14 ECC) stored as 2×39b.

### 16. `bw_r_l2t.v` — L2 tag array (six subbanks, 2 ways each, 1024×28b per way = 12 ways)

1. **Branches:** no FPGA branch; active default throughout. `RTL_L2_POR_INIT` (**active**) at two sites: subbank array `:751-762` and subbank registered outputs `:730-742`. `INNO_MUXEX/MODELSIM` diagnostics only.
2. **Collision (active):** in `bw_r_l2t_subbank` read block (`:909-957`):
   ```
   if( rden_d1) begin
     if( wren_d1 ) begin
       temp_tag_way0 = 28'bx ;
       temp_tag_way1 = 28'bx ;
     end else begin
       temp_tag_way0 = way0[index_d1] ;
       temp_tag_way1 = way1[index_d1] ;
     end
   end else begin
     temp_tag_way0 = 0;
     temp_tag_way1 = 0;
   end
   ```
   Any read while write present (`wren_d1 = (bist_wr_en|wr_en)`, regardless of way/address) → **all-X** on both tag read outputs. Write block at **`negedge rclk`** (`:962-994`):
   ```
   if( wren_d1 & ~rst_tri_en) begin
     temp_tag_way0 = 0; temp_tag_way1 = 0;
     case(way_d1)
       2'b01 : way0[index_d1] = ~wd_b_l;
       2'b10 : way1[index_d1] = ~wd_b_l;
       default: ;
     endcase
   end
   ```
   Stored tag is inverted (`wrdata0_d1_l` captured inverted; written `~wd_b_l`, read-out raw = true tag). Read outputs `temp_tag_way*` registered on posedge into `tag_way0/1`; way-select compare `lkuptag == temp_tag_way[27:1]` gated by `rden_d1` and then registered (`wayselect0/1 <= temp_wayselect` at posedge, `:903-904,888-893`); read output tag/wayselect is zero when no read.
3. **Timing:** inputs `index/bist_index,way/bist_way,wren_d1,rden_d1` capture on **`posedge rclk`** with `sehold` (`:874-885`), BIST mux (`bist_wr_en|bist_rd_en`); write data `wrdata0/1_d1_l` capture posedge (`:121-123`, inverted, `~sehold`); array write on **`negedge rclk`**; read combinational from `index_d1/rden_d1` into `temp_tag_way*`; tag/wayselect outputs registered on **`posedge rclk`** (`:888-893`); compare/output pipeline adds another cycle (outputs correspond to prior posedge). `rst_tri_en` gates write only, but read sees `wren_d1` so yields X during scan writes.
4. **Write enables:** per-subbank 2-bit way select (`way_d1`: `2'b01` way0, `2'b10` way1; other encodings no write); 28b full word, no mask; 12 ways across 6 subbank instances; BIST write data path (`bist_wr_en ? {bist_wrdata0[3:0], {3{bist_wrdata0[7:0]}}} : wrdata0`).
5. **Reset/POR:** no `reset_l` port. `arst_l` is async reset for redundancy registers only (`:799-836`, `always @(posedge fclk1 or arst_l)` clears `rid_subbank*_reg*`; used in subbank); does not touch tag arrays. Tag arrays and registered outputs/wayselect only cleared by `RTL_L2_POR_INIT` (`:730-742,751-762`). No hardware array reset.
6. **Parameterization:** none (fixed 1023:0 × 28b × 2 ways/subbank, 6 subbanks); no generate (six explicit instances `subbank01..ab`).
7. **Interface quirks:** 12-way parallel outputs `tag_way0..11` (28b) + way select compare `way_sel/way_sel_1[11:0]`; BIST inputs (`bist_index, bist_rd_en, bist_way, bist_wr_en, bist_wrdata0/1`); fuse/redundancy ports (`fuse_l2t_*`, `efc_sctag_fuse_clk1`, `l2t_fuse_repair_*`, `arst_l`); `wr_en_subbank` tied directly to `fuse_l2t_wren` for all subbanks (no per-bank gating in this RTL); read enable `rd_en` output-zero gating; `sehold`; `se/si/so` mostly unused (`si/sout` unconnected); tag stored inverted.

### 17. `bw_r_l2d_32k.v` + `bw_r_l2d.v` — L2 data 2-way array (1024×156b per way) with fused wrapper

1. **Branches:** `bw_r_l2d_32k`: `FPGA_SYN`→`FPGA_SYN_RED` only changes whether second fuse always block clears `m_red_reg*` (`:401-414`); active = default. Nested `DEFINE_0IN` macro `l2data_axis` (dead) vs behavioral active; `RTL_L2_POR_INIT` (**active**, `:78-86`) clears `way0_decc`/`way1_decc`. `bw_r_l2d.v`: no ifdefs; purely structural wrapper instantiating `bw_r_l2d_rep_bot`, `bw_r_l2d_rep_top`, and two `bw_r_l2d_32k` (`mem_0`, `mem_1`) with `mem_0.decc_out` → `mem_1.decc_read_in` wired-OR chain, and `so`/`si` chained via implicit `scan_out_0`.
2. **Collision (active):** array access is single-ported by `wr_en_d1` (`:246-305`, no simultaneous read/write branch); if `~wr_en_d1` read `decc_out_tmp = way_sel_d1[0] ? way0_decc[set_d1] : way1_decc[set_d1];`; if `wr_en_d1` write RMW (`tmp_decc_out` old selected way; merge each 39b word by `word_en_d1[0..3]`; then `if (way_sel_d1[0]) way0_decc[set_d1] = reg_decc_in; if (way_sel_d1[1]) way1_decc[set_d1] = reg_decc_in;`) and `decc_out_tmp = 156'b0;` (store data **not** reflected on read output). Output mux (`:319-321`):
   ```
   assign decc_out[155:0] = (acc_en_d1 & ~wr_en_d1) ? 156'bX : (keep_rd_out) ? 
               (decc_out_d1[155:0] | decc_read_in[155:0]) : 
               (decc_out_tmp[155:0] | decc_read_in[155:0]);
   ```
   So during an active read cycle `decc_out` is all-X; read data is returned through `keep_rd_out`/`decc_out_d1` pipeline next cycle ORed with neighbor's `decc_read_in` (inverted bus chain via wrapper). During write/no-access output is `decc_out_tmp(0) | decc_read_in`. `mem_write_disable` forces `col_offset = 0` → no access → output 0/decc_read_in; `stop_1_cyc` kills `col_offset` for one cycle after col_offset&way_sel. `keep_rd_out` holds read for extra cycle.
3. **Timing:** all controls/data capture on `posedge rclk` (`:140-155`): `col_offset_d1, way_sel_d1, set_d1, word_en_d1, wr_en_d1, decc_in_d1 <= ~decc_in_l, decc_out_d1 <= decc_out_tmp`; `keep_rd_out/stop_1_cyc` posedge (`:115-124`); `sehold` muxes inputs at `:128-131`. Read/write array access is **combinational from d1** after posedge (blocking assignments in always `:225-312`); outputs combinational assign with `decc_out_d1` pipeline and wired-OR; `acc_en_d1 = col_offset_d1 & (|way_sel_d1)`. No negedge clk. Fuse logic uses asynchronous/busy `always @(arst_l or fuse_clk1 ...)` and `always @(arst_l or fuse_clk2 ...)` with level conditions `if (arst_l && fuse_clk1)`/`if (fuse_clk2)`, not posedge/negedge edges (latches/comb on fuse clocks). `arst_l` only resets fuse `m_red_reg*`.
4. **Write enables:** `word_en_l[3:0]` (input active-low; inverted to `word_en_sehold`) selects 4×39b groups of 156b (`[155:117]` word3, `[116:78]` word2, `[77:39]` word1, `[38:0]` word0); `way_sel_l[1:0]` (active-low, decoded per instance; wrapper passes only bits `[9:8]` to `mem_0`, `[11:10]` to `mem_1` — lower bits of 12-bit `way_sel` unused by these two instances) selects `way0` and/or `way1`; `wr_en_l` active-low; `set_l[9:0]` active-low index; `decc_in_l[155:0]` active-low inverted data; `col_offset_l` active-low. Write (`:271-303`) RMW merge of selected 39b words.
5. **Reset/POR:** no `reset_l` port at all. `arst_l` resets only fuse redundancy registers (`m_red_reg*` in both fuse blocks, `always @(arst_l or ...) if(!arst_l) ...`); `s_red_reg*` are loaded from `m_red_reg*` on `fuse_clk2`; `l2d_fuse_data_out = s_red_reg5[8]`. Data arrays and `decc_out_d1/keep_rd_out/stop_1_cyc` are not reset. `RTL_L2_POR_INIT` clears only `way0_decc`/`way1_decc[0..1023]` to 0 (`:80-85`), not pipeline/output regs.
6. **Parameterization:** none (1024×156×2 fixed; 10-bit set, 4-bit word); no generate. `bw_r_l2d` hardcodes 2 instances, `way_sel_l[9:8]/[11:10]` slices.
7. **Interface quirks:** active-low ports on `bw_r_l2d_32k` (`word_en_l, way_sel_l, set_l, col_offset_l, wr_en_l, decc_in_l`) while wrapper `bw_r_l2d` presents positive-polarity `word_en/way_sel/set/col_offset/wr_en/decc_in` and `rep_bot` inverts them (and `rep_top` re-inverts for sibling direction); `mem_write_disable`; ESB/fuse ports `fuse_l2d_*`, `fuse_clk1/2`, `fuse_read_data_in`, `l2d_fuse_data_out`; `decc_read_in` wired-OR input chain; `sehold`; `se/si/so` scan unmodeled (`so` undriven in `l2d_32k`; `si` only to mem0 via implicit `scan_out_0`); `way_sel_l` 12-bit wrapper bus with only pair slices used; output X during active read and keep_rd_out cycle behavior; no reset.

---

## Synthesis: logical primitive families

Grouping by **(timing shape × collision semantics × port structure)** gives these minimal logical families. “Unique” = needs its own primitive unless the abstraction is willing to take behavior-specific quirks as parameters.

| Family | Members | Why they group | Distinct primitive? |
|---|---|---|---|
| **F1: Pos-edge-captured control + combinational-access RF, old-data collision, masked write, reset_l gate+zero-dout, L2-POR clear** | `bw_r_rf32x108`, `bw_r_rf16x160` | Same structure: registers capture all controls on posedge (`160` uses separate rd/wr clocks), array read/write combinational in same cycle, collision copies `tmp_dout` (old data), `reset_l` gates read/write/zeroes dout, `RTL_L2_POR_INIT` clears array+pipeline regs, word/byte mask interleaved mod 4. | One parameterized primitive (width, clocks, mask mode, dual-read-addr option). `bw_r_rf16x128d` is close but has decoded wordlines and **collision X** + all-ones scan read; can be a second collision/address mode of F1, or F1b. |
| **F2: Pos-edge registered array with write-through-new collision + async reset-to-X output** | `bw_r_rf32x152b` | posedge input capture (`sehold` mux), posedge read/write, same-address bypass new data via `sehold_din`, `always @(~reset_l)` sets output X, no mask. | Parameterized masked-array variant could absorb F2 only with bypass/reset-X options; otherwise own primitive. |
| **F3: Single-port masked-RMW array with X-on-same-address collision** | `bw_r_rf32x80` (posedge; `posedge reset_l` legacy blocks; negedge reset clears output) | Masked RMW write, read returns **X** on same read/write address, reset clears output (active branch also has reset-as-clock behavior). | Own timing/collision variant; share masked-RMW engine with F4/F7 if timing/collision parameterized. |
| **F4: Neg-edge masked-RMW array, no collision clause (implementation race) / no reset** | `bw_r_dcd` | Read/write at negedge, byte mask (parity bit replicated per byte), output 0 when `!rvld`, no `reset_l`, `arst_l`/fuse unused. | Own primitive (negade RMW + parity/way/BIST port structure); collision behavior is simply the race, very sensitive. |
| **F5: Posedge-captured CAM/RAM with combinational access, collision-X** | `bw_r_cm16x40`, `bw_r_cm16x40b` | Registered inputs, CAM compare combinational, read/write combinational; read-X on same non-zero addr; decoded `adr[15:0]`; reset_l clears output/match; POR clears array. `40b` adds negedge lookup + posedge-registered match (timing parameter) and removes write-X masking in match. | One CAM primitive with lookup-phase parameter + match-registration option; `40b` could be a configuration. |
| **F6: Directory CAM/panel with write-through-new data + valid-clear latch** | `bw_r_dcm` | Posedge input capture, **negedge** read/write, read+write same set → new write data via write-through (no X), valid-bit latch reset by `rst_l`/`rst_warm` and invalidated on CAM hit, `inv_mask`, 4-panel/pair wrapper. | Own primitive (write-through + valid-latch semantics + negative-edge access unique). |
| **F7: L1 cache array with combinational read, low-phase SA latch, negedge write, any rd+wr→X** | `bw_r_idct`, `bw_r_icd` | Posedge capture controls, combinational array read, `~clk` transparent SA latch, negedge write; any simultaneous `rdreq & wrreq` (no address compare) → all-X; no-read behavior; `rst_tri_en` write gate. `idct`: `reset_l` gates read/write, held output, 4-way write enables. `icd`: `reset_l` only fuses, output register stage, BIST/2 read buses. | One family primitive with options (output register vs hold, reset_l gating vs fuse-only, 4-way segments vs words); `icd`’s reset_l-not-gating and extra output register/BIST are non-trivial option deltas. |
| **F8: Valid-bit write-priority array with AND/merge-X collision** | `bw_r_rf16x32` | Posedge input capture, high-phase latch, negedge write; read returns old&new with 0→1 = **X**; 16-bit line×way write enables; reset_l masks output/write; no array reset. | Unique primitive (collision semantics unlike any other: write-priority with 0→1 X, not all-X and not old-data). |
| **F9: L2 multi-way tag array** | `bw_r_l2t` | Negedge write, posedge-registered read outputs, write data stored inverted, read-during-write X, BIST/fuse ports, `RTL_L2_POR_INIT` clears array+outputs, no reset_l. | Unique primitive (12-way parallel/compare ports, BIST/fuse, inverted storage, negedge write). |
| **F10: L2 data 2-way masked-RMW array with pipeline/wired-OR output** | `bw_r_l2d_32k` (+ `bw_r_l2d`, `rep_bot/top`) | Pos-edge capture + combinational RMW access after capture, active read outputs X (2-cycle keep/output OR), active-low port polarity, fuse registers with `arst_l`, POR clears array only, no reset_l. | Unique primitive; wrapper is structural. |
| **F11: Windowed integer register file** | `bw_r_irf` | Negedge write capture + posedge array write, **clk-low level read latches** (clk = rclk & reset_l), explicit read-during-write X, 2-write same-dest X, window swap arrays, active-low outputs, reset gates clock. | Unique primitive (not a simple SRAM; must preserve window/swap and latch semantics). |
| **F12: Floating-point half-word register file with RTL_FF_POR_INIT split** | `bw_r_frf` | Posedge input + posedge output (1-cycle), combinational read, even/odd 39b write halves, read-priority (read X/0, write suppressed on `ren`), `rst_tri_en` negedge sample, no reset_l; behavior differs when `RTL_FF_POR_INIT` on/off (`X` vs `0`, array init). | Unique primitive unless willing to parameterize `RTL_FF_POR_INIT` behavior; flag as high-risk. |
| **F13: Store TLB CAM + data RAM + replacement/demap** | `bw_r_tlb` | Posedge capture, negedge access, write-through/read-old + `rst_tri_en` read-wins, CAM multi-hit destructive X to array, `arst_l` async valid clear, `rst_soft_l` sync valid clear, replacement encoder/used bits. | Unique (or decomposes into CAM array + allocator logic; not a plain wrapper). |

**Minimal count if strictly behavior-neutral:** ~10–12 logical primitives (F1+rf128d variant, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12, F13). If allowed parameterization of edge/phase and collision policy, F1/F2/F3/F4/F5/F7 can share a common “behavioral array” primitive with a **collision-policy enum** and **edge/phase option**, reducing to roughly **7 core primitives** (combinational-access RF; masked-RMW sync array; CAM/TCAM directory; L1 tag/data with SA latch; valid-bit merge array; L2 tag/data/tag-array variants; IRF/FRF/TLB as special register/CAM structures). However, the strict grouping above is safer for bit-exact equivalence.

### Behavior-neutral conversion hazards (non-trivial flags)

1. **`negedge` array access cannot map to ordinary posedge SRAM primitives** in: `bw_r_rf16x32` (write negedge), `bw_r_idct` (write negedge, clock-low read latch), `bw_r_icd` (write negedge, clock-low SA latch), `bw_r_l2t` (write negedge, read/registered output posedge), `bw_r_dcm` (read+write negedge), `bw_r_tlb` (write/read/valid/CAM update negedge), `bw_r_dcd` (read+write negedge), `bw_r_irf` (negedge capture, posedge array write, level-sensitive clock-low read). Any “sync SRAM” primitive would change cycle timing/collision outcomes.
2. **Collision X semantics are implementation-sensitive / race-prone:**
   - `bw_r_rf32x108` and `bw_r_rf16x160` claim old-data but the read and write are separate combinational `always` blocks triggered by the same register update; process order can yield new data in some simulators. The abstraction must either reproduce Icarus ordering or the wrappers need a deterministic collision model; the R14 comments deliberately changed X to old-data based on one observed race resolution.
   - `bw_r_dcd`: same-set read (nonblocking) and write (blocking) at negedge in separate always blocks — outcome is a Verilog scheduler race, not a specified contract.
   - `bw_r_tlb`: write-through and read old data compete in one negedge block via nonblocking assignments; last assignment wins deterministically in same block, but order dependence on `rst_tri_en` branches is subtle.
   - `bw_r_rf16x32`/`bw_r_rf16x128d`/`bw_r_cm16x40*`/`bw_r_rf32x80`/`bw_r_idct`/`bw_r_icd`/`bw_r_l2t` all inject **X** by design (address-dependent or any rd+wr); a primitive that returns old/new/0 will diverge on first collision unless X injection is explicit.
3. **Special legacy/reset-as-clock/edge constructs** that do not fit standard resets: `bw_r_rf32x80` active branch has `always @(posedge reset_l)` copies of read/write (and `negedge reset_l` output clear); `bw_r_re16x32` `rst_all = rst_tri_en | ~reset_l`; `bw_r_irf` `clk = rclk & reset_l`; `bw_r_rf32x152b` `always @(~reset_l)` output-to-X; `bw_r_frf` has no reset port; `bw_r_idct`/`bw_r_icd` `~clk` level latches; `bw_r_dcm` valid is a combinational latch with asynchronous `rst_l`/`rst_warm` clear; `bw_r_l2d_32k` output OR/wired-OR chain and `X` on active read; `bw_r_tlb` `always @(clk) rst_tri_en_lat = rst_tri_en` level latch and `always @(async_reset)` clearing valid on both reset edges; `bw_r_l2d_32k` fuse logic uses level-sensitive fuse clocks (`always @(arst_l or fuse_clk1 ...)`).
4. **Compile-time POR macros change behavior, not just initialization**: `bw_r_frf` full-chip build has `RTL_FF_POR_INIT` **off** (read-during-write = 78'bx, array X) vs core-level sims **on** (read-during-write = 0, array zero, `f_def_bit` X→0). Any conversion must choose/support these two behaviors. `RTL_ANY_POR_INIT` in full-chip sim initializes `*_por0` control flops in rf32x80, rf32x152b, frf, irf, icd to 0 (affects first-cycle control state). `RTL_L2_POR_INIT` initializes arrays/pipelines in 8 wrappers; removing it changes power-up X propagation (bench currently relies on it for L2).
5. **Port-structure quirks the abstraction interface must carry or explicitly drop (with impact):** decoded one-hot wordlines (`rf16x128d`, `cm16x40*`); active-low busts (`l2d_32k`), active-low data outputs (`irf`); two-clock domains (`rf16x160` rd_clk/wr_clk); multiple read addresses/ports (`rf16x32`, `rf32x108`); non-contiguous mask mapping (word lanes mod 4 in rf32x108/160; byte×(8+parity) in dcd; nibble×4 in rf32x80); BIST muxes (`l2t`, `icd`, `dcd`, `idcm` via alt addr); fuse/redundancy ports (`l2t`, `icd`, `dcd` stubs, `l2d`, `tlb` none); scan/sehold (`rf32x108/160/128d`, `rf32x80/152b`, `irf`, `tlb`, `icd/dcd/l2t/l2d_32k` mostly inert); `rst_tri_en` polarity/gating differs per wrapper (write-only, read+write, registered vs live, changes read data to all-1s in rf16x128d/cm16x40, changes read to write-through old in tlb, etc.); L2 `way_sel` slices ignored in `l2d`; `tlb`/`irf`/`l2d_32k`/`dcm` expose behavior beyond storage (allocation/windows/fuse/write-through) that any “logical type” abstraction must either keep as wrapper logic or carry as primitive options.
*End of semantics map.*

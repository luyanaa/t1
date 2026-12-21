# Golden collision truth for the T1 SRAM wrappers

Recorded from unmodified `design/sys/iop/srams/rtl/bw_r_*.v` with Icarus Verilog
12.0, `-g2005 -DRTL_L2_POR_INIT`.  Goldens are in `port/tb/t1mem/golden/`.
All observations below are for this harness's exact stimulus sequence.  No
wrapper was modified.

The seven older benches (`rf32x108`, `rf16x160`, `rf16x128d`, `rf32x80`,
`rf32x152b`, `cm16x40`, `cm16x40b`) are compiled with the active full-chip
defines `-DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT`.  In the current tree all seven
`bw_r_*.v` wrapper files are thin top modules instantiating `t1mem_*_core.v`,
so `run_golden.sh` adds the matching core file to every one of those compile
lines (`rf32x80`/`rf32x152b` also compile `swrvr_clib.v`/`swrvr_dlib.v`).  The
goldens for the seven older benches are unchanged.  All ten are deterministic
across two consecutive runs (diff-clean).

The three new benches added this round (`rf16x32`, `idct`, `icd`) also compile
with `-DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT`; `icd` additionally compiles
`design/sys/iop/common/rtl/swrvr_clib.v` + `swrvr_dlib.v` (for
`dffe_s_por0`/`mux3ds`) and uses `-I design/sys/iop/include` for its `ifu.h`
include.  `idct` and `rf16x32` are standalone behavioral wrappers (not yet thin
cores).  Their goldens are recorded from the unmodified RTL.

## How the collision matrix is driven

`M00..M31` is the 5-bit pattern index printed in `extra=%b`:

| bit | meaning in the read/collision cycle relative to the write cycle |
|-----|------------------------------------------------------------------|
| 4 | `0` = read address `A` (same), `1` = read address `B` (different) |
| 3 | `0` = write address `A` (same), `1` = write address `B` (different) |
| 2 | `0` = `wr_en` off, `1` = `wr_en` on |
| 1 | `0` = write data same (`D2`), `1` = write data changed (`D3`) |
| 0 | `0` = `read_en` off, `1` = `read_en` on |

Addresses: `A=3`, `B=7` (for `rf16x128d`, one-hot wordlines `A=16'h0008`,
`B=16'h0020`).  Each matrix case runs independently:

1. preload `A=D1`, `B=PB`;
2. quiet cycle;
3. write cycle `W`: write `A=D2` (`rd` quiet, `read_en=0`);
4. collision/read cycle `R`: apply the `Mxx` knobs. At the start of `R`, array
   `A` holds `D2` and array `B` holds `PB`; the incoming `R` write data is `D3`
   when bit 1 is set, otherwise `D2`.

Therefore in `Mxx`:

- for address `A`, "OLD" = `D2`, "NEW" = `D3` (only distinguishable when bit1=1);
- for address `B`, "OLD" = `PB`, "NEW" = `D2` or `D3`.

Data constants: `D1=123456789...`, `D2=23456789a...`, `D3=3456789ab...`,
`PB=456789abc...` (repeated to the wrapper width; exact widths are in the
goldens).

## bw_r_rf32x108

Observed matrix classes:

- **`ren` visibly 0 (bit0=0)** -> `dout=0`.  With `reset_l=1` and `ren_d1=0`,
  the read always block's `else dout = 0` branch runs when the block triggers
  (and the write cycle's setup already left it zero).
  - `@14 M00 dout=000000000000000000000000000 extra=00000`
- **`ren=1`, write off (bit2=0)** -> plain array read (`D2` if reading `A`,
  `PB` if reading `B`).
  - `@19 M01 dout=23456789a23456789a23456789a extra=00001`
- **`ren=1`, write on, same address `A`**:
  - same write data (`D2`): reads `D2` (old and new are equal).
    - `@39 M05 dout=23456789a23456789a23456789a extra=00101`
  - changed write data (`D3`): Icarus returns **NEW `D3`**.
    - `@49 M07 dout=3456789ab3456789ab3456789ab extra=00111`
- **write to `B`, read `A`** -> reads `A=D2` regardless of write enable/data.
- **read `B` and write `B`**:
  - write data unchanged (`M29`): returns **OLD `PB`** (read runs before write).
    - `@159 M29 dout=456789abc456789abc456789abc extra=11101`
  - write data changed (`M31`): returns **NEW `D3`** (write runs before read).
    - `@169 M31 dout=3456789ab3456789ab3456789ab extra=11111`
    (This differs from `rf16x160`, whose `M31` stays `PB`.)

Directed fresh/idle collision evidence:

- Fresh-address collision, both pointers move `B->A` while write data does not
  change: **OLD `D1`** is returned, even though the write lands in the array
  (`F01_ARRAY_A` shows `D2` after the cycle).
  - `@173 F01_FRESH_BOTH dout=123456789123456789123456789 extra=00000000`
  - `@174 F01_ARRAY_A dout=23456789a23456789a23456789a extra=00000000`
- Write pointer changes into `A` while read `A` is already active: **OLD `D1`**.
  - `@178 F02_WRPTR_INTO_A dout=123456789123456789123456789 extra=00000000`
- Read pointer only changes to an address whose write already landed in the
  previous cycle (write process is not retriggered): returns **NEW `D2`**.
  - `@181 F03_RDPTR_ONLY dout=23456789a23456789a23456789a extra=00000000`
- wrdata-only change while read `A` is already active: dout **stale-holds OLD
  `D1`** because the read sensitivity list excludes `wrdata_d1`/`inq_ary`; the
  write does land (read-back after retriggering the read shows `D2`).
  - `@183 HOLD0_D1 dout=123456789123456789123456789 extra=00000000`
  - `@184 HOLD1_WRDATA_ONLY dout=123456789123456789123456789 extra=00000000`
  - `@185 HOLD1_READ_OFF dout=000000000000000000000000000 extra=00000000`
  - `@186 HOLD2_READ_BACK dout=23456789a23456789a23456789a extra=00000000`
- Idle after a read: deasserting `read_en` **zeroes** `dout`.
  - `@205 IDLE_LAST_READ dout=21476d8ba21476d8ba21476d8ba extra=00000000`
  - `@206 IDLE_1 dout=000000000000000000000000000 extra=00000000`

## bw_r_rf16x160

`wr_clk`/`rd_clk` are separate nets driven from the same bench clock.

Observed matrix classes:

- **`ren=0` (bit0=0)** -> read branch does nothing when `reset_l=1`; `dout`
  **stale-holds** the previous value (NOT zero).  First matrix entry holds the
  value from the last basic read of `B`; later entries hold the prior result.
  - `@12 M00 dout=456789ab456789ab456789ab456789ab456789ab extra=00000`
- **`ren=1`, write off** -> array read (`D2` for `A`, `PB` for `B`).
  - `@17 M01 dout=2345678923456789234567892345678923456789 extra=00001`
- **`ren=1`, write on, same address `A`**:
  - same data (`M05`): `D2`.
    - `@37 M05 dout=2345678923456789234567892345678923456789 extra=00101`
  - changed data (`M07`): **OLD `D2`** (contrast with `rf32x108` `M07`, which
    returned `D3` NEW).
    - `@47 M07 dout=2345678923456789234567892345678923456789 extra=00111`
- **write to `B`, read `A`** -> `A=D2`.
- **read `B` and write `B`**:
  - `M29` (same data) -> **OLD `PB`**.
    - `@157 M29 dout=456789ab456789ab456789ab456789ab456789ab extra=11101`
  - `M31` (changed data `D3`) -> still **OLD `PB`**.
    - `@167 M31 dout=456789ab456789ab456789ab456789ab456789ab extra=11111`

Directed evidence:

- Fresh-address collision returns **OLD `D1`**, while the write lands (next
  cycle array `A` reads `D2`).
  - `@171 F01_FRESH_BOTH dout=1234567812345678123456781234567812345678 extra=00000000`
  - `@172 F01_ARRAY_A dout=2345678923456789234567892345678923456789 extra=00000000`
- Write pointer changes into `A` while read `A` active: **OLD `D1`**.
  - `@176 F02_WRPTR_INTO_A dout=1234567812345678123456781234567812345678 extra=00000000`
- Read pointer only changes to an already-written address (write process not
  retriggered): **NEW `D2`**.
  - `@179 F03_RDPTR_ONLY dout=2345678923456789234567892345678923456789 extra=00000000`
- wrdata-only change with read active: **stale-holds OLD `D1`**, array updated
  to `D2`; dropping `read_en` also holds `D1` (no zeroing when idle).
  - `@181 HOLD0_D1 dout=1234567812345678123456781234567812345678 extra=00000000`
  - `@182 HOLD1_WRDATA_ONLY dout=1234567812345678123456781234567812345678 extra=00000000`
  - `@183 HOLD1_READ_OFF dout=1234567812345678123456781234567812345678 extra=00000000`
  - `@184 HOLD2_READ_BACK dout=2345678923456789234567892345678923456789 extra=00000000`
- Idle after a read holds the last value across idle cycles.
  - `@207 IDLE_LAST_READ dout=0365472903654729036547290365472923546798 extra=00000000`
  - `@208 IDLE_1 dout=0365472903654729036547290365472923546798 extra=00000000`

## bw_r_rf16x128d

Decoded one-hot wordlines.  Read always block sets `dout=X` when
`(wr_en_d1 & ~rst_tri_en) & (rd_wl_d1 == wr_wl_d1)` or when the masked read
wordline is zero; otherwise it copies `inq_ary[rdptr_d1]`.  If `ren_d1=0` while
`reset_l=1`, the read block does nothing and `dout` holds.

Observed matrix classes:

- **`ren=0`** -> stale-hold previous value (`PB` on `M00`).
  - `@12 M00 dout=456789ab456789ab456789ab456789ab extra=00000`
- **`ren=1`, write off** -> array read (`D2` for `A`, `PB` for `B`).
  - `@17 M01 dout=23456789234567892345678923456789 extra=00001`
- **`ren=1`, write on, same decoded wordline** (`M05`, `M07`, `M29`, `M31`)
  -> **X** (deterministic collision rule, independent of data):
  - `@37 M05 dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00101`
  - `@47 M07 dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00111`
  - `@157 M29 dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=11101`
  - `@167 M31 dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=11111`
- **write to `B`, read `A`** -> `A=D2`; **read `B` with write off** -> `PB`.

Directed/special evidence:

- Fresh-address collision: **X**; write does land (`F01_ARRAY_A` = `D2`).
  - `@171 F01_FRESH_BOTH dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00000000`
  - `@172 F01_ARRAY_A dout=23456789234567892345678923456789 extra=00000000`
- Write wordline changes into `A` with read `A` active: **X**.
  - `@176 F02_WRPTR_INTO_A dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00000000`
- Read wordline only changes into an already-written `A`, write still enabled
  and same wordline: collision rule still fires -> **X**.
  - `@179 F03_RDPTR_ONLY dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00000000`
- wrdata-only change while colliding read is active: `HOLD0` is already X due
  the collision rule, and `HOLD1` stale-holds X because the read sensitivity
  excludes `wrdata_d1`; disabling write and retriggering read shows `D2`.
  - `@181 HOLD0_D1 dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00000000`
  - `@182 HOLD1_WRDATA_ONLY dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00000000`
  - `@183 HOLD1_READ_OFF dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00000000`
  - `@184 HOLD2_READ_BACK dout=23456789234567892345678923456789 extra=00000000`
- Zero read wordline -> **X**.
  - `@197 ZERO_RD_WL dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00000000`
- Read and write same wordline, both enabled -> **X**.
  - `@199 COLL_READ_WRITE dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx extra=00000000`
- `rst_tri_en=1` captured in `rst_tri_en_d1` -> **all-ones `FFFF...`**; the
  concurrent write is suppressed (`TRI_REL_RD_B` still returns original `PB`).
  - `@201 TRI_RD_AND_WR dout=ffffffffffffffffffffffffffffffff extra=00000000`
  - `@202 TRI_STAY_HIGH dout=ffffffffffffffffffffffffffffffff extra=00000000`
  - `@203 TRI_REL_RD_B dout=456789ab456789ab456789ab456789ab extra=00000000`
- Zero write wordline does nothing; read of `A` unchanged.
  - `@206 ZERO_WR_WL_RD_A dout=23456789234567892345678923456789 extra=00000000`
- Idle after read holds the last value across idle cycles.
  - `@207 IDLE_LAST_READ dout=23456789234567892345678923456789 extra=00000000`
  - `@208 IDLE_1 dout=23456789234567892345678923456789 extra=00000000`

## Other coverage in the goldens (brief)

- **Reset low**: all three zero `dout` while `reset_l=0`
  (`RST_LO_ACTIVE`/`RST_LO_BEFORE_RELEASE` are all-zero) and suppress writes:
  after release, `RST_REL_RD_B` still shows the pre-reset `PB` value for all
  three.
- **rf32x108 masks** (`word_wen` interleaved mod-4 bit lanes):
  - `@200 MASK_WEN_0101 dout=036547298036547298036547298 extra=00000000`
  - `@202 MASK_WEN_1010 dout=21476d8ba21476d8ba21476d8ba extra=00000000`
  - `@204 MASK_WEN_0000` leaves the array unchanged.
- **rf16x160 masks** (`word_wen[3:0]` x `byte_wen[19:0]`):
  - `@198 MASK_W0101_FF dout=0365472903654729036547290365472903654729 extra=00000000`
  - `@200 MASK_B00005 dout=036547290365472903654729036547290356479a extra=00000000`
  - `@202 MASK_COMB_1010_0000F dout=0365472903654729036547290365472923546798 extra=00000000`
  - both `MASK_ZERO_WEN` and `MASK_ZERO_BYTE` leave the array unchanged.

## Verdict on the oracle priors

1. **"rf32x108 returns NEW when address regs change"** — **partly incorrect /
   order-dependent.**  In the directed fresh-address collisions where the write
   data does not change in the colliding cycle, Icarus returns **OLD**:
   `F01_FRESH_BOTH` = `D1`, `F02_WRPTR_INTO_A` = `D1`.  It returns **NEW** when
   the cross-triggering data change is present (`M07`/`M31` = `D3`) or when the
   read pointer moves to an address whose write already landed and the write
   block is not retriggered (`F03_RDPTR_ONLY` = `D2`).
2. **"rf32x108 OLD/stale when only wrdata changes"** — **confirmed** for the
   read-already-active case: `HOLD1_WRDATA_ONLY` = `D1` (stale), and the array
   actually becomes `D2` (`HOLD2_READ_BACK`).  Note a single-cycle collision
   that also turns `ren` on (`M07`) shows `D3`, not stale `D2`.
3. **"rf16x160 NEW for fresh-address collision"** — **corrected: OLD.**  Both
   `F01_FRESH_BOTH` and `F02_WRPTR_INTO_A` return `D1`; the write is visible
   only on the following read (`F01_ARRAY_A` = `D2`).  Same-address
   `ren`+data-change collision `M07` also returns `D2` OLD, and `B/B` `M31`
   returns `PB` OLD.
4. **"rf16x160 OLD/X for ren/rdptr-only change"** — **refined.**  With read
   active, if only `ren`/`rdptr` retrigger (write block not retriggered) the
   read sees the already-written array value: `F03_RDPTR_ONLY` = `D2` (NEW
   relative to pre-write `D1`).  Simultaneous `ren`+wrdata retrigger gives OLD
   (`M07`), and idle `ren=0` stale-holds rather than zeroing.  No X is produced
   by this wrapper in these cases.
5. **rf16x128d** — all same-wordline read+write with `wr_en` produce **X**,
   zero read wordline produces **X**, `rst_tri_en_d1` produces all-ones, and
   idle/`ren=0` stale-holds, as expected from its RTL.

`collisions_observed` counts directed/matrix cases where read and write are
both enabled on the same address: 6 for `rf32x108`/`rf16x160` (2 matrix + F01 +
F02 + F03 + HOLD1) and 7 for `rf16x128d` (same plus `COLL_READ_WRITE`).

## bw_r_rf32x80

Nibble mask `nib_wr_en[19:0]` (bit `k` expands to data bits `[4k+3:4k]`);
same-address read while writing gives **X** on `dout`; `negedge reset_l`
clears `local_dout=0`; `posedge reset_l` while `clk` is high replays the
registered `d1` controls as an extra clock edge.

Matrix classes (`M00..M31`, same index meanings as above):

- **`ren=0` (bit0=0)** -> read blocks do nothing and `dout` **stale-holds**
  the prior value (unlike `rf32x108`, not zero).  `M00` holds the last basic
  read (`PB`), later read-off cases hold the previous matrix result.
  - `@12 M00 dout=45454545454545454545 extra=00000`
  - `@22 M02 dout=23232323232323232323 extra=00010`
- **`ren=1`, write off (bit2=0)** -> array read (`D2` for `A`, `PB` for `B`).
  - `@17 M01 dout=23232323232323232323 extra=00001`
  - `@97 M17 dout=45454545454545454545 extra=10001`
- **`ren=1`, write on, same address `A`** -> **X**, independent of whether
  the write data changed (deterministic collision rule).
  - `@37 M05 dout=xxxxxxxxxxxxxxxxxxxx extra=00101`
  - `@47 M07 dout=xxxxxxxxxxxxxxxxxxxx extra=00111`
- **`ren=1`, write on, read/write same address `B`** -> **X** too.
  - `@157 M29 dout=xxxxxxxxxxxxxxxxxxxx extra=11101`
  - `@167 M31 dout=xxxxxxxxxxxxxxxxxxxx extra=11111`
- Note `M06`/`M08`/`M30` are read-off cases and show X only because they
  stale-hold the X produced by the preceding read-on collision (`M05`/`M07`/
  `M29`), e.g. `@42 M06 dout=xxxxxxxxxxxxxxxxxxxx extra=00110`.
- **write to `B`, read `A`** -> returns `A=D2`; **read `B` write off** -> `PB`.

Directed/special evidence:

- Fresh-address collision `B->A`, both pointers moving in the same cycle:
  **X**, and the write lands (`F01_ARRAY_A` = `D2`).
  - `@171 F01_FRESH_BOTH dout=xxxxxxxxxxxxxxxxxxxx extra=00000000`
  - `@172 F01_ARRAY_A dout=23232323232323232323 extra=00000000`
- Write address moves into `A` while read `A` is active: **X**.
  - `@176 F02_WRPTR_INTO_A dout=xxxxxxxxxxxxxxxxxxxx extra=00000000`
- Read address moves to `A` while write `A` is still enabled: collision rule
  still fires -> **X**.
  - `@179 F03_RDPTR_ONLY dout=xxxxxxxxxxxxxxxxxxxx extra=00000000`
- wrdata-only change while colliding read/write active: already **X**;
  dropping read holds X stale; disabling write and retriggering read shows
  the landed `D2`.
  - `@181 HOLD0_D1 dout=xxxxxxxxxxxxxxxxxxxx extra=00000000`
  - `@182 HOLD1_WRDATA_ONLY dout=xxxxxxxxxxxxxxxxxxxx extra=00000000`
  - `@183 HOLD1_READ_OFF dout=xxxxxxxxxxxxxxxxxxxx extra=00000000`
  - `@184 HOLD2_READ_BACK dout=23232323232323232323 extra=00000000`
- Non-colliding simultaneous read `B` + write `A` (`A=D2`): read returns `PB`
  and a later read of `A` returns `D2`.
  - `@187 SIMUL_RD_B_WR_A dout=45454545454545454545 extra=00000000`
  - `@189 SIMUL_RD_A_NEW dout=23232323232323232323 extra=00000000`
- Reset low: `negedge reset_l` clears output to 0 immediately and normal
  read/write are gated; the low-write is suppressed (`RST_REL_RD_A` still `D1`,
  `RST_REL_RD_B` still `PB`).
  - `@192 RST_LO_ACTIVE dout=00000000000000000000 extra=00000000`
  - `@193 RST_LO_BEFORE_RELEASE dout=00000000000000000000 extra=00000000`
  - `@194 RST_REL_RD_B dout=45454545454545454545 extra=00000000`
  - `@195 RST_REL_RD_A dout=12121212121212121212 extra=00000000`
- Nibble masks (write `D2` with `20'h55555` over `D1`; then `D3` with
  `20'hAAAAA`; then single-bit top/low nibbles; then zero):
  - `@198 MASK_55555 dout=13131313131313131313 extra=00000000`
  - `@200 MASK_AAAAA dout=33333333333333333333 extra=00000000`
  - `@202 MASK_BIT19 dout=23333333333333333333 extra=00000000`
  - `@204 MASK_BIT0  dout=23333333333333333332 extra=00000000`
  - `@206 MASK_ZERO dout=23333333333333333332 extra=00000000` (unchanged)
- `sehold=1` recirculates captured read controls: changing live `rd_adr` to `B`
  keeps reading `A`; releasing reads `B`.
  - `@210 SEHOLD_RD_HOLD dout=12121212121212121212 extra=00000000`
  - `@211 SEHOLD_RD_REL_B dout=45454545454545454545 extra=00000000`
- **posedge `reset_l` replay (legacy reset-as-clock)**:
  - `negedge reset_l` clears `dout` to 0, and while `clk` is held high with
    `reset_l` low it stays 0.
    - `@215 REPLAY_RST_LOW_CLEAR dout=00000000000000000000`
    - `@215 REPLAY_RST_LOW_CLK_HI dout=00000000000000000000`
  - Raising `reset_l` while `clk` is high replays the captured `d1` read
    (`rd_en_d1=1, rd_adr_d1=A`) with no clock edge: `dout` repopulates
    `A=D1`.
    - `@215 REPLAY_RD_POSEDGE_RST dout=12121212121212121212 extra=00000000`
  - Captured write replayed by `posedge reset_l` (clk high) writes the array:
    local_dout stayed 0, and the next normal read of `A` returns `D2`.
    - `@217 REPLAY_WR_POSEDGE_RST dout=00000000000000000000`
    - `@219 REPLAY_WR_READBACK_A dout=23232323232323232323`
  - Captured read+write collision replayed by `posedge reset_l`: output **X**,
    and the replayed write lands (`A=D3` on next read).
    - `@219 REPLAY_COLL_POSEDGE_RST dout=xxxxxxxxxxxxxxxxxxxx`
    - `@221 REPLAY_COLL_ARRAY_A dout=34343434343434343434`
- Idle after a read **holds** the last read value (no zeroing).
  - `@222 IDLE_LAST_READ dout=34343434343434343434`
  - `@223 IDLE_1 dout=34343434343434343434`

RTL note: the active branch also has an early plain-read `always @(posedge clk)`
(`:252-257`) driving `local_dout` alongside the later collision-X read block
(`:528-543`).  Under Icarus the later block wins on a collision (X observed);
this duplicate driver is not called out in the semantics map but does not
change the recorded outcome.

`collisions_observed=7` (2 matrix same-address + F01 + F02 + F03 + HOLD1 +
REPLAY_COLL).

## bw_r_rf32x152b

Full-word writes only; same-address collision **bypasses NEW data** (write-
through on the read output); async `always @(~reset_l)` drives `local_dout` to
**all-X** (not 0).  The `@(~reset_l)` event fires on **both** reset edges.

Reset evidence:

- Asserting `reset_l=0` immediately drives output X; releasing `reset_l=1`
  fires the same block again and leaves output X until a read.
  - `@1 RESET_LOW_EDGE dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx`
  - `@2 RESET_LO dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx`
  - `@2 RESET_HI_EDGE dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx`
  - `@3 RESET_HI dout=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx`
- Basic writes `A=D1`, `B=PB` while output is X; reads return them.
  - `@6 BASIC_RD_A dout=1212...12` (`{19{8'h12}}`)
  - `@7 BASIC_RD_B dout=4545...45` (`{19{8'h45}}`)

Matrix classes:

- **`ren=0`** -> read block does nothing; `dout` **stale-holds** prior value.
  - `@12 M00 dout=45454545454545454545454545454545454545 extra=00000`
  - `@22 M02 dout=23232323232323232323232323232323232323 extra=00010`
- **`ren=1`, write off** -> array read (`D2` for `A`, `PB` for `B`).
  - `@17 M01 dout=23232323232323232323232323232323232323 extra=00001`
  - `@97 M17 dout=45454545454545454545454545454545454545 extra=10001`
- **`ren=1`, write on, same address `A`** -> bypasses the **NEW** write data:
  - same data (`M05`, `D2`): `D2`.
    - `@37 M05 dout=23232323232323232323232323232323232323 extra=00101`
  - changed data (`M07`, `D3`): **NEW `D3`**.
    - `@47 M07 dout=34343434343434343434343434343434343434 extra=00111`
- **read `B` + write `B`** -> also **NEW bypass** (`D2` when unchanged,
  `D3` when changed), not old `PB`.
  - `@157 M29 dout=23232323232323232323232323232323232323 extra=11101`
  - `@167 M31 dout=34343434343434343434343434343434343434 extra=11111`
- `M08`/`M30` are read-off and stale-hold the preceding bypass value.

Directed evidence:

- Fresh-address collision, both pointers `B->A` with `din=D2`: bypasses **NEW
  `D2`**; array also holds `D2` on the following read.
  - `@171 F01_FRESH_BOTH dout=2323...23 extra=00000000`
  - `@172 F01_ARRAY_A dout=2323...23 extra=00000000`
- Write address moves into `A` while read `A` active: **NEW `D2`**.
  - `@176 F02_WRPTR_INTO_A dout=2323...23`
- Read address only moves into `A` (write already enabled at `A=D2`):
  **NEW `D2`**.
  - `@179 F03_RDPTR_ONLY dout=2323...23`
- wrdata-only change while read+write active: bypass follows the new data
  (`HOLD0=D1`, then `HOLD1=D2`); dropping read holds `D2`.
  - `@181 HOLD0_D1 dout=1212...12`
  - `@182 HOLD1_WRDATA_ONLY dout=2323...23`
  - `@183 HOLD1_READ_OFF dout=2323...23`
  - `@184 HOLD2_READ_BACK dout=2323...23`
- Non-colliding simultaneous read `B` + write `A` returns `PB`, then `A=D2`.
  - `@187 SIMUL_RD_B_WR_A dout=4545...45`
  - `@189 SIMUL_RD_A_NEW dout=2323...23`
- Reset low during read/write:
  - Edge sets X; with no read it stays X.
    - `@191 RST_LO_EDGE_X dout=xxxx...`
    - `@192 RST_LO_NO_READ dout=xxxx...`
  - Read is **not gated by `reset_l`**: while `reset_l=0`, a read of `B`
    overwrites X with the stored old `PB`; the write is suppressed by
    `wr_vld` including `reset_l` (`A` still `D1` later).
    - `@193 RST_LO_WITH_READ_B dout=4545...45`
  - Releasing `reset_l` fires `@(~reset_l)` -> X again before the next read;
    then `B` is still `PB`, `A` still `D1`.
    - `@193 RST_REL_EDGE_X dout=xxxx...`
    - `@194 RST_REL_RD_B dout=4545...45`
    - `@195 RST_REL_RD_A dout=1212...12`
- `rst_tri_en=1` suppresses the write (`A` remains `D1`).
  - `@198 TRI_WR_SUPPRESSED_A dout=1212...12`
- `sehold=1` holds captured read address `A` when live `rd_adr` changes to `B`;
  releasing reads `B`.
  - `@202 SEHOLD_RD_HOLD dout=1212...12`
  - `@203 SEHOLD_RD_REL_B dout=4545...45`
- Idle after read holds the last value.
  - `@204 IDLE_LAST_READ dout=1212...12`
  - `@205 IDLE_1 dout=1212...12`

`collisions_observed=6` (2 matrix + F01 + F02 + F03 + HOLD1).  This confirms
the semantics map section 6, with the explicit detail that reset release also
triggers the reset-to-X block.

## bw_r_cm16x40

Decoded one-hot `adr_w/adr_r[15:0]`; miss-buffer CAM.  All inputs capture on
`posedge rclk`; lookup is combinational from the captured `d1` inputs, and the
read/write access block is gated by `rclk` high.

Basic / special reads:

- Entry 0=`E0`, 3=`E3`, 5=`E5`, 15=`E15` write and read back:
  - `@7 BASIC_RD_E0 dout=1122334411`
  - `@8 BASIC_RD_E3 dout=5566778822`
  - `@9 BASIC_RD_E5 dout=1122334433`
  - `@10 BASIC_RD_E15 dout=1122335544`
- Read wordline 0 -> **all-ones**; same with `write_en=1` at wordline 0 (the
  collision clause requires `adr_r_d1 != 0`, so still all-ones).
  - `@11 ZERO_ADDR_READ dout=ffffffffff`
  - `@12 ZERO_ADDR_RW_ALLONES dout=ffffffffff`
- Read and write at the **same non-zero wordline** with `write_en=1` ->
  **X** (RTL also prints `ERROR: PH1_CAM2_ERROR: read write conflict ...` on
  stdout during these cycles, deterministic).
  - `@42 M05 dout=xxxxxxxxxx extra=00101`
  - `@47 M07 dout=xxxxxxxxxx extra=00111`
  - `@162 M29 dout=xxxxxxxxxx extra=11101`
  - `@172 M31 dout=xxxxxxxxxx extra=11111`
- `ren` off stale-holds previous output (e.g. `M00` holds the all-ones from
  `ZERO_ADDR_RW_ALLONES`; read-off cases after collisions stale-hold X).
  - `@17 M00 dout=ffffffffff extra=00000`
  - `@52 M06 dout=xxxxxxxxxx extra=00110`
- Non-colliding read `B` + write `A` returns `PB`, then `A=D2`.
  - `@192 SIMUL_RD_B_WR_A dout=456789abcd`
  - `@194 SIMUL_RD_A_NEW dout=23456789ab`
- Fresh/wrptr/rdptr-only collision (F01/F02/F03) and HOLD all give **X**;
  writes land (`F01_ARRAY_A`=`D2`, `HOLD2_READ_BACK`=`D2`).
  - `@176 F01_FRESH_BOTH dout=xxxxxxxxxx`
  - `@177 F01_ARRAY_A dout=23456789ab`
  - `@181 F02_WRPTR_INTO_A dout=xxxxxxxxxx`
  - `@184 F03_RDPTR_ONLY dout=xxxxxxxxxx`
  - `@186 HOLD0_D1 dout=xxxxxxxxxx`
  - `@189 HOLD2_READ_BACK dout=23456789ab`
- Reset low: `dout` and `match/match_idx` are 0 while `rst_l=0`, writes gated
  (after release `A=D1`, `B=PB`).
  - `@196 RST_LO_EDGE dout=0000000000 match=0000 midx=0000`
  - `@197 RST_LO_ACTIVE dout=0000000000 match=0000 midx=0000`
  - `@199 RST_REL_RD_B dout=456789abcd`
  - `@200 RST_REL_RD_A dout=123456789a`
- `rst_tri_en=1` read -> **all-ones** and write suppressed (`B` still `PB`).
  - `@202 TRI_RD_AND_WR dout=ffffffffff`
  - `@203 TRI_STAY_HIGH dout=ffffffffff`
  - `@204 TRI_REL_RD_B dout=456789abcd`

CAM lookup sweep (entries 0,5 both address `K1`; entry3 `K2`; entry15 `K3`):

- Hit pattern and multihit:
  - `@209 LOOKUP_K1 dout=456789abcd match=0021 midx=0021` (entries 0 and 5)
  - `@210 LOOKUP_K2 dout=456789abcd match=0008 midx=0008` (entry 3)
  - `@211 LOOKUP_K3 dout=456789abcd match=8000 midx=8000` (entry 15)
  - `@212 LOOKUP_NOHIT dout=456789abcd match=0000 midx=0000`
- `match_idx` uses only `key[17:8]` / `data[17:8]`: a key with the same low 10
  bits as `K1` but different upper bits misses `match` yet hits `match_idx`
  on the same entries.
  - `@213 LOOKUP_K1X_PARTIAL dout=456789abcd match=0000 midx=0021`
- POR-zeroed entries are real CAM entries: with `RTL_L2_POR_INIT`, key 0 hits
  every never-written entry (bits for unwritten entries 1,2,4,6..14 = 0x7fd6).
  - `@214 LOOKUP_ZERO_KEY_POR dout=456789abcd match=7fd6 midx=7fd6`
- `lookup_en=0` forces `match/match_idx` to 0.
  - `@215 LOOKUP_OFF dout=456789abcd match=0000 midx=0000`
- Concurrent write to entry 0 during a lookup of `K1`: bit 0 of both
  `match` and `match_idx` becomes **X** (entry 5 read remains 1).
  - `@216 COLL_LOOKUP_WR_E0 dout=456789abcd match=002X midx=002X`
  - After the write lands entry 0=`E0B` (address `K2`), re-lookup `K1` ->
    only entry 5 matches (`0020`).
    - `@217 LOOKUP_AFTER_WR_E0 dout=456789abcd match=0020 midx=0020`
- Late reset assertion with an active lookup clears `match` immediately
  (combinational reset), and release with `lookup_en`/`key` still active
  immediately recomputes `0021`.
  - `@219 RST_LO_ASSERT_MATCH dout=0000000000 match=0000 midx=0000`
  - `@221 RST_REL_CLOCKED dout=0000000000 match=0021 midx=0021`
- `sehold` holds captured read controls; idle after a read stale-holds dout.
  - `@224 SEHOLD_RD_HOLD dout=123456789a`
  - `@225 SEHOLD_RD_REL_B dout=456789abcd`
  - `@226 IDLE_LAST_READ dout=123456789a`
  - `@227 IDLE_1 dout=123456789a`

`collisions_observed=6` (2 matrix + F01 + F02 + F03 + HOLD1; wordline 0
read/write is not counted because it is not a collision).

## bw_r_cm16x40b

Dual-ported CAM: same read/write behavior as `cm16x40` (same non-zero
read/write wordline -> **X**, wordline 0 -> all-ones, reset low -> 0,
`rst_tri_en` read -> all-ones, idle stale-holds), plus lookup runs on
**`negedge rclk`** and `match/match_idx` are **registered on `posedge rclk`**.

Basic and matrix evidence is identical to `cm16x40` (goldens match on all
`BASIC_*`, `M00..M31`, `F*`, `HOLD*`, `SIMUL_*`, `RST_*`, `TRI_*` lines,
including the RTL stdout `ERROR: PH1_CAM2_ERROR` lines on collisions; e.g.
`@42 M05 dout=xxxxxxxxxx match=0000 midx=0000 extra=00101`, `@11 ZERO_ADDR_READ
dout=ffffffffff`).

Registered lookup timing (extra `0` = first tick after key/`lookup_en` set,
extra `1` = next tick):

- `lookup_en`/`key` are sampled at the negedge; `match` updates at the
  **following posedge**, one cycle later than `cm16x40`'s combinational output:
  - `@211 LOOKUP_K1 dout=456789abcd match=0000 midx=0000 extra=00000000`
  - `@212 LOOKUP_K1 dout=456789abcd match=0021 midx=0021 extra=00000001`
  - each new key's first tick shows the previous key's registered result:
    `@213 LOOKUP_K2 ... match=0021 ... extra=0`,
    `@214 LOOKUP_K2 ... match=0008 ... extra=1`.
  - `@216 LOOKUP_K3 ... match=8000 extra=1`;
    `@218 LOOKUP_NOHIT ... match=0000 extra=1`;
    `@220 LOOKUP_K1X_PARTIAL ... match=0000 midx=0021 extra=1`.
- Zero key with POR-zeroed entries hits unwritten entries (same `7fd6`).
  - `@222 LOOKUP_ZERO_KEY_POR dout=456789abcd match=7fd6 midx=7fd6 extra=00000001`
- `lookup_en=0` clears registered match after the pipeline cycle:
  - `@224 LOOKUP_OFF dout=456789abcd match=0000 midx=0000 extra=00000000`
- Concurrent write to entry 0 during lookup: **NO write-conflict X masking**.
  The write updates the array before the negedge lookup, so entry 0 matches
  its NEW value (`E0B`=`K2`), leaving only entry 5 matching `K1` (`0020`), not
  X in bit 0:
  - `@225 COLL_LOOKUP_WR_E0_C0 dout=456789abcd match=0000 midx=0000 extra=00000000`
  - `@226 COLL_LOOKUP_WR_E0_C1 dout=456789abcd match=0020 midx=0020 extra=00000001`
  - `@227 LOOKUP_K1_AFTER_WR dout=456789abcd match=0020 midx=0020 extra=00000000`
  (contrast `cm16x40` `@216 ... match=002X`).
- Reset low: `dout` goes 0 combinationally on the `rst_l` edge, while the
  registered `match` still shows its prior `0021` until the next posedge
  (`match_p`/`match_idx_p` are cleared asynchronously in the negedge/rst_l
  block); after one clock both are 0.
  - `@230 RST_LO_ASSERT_MATCH dout=0000000000 match=0021 midx=0021`
  - `@231 RST_LO_CLOCKED dout=0000000000 match=0000 midx=0000`
  - `@232 RST_REL_CLOCKED dout=0000000000 match=0000 midx=0000`
- `sehold`/idle behavior matches `cm16x40`.
  - `@236 SEHOLD_RD_HOLD dout=123456789a`
  - `@237 SEHOLD_RD_REL_B dout=456789abcd`
  - `@238 IDLE_LAST_READ dout=123456789a`

`collisions_observed=6` (same directed/matrix set as `cm16x40`).

## Verdict on the four new wrappers

1. **`rf32x80`** confirms map section 5: same-address collision -> X (any
   data), nibble mask bit `k` -> data nibble `k`, `negedge reset_l` clears
   `dout=0`, and `posedge reset_l` with `clk` high genuinely acts as an extra
   clock edge replaying `d1` controls for both read (populates `dout`) and
   write (updates array), including replay of a collision to X.  Idle/`ren=0`
   stale-holds (map did not spell out the idle hold, but it follows from the
   gated read block).
2. **`rf32x152b`** confirms map section 6: collision is deterministic NEW-data
   bypass, `@(~reset_l)` drives all-X on both reset assertion and release, and
   reads are not gated by `reset_l` (a read while reset is low overwrites X
   with stored data).  No discrepancy found.
3. **`cm16x40`** confirms map section 7: combinational lookup from posedge-
   captured inputs, `match_idx` only compares `[17:8]`, concurrent write masks
   the written entry's match bits to X, non-zero same-address read/write is X,
   wordline 0 read and `rst_tri_en` read are all-ones, `rst_l` low clears
   `dout`/`match` immediately.  Observed extra detail: `RTL_L2_POR_INIT`
   zeroed entries are valid CAM entries, so key 0 matches all unwritten
   entries (`7fd6` after writing 0/3/5/15), which the map's POR note implies.
4. **`cm16x40b`** confirms map section 8: lookup at `negedge rclk` with
   registered `match/match_idx` updating at the next `posedge rclk`, and no
   write-conflict X masking in the lookup compare (concurrent write is seen
   by the negedge lookup as the new array value).  `rst_l` clears `match_p`
   immediately but the registered output clears only on the next posedge.
5. **Compile note:** active full-chip builds define both `RTL_L2_POR_INIT`
   and `RTL_ANY_POR_INIT`; the latter gives `dff_s_por0` control flops a 0
   power-up value (consistent with the map).  The original three wrappers in
   the current tree are thin top modules instantiating `t1mem_*_core.v`, so
   their compile lines (and goldens) now include those core files; their
   recorded golden content is unchanged.

---

# Round 20 extensions: bw_r_rf16x32, bw_r_idct, bw_r_icd

New benches: `tb_t1mem_rf16x32.v`, `tb_t1mem_idct.v`, `tb_t1mem_icd.v`.
All three compile rc=0, run rc=0, and goldens are diff-clean across two
consecutive runs.  No RTL was modified.

## bw_r_rf16x32

512-bit array = 128 sets x 4 **lines** x 4 **ways** x 1b.  `wr_adr[6:2]` is the
set; the 4-bit line group is selected by the position of `bit_wen[15:0]` (bits
4*line+way), not by any write-address line field.  Read address
`rd_index = rd_adr1_sel ? rd_adr1 : rd_adr2` is captured on posedge, read data
is combinational into `vbit`, `vbit_sa` is a **high-phase latch** (`if (clk)`),
array write is on **negedge**, and
`dout = (~reset_l | ~rdreq_d1) ? 4'b0000 : vbit_sa`.

Matrix stimulus for this wrapper uses line 0 at sets A=3 and B=7; A preloaded
`0101`, B preloaded `1010` (bit index = way).  `Mxx` bit1=0 drives incoming
`din=1`, bit1=1 drives `din=0`; `bit_wen=16'h000F` (line0 all ways).  Observed
classes:

- **No-read (`bit0=0`) -> `dout=0000`** (not hold; `rdreq_d1=0` masks output).
  - `@18 M00 dout=0000 extra=00000`
  - `@60 M06 dout=0000 extra=00110`
- **Read, write off** -> array data (`A=0101`, `B=1010`).
  - `@25 M01 dout=0101 extra=00001`
  - `@137 M17 dout=1010 extra=10001`
- **Same-set collision (read A, write A; same set/line0 mask active)**:
  - incoming `din=1`: old0/new1 ways become **X**, old1/new1 stay **1**:
    - `@53 M05 dout=x1x1 extra=00101`
  - incoming `din=0`: old0/new0 and old1/new0 both become 0:
    - `@67 M07 dout=0000 extra=00111`
  - same for B/B (old `1010`):
    - `@221 M29 dout=1x1x extra=11101`
    - `@235 M31 dout=0000 extra=11111`
- **Different set** (read A, write B): merge condition
  `rd_index_d1[6:2]==wr_index_d1[6:2]` is false, no merge; read A old.
  - `@109 M13 dout=0101 extra=01101`
  - `@193 M25 dout=1010 extra=11001`

Explicit per-way truth table (`TRUTH w=old=new=`, only that way's `bit_wen`
enabled; array read back after each collision):

- `w=0 old=0 new=0 dout=0000`; `TRUTH_ARRAY 0000`
- `w=0 old=0 new=1 dout=000x`; `TRUTH_ARRAY 0001` (write succeeds -> 1)
- `w=0 old=1 new=0 dout=0000`; `TRUTH_ARRAY 0000`
- `w=0 old=1 new=1 dout=0001`; `TRUTH_ARRAY 0001`
- same four results repeated for `w=1,2,3` (X is on `dout[w]`; readback has
  the new bit set where new=1).
  - e.g. `@242 TRUTH w=0 old=0 new=1 dout=000x`,
    `@243 TRUTH_ARRAY ... dout=0001`.

Same-SET / different-LINE behavior refines the map's "selecting the line slice
by `rd_index_d1[1:0]`":

- Read line1 while writing only line0 ways (`bit_wen=16'h000F`): set matches so
  the collision branch runs, but the merge mask is the **read line's** mask
  `[7:4]=0`, so `wr_data=0` and read returns line1 old `1100` with no X (write
  to line0 still lands):
  - `@304 SAMESET_DIFFLINE_RD_L1 dout=1100`
  - `@305 SAMESET_DIFFLINE_RD_L0 dout=1111`
- Same read line1 with `bit_wen=16'h00FF` (line1 mask also enabled): the read
  line's slice is active, so the merge DOES fire on line1 (`old 0101`, din=1):
  - `@310 SAMESET_DIFFLINE_MASKED_L1 dout=x1x1`
  - `@311 SAMESET_DIFFLINE_READBACK_L1 dout=1111`
- Different SET (read A old `0011`, write B line0 full, din=1): no merge,
  read A `0011`; B updates to `1111`:
  - `@316 DIFFSET_RD_A dout=0011`
  - `@317 DIFFSET_READBACK_B dout=1111`

Other findings:

- `rd_adr1_sel` mux works in both directions:
  `@322 SEL1_RD_ADR1_A=0101`, `@323 SEL0_RD_ADR2_B=1010`,
  `@324 SEL1_RD_ADR1_B=1010`, `@325 SEL0_RD_ADR2_A=0101`.
- `bit_wen[15:0]` = line x way: writing only bits 0 and 15 (`16'h8001`) sets
  line0 way0 and line3 way3; middle lines unchanged; zero mask no-op:
  - `@335 WEN_LINE0_WAY0=0001`, `@336/337` line1/line2 `0000`,
    `@338 WEN_LINE3_WAY3=1000`, `@340 WEN_ZERO_UNCHANGED=1000`.
- `reset_l=0` masks dout to 0 and suppresses writes; no-read also dout=0:
  - `@8 RST_LO_ACTIVE_DOUT0=0000`, `@342 NO_READ_DOUT0=0000`,
    `@344 RESET_LOW_DOUT0=0000`; after release array/write suppression
    evidence `@10 RST_REL_RD_B=1010`, `@11 RST_REL_RD_A=0101`.
- `rst_tri_en=1` suppresses writes **and** zeroes the merge mask (so a
  read+write collision does not produce X; old value is read, array unchanged):
  - `@348 TRI_RD_AND_WR=0000`, `@350 TRI_REL_RD_OLD=0000`,
    `@351 TRI_REL_ARRAY_UNCHANGED=0000`.
- High-phase latch confirmation (`set A line0 = 0000`, collide read A + write
  way0 0->1):
  - high phase after posedge already shows merge X (`@353 dout=000x`);
  - after negedge the array has way0=1 but latch holds X while clk is low
    (`@354 LATCH_LOW_AFTER_NEGEDGE dout=000x`);
  - next posedge (write off, read still active) latch updates to array value
    (`@354 LATCH_HIGH_NEXT_POSEDGE dout=0001`, then holds `@355`).
- `sehold=1` holds captured inputs; idle after read -> 0000.

`collisions_observed=7` (2 matrix same-set read+write + 4 truth-table 0->1
collisions + 1 same-set/different-line masked collision).

## bw_r_idct

512x33 x 4 ways, single shared index (`index_sel_x ? index1_x : index0_x`).
Inputs capture on posedge under `~sehold`.  Read combin:
`rdreq_y & reset_l ? (wrreq_y ? all-X : array[ways]) : all-X`.
SA latch `rdtag_sa_y` transparent only when `~clk`, gated by
`rdreq_y & ~clk & reset_l`.  Write on negedge if `wrreq_y & reset_l &
~rst_tri_en`, per way `dec_wrway_y`, using unflopped same-cycle
`wrtag_w0..3_y`.

Key truths:

- **Any simultaneous `rdreq_y & wrreq_y` -> all 4 ways all-X**, regardless of
  data (there is no address compare; both share the single index_y).  Write
  still lands:
  - `@41 M05 w0..w3=xxxxxxxxx extra=00101`
  - `@51 M07 ... xxxxxxxxx extra=00111`
  - `@161 M29 ... xxxxxxxxx extra=11101`
  - `@171 M31 ... xxxxxxxxx extra=11111`
  - `@179 F01_FRESH_BOTH` all-X, `@180 F01_ARRAY_A`=`023456789` (D2 landed).
  - `@184 F02_WRPTR_INTO_A` all-X; `@188 F03_RDPTR_ONLY` all-X.
  - `@193 HOLD2_READ_BACK` after dropping collision -> `023456789` (write
    landed).
- Even a subset-way write enable makes **all four read ways X**
  (`dec_wrway=0001`, read+write A):
  - `@174 COLL_SUBSET_WAY_READ_X w0..w3=xxxxxxxxx`;
  - `@175 COLL_SUBSET_WAY_READBACK`: way0 = D2, ways1..3 remain D1
    (`w1=w2=w3=123456789`).
- **No-read holds output (not zero)**: `rdreq_y=0` makes read comb `bl_y=X`,
  but latch is gated off by `rdreq_y`, so output keeps the last read:
  - `@16 M00 w0..w3=123456789 extra=00000` (holds prior read A)
  - `@210 IDLE_NO_READ_HOLD_B=0456789ab`, `@211` still holds.
- **Reset_l low gates read latch and write, output holds stale (not zero)**:
  - `@213 RST_LO_HOLD_NOT_ZERO` = D1 (`123456789`),
    `@214 RST_LO_RD_STILL_HOLDS`; write suppressed:
    `@215 RST_REL_RD_B_UNCHANGED=0456789ab`,
    `@216 RST_REL_RD_A_UNCHANGED=123456789`.
- **Low-phase SA latch transparency**: with request read A settled, switch
  request to B and drive manual phases:
  - after posedge with clk high output still old A
    (`@208 LATCH_HIGH_POSEDGE_HOLDS_A=123456789`);
  - after negedge clk low output captures B
    (`@209 LATCH_LOW_NEGEDGE_CAPTURES_B=0456789ab`).
  This confirms x/y pipeline: request captured at posedge, read result becomes
  visible in the following low phase (latch transparent only while clk is low).
- Per-way write masks: init A=D1, write dec `0101` with D3, then `1010` PB,
  then `1000` D2, then zero:
  - `@196 WAYMASK_0101`: ways 0,2=D3 (`03456789a`), ways1,3=D1;
  - `@198 WAYMASK_1010`: ways1,3=PB (`0456789ab`), ways0,2 keep D3;
  - `@200 WAYMASK_1000`: only way3 = D2 (`023456789`);
  - `@202 WAYMASK_0000_UNCHANGED` unchanged.
- **Write data sampled at negedge** (same-cycle unflopped Y): changing
  `wrtag_w*_y` from D1 to D3 after posedge capture but before negedge writes
  D3 (`@205 WRDATA_SAMPLED_AT_NEGEDGE_D3`).
- `rst_tri_en=1` gates writes only; collision condition still fires -> all-X
  read while array stays unchanged:
  - `@218 TRI_COLL_READ_X` all-X; `@219 TRI_RD_NO_COLL_OLD_D1=123456789`;
    `@220 TRI_REL_RD_A_UNCHANGED=123456789`.
- `index_sel_x` mux verified (`@8..@11`); `sehold` holds captured controls
  (`@223..@225`); per-way read layout (`@7 BASIC_RD_C_PERWAY` shows way0..3).

`collisions_observed=8` (2 matrix same-index rd+wr + 1 subset-way + F01 + F02 +
F03 + HOLD1 + TRI_COLL).

## bw_r_icd

4096x34 I$ data array, single shared 10-bit index
`fcl_icd_index_sel_ifq_bf ? ifq_icd_index_bf : fdp_icd_index_bf`.  Inputs and
`wrdata_f` (mux3ds -> `dffe_s_por0`, harness selects `ifq_icd_wrdata_i2` via
`ifq_icd_data_sel_fill_i2=1`) capture on posedge under `~sehold`.  BIST/fuse
ports tied inactive (`bist_ic_data=0`, selects bist=0, `fuse_icd_wren=0`,
`efc_spc_fuse_clk1=0`); not exercised.

Key truths:

- **Any `rdreq_f & wrreq_f` -> all-X on BOTH 136b buses** (`fet` and `top`),
  no address compare (shared index), write still lands at negedge:
  - `@113 M05 fet=xxx... top=xxx... extra=00101`
  - `@143 M07` both X; `@473 M29` both X; `@503 M31` both X.
  - `@514 COLL_T0_OUT_STILL_OLD`: at first pipeline step output still old;
    `@515 COLL_T1_OUT_X`: both buses X after output register posedge;
    `@517 COLL_WRITE_LANDED_WAY0_D3`: way0 updated to D3 words.
- **No-read -> 0, not hold**, with one-cycle output-register delay: after
  deasserting read, first tick still shows old data, second tick zeroes:
  - `@508 NO_READ_T1_HOLDS_DATA` = old;
  - `@509 NO_READ_T2_ZEROES fet=0 top=0`;
  - `@510 NO_READ_T3_ZEROES` still 0.
  Matrix read-off cases (M00 etc) are all-zero for the same reason
  (`@38 M00 fet=0 top=0`), unlike idct/rf16x32/rf32x80 stale-hold.
- **Extra output pipeline stage**: `fetdata_s1/topdata_s1` update EVERY
  posedge, after the `~clk`-transparent SA latch:
  - `@505 PIPE_SETTLED_A`: output A;
  - `@505 PIPE_HIGH_POSEDGE_STILL_A`: request B captured at posedge, s1 still
    loads old SA = A;
  - `@506 PIPE_LOW_NEGEDGE_SA_B_S1_A`: negedge SA captures B, s1 still A;
  - `@506 PIPE_NEXT_POSEDGE_S1_B`: next posedge s1 becomes B.
  Request capture at posedge -> fetch in high phase -> SA capture at negedge ->
  s1 output at the following posedge (one extra stage vs idct direct latch).
- **Dual-bus address relationship** (`top_index = {index_f[11:3],1'b1}`):
  line 0x12 all 4 ways x 4 words written with distinct PAT0..3:
  - `@11 RD_A_W0_FET_W0_TOP_W1`: fet word0, top word1;
  - `@13 RD_A_W1_FET_W1_TOP_W1`: index bit2=1 -> both fetch word1 (same);
  - `@15 RD_A_W2_FET_W2_TOP_W3`: fet word2, top word3;
  - `@17 RD_A_W3_FET_W3_TOP_W3`: bit2=1 -> both word3.
  So top is not always "the other word": it forces word-offset bit2=1 while
  preserving bit3.
- **Write packing is reversed word order**: `worden_f[0]` writes
  `wrdata_f[135:102]` to word0, `[1]` -> `[101:68]` word1, `[2]` -> `[67:34]`
  word2, `[3]` -> `[33:0]` word3; read fetdata packs way0 in `[33:0]` .. way3
  `[135:102]` all at `index_f`.  Verified by PAT0..PAT3 init (`@11` etc),
  masked word2 write (`@524 WORDEN_W2_WAY0_ONLY`), word0/3 unchanged
  (`@526/@528`), way2 full write (`@531`), zero worden no-op (`@536`).
- `fdp`/`ifq` index mux verified (`@21 INDEX_SEL_FDP_B`, `@23 INDEX_SEL_IFQ_A`).
- `rst_tri_en=1` gates writes only; collision read still X while write is
  suppressed:
  - `@543 TRI_WR_SUPPRESSED` unchanged;
  - `@545 TRI_COLL_READ_X` both X;
  - `@547 TRI_COLL_WRITE_SUPPRESSED` array unchanged.
- **`reset_l` is not used by the data array/control path** (only async reset
  for redundancy regs): with `reset_l=0`, reads still work and a write lands
  - `@549 RST_LO_READ_STILL_WORKS`;
  - `@552 RST_LO_WRITE_LANDS_WAY1` (way1 updated).
- `sehold` holds captured request/index/wrdata/worden/wrreq, but the s1 output
  register still updates at EVERY posedge during `sehold`:
  - `@562 SEHOLD_PRE_A`, `@563 SEHOLD_CAPTURED_B_S1_A` (B captured in SA, s1
    still A);
  - `@564 SEHOLD_S1_LOADS_HELD_B` while `sehold=1` and live index changed to
    A, s1 loads held-index B;
  - `@565 SEHOLD_REL1_STILL_B`, `@566 SEHOLD_REL2_A`;
  - held write repeats D2 (`@571 SEHOLD_WRITE_HELD_D2`).

`collisions_observed=4` (2 matrix same-index rd+wr + 1 explicit collision
pipeline + 1 rst_tri_en collision).

## Verdict on the three new wrappers vs the semantics map

1. **`rf16x32`**: confirms map section 1 exactly — truth table old0/new0=0,
   old0/new1=X, old1/new0=0, old1/new1=1 with write always succeeding;
   `bit_wen` is 4 lines x 4 ways selected by bit position (write set from
   `wr_adr[6:2]`), no-read/reset zero dout, high-phase `vbit_sa` latch,
   negedge write, `rd_adr1_sel` mux, `rst_tri_en` write/merge suppression.
   Refinement: the merge mask uses the **read** line slice
   (`rd_index_d1[1:0]`) whenever sets match, not the written line; a same-set
   read/write on different lines therefore merges only if that line's
   `bit_wen` slice is enabled, otherwise `wr_data=0` reads the untouched line.
2. **`idct`**: confirms map section 13 — any rd+wr collision all-X, output
   holds across no-read/idle and reset_l low (not zero), SA latch `~clk`
   transparent, negedge write with per-way `dec_wrway_y`, reset_l gates read
   latch/write, `rst_tri_en`/`sehold` behavior, and same-cycle unflopped
   `wrtag_wX_y` sampled at negedge.  Refinement: collision X covers all four
   read ways even if `dec_wrway` only enables a subset (or even zero ways).
3. **`icd`**: confirms map section 11 — any rd+wr collision all-X on both
   buses with write still landing, no-read zeroes both buses, `~clk` SA latch,
   extra posedge output registers, reversed word packing, dual fet/top buses,
   `rst_tri_en` write-only gating, no `reset_l` on the data path.  Refinements:
   (a) no-read zeroing becomes visible only after the extra output stage (one
   cycle of old data then zero); (b) topdata always forces word-offset bit2=1,
   so when live index bit2=1 fetdata and topdata read the same word rather than
   two different words; (c) `sehold` holds inputs/wrdata but `fetdata_s1`/
   `topdata_s1` still update every posedge; (d) `rst_tri_en=1` suppresses the
   write but does not suppress the read-collision X injection.

---

# Round 21 extensions: bw_r_dcd, bw_r_scm, bw_r_dcm

New benches: `tb_t1mem_dcd.v`, `tb_t1mem_scm.v`, `tb_t1mem_dcm.v`.
All three compile rc=0, run rc=0, and their goldens are diff-clean across two
consecutive runs.  No RTL was modified.  `run_golden.sh` now runs all thirteen
benches; `dcd` adds `design/sys/iop/sparc/lsu/rtl/lsu_dc_parity_gen.v`, while
`scm` and `dcm` are self-contained (dcm contains `dcm_panel_pair`/`dcm_panel` in
the same file).  While updating the script, the already-converted thin wrappers
`rf16x32`/`idct`/`icd` were given their `t1mem_*_core.v` compile dependency so
the full script returns rc=0; their goldens are unchanged.

## bw_r_dcd

New bench: `tb_t1mem_dcd.v`.  Active default branch, 4 ways x 128 sets x 144b
(128b data + 16b parity).

**Structural correction to the map:** there is only **one** shared wordline
address.  `dcache_rd_addr_e` and `dcache_alt_addr_e` feed `dcache_rwaddr_e`
and `dcache_raddr_e` through the same `dcache_alt_mx_sel_e` mux, and the read
block uses the same one-hot `rw_wdline` as the write block.  A simultaneous
read+write therefore always targets the **same set**; different-set
simultaneous read+write is structurally impossible through this wrapper.

**Same-set read+write race (measured on Icarus Verilog 12.0):** the read
`always @(negedge clk)` (nonblocking `temp_wXa_reg <= wX[i]`) and the write
`always @(negedge clk)` (blocking RMW `temp_wX = wX[j]; wX[j] = ...`) are two
separate blocks.  Icarus executes both blocks on every falling edge in an order
that **alternates on successive falling edges** (observed order:
read-then-write, write-then-read, read-then-write, ...).  The result is
deterministic for a fixed stimulus/cycle sequence but is a falling-edge parity
race:
- read block first -> the NBA captures **OLD** array data;
- write block first -> the blocking write lands before the read evaluates, so
  the NBA captures **NEW** write data.
The write itself always lands (all readbacks show the new data).  Evidence from
the golden:

- First same-set collision in the matrix (read block ran after write):
  `@65 COLL_SAME_D1_WR_D3_HI data=2d3c4b5a69788796 par=e5` (NEW `D3`);
  readback `@67` also `D3`.
- Next same-set collision (read block ran first):
  `@70 COLL_SAME_LO_D1_WR_D3 data=8796a5b4c3d2e1f0 par=b2` (OLD `D1`);
  readback `@72 data=a5b4c3d2e1f00110` (write `D3` landed).
- Explicit phase pair: `@112 RACE_PHASE_1` = OLD `D1` and
  `@115 RACE_PHASE_2` = NEW `D3` (`do_write`+`do_collision` has an odd negedge
  stride between the two cases).
- Partial byte mask collision still reads whichever complete word the race
  selected: `@78 COLL_PARTIAL_BE0001_LO` = OLD `D1`; readback
  `@80 ...e110` shows byte0 updated by the masked `D3` write.
- Writing a different way than the selected read-out way: way0 is untouched,
  way1 write lands (`@84 COLL_WR_WAY1_RD_WAY1` old `D1`; `@88` readback `D3`).
- `rst_tri_en=1` suppresses the write via `dcache_wvld_m = wvld_m &
  ~rst_tri_en`, so the collision reads OLD deterministically and the write is
  suppressed (`@91/@93`).
- Same-data collision (`D2`->`D2`) is indistinguishable (`@75`).

**Other measured behaviors:**
- Read capture is at negedge into `temp_wXa_reg` for all four ways; the output
  is 0 when `dcache_rvld_m=0`.  WB registers update one posedge later:
  `@100 PIPE_HOLD_A`, `@101 PIPE_T0_WB_STILL_A`, `@102 PIPE_T1_WB_B` (new
  address), then `@103/@104` all-zero when read deasserts.
- Way select: write way is `dcache_wr_rway_m[3:0]` one-hot; output way mux is
  the live `dcache_rsel_way_wb` (OR of selected WB ways, multi-bit selection
  ORs ways: `@13 WAYMUX_MULTI_OR data=1f3f3d7f5b7b79ff`).  `alt_mx_sel` muxes
  the shared address; `dcache_arry_data_sel_m=0` substitutes
  `dcache_alt_data_w0_m` only for way0's M-stage data (`@49`).
- Byte mask: `byte_wr_enable[k]` covers data byte k (8 bits) and parity bit k
  (lower 16 bits of `way_mask`).  `16'h0101` updated bytes 0 and 8
  (`@17/@19`); `16'h8001` updated bytes 0 and 15 (`@22/@24`); zero mask left
  data/parity unchanged (`@27/@29`); writing way1 left way0 unchanged
  (`@34..@40`).
- Address bit3 selects upper (0) vs lower (1) 64b+8par column half.
- `sehold` holds input flops (`@111/@113`).
- `arst_l` and all fuse ports are inert in this file (`@62 ARST_FUSE_WR_RD`
  behaves normally while `arst_l=0` and fuse inputs are active).
- `dcache_rparity_err_wb` is 1 throughout the golden because the test's
  arbitrary parity bytes do not match the odd parity generator; parity bits
  themselves are directly writable/readable via the low 16 bits.
- `collisions_observed=9`.

## bw_r_scm

New bench: `tb_t1mem_scm.v`.  This type was not analyzed in the semantics map;
the golden is the primary truth.  Active module, 32 entries x 45b.

**Entry format / no valid array:** entry `{tag[36:0] (entry[44:9] going to
cam_tag[36:0] compare), stquad/bit8 (entry[8]), byte_mask (entry[7:0])}`.
Confirmed the header's statement that valid bits live outside the array: the
module has **no valid bit ports or storage at all**.  Every array entry
participates in CAM compare; an entry with matching tag and nonzero byte
overlap produces hits regardless of any "valid" concept (`@108
CAM_NO_VALID_PORT`).  Unwritten entries are X (no POR init), so the bench
writes all 32 entries with `bmask=0` first.

**Port read/write (single port, shared address):**
- Address is `{stb_cam_rw_tid[1:0], stb_cam_rw_ptr[2:0]}` decoded to one-hot
  `rw_wdline` on posedge; write data/enables are captured posedge; array
  read/write happens on **negedge rclk**.
- Write is **write-through to `stb_rdata_ramc` even with `rptr_vld=0`**:
  `@34 PORT_WR11_OUT_NEW rdata=02468acf120f`.
- Simultaneous read+write of the same entry returns NEW write data (write-
  through); `@38 PORT_RW11_WRITETHRU rdata=068acf1356aa`,
  `@39` readback same.
- `stb_alt_wsel=1` selects `stb_alt_wr_data[44:15]` for the upper 30 bits while
  `stb_camwr_data[14:0]` remains common (`@41 PORT_ALT_WSEL_RD20
  rdata=0152d28f7833`).
- `rst_tri_en=1`: write suppressed and old array value forced onto rdata even
  with `rptr_vld=0` (because `rptr_vld = rptr_vld_tmp | rst_tri_en`);
  `@43/@44` both old `02468acf120f`, release `@45` same.
- Both `wptr_vld=0` and `rptr_vld=0` holds rdata (`@46/@47`).
- Different-entry simultaneous read/write is impossible (same decoded
  `rw_wdline` used by both loops).

**CAM compare/outputs:**
- Compare is recomputed on `posedge rclk` from the live `stb_cam_data` /
  `stb_camwr_data` / `stb_cam_vld` / `stb_quad_ld_cam` (`ldq`) against all 32
  array entries; `stb_cam_cm_tid` is captured on posedge and selects one of
  four 8-entry slices for `ptag_hit_mx` / output raw signals.
- `ptag` compares entry[44:9] (36b) to key[35:0], and unless
  `stb_quad_ld_cam=1` also requires entry[8]==key[8].  `byte_match =
  |(stored_bmask & requested_byte_mask)`; `byte_overlap = |(~stored_bmask &
  requested_byte_mask)`; byte count is the 8-bit `[7:0]` field.
- `stb_ld_full_raw = cam_hit & ~byte_overlap`; `stb_ld_partial_raw = cam_hit
  & byte_overlap`; `cam_hit = ptag & byte_match & ~sqsh` where `sqsh` is the
  selected slice of `stb_cam_sqsh_msk`.
- Observed: full hit at ptr3 (`@81 full=08 ptr=3 hit=1`), partial
  (`@82 part=08`), disjoint bytes miss (`@83`), tag miss (`@84`), bit8
  mismatch misses quad=0 (`@85`) but is ignored quad=1 (`@86`), `cam_vld=0`
  clears (`@87`), squashing the hit bit masks it (`@88`) while another bit
  does not (`@89`).
- `stb_cam_hit_ptr` is an **OR encoding, not a priority encoder**:
  bit0=hit1|3|5|7, bit1=2|3|6|7, bit2=4|5|6|7.  Two hits at ptr3 and ptr5 give
  `full=28 ptr=7 mhit=1` (`@93`); squashing ptr3 leaves ptr5 (`@100 full=20
  ptr=5 mhit=0`).
- Thread slices are independent: tid1 hits ptr3/5, tid2 only ptr2 (`@94`),
  tid0 none (`@95`).
- **Shared live bus:** `stb_cam_data`/`stb_camwr_data` is simultaneously the
  CAM lookup key and the port write data.  In a write+lookup cycle the live bus
  carries the write data, so the CAM compare key equals the write data (not an
  independently selectable lookup key): `@101 CAM_SAME_CYCLE_WR_KEY_IS_WDATA
  full=00`.  When that write key equals a *different* existing entry's tag,
  the CAM compare (posedge, pre-write array snapshot) matches that other entry
  (`@105 full=20 ptr=5`), then the write lands at negedge and the next lookup
  sees both entries (`@106 full=28 ptr=7 mhit=1`).
- `rst_tri_en=1` does not gate CAM compare; lookup still hits (`@107`).

`collisions_observed=4` (same-entry port read+write, rst_tri write+read cycle,
and two CAM-lookup+write cycles).

## bw_r_dcm

New bench: `tb_t1mem_dcm.v`.  `bw_r_dcm` instantiates two `dcm_panel_pair`,
each with two `dcm_panel` (4 panels x 64 entries x 32b read word).

**Write-through collision (confirmed):** the active negedge block reads
`{addr_array, parity, valid_bit}` and then, if `wr_en_d & ~rst_tri_en`,
unconditionally overwrites `rd_data` with `{wr_data[32:3], wr_data[1],
wr_data[0]}` and updates addr/parity/valid.  Same-entry read+write returns NEW
write data, no X:
- `@14 WT_PRE_RD9_OLD d0=48d159e1`, then `@15 WT_P0_NEW_NO_X
  d0=8d159e26` and readback `@16` same `8d159e26`.
- Panel2 same: `@18 WT_P2_NEW_NO_X d2=159e26af`, readback `@19` same.
- The RTL prints `ERROR: L2_DIR_ERR:  rd/wr conflict` on stdout during such
  cycles (deterministic; no MODELSIM/DEFINE_0IN/INNO_MUXEX).
- Write-through word ignores `wr_data[2]` (the even/odd subline selector).

**Negege access / capture timing:**
- `rd_en/wr_en/rw_addr/cam_en/inv_mask` capture on posedge (`sehold` holds);
  pair registers `rst_warm` into `rst_warm_d` on posedge; read/write/rd_data
  happen on **negedge**.
- Changing live `rw_addr` after the posedge does not affect the coming negedge
  read (uses captured address): `@19 NEG_AFTER_POSEDGE_HOLDS_OLD`,
  `@20 NEG_NEGEDGE_USES_CAPTURED_ADDR5 d0=0000048f`.
- `wr_data` is **not registered**: changing live `wr_data` after posedge before
  negedge writes the new live value (`@22 NEG_WRDATA_LIVE_AT_NEGEDGE_PD
  d0=159e26ad`).  The CAM block also uses live `wr_data`.
- `sehold_0` holds captured read address: `@113..@115`.

**Valid clear behaviors:**
- `rst_l_0=0` clears the valid latch for panels 0/1 only; `valid_bit` updates on
  posedge; read returns valid=0 while addr/parity remain intact:
  `@31 RST_L_PRE_P0_VALID1 0000048f` -> `@33 ...0000048e`,
  panel1 `@34` `0000115a`, panels2/3 unaffected (`@35/@36`).  Release leaves
  valid 0 (`@38`).  `rst_l_1=0` affects panels 2/3 only (`@42` p3 valid0,
  `@43` p0 unaffected valid1).
- `rst_warm_0=1` clears valid for panels 0/1 through the pair-registered
  `rst_warm_d`: `@47 WARM_PRE_P0_VALID1 00001e27` -> `@50 ...00001e26`,
  panel3 unaffected (`@51` d3 still `2af3`).
- `rst_warm` clear is blocked while `rst_tri_en=1` (or its delayed dummy):
  `@54` valid1, hold warm+tri two cycles, release warm then tri:
  `@58 WARM_BLOCKED_BY_TRI_VALID1 00001e27`; later warm without tri clears
  (`@61` `00001e26`).
- `rst_l`/`rst_warm` do not clear addr/parity: readback keeps the same upper
  30b addr and parity bit, only bit0 valid changes.

**CAM / row_hit / invalidation:**
- CAM compare uses live `wr_data[32:3]` and subline bit `wr_data[2]`: even
  entries require bit2=0, odd entries bit2=1; it is gated by
  `cam_en_d & ~(rst_tri_en | rst_tri_en_d1)` and requires `valid_bit[i]`.
  `lkup_hit[i]` ORs the even/odd entry pair `2i/2i+1`; `row_hit` ORs all four
  panels' `lkup_hit`.
- Hit evidence: panel0 entries 0 and 2 valid on line T0 subline0 give
  `@72 CAM_T0_SUBLINE0_HIT_BITS01 hit=00000003`; subline1 hits entry1 ->
  `@73 hit=00000001`; missing line misses (`@74`); `cam_en=0` misses (`@75`);
  entry9 valid=0 misses (`@76`); entry8 valid line subline0 gives bit4
  (`@77 hit=00000010`).
- Panel independence in `row_hit`: panel0 addrs produce bits01
  (`@80 hit=00000003`); enabling only panel1 on same line produces its own
  bit0 (`@81 hit=00000001`).
- CAM hit with `inv_mask_d` clears matched valid bits in groups of 8 entries
  (`inval_mask_d[k]` covers entries 8k..8k+7).  `@84 INV_CAM_HIT_CYCLE
  hit=00000003`, then read entry0 `@85 0000048e` (valid0) and entry2
  `@87 0000048c` (valid0); group1 entry8 stays valid1 (`@88 0000115b`).
  Lukewise lookup T1 with `inv_mask=8'h02` hits entry8 (`@89 hit=00000010`)
  and clears its valid (`@90 0000115a`).  `inv_mask=0` hit leaves valid1
  (`@94 hit=00000002`, `@95 00002af3`); a second hit with `inv_mask=8'h01`
  clears entry3 (`@96 hit=00000002`, `@97 00002af2`).  The first read after a
  CAM-cycle invalidation already observes valid=0 because `valid_bit`
  updates at the posedge before the negedge read.
- `rst_tri_en_0=1` blocks CAM hits and hence invalidation: `@100` entry4
  valid1, `@101 CAM_TRI_BLOCKS_HIT hit=00000000`, `@102` read still valid1.
- `rst_tri_en_0=1` also suppresses port reads (rd_data holds old: `@25
  TRI_P0_RD_HOLDS_OLD_DATA`) and writes (`@28` still old PA, write suppressed),
  while panel2 in the other pair works normally (`@27
  TRI_P2_UNAFFECTED_BY_PAIR0`).

**Multi-panel independence:** simultaneous 4-panel writes and reads at
different entries (`@108`), then distinct data stored at the **same entry
address 20** on all four panels read back independently (`@110
d0=48d159e3 d1=8d159e25 d2=d159e26a d3=159e26af`).  Pair01 simultaneous
read+write collisions return each panel's own new write data while panels2/3
keep their previous data (`@111`).  `row_hit` is an OR across panels, while
`rd_data0..3` are fully independent.

`collisions_observed=4` (read+write same-entry on panel0, panel2, and both
panels of pair01 in one cycle; CAM hit+write is separately tested only with
port enables off).

## Map refinements from this round

1. **dcd section 12 / F4:** same-set read+write is the only possible collision
   (single shared address).  Under Icarus the two negedge blocks alternate
   execution order on successive falling edges, so the captured read word is
   OLD or NEW depending on falling-edge parity, while the write always lands.
   The bench pins this down with an explicit alternating pair (`RACE_PHASE_1`
   OLD, `RACE_PHASE_2` NEW); there is no deterministic contract.
2. **dcm section 9:** confirmed write-through-new, valid-latch clear semantics,
   negedge read/write, pair-shared resets/tri and registered `rst_warm_d`.
   Additional details: `rst_tri_en=1` makes reads hold old rd_data (not just
   "blocks read/write"); `wr_data` is live/unregistered for both write and CAM
   while address/enables are posedge-captured; `inv_mask_d` groups are 8
   entries per bit; `row_hit` is the OR across all four panels; CAM invalidation
   is observed by the first read on the next cycle; `rst_tri_en` blocks CAM
   hits and thus invalidation; pair reset/tri scope is pair0=panels0/1,
   pair1=panels2/3.
3. **scm (new):** documented above — no valid bits in the wrapper; entry tag/
   bit8/byte-mask compare; write-through port; OR-encoded hit pointer with
   multihit; thread-sliced outputs; live shared CAM/write data bus and old-array
   snapshot for concurrent write+lookup; `rst_tri_en` gates port only.

# Golden collision truth for the T1 SRAM wrappers

Recorded from unmodified `design/sys/iop/srams/rtl/bw_r_*.v` with Icarus Verilog
12.0, `-g2005 -DRTL_L2_POR_INIT`.  Goldens are in `port/tb/t1mem/golden/`.
All observations below are for this harness's exact stimulus sequence.  No
wrapper was modified.

The four newer benches (`rf32x80`, `rf32x152b`, `cm16x40`, `cm16x40b`) are
compiled with the active full-chip defines `-DRTL_L2_POR_INIT -DRTL_ANY_POR_INIT`;
`rf32x80`/`rf32x152b` also compile the `dff_s_por0`/`dp_mux2es` library files
`design/sys/iop/common/rtl/swrvr_clib.v` and `swrvr_dlib.v`.  The original
three wrappers are thin instances of `t1mem_*_core.v` in the RTL tree, so
`run_golden.sh` also adds those core files to their compile lines.  All seven
are deterministic across two consecutive runs (diff-clean).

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

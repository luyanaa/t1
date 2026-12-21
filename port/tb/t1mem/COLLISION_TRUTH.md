# Golden collision truth for the T1 SRAM wrappers

Recorded from unmodified `design/sys/iop/srams/rtl/bw_r_*.v` with Icarus Verilog
12.0, `-g2005 -DRTL_L2_POR_INIT`.  Goldens are in `port/tb/t1mem/golden/`.
All observations below are for this harness's exact stimulus sequence.  No
wrapper was modified.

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

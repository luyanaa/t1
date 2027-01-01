# OS simulation platform memory map (C3, round 63+)

Original platform specification for the OS simulation environment.
Everything here is design decision or verified in-tree measurement;
kernel-interface semantics are described functionally, not copied from
any specification text.  Nothing is claimed to exist until its
validation evidence is cited in DIAG_STATUS.

## 1. Constraints from the verified in-tree reality

| fact | evidence |
|---|---|
| full-chip RED window: PA 0xfff0000000..0xfff03fffff (4 MB) served by boot_mem_red (sparse preload array, zero-filled) | cmp_top_env.v BOOT_RED_WORDS=1<<19, PA[21:3] |
| low DRAM preload window: PA 0x0..0x7fffff (8 MB) served by boot_mem_low | cmp_top_env.v BOOT_LOW_WORDS=1<<20 |
| AXI backend line memory carries all L2 fill/write-back traffic; current pool 2 MiB distinct lines/instance | axi_sram_model.v round-62 header |
| sparse-preload windows are NOT what the L2 talks to: the bench preload arrays feed the boot/responder path; sustained traffic goes through the AXI memory | cmp_top_env.v bench structure |
| small-SoC MMIO pages (UART 0xfff0021000, timer 0xfff0022000, IRQ 0xfff0023000, thread-ctl 0xfff0024000) exist only in the small-SoC wrapper, NOT in the full-chip iop | t1_iob.v; grep count in iop.v = 0 |
| the full-chip bench has no MMIO device fabric at all: IOB-space accesses are answered by the bench responder | cmp_top_env.v jbus/legacy responder |

Consequence: the OS platform cannot reuse the small-SoC MMIO pages
as-is inside the full-chip bench.  The platform needs a device-answer
layer in the full-chip environment.  Two structural options:

  A. bench-answered MMIO (simulation-only): the cmp_top_env responder
     traps accesses to the platform MMIO pages and implements device
     behavior in the bench (console bytes, tick control, reset
     control).  Zero RTL change, fastest to build, honest as long as
     the simulation-only nature is explicit.
  B. RTL device fabric: port the t1_iob.v device layer into the
     full-chip memory hierarchy (PCX/CPX responder).  Real-RTL path,
     reusable for FPGA later, but a significant design effort touching
     the frozen iop integration.

Decision for the first Linux boot: OPTION A.  The hypervisor services
(C5) are firmware-level code running on the core, so the parts of the
platform the kernel sees through the sun4v interface are real executed
SPARC code either way; only the console byte transport and the board
control plane are bench-answered.  Option B is tracked as the FPGA
follow-up, not as a boot prerequisite.

## 2. Physical memory map presented to the OS

```
PA range                        size      content
------------------------------  --------  -------------------------------------
0x0000_0000_0000 - 0x007f_ffff   8 MiB    firmware + bootloader window
                                           (sparse-preload window 1; firmware
                                           image, boot params, machine
                                           description blob, ramdisk staging)
0x0000_0080_0000 - 0x3fff_ffff   888 MiB   OS RAM (sparse page memory, C2)
                                           kernel image loaded at
                                           0x0000_0080_0000 + linkage offset;
                                           ramdisk at platform-defined
                                           alignment inside this window
0xfff0_0000_0000 - 0xfff0_3fffff   4 MiB   RED boot window (reset/vectors,
                                           firmware entry, early handoff)
0x0000_00ff_f002_1000 page                platform MMIO (bench-answered):
                                           console data/status, platform
                                           reset, tick calibration data.
                                           NOTE: 0xfff0020000 itself is the
                                           full-chip bench DIAG status sink
                                           (boot_store_record) - the OS
                                           device page MUST NOT overlap it,
                                           hence base 0xfff0021000 matching
                                           the small-SoC UART page layout
```

Rationale and honesty notes:

* The kernel image placement follows the sun4v bootstrap convention of
  a low physical load address outside the firmware window; the exact
  linkage is whatever the kernel build produces, relocated by
  elf2hex.py --reloc-base if needed.
* 888 MiB is the presented size, NOT the host memory cost: C2 sparse
  pages allocate on first touch.  A boot to a shell touches on the
  order of tens of MiB.
* The RED window is where the core actually starts; the firmware is
  entered there at reset and relocates itself or chains into the low
  window.  This is the silicon-realistic T1 reset shape already proven
  by every diag in the tree.
* The bench-answered MMIO page lives in IOB space (bit 39 region,
  consistent with how the T1 routes noncacheable device space); its
  exact decode is defined in the bench responder, documented here as
  the single source of truth.

## 3. Boot contract (what the firmware hands to the kernel)

Original minimal contract derived from what the kernel's entry code
consumes, verified against the kernel build when it exists:

1. CPU state at entry: hyperprivileged mode, RED mode clear, TL=0,
   one thread running (thread 0); other threads parked in a firmware
   idle loop or never started.
2. A machine-description blob in memory, physical address passed in a
   boot-parameters structure at a platform-agreed location; the blob
   describes CPUs, memory blocks, and the console device in the format
   the kernel parses (format definition is part of C5, written from
   the kernel's parsing requirements).
3. The sun4v service entry mechanism active: hyperprivileged fast-trap
   table and service-call vector in place (implemented by the firmware
   hypervisor layer, C5).
4. RAM disk location and size in the boot parameters.
5. Console service functional before kernel entry (kernel early
   printk depends on it).

## 4. Device semantics (bench-answered MMIO page, Option A)

| offset | name | semantics |
|---|---|---|
| 0x00 | CONSOLE_TXDATA | write: byte emitted to host console stream |
| 0x08 | CONSOLE_TXSTAT | read: bit0 = ready (always 1 in v1; the bench never back-pressures) |
| 0x10 | CONSOLE_RXDATA | read: bit8 = valid, bits7:0 = byte; read consumes |
| 0x18 | CONSOLE_RXSTAT | read: bit0 = input pending |
| 0x20 | PLATFORM_RESET | write nonzero: end simulation with the value as exit code |
| 0x28 | TICK_HZ | read: nominal tick frequency constant for calibration |
| 0x30 | RAMDISK_PA | read: ramdisk base PA (mirrors boot param) |
| 0x38 | RAMDISK_SIZE | read: ramdisk byte size |

Access semantics: all accesses uncached, 8-byte granularity (the T1
IOB path is naturally 64-bit); subword behavior undefined.  This is a
simulation device contract, explicitly NOT silicon-plausible hardware
- documented as such wherever the platform is described.

## 5. What this document deliberately does NOT define yet

* the exact machine-description binary format (part of C5, derived
  from the kernel parser);
* interrupt delivery beyond the timer/console needs of the boot path;
* SMP CPU-start details (part of the SMT/SMP ladder stage);
* the Linux-compatible TSB layout (explicitly deferred; first boot is
  software-walk with TSB_HW_EN=0).

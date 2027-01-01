# OS simulation platform - architecture and phase plan (round 63+)

Next major phase after the round-62 closeout.  Goal (user-directed):
a real OS simulation environment on the full-chip T1, then Linux boot
and joint validation of the enhancement features.  TSB_HW_EN=0 for the
first Linux boot (user direction: the hardware walker's TSB tag ABI is
project-specific and NOT Linux-compatible; a Linux-compatible TSB mode
is a separate later item - widening TSB_IDX_W is not a substitute).

This document is the architecture record.  Nothing here is claimed to
work until its validation evidence is cited.

## 1. What exists already (asset inventory, verified in-tree)

| asset | where | status |
|---|---|---|
| boot-image preload into sparse red/low DRAM windows | cmp_top_env.v boot_load_image | works, diag2hex format |
| firmware console + boot handoff descriptor (small-SoC) | soc_boot.s, SOC_FW_BOOT.md | validated in tb_soc_fw |
| thread reset/wake/nuke CPX control + IRQ target (small-SoC) | t1_iob.v THREAD_CTL | validated in tb_soc_mt |
| UART model with loopback + pins | t1_uart.v + uart-cdc-unit | validated small-SoC only |
| sparse no-aliasing line memory | axi_sram_model.v | 32768 lines x 64B = 2 MiB/instance |
| full-chip AXI DRAM endpoint | dram02 aximem | validated through matrix |

Key structural facts that shape the design:

* The full-chip bench is a two-part memory world: the RED window
  (0xfffff0000000..) and the low DRAM window (0x0000000xxxxx) are
  served by the same sparse preload arrays; the AXI backend line memory
  is what the L2 write-back/fill traffic actually uses.  An OS image
  needs hundreds of MiB of *simulated* physical space, but only a few
  MiB of it is ever touched - hence sparse pages, not dense arrays.
* Linux/sparc64 (sun4v) expects a hypervisor environment: console
  service, CPU start/stop control, machine description, MMU/TSB
  services, and a boot contract (initial thread state, memory
  description, ramdisk location).  These are originally documented in
  the OpenSPARC/sun4v public architecture specifications; the
  implementation here is original work written against the kernel's
  interface requirements, never a copy of any proprietary hypervisor.
* The kernel's early console on sun4v is hypervisor-console calls, not
  direct UART MMIO.  A hardware UART is still needed for the firmware
  stage and as a debug transport; the hv console can be bridged to the
  same host-facing byte stream.

## 2. Component plan (ordered, dependency-driven)

### C1. ELF64 loader - `port/scripts/elf2hex.py` [first deliverable]
Reads a 64-bit ELF (kernel or firmware payload), extracts PT_LOAD
segments, applies a physical-address relocation rule, and emits the
existing diag2hex image format (@index = PA/8 lines) so the current
bench preload flow works unmodified.  Validation: synthetic ELF with
known segments -> byte-exact image comparison; real vmlinux when the
kernel build exists.  Zero interference with in-flight regressions.

### C2. Sparse dynamic page memory - axi_sram_model extension
Replace the 32768-entry line pool with a page-table structure:
4 KiB-page granularity, pages allocated on first touch, host memory
usage proportional to the working set, capacity limited by host RAM
rather than a fixed pool.  Same AXI endpoint contract and the same
full-line write enforcement (the assertions stay - the master contract
does not change).  ECC sideband must be preserved per line.  Blocked
until the matrix3 regression completes (shared file freeze); the
write-contract assertions added in round 62 are the exact regression
protection for this rewrite.

### C3. Platform memory map + machine description
Original platform specification document: physical memory base/size
presented to the OS, MMIO windows (UART, interrupt control, thread
control), ROM/flash window, ramdisk window.  The machine description
passed to the kernel is generated in the format the kernel expects,
describing exactly this platform - written from the kernel's parsing
requirements, not copied from any existing machine description.

### C4. Firmware stage (real entry point)
Extends the soc_boot.s lineage into the full-chip environment: CPU
self-test, memory sizing probe, machine-description construction,
kernel ELF already resident (preloaded) or loaded through the console,
boot-parameter setup, handoff with the kernel's expected register/
memory state.  First boot: TSB_HW_EN=0, software TSB walk only.

### C5. sun4v hypervisor basic services (original implementation)
Minimum service set the kernel needs to reach userspace:
console-in/out, cpu-start/stop/yield, memory description query,
MMU/TSB configuration services used by the kernel's boot path, and
time/tick services.  Implemented as an original lightweight hypervisor
layer in the firmware image, written against the kernel's call sites.
Fast trap-handler TLB refill is part of the boot contract and uses the
project's own software-walk format initially (Linux-compatible TSB
layout is the separate later item).

### C6. UART host console bridge
Bidirectional host-facing byte stream for the firmware/hv console in
the full-chip bench (pty or socket-backed PLI/IPC bridge), so the boot
is observable and interactive outside the simulation log.

### C7. Linux boot validation ladder
Exactly the user-directed sequence: single-core software-walk boot
first (TSB_HW_EN=0) -> SMT -> SMP (core2) -> then, separately,
hardware walker / 16-way L2 / VIS2 with before-after measurement.
S4 (software-walker boot) and S5 (hardware walker) are deliberately
separate stages so a boot failure is attributable.

## 3. Explicit non-goals for this phase

* No physical board claims; everything is simulation.
* No Linux-compatible hardware TSB mode in the first boot (separate
  item, needs tag/ctx/lock/invalid ABI work - see round-62 review).
* No hypervisor feature beyond what the kernel boot path requires.
* No proprietary hypervisor or machine-description content; all
  implementation and documentation here is original work against the
  kernel's public interface requirements.

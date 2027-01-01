# Firmware + hypervisor architecture (C4/C5 design, round 63+)

Original design for the boot firmware, mini-OpenFirmware client
interface and sun4v hypervisor layer.  Every kernel-facing requirement
cited here was extracted from the Linux 6.12.58 source (see
OS_SUN4V_SERVICES.md section 4); nothing is copied from any firmware
implementation.  Nothing in this document is claimed to work until its
validation evidence exists in DIAG_STATUS.

## 1. What the firmware image is

One statically-linked big-endian SPARCv9 binary, loaded into physical
memory by the bench preload (elf2hex image format), entered at the
core's architectural RED-mode reset entry.  Layout inside the image:

```
+-----------------------------+  low PA (OS_MEMMAP firmware window)
| reset entry + early init    |  core state setup, memory probe,
| mini-OF client-interface    |  device tree blob (static, original),
|   handler + service table   |  client-interface argument-array
| sun4v hypercall fast-trap   |  dispatch, service implementations
|   table + services          |
| kernel loader / handoff     |  boot-params construction, entry
| strings + device tree blob  |
+-----------------------------+
```

## 2. Boot flow (two-contract design)

The kernel consumes TWO firmware interfaces (proven in extraction):

1. OF1275 client interface: `%o4` at kernel entry is the client
   interface handler entry point.  Calls are ordinary subroutine
   calls (`call %l2` in prom_cif_direct) with `%o0` pointing to an
   argument array in the kernel's memory:
   `[0]=service-name-string-ptr, [1]=nargs, [2]=nreturns, [3..]=args,
   then return cells`.  Services needed: tree navigation (peer/child/
   nextprop/getprop/proplen/finddevice), memory queries, "map"/"unmap"
   (may be trivially implemented for an identity-mapped boot),
   "SUNW,set-trap-table", "exit"/"boot" for reset paths, console
   read/write through the /chosen stdout device.
2. sun4v hypercalls: `ta` fast traps into hyperprivileged mode using
   %htba - INDEPENDENT of the guest's %tba trap table by hardware
   construction, so hypercalls work at every kernel life stage without
   any mapping contract.

## 3. The world-switch problem and the v1 contract (key decision)

Problem: the client-interface handler is `call`ed at a fixed address
in whatever MMU context the kernel happens to be running.  After the
kernel takes over the MMU, an arbitrary firmware physical page is not
necessarily translatable, and the handler itself may need memory the
kernel has repurposed.  Real OpenFirmware solves this with a permanent
co-designed mapping contract and world-switch handshakes.

Measured reality from the extraction: after early boot the kernel's
steady-state firmware usage is hypercalls (console, cpu control,
interrupt, TOD, MMU demap).  OF client calls dominate exactly one
phase: boot, before and during MMU takeover - when the kernel still
runs in a context derived from the boot-time state.

v1 contract (explicit, documented, honest):
- the OF1275 client interface is supported during the boot phase
  while the kernel runs in boot-derived translation contexts; the
  handler and device tree live in the firmware window which the
  kernel's boot-time mappings cover;
- memory occupied by the firmware, device tree and boot parameters is
  EXCLUDED from the memory blocks given to the kernel in the memory
  description, so the kernel never allocates over it;
- if a post-boot OF client call ever happens beyond what this covers,
  the failure mode is explicit (firmware fatal/reset with a console
  message), never silent corruption.  The validation ladder will show
  whether a boot-to-shell ever triggers it; hypercalls carry the
  steady state by design.

This is the same structural shortcut real thin-hypervisor bring-up
efforts use; it is recorded as a limitation, not hidden.

## 4. sun4v hypercall implementation shape

Hyperprivileged fast-trap table (%htba) inside the firmware image:
each `ta` immediate vector dispatches to the service implementation.
v1 service set (from the extraction, boot-to-shell critical path):

| group | services | implementation plane |
|---|---|---|
| console | PUTCHAR(0x61), GETCHAR(0x60), READ(0x62) + write variants | platform MMIO console page (bench-answered, OS_MEMMAP section 4) |
| core | cpu-start/stop/yield/state | parked-thread memory-flag handshake; v1 machine description advertises ONE cpu so start/stop of others is unreachable until the SMT/SMP ladder stage |
| hvapi | get-version negotiation | static version table matching what hvapi.c requires for the groups we implement |
| TOD | get/set time-of-day | %tick-derived; TICK_HZ platform constant |
| MMU | demap services if the kernel's init path requires them | direct T1 demap ASI ops executed hyperprivileged |
| INTR | vintr state/target/cookie subset | minimal: enough for console/timer interrupts on the boot path; full device interrupt plumbing is later |

Error protocol fidelity matters: unimplemented services must return
the correct sun4v error code (HV_ENOTSUPPORTED-class), never garbage -
the kernel probes capabilities by exactly these errors.

## 5. Device tree (original content)

Static blob in the firmware image, authored for this platform:
- /: compatible includes the strings the kernel probes (the exact
  comparison strings are part of the implementation surface - recorded
  at implementation time from the kernel comparison sites);
- /chosen: bootargs, stdout-path to the console device node;
- /memory (or the mdesc-equivalent memory description the sun4v path
  actually consumes - both exist in the kernel: read_obp_memory for
  the OF path and the mdesc subsystem; which one the sun4v boot path
  uses is a concrete implementation-time extraction item);
- /cpus/cpu@0: device_type "cpu", clock-frequency, the cpuid mdesc
  properties the smp code parses.
- console device node with the compatible string sunhv matches.

## 6. Implementation/validation ladder for the firmware itself

F0. assembly skeleton + linker script + elf2hex integration: image
    builds and loads into the bench preload; validation = byte-exact
    image inspection.
F1. reset entry runs on the full-chip bench (sparsemem config):
    firmware banner on the console MMIO page visible in the sim log.
    This needs the bench-answered MMIO device layer (cmp_top_env
    responder extension, C6 device half) - unblocked now that the
    matrix freeze is over.
F2. mini-OF services self-test: firmware exercises its own client
    interface dispatch against a test argument array in memory.
F3. hypercall self-test: `ta` vectors dispatch correctly in
    hyperprivileged mode (harness idiom already proven by R12/R13
    hyperpriv diag shapes in this tree).
F4. kernel handoff: exact boot-params/mdesc construction validated by
    the kernel reaching its first printk (the true acceptance gate).

## 7. Explicitly out of scope for v1

- virtio/vdev devices, PCI, networking, disk beyond the ramdisk;
- multiple guest domains, any form of virtualization security;
- post-boot OF client interface beyond the documented contract;
- performance: everything is functional-first, the measurement stage
  (walker/16-way/VIS2 comparisons) comes after boot exists.

# sun4v basic services for the OS simulation platform (C5, round 63+)

Original design definition of the hypervisor service layer the
firmware implements.  Authoring discipline: nothing in the
implementation is copied from any proprietary or reference hypervisor;
the service semantics are derived functionally from what the kernel
requires, and exact identifiers are extracted from the kernel source
or binary at build time (recorded in section 4), never assumed.

## 1. Service delivery mechanism (hardware reality, already in the core)

The T1 core implements hyperprivileged state and fast-trap entry
exactly as documented in the architecture manuals and already
exercised by this tree's hypervisor-lite diag harnesses:

* `%hpstate` hyperprivileged mode, `%htba` hyperpriv trap base, TL
  nesting, `%gl` global-level switching on trap entry;
* hyperprivileged fast traps on `ta` instructions with the immediate
  selecting the service vector;
* the round-62 diags already run handlers in this mode (R12/R13 idiom,
  patched hyperpriv vector slots), so the entry mechanics are proven
  in the bench.

The service layer is therefore ordinary SPARC code running
hyperprivileged inside the same image as the firmware - there is no
separate hypervisor binary or privilege hardware beyond what the core
already implements.

## 2. Service groups the kernel boot path needs (functional analysis)

Derived from the kernel's boot requirements, grouped by subsystem.
Exact per-function identification (call numbers, argument registers,
return conventions) is extracted at kernel-build time; the functional
content below is what must exist regardless of encoding:

### 2.1 Console
* console-write: emit a byte or buffer to the platform console.
  Implementation: write through to the platform MMIO console page
  (OS_MEMMAP.md section 4); the bench-answered page moves the bytes to
  the host stream.
* console-read: poll/receive input bytes.  Required once the kernel
  shell or init prompts appear.

### 2.2 CPU control
* cpu-state query/start/stop/yield: the kernel uses these for SMP
  bring-up and idle.  Implementation plane: thread control already
  exists as CPX-level primitives in the small-SoC (THREAD_CTL); for
  the full-chip bench the hypervisor layer implements parking by
  executing the target thread's entry/idle control directly (the
  hypervisor runs on the core and controls what each thread executes
  at reset) - no new hardware is needed for the first boot since Linux
  sees a machine description that initially describes ONE cpu.
* SMP stage note: the machine description grows to N cpus at the SMT/
  SMP ladder stages; cpu-start then needs the parked-thread release
  mechanism (a memory-flag handshake the parked threads poll - the
  standard bootstrap shape, original implementation).

### 2.3 Memory description
* the machine-description blob (format derived from the kernel parser)
  carries the memory blocks from OS_MEMMAP.md section 2.  Statically
  generated at firmware-build time in v1 - the platform memory size is
  fixed by the platform definition, so no dynamic probing is required.
  (A sizing probe is meaningless against sparse pages anyway: every
  probe touch allocates what it probes.)

### 2.4 MMU / TSB services
* the kernel boot path configures its MMU/TSB state through a mix of
  direct privileged writes and hypervisor services depending on the
  platform.  First-boot decision (user-directed): TSB_HW_EN=0, the
  kernel's own software TSB walk path handles misses - which means
  the hypervisor layer must provide the fast TLB-miss handler chain
  or the demap/map services the kernel installs through.  Exact set:
  extracted from the kernel's actual calls at build time.
* demap services are the one MMU group the kernel cannot trivially
  do without on sun4v-style systems: demap-page/demap-context/demap-all
  per cpu are implemented as straightforward hyperpriv routines
  executing the corresponding T1 demap ASI operations - the T1 demap
  semantics are already verified by mmu_lock/mmu_shoot diags in this
  tree.

### 2.5 Time
* the kernel calibrates against %tick; the platform TICK_HZ constant
  in the MMIO page is informational for the firmware, and the machine
  description carries the frequency the kernel needs.  No tick
  emulation beyond the core's own %tick is required (the T1 %tick is
  real hardware).

## 3. What is explicitly NOT implemented in v1

* vdev/vcons transport devices beyond the simple console;
* PCI or any bus fabric;
* service groups the kernel never calls in a boot-to-shell path
  (measured, not guessed: anything uncalled that turns out to be
  required is a boot-stopper and gets implemented then - the ladder is
  evidence-driven);
* soft-state/reset services beyond PLATFORM_RESET exit;
* any performance or virtualization feature.

## 4. Interface extraction record (Linux 6.12.58 source, round 63)

Extracted directly from the kernel tree (arch/sparc/kernel/head_64.S,
hvcalls.S, hvapi.c, arch/sparc/include/asm/hypervisor.h,
drivers/tty/serial/sunhv.c).  This section replaces speculation with
kernel-source evidence.

### 4.1 Boot contract discovered (head_64.S)

* the kernel image carries a HdrS header (version 0x0301) compatible
  with SILO-style boot loaders; entry at `_start` flushes the register
  windows and immediately expects the boot environment to be live;
* `%o4` at entry is the OpenFirmware client-interface handler entry
  point (saved in %l7, used for ALL early firmware calls);
* the kernel probes the firmware DEVICE TREE through the OF1275 client
  interface: root node via "peer"(0), "compatible" property lookup -
  the strings "sun4v" and "SUNW,UltraSPARC-T" drive is_sun4v and the
  chip-type detection.  Consequence: the firmware must implement an
  OF1275 client interface with a real device tree, not only sun4v
  hypercalls.  This widens C5: the original mini-OpenFirmware layer is
  the actual centerpiece, hypercalls are the second layer;
* trap-table installation goes through the client interface service
  "SUNW,set-trap-table" (sun4v variant passes the fault-info scratchpad
  address too);
* hypercalls are `ta` fast traps: HV_FAST_TRAP-based numbering, exact
  numbers in arch/sparc/include/asm/hypervisor.h (330 defines);
* console: HV_FAST_CONS_GETCHAR=0x60, HV_FAST_CONS_PUTCHAR=0x61,
  HV_FAST_CONS_READ=0x62 (sunhv.c) - the minimum console triple.

### 4.2 OF1275 client-interface services the boot path requires

Extracted from arch/sparc/prom/*.c usage (boot-relevant subset):
tree navigation: peer, child, parent, nextprop/proplen/getprop,
finddevice, instance-to-path; memory/VM: the kernel installs its own
MMU state early but still queries memory layout and mmu instances;
control: SUNW,set-trap-table, exit/boot for the reset path; console
through the OF console device before sunhv initializes.
The device tree content the kernel parses: /cpus entries with
compatible/clock-frequency, /memory with reg, /chosen with bootargs,
console/stdout-path.  All original content authored for this platform.

### 4.3 sun4v hypercall groups the boot-to-shell path touches

CORE group: cpu-start/stop/yield/state (smp_64.c, process_64.c);
console: 0x60-0x62 plus the CONS_READ/WRITE buffer variants;
TOD: time-of-day get/set (used for clocksource calibration);
MMU: demap-map services IF the kernel's sun4v MMU init path uses them
  (arch/sparc/mm/init_64.c - exact list at implementation time; the
  kernel prefers direct TLB access when the platform allows);
INTR: interrupt state/target/cookie services for device interrupts;
HVAPI versioning: the kernel negotiates API group versions via
hvapi_get_version at init (hvapi.c group list extracted: CORE, INTR,
CONSOLE-era groups must be present with versions the kernel accepts).

### 4.4 kernel config requirements (to be validated at build time)

sparc64 defconfig is the starting point; expected critical options:
CONFIG_SPARC64, sun4v hypervisor console (sunhv), HVC drivers off,
SMP on for the ladder stages.  Recorded with evidence at kernel-build
time, never assumed.

### 4.5 mdesc: the machine description channel (extracted round 63)

The machine description does NOT travel in the OF device tree.  It is
fetched through a hypercall:

* HV_FAST_MACH_DESC = 0x01.  Calling convention (hvcalls.S:335):
  ARG0=real-address buffer, ARG1=length, RET0=status, RET1=actual
  length.  Zero-length probe first, allocate, re-fetch (mdesc.c:509,
  1330).  Buffer must be 16-byte aligned; errors HV_EBADALIGN /
  HV_ENORADDR / HV_EINVAL (hypervisor.h:105-126).
* On success-or-EINVAL the actual size is always returned.
* The blob is a tagged DAG (mdesc.c:37-66): header
  {version,node_sz,name_sz,data_sz} then elements tagged
  MD_NODE(0x4e)/MD_NODE_END(0x45)/MD_PROP_VAL(0x76)/MD_PROP_STR(0x73)/
  MD_PROP_DATA(0x64)/MD_PROP_ARC(0x61)/MD_NOOP(0x20)/MD_LIST_END(0x00),
  each {tag,name_len,name_offset,{val | {data_len,data_offset}}}.
  PROP_ARC elements create back-pointers (cycles) - that is how the
  kernel discovers cpu->cache relationships.
* Hypercall address arguments are REAL addresses, not physical; the
  mdesc mblock table carries an RA-to-PA offset per memory block
  (init_64.c:940).  For this platform RA==PA is the honest simplification
  (offset 0 in every mblock) - recorded, never hidden.
* Node content the kernel actually parses:
  - "cpu" nodes (cpuid) back-pointed by "cache" nodes with
    level/type properties ("instn" in type, mdesc.c:911-917) - this
    is the core/cpu enumeration path;
  - "memory" mblock/mlgroup nodes: base+size+offset per block -
    the memory the kernel will manage.  The firmware/OS memory and
    device windows must be EXCLUDED from these blocks;
  - platform/console identity nodes feed /chosen and the sunhv
    console binding.

### 4.6 OF1275 client-interface service inventory (F2 spec, extracted round 63)

Call shape (proven at cif.S/console_64.c/tree_64.c): ordinary `call` to
the handler address passed in %o4 at kernel entry; %o0 = pointer to a
cell array [0]=service-name-ptr [1]=nargs [2]=nreturns [3..]=input
args, results written into the trailing cells.  String arguments are
passed by kernel-memory pointer.  The handler runs in the caller's
context (boot-phase contract, OS_FIRMWARE_ARCH.md section 3).

Device-tree navigation and properties (tree_64.c):
  "peer"(1,1) "child"(1,1) "parent"(1,1) - node handles, phandle is a
  firmware-chosen nonzero cookie; "finddevice"(1,1) - path string in,
  phandle out; "getproplen"(2,1); "getprop"(4,1) - node,propname,
  buffer,bufsize in / length out; "nextprop"(3,1) - iterate property
  names; "setprop"(4,1); "instance-to-package"(1,1);
  "instance-to-path"(3,1); "test"(1,1) - service existence probe,
  the kernel uses it to detect optional methods.

Console (console_64.c): "write"(3,1) - ihandle,buf,len in / written
  out.  The stdout ihandle comes from /chosen "stdout" property
  (prom_stdout, init_64.c:39).  v1: one console device node; its
  instance handle is static, write emits bytes into the platform
  console MMIO page - the kernel's prom_printf and early console both
  flow through exactly this one service.

Control/boot (misc_64.c): "exit"(0,0), "boot"(1,0), "enter"(0,0),
  "interpret"(1,1) (Forth command evaluation - v1 returns failure for
  everything; the kernel only uses it on non-critical paths),
  "SUNW,power-off"(0,0).  CPU control: "SUNW,start-cpu"(3,0),
  "SUNW,start-cpu-by-cpuid"(3,0), "SUNW,stop-self"(0,0),
  "SUNW,stop-cpu-by-cpuid"(1,0), "SUNW,idle-self"/"SUNW,sleep-self" -
  the SMP ladder stage implements these against the parked-thread
  handshake; the v1 single-cpu machine description makes them
  unreachable in the first boot.
  "SUNW,set-trap-table" (proven in head_64.S) - installs the OS trap
  table, v1 records and acknowledges; the T1's own trap architecture
  is hyperprivileged-clean because hypercalls vector through %htba
  independently of the guest %tba.

Memory/VM (memory.c + boot usage): the kernel queries memory layout
  through the device tree "memory" nodes / "reg" properties and calls
  "map"/"unmap" only on paths an identity-mapped boot can stub -
  extraction shows no map/unmap on the boot critical path before the
  kernel installs its own trap table and takes over the MMU.

## 5. Validation strategy

1. unit: firmware self-test hyperpriv-calls each implemented service
   directly and verifies semantics (console echo loop, demap behavior
   against locked TLB entries reusing the mmu_lock harness shape).
2. integration: the kernel boot log on the host console is the
   acceptance evidence per ladder stage (single-core -> SMT -> SMP ->
   walker/16-way/VIS2 comparisons), each stage recorded in DIAG_STATUS
   with the kernel log excerpt and the exact image provenance.

## 6. F4 kernel-boot contract extraction (round 63, head_64.S + hypervisor.h)

The following facts were extracted instruction-by-instruction from Linux
6.12.58 arch/sparc/kernel/head_64.S and arch/sparc/include/asm/hypervisor.h
while implementing the firmware. They are the authoritative F4 requirements.

### 6.1 The kernel runs HYPERPRIVILEGED on this platform

sun4v_init in head_64.S writes PRIMARY/SECONDARY context directly through
ASI_MMU (privileged hypervisor ASI operations), and niagara1_patch sets
tlb_type to hypervisor: Linux on Niagara class IS the hypervisor.  It
manages its own TLB fills, contexts and trap table at runtime.
Consequences for the firmware:

- No hypervisor MMU services are needed at runtime (mmu_map/demap etc.
  are guest-console-only features Linux never uses on Niagara).
- The firmware's job at boot is: device tree answers, the boot mapping,
  console hypercalls, and the machine description.  Everything MMU is
  the kernel's own hardware privilege.
- The firmware itself also runs hyperprivileged (it must, to write
  %htba/%hpstate at reset), so the world-switch complexity real
  hypervisors implement never exists here.  This is the documented
  simplification in OS_FIRMWARE_ARCH.md section 3.

### 6.2 Kernel probe strings (exact byte contracts)

- root node compatible: the kernel compares the first 5 bytes against
  "sun4v" (loop at head_64.S:327-337).  Root must answer "sun4v".
- /cpu node compatible: kernel compares prefix "SUNW,UltraSPARC-T"
  (17 bytes) then reads byte 17 as the chip-id character; '1' ->
  SUN4V_CHIP_NIAGARA1.  The /cpu alias node must answer
  "SUNW,UltraSPARC-T1" (fw_of.c implements exactly this).
- finddevice("/cpu") singular is probed separately from /cpus.

### 6.3 Boot prom-call sequence (head_64.S order)

1. peer(0) -> root node phandle
2. getprop(root, "compatible", buf, 64)
3. call-method("translate", mmu_ihandle, boot_va) and unmap dance for
   the boot mapping
4. call-method("map", mmu_ihandle, -1, roundup(ksize,4MB), KERNBASE,
   0, phys_addr) for the final kernel mapping
5. finddevice("/chosen"), getprop stdout/mmu/memory ihandles
6. finddevice("/cpu"), getprop compatible -> chip classification
7. sun4v_init: direct context register writes (hyperprivileged)
8. SUNW,set-trap-table(VA, computed_phys): the kernel hands BOTH the
   virtual address (arg1 = sparc64_ttable_tl0 linked VA) and its own
   physical computation (arg2 = VA - KERNBASE + kern_base).  Because
   the boot mapping is 1:1 VA==PA on this platform, writing arg1 into
   %tba is correct; the arg2 path is the general-case contract and is
   recorded here for completeness.
9. jump into startup_64 at KERNBASE

### 6.4 Hypercall ABI corrections made during F3 implementation

- mach_desc (0x01): the machine-description length returns in RET1 of
  the hypercall itself (hypervisor.h:111-131), both on success and on
  HV_EINVAL.  len==0 is the documented sizing probe.  There is NO
  pointer argument for the length - an earlier firmware draft had this
  wrong and it was corrected before bench validation.
- ta immediate encoding: `ta N` computes trap type tt = 0x100 + N.
  N >= 0x80 vectors through %htba (hyperprivileged software traps), so
  ta 0x80 lands at HTBA + 0x180*0x20 = HTBA + 0x3000.
- Trap-entry register contract proven in tlu_hyperv.v:1035-1048: trap
  entry INCREMENTS %gl (the global-register set selector), so the
  handler sees a fresh %g1-%g7 bank automatically and `done` restores
  the guest's globals.  Only %o/%l/%i registers are shared and must be
  saved/restored by hand in the dispatch glue.
- `done` resumes at tnpc (the instruction after ta), so the hypercall
  return path needs no tpc adjustment.

### 6.5 mdesc content requirements (from mdesc.c consumers)

- platform node: name + max-cpus (mdesc.c:795-810 reads max-cpus)
- cpu nodes under /cpus with: id, cpuid, clock-frequency, fwd arc to
  a cache node; cache nodes need level/type("instn")/size/line-size
  and a back arc to the cpu (core enumeration walks this pair)
- memory node with mblock properties: 24-byte big-endian triples
  (base, size, offset).  RA==PA means offset is always 0 here.

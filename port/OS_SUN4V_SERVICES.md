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

## 4. Interface extraction record (filled at kernel-build time)

For each sun4v service the kernel actually invokes, this table records
the exact encoding extracted from the kernel source/binary, the
implementation location in the firmware image, and the validation
evidence.  Empty until the kernel build exists - entries are never
written from memory or assumption.

| service | kernel call site | encoding | implementation | validation |
|---|---|---|---|---|
| (pending kernel build) | | | | |

## 5. Validation strategy

1. unit: firmware self-test hyperpriv-calls each implemented service
   directly and verifies semantics (console echo loop, demap behavior
   against locked TLB entries reusing the mmu_lock harness shape).
2. integration: the kernel boot log on the host console is the
   acceptance evidence per ladder stage (single-core -> SMT -> SMP ->
   walker/16-way/VIS2 comparisons), each stage recorded in DIAG_STATUS
   with the kernel log excerpt and the exact image provenance.

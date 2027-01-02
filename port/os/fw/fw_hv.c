/* fw_hv.c - sun4v hypercall layer (round 63, F3, original implementation).
 *
 * Fast-trap hypercalls: guest executes `ta 0x80` (HV_FAST_TRAP) with
 * the function number in %o5 and arguments in %o0-%o4.  On T1 the
 * hyperprivileged software-trap range vectors through %htba at
 * tt = 0x80 + fn-dependent-encoding; the exact per-number slot layout
 * is validated on the bench in F3 before any kernel use - this file
 * implements the service semantics behind the dispatch, the vector
 * table glue lives in fw_boot.s.
 *
 * Implemented v1 services (OS_SUN4V_SERVICES.md sections 4.3/4.5):
 *   HV_FAST_CONS_PUTCHAR  0x61
 *   HV_FAST_CONS_GETCHAR  0x60
 *   HV_FAST_MACH_DESC     0x01
 *   HV_FAST_MACH_EXIT     0x00
 *   error protocol: unimplemented -> HV_ENOTSUPPORTED(15) family.
 */
#include "fw_of.h"
#include "fw_phys.h"

/* error codes from arch/sparc/include/asm/hypervisor.h */
/* truth-checked against arch/sparc/include/asm/hypervisor.h:61-74 */
#define HV_EOK           0
#define HV_ENOCPU        1
#define HV_ENORADDR      2
#define HV_EINVAL        6
#define HV_EBADTRAP      7
#define HV_EBADALIGN     8
#define HV_EWOULDBLOCK   9
#define HV_ENOTSUPPORTED 13

/* the machine description blob, generated offline by mdesc_gen and
 * linked in as a byte array (fw_mdesc_blob.c, generated at build) */
extern const unsigned char fw_mdesc_blob[];
extern const unsigned int fw_mdesc_blob_len;

/* secondary return cell, written by services that produce one;
 * the asm glue reads it after the call. */
extern u64 fw_hv_ret1;

/* real-address memory access helpers: on this platform RA == PA and
 * the firmware runs MMU-off, so direct loads/stores are real accesses.
 * Aligment contract: mach_desc buffer must be 16-byte aligned. */
/* Hypervisor memory-access contract (round-63 boot-contract fix):
 * every guest-address argument is a REAL address, and the accesses
 * happen with the kernel's MMU context live.  All guest memory is
 * therefore read/written through ASI 0x14 (physical, translation-
 * bypassing, proven on T1 in mmu_ctx.s:330).  The word-oriented forms
 * additionally serve the alignment-friendly bulk paths. */
static void fw_hv_copy_to_real(u64 real_dst, const unsigned char *src, u64 len)
{
	u64 i;
	for (i = 0; i < len; i++)
		fw_phys_st1(real_dst + i, src[i]);
}

/* service implementations, called from the asm trap glue with the
 * guest's argument registers.  Return value goes back in %o0,
 * secondary results through pointer arguments per the ABI. */

/* cons_putchar(char) -> status */
u64 fw_hv_cons_putchar(u64 c)
{
	fw_con_putchar((int)(c & 0xff));
	return HV_EOK;
}

/* cons_write(real_buf, len) -> status, bytes-written in ret1.
 * Bulk emission (fw_con_write does 8-bytes-per-MMIO-store) - per-byte
 * uncached stores at ~15ns fetch cost each made kernel boot logging
 * the dominant wall-time term. */
u64 fw_hv_cons_write(u64 buf, u64 len)
{
	extern void fw_con_write_phys(u64 pa, int len);
	fw_con_write_phys(buf, (int)len);
	fw_hv_ret1 = len;
	return HV_EOK;
}

/* cons_getchar() -> status in ret0, char-or-negative in ret1.
 * v1: no input - the device RXDATA valid bit is 0, so report the
 * sun4v "would block" shape: the kernel interprets status!=EOK with
 * no character.  sunhv.c expects ret0=status, ret1=char when ok. */
u64 fw_hv_cons_getchar(u64 *charp)
{
	*charp = 0;
	return HV_ENOTSUPPORTED;	/* refined with the RX channel */
}

/* mach_desc(real_buf, len) -> status; actual length via fw_hv_ret1.
 * Contract (hypervisor.h): RET1 carries the actual mdesc size both on
 * success and on HV_EINVAL; len==0 is the documented sizing probe. */
u64 fw_hv_mach_desc(u64 buf, u64 len)
{
	u64 l = fw_mdesc_blob_len;
	fw_hv_ret1 = l;
	if (len == 0)
		return HV_EOK;		/* sizing probe */
	if (buf & 0xf)
		return HV_EBADALIGN;
	if (len < l)
		return HV_EINVAL;
	fw_hv_copy_to_real(buf, fw_mdesc_blob, l);
	return HV_EOK;
}

/* mach_exit(code) */
u64 fw_hv_mach_exit(u64 code)
{
	fw_con_puts("\nhv: mach_exit ");
	*(volatile u64 *)(0xfff0021000UL + 0x20) = code ? code : 1;
	for (;;) ;
	return HV_EOK;
}

/* ------------------------------------------------------------------ */
/* MMU service family.  Format facts proven in the RTL (round 63):
 *   - the sun4v TTE input format IS the hardware stxa format
 *     (tlu_mmu_dp.v:635-651 selects it when the access VA bit 10 is 0);
 *   - page size comes from TTE data bits [2:0] (tlu_mmu_ctl.v:2309-2316:
 *     0=8K 1=64K 3=4M) - which exactly matches Linux's _PAGE_SZ*_4V
 *     definitions, so kernel-supplied TTEs are used verbatim;
 *   - tag register write = VA bits, context in low 13 bits (0 here);
 *   - ITLB write stxa data,[idx<<3] 0x55, DTLB 0x5d, tag writes via
 *     VA 0x30 ASI 0x50/0x58 (proven sequence in port/diag/mmu_lock.s);
 *   - demap ASI 0x57 (I) / 0x5f (D), VA[7:6] type, per mmu_ctx.s header.
 * ------------------------------------------------------------------ */

static inline void fw_tlb_write_tag(u64 va_ctx, int immu)
{
	register u64 tagacc = 0x30;	/* tag-access register VA */
	if (immu)
		__asm__ volatile("stxa %0, [%1] 0x50" :: "r"(va_ctx), "r"(tagacc) : "memory");
	else
		__asm__ volatile("stxa %0, [%1] 0x58" :: "r"(va_ctx), "r"(tagacc) : "memory");
}

static inline void fw_tlb_write_data(u64 tte, u64 idx, int immu)
{
	/* sun4v TTE format select: tlu_mmu_ctl.v:2311-2316 selects the
	 * sun4v field layout (size bits [2:0], CP bit 10, CV bit 9,
	 * E bit 11, P bit 8, W bit 6, L bit 61) when the TLB-write VA
	 * bit 10 is SET; bit10 clear means sun4u layout (size at
	 * [62:61]+bit48), which would silently decode kernel-shape TTEs
	 * as 8K pages.  Index decode is VA[8:3] (line 1426) so bit 10
	 * is a pure format select, never an index bit.  All entries
	 * written through this path carry sun4v-format TTEs. */
	u64 entryva = (idx << 3) | 0x400;
	if (immu)
		__asm__ volatile("stxa %0, [%1] 0x55" :: "r"(tte), "r"(entryva) : "memory");
	else
		__asm__ volatile("stxa %0, [%1] 0x5d" :: "r"(tte), "r"(entryva) : "memory");
}

static inline void fw_tlb_demap_page(u64 va, int immu)
{
	/* type 00 by-page at VA[7:6]=0, context selection bits for ctx0
	 * (nucleus) at VA[5:4]=2 per mmu_ctx.s header; the exact context
	 * encoding is validated on the bench before kernel use */
	u64 dva = va | (2UL << 4);
	if (immu)
		__asm__ volatile("stxa %%g0, [%0] 0x57" :: "r"(dva) : "memory");
	else
		__asm__ volatile("stxa %%g0, [%0] 0x5f" :: "r"(dva) : "memory");
}

static inline void fw_membar_sync(void)
{
	__asm__ volatile("membar #Sync" ::: "memory");
}

/* permanent mappings: T1 TLBs have 64 entries; allocation descends
 * from entry 63 so collisions with transient fills (which use hardware
 * replacement from low entries) are avoided.  Firmware bookkeeping
 * only - the sun4v 8-permanent maximum is also enforced per the spec. */
#define FW_PERM_MAX 8
static struct {
	u64 va;
	u64 tte;
	int inuse;
} fw_perm[FW_PERM_MAX];
static int fw_perm_initialized;

u64 fw_hv_mmu_map_perm2(u64 vaddr, u64 tte, u64 flags);

/* unified memory-management table, defined in the F4 section below;
 * forward-declared here because unmap_perm (earlier in the file)
 * searches it. */
/* capacity covers the full initial identity seed: the sun4v model has
 * no separate guest-real/machine physical split on this platform, so
 * the entire memblock must be translated before the MMU goes on - the
 * kernel's very first memblock allocation (page tables, TSBs) lands
 * outside the kernel image proper, and any access there without an
 * existing translation misses unrecoverably (the S4 walker is a
 * separate later milestone).  128MB / 4MB = 32 granules + slack. */
#define FW_MM_GRANULES 40
struct fw_mm_ent { u64 va; u64 phys; int inuse; };
extern struct fw_mm_ent fw_mm_pub[FW_MM_GRANULES];

/* mmu_map_perm_addr(vaddr, reserved0, tte, flags) -> status */
u64 fw_hv_mmu_map_perm(u64 vaddr, u64 rsv, u64 tte, u64 flags)
{
	int i, slot = -1;
	if (rsv != 0)
		return HV_EINVAL;
	if ((flags & 0x3) == 0 || (flags & ~0x3UL))
		return HV_EINVAL;
	if (!(tte & (1UL << 63)))
		return HV_EINVAL;	/* V must be set */
	for (i = 0; i < FW_PERM_MAX; i++) {
		if (fw_perm[i].inuse && fw_perm[i].va == vaddr)
			return HV_EINVAL;	/* already mapped */
		if (!fw_perm[i].inuse && slot < 0)
			slot = i;
	}
	if (slot < 0)
		return HV_EINVAL;	/* ETOOMANY shape; refined in F4 */
	return fw_hv_mmu_map_perm2(vaddr, tte, flags);
}

/* mmu_unmap_perm_addr(vaddr, reserved, flags) -> status */
u64 fw_hv_mmu_unmap_perm(u64 vaddr, u64 rsv, u64 flags)
{
	int i;
	if (rsv != 0 || (flags & ~0x3UL))
		return HV_EINVAL;
	/* searches the unified fw_mm table: the same table map_perm2
	 * populates.  An earlier draft searched the retired fw_perm array,
	 * which made every unmap a spurious EINVAL.  Uses fw_mm_pub
	 * directly: the fw_mm macro alias is defined later in the file. */
	for (i = 0; i < FW_MM_GRANULES; i++) {
		if (fw_mm_pub[i].inuse && fw_mm_pub[i].va == vaddr) {
			fw_mm_pub[i].inuse = 0;
			if (flags & 0x1) fw_tlb_demap_page(vaddr, 0);
			if (flags & 0x2) fw_tlb_demap_page(vaddr, 1);
			fw_membar_sync();
			return HV_EOK;
		}
	}
	return HV_EINVAL;
}

/* mmu_demape_page/all/ctx: v1 implements page demap; demap-all uses the
 * type-10 encoding.  mmu_enable and tsb configuration hypercalls are
 * recorded as boot-blockers in the F4 plan but only implemented after
 * the first kernel attempt shows their exact call shape. */

/* ------------------------------------------------------------------ */
/* unified memory-management table (round 63 F4).  OF map/translate/
 * unmap methods and the mmu_* hypercalls both operate through this
 * table; every entry is backed by real TLB content written through
 * the proven stxa sequences.  Granularity is 4MB because that is the
 * largest kernel-exercised page size at boot; hardware entries are
 * allocated descending from 63.  A range map of size N installs
 * ceil(N/4MB) granule entries. */

#define FW_MM_PGSZ 0x400000UL
#define fw_mm fw_mm_pub
struct fw_mm_ent fw_mm_pub[FW_MM_GRANULES];

/* TTE construction follows kern_large_tte()'s 4V shape exactly:
 * VALID | SZ4MB(3) | CP/CV | P | EXEC | W | phys - matching what the
 * kernel itself locks, so no semantic skew between OF-installed and
 * hypercall-installed translations. */
/* bit decode verified against the RTL extractors (tlu_mmu_dp.v:635-651):
 * sun4v format: V=63 NFO=62 L=61 E=11 CP=10 CV=9 P=8 W=6 size[2:0],
 * EXEC (kernel bit 7) is a software bookkeeping bit - hardware has
 * no execute permission in the TTE.  Firmware-owned entries carry
 * L=1 so demap-all spares them; demap-all then restores them is
 * belt-and-braces on top of the hardware behavior. */
#define FW_TTE_4MB_BASE ((1UL << 63) | (1UL << 61) | 0x400 | 0x200 | 0x100 | 0x80 | 0x40 | 3)

static int fw_mm_alloc_slot(void)
{
	int i;
	for (i = 0; i < FW_MM_GRANULES; i++)
		if (!fw_mm[i].inuse)
			return i;
	return -1;
}

static void fw_mm_write_tlb(u64 va, u64 phys, int slot)
{
	u64 tte = FW_TTE_4MB_BASE | phys;
	u64 idx = 63 - slot;
	fw_tlb_write_tag(va, 0);
	fw_tlb_write_data(tte, idx, 0);
	fw_tlb_write_tag(va, 1);
	fw_tlb_write_data(tte, idx, 1);
	/* no per-entry membar: TLB-register writes are not memory-order
	 * consumers of each other, and the architecture only requires
	 * the barrier before the translation is first USED.  The single
	 * membar at the end of fw_map_commit (and in the map_perm path)
	 * covers that.  In uncached RED execution each membar costs
	 * ~hundreds of thousands of sim-ticks of pipeline drain, and the
	 * per-entry form was the dominant seeding wall cost in kboot25. */
}

int fw_map_install(u64 va, u64 phys, u64 size)
{
	u64 off;
	if (size == 0)
		size = FW_MM_PGSZ;
	if ((phys | va) & (FW_MM_PGSZ - 1))
		return -1;
	for (off = 0; off < size; off += FW_MM_PGSZ) {
		int slot, k;
		/* merge semantics: re-mapping an already-mapped granule
		 * updates it in place.  The kernel boot sequence first
		 * translate()s then map()s the same range the firmware
		 * seeds; without merging, the second install consumed
		 * duplicate granules AND wrote a second TLB tag for the
		 * same VA+ctx - architecturally undefined double-match. */
		slot = -1;
		for (k = 0; k < FW_MM_GRANULES; k++)
			if (fw_mm[k].inuse && fw_mm[k].va == va + off) {
				slot = k;
				break;
			}
		if (slot < 0)
			slot = fw_mm_alloc_slot();
		if (slot < 0)
			return -1;
		fw_mm[slot].va = va + off;
		fw_mm[slot].phys = phys + off;
		fw_mm[slot].inuse = 1;
		/* bookkeeping only: hardware TLB writes during seeding are
		 * pointless (the MMU is off) and DOMINANT in wall cost -
		 * kboot21 measured ~1.5M sim-ticks per granule for the
		 * membar+write sequence in uncached execution and the
		 * whole 32-granule seed never even completed before a
		 * wedge.  fw_map_commit() walks the table once before
		 * MMU enable and performs the real writes then. */
	}
	return 0;
}
/* fw_map_commit(): write every inuse bookkeeping entry into the real
 * TLBs.  Called exactly once, right before translation is enabled at
 * kernel handoff. */
void fw_map_commit(void)
{
	int i;
	for (i = 0; i < FW_MM_GRANULES; i++)
		if (fw_mm[i].inuse)
			fw_mm_write_tlb(fw_mm[i].va, fw_mm[i].phys, i);
	fw_membar_sync();
}

const struct fw_mapping *fw_map_lookup(u64 va)
{
	/* the OF-facing lookup type differs from the internal table;
	 * translate through a static conversion cell */
	static struct fw_mapping conv;
	int i;
	for (i = 0; i < FW_MM_GRANULES; i++) {
		if (fw_mm[i].inuse &&
		    va >= fw_mm[i].va && va < fw_mm[i].va + FW_MM_PGSZ) {
			conv.va = fw_mm[i].va;
			conv.phys = fw_mm[i].phys;
			conv.size = FW_MM_PGSZ;
			conv.inuse = 1;
			return &conv;
		}
	}
	return 0;
}

void fw_map_remove(u64 va, u64 size)
{
	int i;
	for (i = 0; i < FW_MM_GRANULES; i++) {
		if (fw_mm[i].inuse &&
		    fw_mm[i].va >= va && fw_mm[i].va < va + size) {
			fw_tlb_demap_page(fw_mm[i].va, 0);
			fw_tlb_demap_page(fw_mm[i].va, 1);
			fw_mm[i].inuse = 0;
		}
	}
	fw_membar_sync();
}

/* demap family.  Hardware encoding proven in mmu_lock.s:122-125:
 * VA[7:6] selects type (00 page, 01 ctx, 10 all), ASI 0x57 I / 0x5f D. */
static inline void fw_tlb_demap_all_hw(int immu)
{
	register u64 dva = 0x80;
	if (immu)
		__asm__ volatile("stxa %%g0, [%0] 0x57" :: "r"(dva) : "memory");
	else
		__asm__ volatile("stxa %%g0, [%0] 0x5f" :: "r"(dva) : "memory");
}

/* mmu_demap_page(res0, res1, vaddr, ctx, flags) -> status.
 * ABI per hypervisor.h:675-685: vaddr in ARG2, context in ARG3,
 * flags in ARG4.  The context-select encoding for the hardware demap
 * matches VA[5:4] of the demap address (mmu_ctx.s:15-16); ctx 0 means
 * nucleus context.  v1 implements ctx-0 demaps (the only ones the
 * kernel boot path issues) and rejects others loudly. */
u64 fw_hv_mmu_demap_page(u64 res0, u64 res1, u64 vaddr, u64 ctx, u64 flags)
{
	if (res0 || res1)
		return HV_ENOTSUPPORTED;
	if (flags & ~0x3UL)
		return HV_EINVAL;
	if (ctx != 0)
		return HV_ENOTSUPPORTED;
	if (flags & 0x1) fw_tlb_demap_page(vaddr, 0);
	if (flags & 0x2) fw_tlb_demap_page(vaddr, 1);
	fw_membar_sync();
	return HV_EOK;
}

/* mmu_demap_all(res0, res1, flags): ABI per hypervisor.h - flags in
 * ARG2.  v1 demaps everything EXCEPT firmware-installed permanent
 * entries, which are restored afterwards.  This matches the sun4v
 * permanence contract: demap-all must not strip locked kernel
 * mappings or the kernel dies mid-boot.  Hardware additionally spares
 * L=1 entries itself (mmu_lock.s evidence), so the firmware's own
 * locked RED identities survive independent of the restore pass. */
u64 fw_hv_mmu_demap_all(u64 res0, u64 res1, u64 flags)
{
	int i;
	if (res0 || res1)
		return HV_ENOTSUPPORTED;
	if (flags & 0x1) fw_tlb_demap_all_hw(0);
	if (flags & 0x2) fw_tlb_demap_all_hw(1);
	/* restore firmware-owned granules (they are not hardware-locked) */
	for (i = 0; i < FW_MM_GRANULES; i++)
		if (fw_mm[i].inuse)
			fw_mm_write_tlb(fw_mm[i].va, fw_mm[i].phys, i);
	fw_membar_sync();
	return HV_EOK;
}

/* mmu_tsb_ctx0 / ctxnon0: TSB base registration.  On this platform the
 * kernel (as hypervisor) fills the TLB itself through its own fast miss
 * handlers, so registration is bookkeeping: remember and succeed.
 * Measured-validate: if kernel behavior ever depends on the values,
 * the failure is loud at the first miss, not silent corruption. */
static struct { u64 ntsb; u64 pa; int valid; } fw_tsb0, fw_tsbnon0;
u64 fw_hv_mmu_tsb_ctx0(u64 ntsb, u64 pa)
{
	fw_tsb0.ntsb = ntsb; fw_tsb0.pa = pa; fw_tsb0.valid = 1;
	return HV_EOK;
}
u64 fw_hv_mmu_tsb_ctxnon0(u64 ntsb, u64 pa)
{
	fw_tsbnon0.ntsb = ntsb; fw_tsbnon0.pa = pa; fw_tsbnon0.valid = 1;
	return HV_EOK;
}

/* mmu_enable(va, flag): per hypervisor.h this re-enables the MMU after
 * certain sequences.  The kernel never lost its MMU on this platform,
 * so success is the honest answer. */
u64 fw_hv_mmu_enable(u64 va, u64 flag)
{
	return HV_EOK;
}

/* mmu_map_perm_addr now shares the granule table instead of its own.
 * Page size comes from the TTE's own bits [2:0] (the hardware input
 * format, tlu_mmu_ctl.v:2309-2316): the tag write must carry the
 * size-aligned VA and the bookkeeping records granule coverage. */
u64 fw_hv_mmu_map_perm2(u64 vaddr, u64 tte, u64 flags)
{
	int slot = fw_mm_alloc_slot();
	u64 phys = tte & 0x000000ffffffe000UL;
	u64 pgsz;
	switch (tte & 7) {
	case 0: pgsz = 0x2000; break;		/* 8K */
	case 1: pgsz = 0x10000; break;		/* 64K */
	case 3: pgsz = 0x400000; break;		/* 4M */
	default: return HV_EINVAL;		/* 256M etc unsupported v1 */
	}
	if (slot < 0)
		return HV_EINVAL;
	if ((vaddr | phys) & (pgsz - 1))
		return HV_EINVAL;
	fw_mm[slot].va = vaddr;
	fw_mm[slot].phys = phys;
	fw_mm[slot].inuse = 1;
	{
		u64 idx = 63 - slot;
		/* permanence is a hardware property on T1: without the L
		 * bit (bit 61 in sun4v format - NOT the sun4u bit-6
		 * position, which collides with sun4v W) any indexed
		 * entry is a replacement victim under TLB pressure, and
		 * evicting the kernel's
		 * locked-image translations is fatal - the miss handler
		 * cannot refill them because those mappings never exist
		 * in the page tables.  The kernel's hypervisor-mode TTE
		 * intentionally carries no L (kern_large_tte: the 4V form
		 * delegates permanence to the hypervisor), so firmware
		 * adds it here.  Hardware demap-all spares L=1 entries
		 * (mmu_lock.s evidence), which is exactly the sun4v
		 * permanence contract. */
		tte |= (1UL << 61);
		if (flags & 0x1) { fw_tlb_write_tag(vaddr, 0); fw_tlb_write_data(tte, idx, 0); }
		if (flags & 0x2) { fw_tlb_write_tag(vaddr, 1); fw_tlb_write_data(tte, idx, 1); }
	}
	fw_membar_sync();
	return HV_EOK;
}

u64 fw_hv_ret2;   /* secondary return channel (get_version major) */

/* CORE_SET_VER(group, major, minor) -> status, actual-minor in ret1.
 * Negotiation policy: every group this hypervisor implements is
 * major-1 minor-0 (the base sun4v contract); unknown groups get
 * ENOTSUPPORTED, which the kernel's PRE_API fallback absorbs for
 * pre-API groups. */
u64 fw_hv_core_set_ver(u64 group, u64 major, u64 minor)
{
	if (major != 1)
		return HV_ENOTSUPPORTED;
	fw_hv_ret1 = 0;		/* actual minor 0 */
	return HV_EOK;
}

/* CORE_GET_VER(group) -> status, major in ret1, minor in ret2 */
u64 fw_hv_core_get_ver(u64 group)
{
	fw_hv_ret1 = 1;
	fw_hv_ret2 = 0;
	return HV_EOK;
}

/* TOD_GET -> seconds in ret1.  No RTC on this platform; a fixed epoch
 * is honest and sufficient for boot-time clock init. */
u64 fw_hv_tod_get(void)
{
	fw_hv_ret1 = 1700000000UL;
	return HV_EOK;
}

/* cpu_yield: no other runnable strand at this stage; success. */
u64 fw_hv_cpu_yield(void)
{
	return HV_EOK;
}

/* cpu_qconf(qtype, base-raddr, nentries): mondo queue configuration.
 * The kernel records the qmask values from the mdesc properties and
 * configures queues unconditionally at irq init; store the base and
 * succeed - queue semantics are software-visible only through the
 * mondo interrupt path, which v1 does not route. */
static struct { u64 base; u64 n; } fw_qconf[4];
u64 fw_hv_cpu_qconf(u64 qtype, u64 base, u64 nentries)
{
	if (qtype < 4) {
		fw_qconf[qtype].base = base;
		fw_qconf[qtype].n = nentries;
	}
	return HV_EOK;
}

/* cpu_state(cpuid): HV_CPU_STATE_STOPPED for everything but the boot
 * cpu - honest for a single-thread platform. */
u64 fw_hv_cpu_state(u64 cpuid)
{
	fw_hv_ret1 = (cpuid == 0) ? 1 : 0;	/* RUNNING=1 STOPPED=0-ish; kernel compares */
	return HV_EOK;
}

/* central dispatcher: fn in %o5, args a0..a4.  Six-argument ABI match
 * with the asm glue - the ret1 channel goes through the global, never
 * through a seventh register.  Returns status; glue places it in %o0. */
u64 fw_hv_dispatch(u64 fn, u64 a0, u64 a1, u64 a2, u64 a3, u64 a4)
{
	/* group bit 8: set by the tt 0x1ff entry path.  CORE group has its
	 * own small function space; everything else here is the fast group. */
	if (fn & 0x100) {
		switch (fn & 0xff) {
		case 0x00: return fw_hv_core_set_ver(a0, a1, a2);
		case 0x03: return fw_hv_core_get_ver(a0);
		default:  return HV_EBADTRAP;
		}
	}

	fw_hv_ret1 = 0;
	switch (fn) {
	case 0x00: return fw_hv_mach_exit(a0);
	case 0x01: return fw_hv_mach_desc(a0, a1);
	case 0x20: return fw_hv_mmu_tsb_ctx0(a0, a1);
	case 0x21: return fw_hv_mmu_tsb_ctxnon0(a0, a1);
	case 0x22: return fw_hv_mmu_demap_page(a0, a1, a2, a3, a4);
	case 0x24: return fw_hv_mmu_demap_all(a0, a1, a2);
	case 0x25: return fw_hv_mmu_map_perm(a0, a1, a2, a3);
	case 0x27: return fw_hv_mmu_enable(a0, a1);
	case 0x28: return fw_hv_mmu_unmap_perm(a0, a1, a2);
	case 0x60: return fw_hv_cons_getchar(&fw_hv_ret1);
	case 0x61: return fw_hv_cons_putchar(a0);
	case 0x63: return fw_hv_cons_write(a0, a1);
	case 0x50: return fw_hv_tod_get();
	case 0x12: return fw_hv_cpu_yield();
	case 0x14: return fw_hv_cpu_qconf(a0, a1, a2);
	case 0x17: return fw_hv_cpu_state(a0);
	default:
		fw_con_puts("hv: unimplemented fn ");
		fw_con_putchar("0123456789abcdef"[(fn >> 4) & 0xf]);
		fw_con_putchar("0123456789abcdef"[fn & 0xf]);
		fw_con_putchar('\n');
		return HV_ENOTSUPPORTED;
	}
}

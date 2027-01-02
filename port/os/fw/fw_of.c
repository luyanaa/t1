/* fw_of.c - mini-OpenFirmware: static device tree + client interface
 * service implementations (round 63 F2, original implementation).
 *
 * The tree models exactly the platform this firmware boots:
 * one UltraSPARC-T1-derived core complex, the platform console device
 * (bench-answered MMIO page, OS_MEMMAP.md section 4), memory as
 * supplied at build time.  Content grows with the kernel-boot ladder;
 * the navigation/dispatch machinery here is content-independent.
 */
#include "fw_of.h"
#include "fw_phys.h"

typedef unsigned long size_t;
extern size_t strlen(const char *);
extern int strcmp(const char *, const char *);
extern int strncmp(const char *, const char *, size_t);
extern char *strcpy(char *, const char *);
extern void *memcpy(void *, const void *, size_t);
extern void *memset(void *, int, size_t);

/* ------------------------------------------------------------------ */
/* console: platform MMIO page (OS_MEMMAP.md section 4)               */
/* ------------------------------------------------------------------ */
#define CON_PAGE 0xfff0021000UL
#define CON_TXDATA ((volatile u64 *)(CON_PAGE + 0x00))
#define CON_TXBLK  ((volatile u64 *)(CON_PAGE + 0x40))
#define CON_TXCNT  ((volatile u64 *)(CON_PAGE + 0x48))

void fw_con_putchar(int c)
{
	*CON_TXDATA = (u64)(unsigned char)c;
}

/* bulk emission: pack up to 8 bytes big-endian into a doubleword and
 * emit them in one uncached store (CONSOLE_TXBLK device semantics,
 * OS_MEMMAP.md section 4 extension).  Short tails set TXCNT first so
 * pad bytes never reach the host stream. */
void fw_con_write(const char *s, int len)
{
	while (len >= 8) {
		u64 w = ((u64)(unsigned char)s[0] << 56) |
			((u64)(unsigned char)s[1] << 48) |
			((u64)(unsigned char)s[2] << 40) |
			((u64)(unsigned char)s[3] << 32) |
			((u64)(unsigned char)s[4] << 24) |
			((u64)(unsigned char)s[5] << 16) |
			((u64)(unsigned char)s[6] << 8) |
			((u64)(unsigned char)s[7]);
		*CON_TXBLK = w;
		s += 8;
		len -= 8;
	}
	if (len) {
		u64 w = 0;
		int i;
		*CON_TXCNT = (u64)len;
		for (i = 0; i < len; i++)
			w |= (u64)(unsigned char)s[i] << (56 - 8 * i);
		*CON_TXBLK = w;
		*CON_TXCNT = 0;
	}
}

/* physical-memory input twin of fw_con_write: the source bytes live in
 * GUEST memory at real addresses (hypercall/CIF contract).  Same bulk
 * emission path; byte loads go through ASI 0x14. */
void fw_con_write_phys(u64 pa, int len)
{
	while (len >= 8) {
		u64 w = (fw_phys_ld1(pa)     << 56) |
			(fw_phys_ld1(pa + 1) << 48) |
			(fw_phys_ld1(pa + 2) << 40) |
			(fw_phys_ld1(pa + 3) << 32) |
			(fw_phys_ld1(pa + 4) << 24) |
			(fw_phys_ld1(pa + 5) << 16) |
			(fw_phys_ld1(pa + 6) << 8)  |
			(fw_phys_ld1(pa + 7));
		*CON_TXBLK = w;
		pa += 8;
		len -= 8;
	}
	if (len) {
		u64 w = 0;
		int i;
		*CON_TXCNT = (u64)len;
		for (i = 0; i < len; i++)
			w |= fw_phys_ld1(pa + i) << (56 - 8 * i);
		*CON_TXBLK = w;
		*CON_TXCNT = 0;
	}
}

/* guest-string helpers: CIF service names and string arguments are
 * NUL-terminated strings in guest memory at real addresses.  Copied
 * into bounded local buffers - malformed input truncates, never
 * overruns. */
static void fw_phys_readstr(u64 pa, char *dst, int cap)
{
	int i = 0;
	while (i < cap - 1) {
		unsigned long long c = fw_phys_ld1(pa + i);
		dst[i] = (char)c;
		if (!c) return;
		i++;
	}
	dst[i] = 0;
}

static int fw_lstr_eq(const char *a, const char *b)
{
	while (*a && *b) {
		if (*a != *b) return 0;
		a++; b++;
	}
	return *a == *b;
}

void fw_con_puts(const char *s)
{
	/* length first, then one bulk write: keeps the MMIO transaction
	 * count at ceil(len/8) instead of len */
	int len = 0;
	while (s[len]) len++;
	fw_con_write(s, len);
}

static void fw_con_hex(u64 v)
{
	int i;
	fw_con_puts("0x");
	for (i = 60; i >= 0; i -= 4)
		fw_con_putchar("0123456789abcdef"[(v >> i) & 0xf]);
}

static void fw_con_dec(long v)
{
	char buf[24];
	int i = 23;
	int neg = 0;
	buf[i] = 0;
	if (v < 0) { neg = 1; v = -v; }
	if (!v) buf[--i] = '0';
	while (v) { buf[--i] = '0' + (v % 10); v /= 10; }
	if (neg) buf[--i] = '-';
	fw_con_puts(&buf[i]);
}

/* ------------------------------------------------------------------ */
/* the static device tree                                             */
/* ------------------------------------------------------------------ */

static const u32 one_cell = 1;

/* helper macro to store integer properties as big-endian cells:
 * the OF convention is big-endian cells in memory.  We author values
 * as u32 arrays already byte-swapped for the big-endian target, so a
 * plain u32 constant IS its own big-endian byte sequence when stored
 * in big-endian memory.  No conversion needed on this target. */

/* / root node */
static const struct fw_prop root_props[] = {
	{ "name", "SUNW,t1-osplat", sizeof("SUNW,t1-osplat") },
	{ "compatible", "sun4v", 6 },	/* the probe string, see
					 * OS_SUN4V_SERVICES.md 4.1 */
	{ "device_type", "bootrom", sizeof("bootrom") },
};

/* /chosen */
static u32 chosen_stdout_cell;		/* patched at init with the ihandle */
static u32 chosen_mmu_cell;		/* virtual-memory instance ihandle */
static u32 chosen_mem_cell;		/* memory instance ihandle */
static const char bootargs_default[] = "";
static struct fw_prop chosen_props[] = {
	{ "bootargs", bootargs_default, sizeof(bootargs_default) },
	{ "stdout", &chosen_stdout_cell, 4 },
	{ "stdin", &chosen_stdout_cell, 4 },
	{ "mmu", &chosen_mmu_cell, 4 },
	{ "memory", &chosen_mem_cell, 4 },
};

/* /platform console device: the sunhv-compatible console */
static const struct fw_prop console_props[] = {
	{ "name", "console", sizeof("console") },
	{ "compatible", "qca,console", sizeof("qca,console") },
	{ "device_type", "serial", sizeof("serial") },
};

/* /memory - content filled per boot map at init time (v1 static) */
static u64 mem_reg[4];	/* addr,size pairs, big-endian cells */
static struct fw_prop memory_props[] = {
	{ "name", "memory", sizeof("memory") },
	{ "device_type", "memory", sizeof("memory") },
	{ "reg", mem_reg, sizeof(mem_reg) },
};

/* /cpus and one cpu */
static const struct fw_prop cpus_props[] = {
	{ "name", "cpus", sizeof("cpus") },
};
static u32 cpu_clock[1] = { 1000000000U };	/* nominal; informational */
static struct fw_prop cpu_props[] = {
	{ "name", "cpu", sizeof("cpu") },
	{ "device_type", "cpu", sizeof("cpu") },
	{ "compatible", "SUNW,UltraSPARC-T1", 19 },
	{ "clock-frequency", cpu_clock, 4 },
	{ "cpuid", &one_cell, 4 },	/* patched to 0 at init */
};

static struct fw_node n_console = {
	"console", 0, 0, 0, console_props,
	sizeof(console_props) / sizeof(console_props[0]), 5, 1,
};
static struct fw_node n_memory = {
	"memory", 0, 0, 0, memory_props,
	sizeof(memory_props) / sizeof(memory_props[0]), 4, 0,
};
static const struct fw_prop vmem_props[] = {
	{ "name", "virtual-memory", sizeof("virtual-memory") },
};
static struct fw_node n_vmem = {
	"virtual-memory", 0, 0, 0, vmem_props,
	sizeof(vmem_props) / sizeof(vmem_props[0]), 6, 0,
};
/* the kernel probes finddevice("/cpu") singular (head_64.S), distinct
 * from the /cpus container */
static const struct fw_prop cpualias_props[] = {
	{ "name", "cpu", sizeof("cpu") },
	{ "device_type", "cpu", sizeof("cpu") },
	/* byte 17 must be the cpu id character: the kernel's head_64.S
	 * compares the prefix "SUNW,UltraSPARC-T" and reads byte 17 to
	 * classify the chip - '1' selects SUN4V_CHIP_NIAGARA1, the only
	 * correct value for T1. */
	{ "compatible", "SUNW,UltraSPARC-T1", 19 },
};
static struct fw_node n_cpualias = {
	"cpu", 0, 0, 0, cpualias_props,
	sizeof(cpualias_props) / sizeof(cpualias_props[0]), 8, 0,
};
static struct fw_node n_cpu0 = {
	"cpu@0", 0, 0, 0, cpu_props,
	sizeof(cpu_props) / sizeof(cpu_props[0]), 7, 0,
};
static struct fw_node n_cpus = {
	"cpus", 0, 0, 0, cpus_props,
	sizeof(cpus_props) / sizeof(cpus_props[0]), 3, 0,
};
/* /openprom: prom_init halts without it (prom/init_64.c) - requires a
 * "version" string property.  Original content for this platform. */
static const char openprom_version[] = "T1-OSFW 1.0";
static struct fw_prop openprom_props[] = {
	{ "name", "openprom", sizeof("openprom") },
	{ "version", openprom_version, sizeof(openprom_version) },
};
static struct fw_node n_openprom = {
	"openprom", 0, 0, 0, openprom_props,
	sizeof(openprom_props) / sizeof(openprom_props[0]), 9, 0
};

static struct fw_node n_chosen = {
	"chosen", 0, 0, 0, chosen_props,
	sizeof(chosen_props) / sizeof(chosen_props[0]), 2, 0,
};
struct fw_node fw_tree_root = {
	"", 0, 0, 0, root_props,
	sizeof(root_props) / sizeof(root_props[0]), 1, 0,
};

/* stdout ihandle: v1 static instance for the console device.
 * Instance handles are firmware cookies: encode (phandle<<8)|inst. */
u32 fw_chosen_stdout_ihandle;

static void fw_tree_init(void)
{
	/* parent/child/sibling linkage (static structure, linked at
	 * runtime so the table stays readable top-down) */
	fw_tree_root.child = &n_chosen;
	n_chosen.parent = &fw_tree_root;
	n_chosen.sibling = &n_cpus;
	n_cpus.parent = &fw_tree_root;
	n_cpus.child = &n_cpu0;
	n_cpus.sibling = &n_console;
	n_cpu0.parent = &n_cpus;
	n_console.parent = &fw_tree_root;
	n_console.sibling = &n_memory;
	n_memory.parent = &fw_tree_root;
	n_memory.sibling = &n_vmem;
	n_vmem.parent = &fw_tree_root;
	n_vmem.sibling = &n_cpualias;
	n_cpualias.parent = &fw_tree_root;
	n_cpualias.sibling = &n_openprom;
	n_openprom.parent = &fw_tree_root;

	fw_chosen_stdout_ihandle = (n_console.phandle << 8) | 1;
	chosen_stdout_cell = fw_chosen_stdout_ihandle;
	chosen_mmu_cell = (n_vmem.phandle << 8) | 1;
	chosen_mem_cell = (n_memory.phandle << 8) | 1;

	/* memory map v1: low DRAM window 0x0..0x07ffffff (128 MiB of
	 * the preloadable low space); adjusted with the real memory
	 * blocks when the mdesc/memory layout work lands (F4). */
	mem_reg[0] = 0;
	mem_reg[1] = 0x08000000UL;
	mem_reg[2] = 0;
	mem_reg[3] = 0;
}

/* ------------------------------------------------------------------ */
/* tree navigation                                                    */
/* ------------------------------------------------------------------ */

static struct fw_node *fw_node_by_phandle(u32 ph)
{
	/* linear walk of the static tree; it has 6 nodes */
	struct fw_node *stack[8];
	int sp = 0;
	stack[sp++] = &fw_tree_root;
	while (sp) {
		struct fw_node *n = stack[--sp];
		if (n->phandle == ph) return n;
		if (n->child) stack[sp++] = n->child;
		if (n->sibling) stack[sp++] = n->sibling;
	}
	return 0;
}

static const struct fw_prop *fw_find_prop(struct fw_node *n, const char *name)
{
	u32 i;
	for (i = 0; i < n->nprops; i++)
		if (!strcmp(n->props[i].name, name))
			return &n->props[i];
	return 0;
}

/* path resolution: absolute paths only in v1, components separated
 * by '/', with optional unit-address part matched verbatim. */
static struct fw_node *fw_finddevice(const char *path)
{
	struct fw_node *cur;
	char comp[64];
	int ci;

	if (path[0] != '/')
		return 0;
	cur = &fw_tree_root;
	path++;
	if (!*path)
		return cur;		/* "/" itself */
	while (*path) {
		struct fw_node *c;
		ci = 0;
		while (*path && *path != '/' && ci < 63)
			comp[ci++] = *path++;
		comp[ci] = 0;
		if (*path == '/') path++;
		if (!ci) continue;
		/* match name or name@unit among children */
		for (c = cur->child; c; c = c->sibling) {
			char fullname[80];
			char *f = fullname;
			const char *s = c->name;
			while (*s && f < fullname + 78) *f++ = *s++;
			*f = 0;
			if (!strcmp(fullname, comp))
				break;
		}
		if (!c) return 0;
		cur = c;
	}
	return cur;
}

/* ------------------------------------------------------------------ */
/* client interface dispatch                                          */
/* ------------------------------------------------------------------ */

#define A_IN(i)  args[3 + (i)]
#define A_OUT(i) args[3 + nargs + (i)]

static int tree_inited = 0;

void fw_cif_dispatch(u64 *args)
{
	/* PHYSICAL marshaling (round-63 boot-contract fix): the kernel
	 * hands over the REAL address of the p1275 cell array; the array,
	 * the service string, and every buffer it points at live in guest
	 * memory.  All of it is read/written through ASI 0x14 - virtual
	 * access would either miss (the kernel's nucleus/primary context
	 * need not translate firmware addresses) or alias.  Before the MMU
	 * comes up VA==PA anyway, so this is correct in every boot phase.
	 *
	 * Layout (OF1275 client interface): cell0 = service name address,
	 * cell1 = nargs, cell2 = nret, then nargs argument cells followed
	 * by nret result cells. */
	u64 pa = (u64)(unsigned long)args;
	u64 nargs, nret;
	u64 in[12];
	char svc[96];
	int i;

	fw_phys_readstr(fw_phys_ld8(pa), svc, sizeof(svc));
	nargs = fw_phys_ld8(pa + 8);
	nret  = fw_phys_ld8(pa + 16);
	if (nargs > 12) nargs = 12;
	for (i = 0; i < (int)nargs; i++)
		in[i] = fw_phys_ld8(pa + 24 + i * 8);

	if (!tree_inited) { fw_tree_init(); tree_inited = 1; }

#define FW_AIN(i)   (in[(i)])
#define FW_AOUT(i,v) fw_phys_st8(pa + 24 + (nargs + (i)) * 8, (u64)(v))

	{
	u32 ph;
	struct fw_node *n;
	const struct fw_prop *p;
	char s1[96], s2[96];

	if (fw_lstr_eq(svc, "peer")) {
		/* peer(node): sibling of node, or root child iteration:
		 * peer(0) = root node per OF1275 */
		if (FW_AIN(0) == 0) {
			FW_AOUT(0, fw_tree_root.phandle);
			return;
		}
		n = fw_node_by_phandle((u32)FW_AIN(0));
		FW_AOUT(0, (n && n->sibling) ? n->sibling->phandle : 0);
		return;
	}
	if (fw_lstr_eq(svc, "child")) {
		n = fw_node_by_phandle((u32)FW_AIN(0));
		FW_AOUT(0, (n && n->child) ? n->child->phandle : 0);
		return;
	}
	if (fw_lstr_eq(svc, "parent")) {
		n = fw_node_by_phandle((u32)FW_AIN(0));
		FW_AOUT(0, (n && n->parent) ? n->parent->phandle : 0);
		return;
	}
	if (fw_lstr_eq(svc, "finddevice")) {
		fw_phys_readstr(FW_AIN(0), s1, sizeof(s1));
		n = fw_finddevice(s1);
		FW_AOUT(0, n ? n->phandle : (u64)-1);
		return;
	}
	if (fw_lstr_eq(svc, "getproplen")) {
		n = fw_node_by_phandle((u32)FW_AIN(0));
		if (!n) { FW_AOUT(0, (u64)-1); return; }
		fw_phys_readstr(FW_AIN(1), s1, sizeof(s1));
		p = fw_find_prop(n, s1);
		FW_AOUT(0, p ? p->len : (u64)-1);
		return;
	}
	if (fw_lstr_eq(svc, "getprop")) {
		u32 k;
		n = fw_node_by_phandle((u32)FW_AIN(0));
		if (!n) { FW_AOUT(0, (u64)-1); return; }
		fw_phys_readstr(FW_AIN(1), s1, sizeof(s1));
		p = fw_find_prop(n, s1);
		if (!p || p->len > (u32)FW_AIN(3)) { FW_AOUT(0, (u64)-1); return; }
		for (k = 0; k < p->len; k++)
			fw_phys_st1(FW_AIN(2) + k, ((const unsigned char *)p->data)[k]);
		FW_AOUT(0, p->len);
		return;
	}
	if (fw_lstr_eq(svc, "nextprop")) {
		/* nextprop(node, prevname, buf): name after prevname;
		 * prevname empty/0-string => first property */
		u32 pi, k;
		const char *outname = 0;
		n = fw_node_by_phandle((u32)FW_AIN(0));
		if (!n) { FW_AOUT(0, (u64)-1); return; }
		fw_phys_readstr(FW_AIN(1), s1, sizeof(s1));
		if (!s1[0]) {
			if (n->nprops) outname = n->props[0].name;
		} else {
			for (pi = 0; pi < n->nprops; pi++) {
				if (!strcmp(n->props[pi].name, s1)) {
					if (pi + 1 < n->nprops)
						outname = n->props[pi + 1].name;
					break;
				}
			}
		}
		if (outname) {
			for (k = 0; outname[k]; k++)
				fw_phys_st1(FW_AIN(2) + k, outname[k]);
			fw_phys_st1(FW_AIN(2) + k, 0);
			FW_AOUT(0, 1);
		} else {
			fw_phys_st1(FW_AIN(2), 0);
			FW_AOUT(0, 0);
		}
		return;
	}
	if (fw_lstr_eq(svc, "write")) {
		/* write(ihandle, buf, len) -> written; buf is guest memory */
		u32 ih = (u32)FW_AIN(0);
		if ((ih >> 8) == n_console.phandle) {
			fw_con_write_phys(FW_AIN(1), (int)FW_AIN(2));
			FW_AOUT(0, FW_AIN(2));
		} else {
			FW_AOUT(0, (u64)-1);
		}
		return;
	}
	if (fw_lstr_eq(svc, "instance-to-package")) {
		u32 ih = (u32)FW_AIN(0);
		FW_AOUT(0, ih >> 8);
		return;
	}
	if (fw_lstr_eq(svc, "instance-to-path")) {
		/* instance-to-path(ihandle, buf, len): v1 console only */
		static const char cpath[] = "/console";
		u32 ih = (u32)FW_AIN(0);
		u32 k;
		if ((ih >> 8) == n_console.phandle && FW_AIN(2) >= sizeof(cpath)) {
			for (k = 0; k < sizeof(cpath); k++)
				fw_phys_st1(FW_AIN(1) + k, cpath[k]);
			FW_AOUT(0, sizeof(cpath) - 1);
		} else {
			FW_AOUT(0, (u64)-1);
		}
		return;
	}
	if (fw_lstr_eq(svc, "call-method")) {
		/* call-method(method, ihandle, arg1..argN) - v1 implements the
		 * mmu-instance method subset the kernel boot path uses
		 * (OS_SUN4V_SERVICES.md 4.6).  Memory management on this
		 * platform is hyperprivileged-direct: "map" programs a real
		 * TLB entry through the firmware's hyperprivileged position,
		 * "translate"/"unmap" follow.  F4 implements the TLB writes;
		 * until then methods report failure honestly - never fake a
		 * translation the hardware does not have. */
		fw_phys_readstr(FW_AIN(0), s1, sizeof(s1));
		if (fw_lstr_eq(s1, "translate")) {
			/* call-method layout (head_64.S:261-284): in[0]=method,
			 * in[1]=mmu-ihandle, in[2]=vaddr.  Return layout the
			 * kernel decodes: res1=status res2=(unused) res3=mode
			 * res4=phys.hi res5=phys.lo - mode is ret-cell index 2,
			 * NOT 1; an earlier version shifted everything by one
			 * and the kernel read phys.hi as the mode and phys.lo
			 * as phys.hi, corrupting the boot mapping base.
			 * Backed by real TLB content installed by map. */
			u64 va = FW_AIN(2);
			const struct fw_mapping *m = fw_map_lookup(va);
			if (!m) {
				if (nret) FW_AOUT(0, (u64)-1);
				return;
			}
			if (nret > 0) FW_AOUT(0, 0);
			if (nret > 1) FW_AOUT(1, 0);
			if (nret > 2) FW_AOUT(2, 0);            /* mode: 0 = default */
			if (nret > 3) FW_AOUT(3, 0);            /* phys.hi */
			if (nret > 4) FW_AOUT(4, m->phys | (va & (m->size - 1)));
			return;
		}
		if (fw_lstr_eq(s1, "map")) {
			/* kernel arg order (head_64.S:294-321): in[0]=method,
			 * in[1]=mmu-ihandle, in[2]=mode(-1), in[3]=size,
			 * in[4]=vaddr(KERNBASE), in[5]=empty(0), in[6]=phys.
			 * An earlier version dropped the ihandle position and
			 * read size=ihandle, va=mode(-1), phys=empty(0) -
			 * garbage in, no real mapping out. */
			u64 size = FW_AIN(3);
			u64 va = FW_AIN(4);
			u64 phys = FW_AIN(6);
			if (fw_map_install(va, phys, size) != 0) {
				if (nret) FW_AOUT(0, (u64)-1);
				return;
			}
			if (nret) FW_AOUT(0, 0);
			return;
		}
		if (fw_lstr_eq(s1, "unmap")) {
			/* prom_unmap (misc_64.c:263): in[1]=ihandle,
			 * in[2]=size, in[3]=vaddr. */
			u64 size = FW_AIN(2);
			u64 va = FW_AIN(3);
			fw_map_remove(va, size);
			if (nret) FW_AOUT(0, 0);
			return;
		}
		fw_con_puts("OF: unimplemented method '");
		fw_con_puts(s1);
		fw_con_puts("'\n");
		if (nret) FW_AOUT(0, (u64)-1);
		return;
	}
	if (fw_lstr_eq(svc, "test")) {
		/* test(name): service exists? v1 implemented set */
		static const char *const known[] = {
			"peer", "child", "parent", "finddevice", "getproplen",
			"getprop", "nextprop", "write", "instance-to-package",
			"instance-to-path", "exit", "boot", "SUNW,set-trap-table",
			"call-method", "test", 0
		};
		int ki;
		fw_phys_readstr(FW_AIN(0), s1, sizeof(s1));
		for (ki = 0; known[ki]; ki++)
			if (!strcmp(s1, known[ki])) { FW_AOUT(0, 0); return; }
		FW_AOUT(0, (u64)-1);
		return;
	}
	if (fw_lstr_eq(svc, "exit") || fw_lstr_eq(svc, "boot") ||
	    fw_lstr_eq(svc, "SUNW,power-off")) {
		volatile u64 *rst = (volatile u64 *)(CON_PAGE + 0x20);
		fw_con_puts("\nOF exit/boot requested\n");
		*rst = 0x42;
		for (;;) ;
	}
	if (fw_lstr_eq(svc, "SUNW,set-trap-table")) {
		/* real behavior (round-63 F4 extraction, head_64.S:793-810):
		 * arg1 = trap table VA (sparc64_ttable_tl0), arg2 = the
		 * kernel's computed physical base.  On this platform the
		 * kernel image is permanently 1:1 VA==PA, so the VA is a
		 * valid %tba value both before and after the MMU comes up.
		 * Hypercalls vector through %htba independently, so the
		 * firmware survives the kernel taking over %tba. */
		u64 tba = FW_AIN(0);
		__asm__ volatile("wrpr %0, %%g0, %%tba" :: "r"(tba) : "memory");
		if (nret) FW_AOUT(0, 0);
		return;
	}

	/* unknown service: report on console, return -1 in the first
	 * return cell if any */
	fw_con_puts("OF: unimplemented service '");
	fw_con_puts(svc);
	fw_con_puts("'\n");
	if (nret) FW_AOUT(0, (u64)-1);
	(void)s2;
	(void)ph;
	}
}

/* ------------------------------------------------------------------ */
/* F2 selftest: exercise the dispatch against in-memory arg arrays    */
/* ------------------------------------------------------------------ */

void fw_of_selftest(void)
{
	u64 args[10];
	char buf[64];
	int fails = 0;

	fw_con_puts("F2 selftest: ");

	/* finddevice /chosen */
	memset(buf, 0, sizeof(buf));
	args[0] = (u64)"finddevice"; args[1] = 1; args[2] = 1;
	args[3] = (u64)"/chosen"; args[4] = 0;
	fw_cif_dispatch(args);
	if (args[4] != n_chosen.phandle) { fails++; fw_con_puts("finddevice FAIL "); }

	/* getprop stdout */
	args[0] = (u64)"getprop"; args[1] = 4; args[2] = 1;
	args[3] = n_chosen.phandle; args[4] = (u64)"stdout";
	args[5] = (u64)buf; args[6] = 4; args[7] = 0;
	fw_cif_dispatch(args);
	if (args[7] != 4) { fails++; fw_con_puts("getprop FAIL "); }

	/* peer navigation: peer(0) then child of root */
	args[0] = (u64)"peer"; args[1] = 1; args[2] = 1; args[3] = 0; args[4] = 0;
	fw_cif_dispatch(args);
	if (args[4] != fw_tree_root.phandle) { fails++; fw_con_puts("peer FAIL "); }

	/* write through the stdout ihandle echoes on console */
	args[0] = (u64)"write"; args[1] = 3; args[2] = 1;
	args[3] = fw_chosen_stdout_ihandle; args[4] = (u64)"[write-ok]";
	args[5] = 10; args[6] = 0;
	fw_cif_dispatch(args);
	if (args[6] != 10) { fails++; fw_con_puts("write FAIL "); }

	/* getproplen missing property must be -1 */
	args[0] = (u64)"getproplen"; args[1] = 2; args[2] = 1;
	args[3] = n_chosen.phandle; args[4] = (u64)"nosuchprop"; args[5] = 0;
	fw_cif_dispatch(args);
	if (args[5] != (u64)-1) { fails++; fw_con_puts("getproplen-neg FAIL "); }

	/* unknown service must not crash and must return -1 */
	args[0] = (u64)"xyzzy"; args[1] = 0; args[2] = 1; args[3] = 0;
	fw_cif_dispatch(args);
	if (args[3] != (u64)-1) { fails++; fw_con_puts("unknown FAIL "); }

	if (!fails)
		fw_con_puts("ALL PASS\n");
	else {
		fw_con_puts("FAILS=");
		fw_con_dec(fails);
		fw_con_puts("\n");
	}
}

/* fw_of.h - mini-OpenFirmware device tree + client interface (round 63 F2).
 * Original implementation against the service inventory extracted in
 * OS_SUN4V_SERVICES.md section 4.6. */
#ifndef FW_OF_H
#define FW_OF_H

typedef unsigned long u64;
typedef unsigned int u32;

/* device tree node: properties are (name, data, len) triples stored
 * big-endian-style in host order; the tree is static, authored here. */
struct fw_prop {
	const char *name;
	const void *data;	/* bytes; integer props stored as u32 cells BE */
	u32 len;
};

struct fw_node {
	const char *name;		/* node name component in the path */
	struct fw_node *parent;
	struct fw_node *child;		/* first child */
	struct fw_node *sibling;	/* next sibling */
	const struct fw_prop *props;
	u32 nprops;
	u32 phandle;			/* nonzero unique cookie */
	/* device methods: v1 only console write */
	int is_console;
};

extern struct fw_node fw_tree_root;
extern u32 fw_chosen_stdout_ihandle;

/* firmware memory-management table: OF map/translate/unmap methods and
 * the mmu hypercalls share the real-TLB backing.  Implemented in fw_hv.c. */
struct fw_mapping {
	u64 va;
	u64 phys;
	u64 size;
	int inuse;
};
const struct fw_mapping *fw_map_lookup(u64 va);
int fw_map_install(u64 va, u64 phys, u64 size);
void fw_map_remove(u64 va, u64 size);

/* client interface dispatch: args = cell array per OF1275 convention.
 * args[0]=service-name-ptr [1]=nargs [2]=nreturns [3..]=in, returns at
 * [3+nargs..]. */
void fw_cif_dispatch(u64 *args);

/* console */
void fw_con_putchar(int c);
void fw_con_write(const char *s, int len);
void fw_con_puts(const char *s);

/* selftest entry (ta 0 vectors hook here in fw_boot.s) */
void fw_of_selftest(void);

#endif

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

/* error codes from arch/sparc/include/asm/hypervisor.h */
#define HV_EOK           0
#define HV_ECPU          1
#define HV_ENORADDR      2
#define HV_EBADALIGN     7
#define HV_ENOTSUPPORTED 15
#define HV_EINVAL        11

/* the machine description blob, generated offline by mdesc_gen and
 * linked in as a byte array (fw_mdesc_blob.c, generated at build) */
extern const unsigned char fw_mdesc_blob[];
extern const unsigned int fw_mdesc_blob_len;

/* real-address memory access helpers: on this platform RA == PA and
 * the firmware runs MMU-off, so direct loads/stores are real accesses.
 * Aligment contract: mach_desc buffer must be 16-byte aligned. */
static void fw_hv_copy_to_real(u64 real_dst, const unsigned char *src, u64 len)
{
	unsigned char *d = (unsigned char *)(unsigned long)real_dst;
	u64 i;
	for (i = 0; i < len; i++)
		d[i] = src[i];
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

/* cons_getchar() -> status in ret0, char-or-negative in ret1.
 * v1: no input - the device RXDATA valid bit is 0, so report the
 * sun4v "would block" shape: the kernel interprets status!=EOK with
 * no character.  sunhv.c expects ret0=status, ret1=char when ok. */
u64 fw_hv_cons_getchar(u64 *charp)
{
	*charp = 0;
	return HV_ENOTSUPPORTED;	/* refined with the RX channel */
}

/* mach_desc(real_buf, len, &real_len) -> status */
u64 fw_hv_mach_desc(u64 buf, u64 len, u64 *real_lenp)
{
	unsigned long l = fw_mdesc_blob_len;
	*real_lenp = l;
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

/* central dispatcher: fn in %o5, args a0..a4; ret1 optional via
 * the pointer the asm glue pre-populates.  Returns status; the glue
 * places it in %o0. */
u64 fw_hv_dispatch(u64 fn, u64 a0, u64 a1, u64 a2, u64 a3, u64 a4, u64 *ret1)
{
	switch (fn) {
	case 0x00: return fw_hv_mach_exit(a0);
	case 0x01: return fw_hv_mach_desc(a0, a1, (u64 *)(unsigned long)a2);
	case 0x60: return fw_hv_cons_getchar(ret1);
	case 0x61: return fw_hv_cons_putchar(a0);
	default:
		fw_con_puts("hv: unimplemented fn ");
		fw_con_putchar("0123456789abcdef"[(fn >> 4) & 0xf]);
		fw_con_putchar("0123456789abcdef"[fn & 0xf]);
		fw_con_putchar('\n');
		return HV_ENOTSUPPORTED;
	}
}

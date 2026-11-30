! Force dirty write-backs out of the L2.
! L2 geometry: index = PA[17:8] (sctag_arbaddrdp.v:535 arbaddr_idx_c3 =
! arbdp_addr_c3[17:8]), 12 ways (tagctl_hit_way_vld_c3[11:0]), partition =
! PA[7:6].  Sixteen lines at 256KB stride share PA[17:8]=0, so the 13th
! fill must evict a way; every line is written after its fill, so the victim
! is dirty and the port must see a full 8-beat write-back.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0x40000, %l5		! 256KB: keeps PA[17:8] = 0
	set	0x11110000, %l4
	mov	16, %l3
	set	0xf0000000, %g1		! PA 0x0f0000000
1:	ldx	[%g1], %g2
	stx	%l4, [%g1]
	add	%l4, 1, %l4
	add	%g1, %l5, %g1
	deccc	%l3
	bne	1b
	 nop
	ta	0x00
	 nop

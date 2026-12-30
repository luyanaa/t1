! Dirty-eviction capacity diagnostic (L2 12-way -> 16-way gate).
! L2 index PA[17:8], partition PA[7:6].  All 17 aliases share index 0 and
! bank 0 at 256KB stride.  Each alias is loaded, then one doubleword is
! written (dirty).  The 17th fill forces replacement:
!   - 16-way target: only 1 dirty eviction (the LRU victim line 0);
!   - 12-way baseline: 5 dirty evictions (lines 0..4).
! Stop here (ta 0) so the bench write-back census before the verdict is
! exactly the first-pass eviction count; cmp_top_env prints the SCB
! write-back total and the regression gate checks it per geometry.
! Round-trip readback after eviction is covered separately by
! mem_evict17_rt.s.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0x40000, %l5		! 256KB stride, PA[17:8] and PA[7:6] fixed
	set	0x11110000, %l4
	mov	17, %l3
	set	0xf0000000, %g1		! fill and dirty 17 aliases
1:	ldx	[%g1], %g2
	stx	%l4, [%g1]
	add	%l4, 1, %l4
	add	%g1, %l5, %g1
	deccc	%l3
	bne	1b
	 nop
	ta	0x00
	 nop

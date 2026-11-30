! Fetch instructions through the real L2.
! main sits in the RED uncached window (PA[39]=1) and jumps into .dramtext,
! which is linked at PA 0x0f0100000 (PA[39]=0).  Every fetch of that body
! must be an IMISS to sctag (dest {PA[39],PA[7:6]} = 0), transformed into a
! fill on dram_l2mem_ch and read back as instruction words.  The body is
! position independent and ends in ta 0x00, so DIAG PASS also proves the
! fetched instructions executed.
#define THREAD_MASK 0x1
	.section .text
	.global main
main:
	set	0xf0100000, %g1		! PA 0x0f0100000: cacheable
	jmp	%g1
	 nop

	.section .dramtext,"ax",@progbits
	.global drambody
drambody:
	mov	1, %l0
	mov	2, %l1
	mov	3, %l2
	mov	4, %l3
	ta	0x00
	 nop

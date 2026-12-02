! =====================================================================
! Four-thread concurrent uncached IOB load test for the minimal T1 port
! harness (R3-P1-1 acceptance closure).
!
! Every thread issues 32 pairs of uncached loads from the RED boot
! window (PA 0xfff000xxxx).  Those addresses are non-cacheable and
! route through the CCX to the IOB responder, so four threads issuing
! them back to back is the only system traffic that can stack more
! than the latency-bound single request into the responder FIFO
! (fifo_hw above 1/8 in the R2 acceptance table).
!
! The window holds the diag's own instructions, so no data values are
! knowable at assembly time.  Instead each iteration loads the SAME
! address twice and compares the pair: the boot image is read-only
! during the run, so a mismatch means the responder or the CCX mixed
! up two responses.
!
!   make -C port cmp-diag \
!       CMP_MEM=port/build/diag/mt_uncached/mt_uncached.mem \
!       CMP_THREADS=4
!
! THREAD_MASK must match the number of threads started by the bench.
! =====================================================================

#define THREAD_MASK 0xf

	.section .text
	.global main
main:
	th_fork(mt_label)
	ta	0x01			! T_BAD_TRAP: TID not in THREAD_MASK

! --- thread 0: base 0xfff0000040 --------------------------------------
mt_label_0:
	set	0xfff0000040, %o0
	ba	mt_body
	 nop

! --- thread 1: base 0xfff0000080 --------------------------------------
mt_label_1:
	set	0xfff0000080, %o0
	ba	mt_body
	 nop

! --- thread 2: base 0xfff00000c0 --------------------------------------
mt_label_2:
	set	0xfff00000c0, %o0
	ba	mt_body
	 nop

! --- thread 3: base 0xfff0000100 --------------------------------------
mt_label_3:
	set	0xfff0000100, %o0
	ba	mt_body
	 nop

! --- common body: %o0 = per-thread base PA ----------------------------
mt_body:
	or	%g0, 32, %o3		! iteration count
mt_loop:
	ldx	[%o0], %o1		! uncached IOB load (RED window)
	ldx	[%o0], %o2		! same PA again: pair-consistency check
	cmp	%o1, %o2
	bne	bad
	 nop
	add	%o0, 8, %o0		! next doubleword
	subcc	%o3, 1, %o3
	bne	mt_loop
	 nop

	ta	0x00			! T_GOOD_TRAP -> thread_status_mem
	 nop
bad:
	ta	0x01			! T_BAD_TRAP -> fail code 0xf
	 nop

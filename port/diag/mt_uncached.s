! =====================================================================
! Four-thread concurrent uncached IOB load test for the minimal T1 port
! harness (R3-P1-1 acceptance closure, R3.5 P0-1 rework).
!
! Every thread issues 32 pairs of uncached loads from its own known-data
! region in the RED boot window (PA 0xfff0018000 + 0x100*thread, 32
! doublewords each).  Those addresses are non-cacheable (PA[39]=1) and
! route through the CCX to the IOB responder, so four threads issuing
! them back to back is the only system traffic that can stack more
! than the latency-bound single request into the responder FIFO
! (fifo_hw above 1/8 in the R2 acceptance table).
!
! R3.5 P0-1 postmortem: the first version built the address with
!     set 0xfff0000040, %o0
! but GNU as `set` is a 32-bit synthetic: it emitted
!     sethi %hi(0xf0000000) ; or 0x40
! i.e. register 0x00000000f0000040 - a CACHEABLE L2 address (PA[39]=0).
! All 256 loads silently went to the L2, the pair-consistency check
! compared zeros and passed vacuously, and the run still reported PASS.
! The assembler warning was invisible because build_diag.py only
! surfaced stderr on a non-zero exit code.
!
! Address construction now follows the repo idiom (mem_img.s):
!     set  0xfff0018n, %o0     ! 32-bit constant: no truncation
!     sllx %o0, 8, %o0         ! 0xfff0018n << 8 = 0xfff0018000+0x100*n
! and every load is checked against a known 64-bit pattern from the
! .iodata section (pinned by t1boot.ld at PA 0xfff0018000), so a load
! that lands anywhere else - or brings back anyone else's data - fails
! the diag instead of passing on zeros.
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

! --- thread 0: region 0xfff0018000, tag 0x11111111 --------------------
mt_label_0:
	set	0xfff00180, %o0
	set	0x11111111, %o4
	ba	mt_body
	 nop

! --- thread 1: region 0xfff0018100, tag 0x22222222 --------------------
mt_label_1:
	set	0xfff00181, %o0
	set	0x22222222, %o4
	ba	mt_body
	 nop

! --- thread 2: region 0xfff0018200, tag 0x33333333 --------------------
mt_label_2:
	set	0xfff00182, %o0
	set	0x33333333, %o4
	ba	mt_body
	 nop

! --- thread 3: region 0xfff0018300, tag 0x44444444 --------------------
mt_label_3:
	set	0xfff00183, %o0
	set	0x44444444, %o4
	ba	mt_body
	 nop

! --- common body: %o0 = 32-bit region word, %o4 = 32-bit tag ----------
mt_body:
	sllx	%o0, 8, %o0		! per-thread base PA, bit 39 set
	set	0xcafebabe, %o5
	sllx	%o4, 32, %o4
	or	%o4, %o5, %o4		! expected = tag<<32 | 0xcafebabe
	or	%g0, 32, %o3		! 32 doublewords per region
mt_loop:
	ldx	[%o0], %o1		! uncached IOB load (RED window)
	ldx	[%o0], %o2		! same PA again: pair-consistency check
	cmp	%o1, %o2
	bne	bad
	 nop
	cmp	%o1, %o4		! known data: the responder must return
	bne	bad			! the .iodata image word, not zeros or
	 nop			! some other thread's response
	add	%o0, 8, %o0		! next doubleword
	subcc	%o3, 1, %o3
	bne	mt_loop
	 nop

	ta	0x00			! T_GOOD_TRAP -> thread_status_mem
	 nop
bad:
	ta	0x01			! T_BAD_TRAP -> fail code 0xf
	 nop

! =====================================================================
! Known data for the load checks.  t1boot.ld pins .iodata at
! PA 0xfff0018000 (RED window offset 0x18000); diag2hex.py emits it as
! .mem records @1ffe003000 and the bench preloads it into
! boot_mem_red[0x3000..], exactly what the IOB responder's mem_read64()
! returns for a LOAD_RQ.  One 0x100-byte region per thread, in the
! same order as the mt_label bases above.
! =====================================================================
	.section .iodata,"a",@progbits
	.align	8
	.rept	32
	.xword	0x11111111cafebabe
	.endr
	.rept	32
	.xword	0x22222222cafebabe
	.endr
	.rept	32
	.xword	0x33333333cafebabe
	.endr
	.rept	32
	.xword	0x44444444cafebabe
	.endr

! =====================================================================
! soc_ecc_atomic.s - real-core ECC fault injection around atomic CAS.
!
! Small-SoC core-level RAS diag (stored-sideband ECC path through
! t1_axi_mem/t1_iob).  The bench preloads the victim line at
! PA 0x00f0000000 with 0x1122334455667788 and flips one data bit
! (mem_flip mask 1) without touching stored ECC.  The diag therefore
! observes:
!   - Correctable Error Trap (tt 0x63) delivery into the real core
!     (handler counts at PA 0xf0000500, clears ASI 0x4B ceen, retries);
!   - atomic CAS compare uses the SECDED-corrected old value, commits
!     the new value exactly once (bench counts AXI AW to victim line);
!   - post-recovery CAS rd / final memory value / no duplicate commit.
!
! Scratch layout (PA):
!   0x00f0000500  ce_count      (tt 0x63 handler increments)
!   0x00f0000508  cas_rd        (CAS rd value after trap recovery)
!   0x00f0000510  cas_trap_tpc  (optional captured %tpc low? not used yet)
!   0x00f0000518  victim_final  (ldx after CAS)
!   0x00f0000000  victim line   (.drambuf preload, bench EE-corrupted)
!
! Handler clobbers %g5/%g6 only; this diag avoids those live.
! =====================================================================
#define THREAD_MASK 0x1
#define SOC_DIAG_ECC_TRAPS 1
	.section .text
	.global main
main:
	! clear handler scratch counter and result words
	set	0xf0000500, %l2
	stx	%g0, [%l2]
	stx	%g0, [%l2+8]
	stx	%g0, [%l2+16]
	stx	%g0, [%l2+24]
	membar	#Sync

	! victim address and corrected compare / new values
	set	0xf0000000, %g1
	setx	0x1122334455667788, %l6, %g3	! compare (corrected old)
	setx	0x0123456789abcdef, %l6, %l0	! rd-in / new value

	! enable core correctable-error trap (ASI 0x4B bit0 ceen)
	mov	1, %l3
	stxa	%l3, [%g0] 0x4b
	membar	#Sync

	! real-core atomic CAS under a single-bit DRAM ECC CE
	casxa	[%g1] 0x80, %g3, %l0

	! save CAS rd result and final victim word
	set	0xf0000508, %l2
	stx	%l0, [%l2]
	membar	#Sync
	ldx	[%g1], %l1
	stx	%l1, [%l2+16]
	membar	#Sync

	! ---- architectural / exactly-once checks ----
	! 1) exactly one CE trap was delivered (handler counter at 0xf0000500)
	ldx	[%l2-8], %l1
	set	1, %g2
	cmp	%l1, %g2
	bne	%xcc, bad
	 nop
	! 2) CAS rd returns the raw old line value with CE
	!    (0x1122334455667788 with injected bit0 of word0 flipped)
	ldx	[%l2], %l1
	setx	0x1122334555667788, %l6, %g2
	cmp	%l1, %g2
	bne	%xcc, bad
	 nop
	! 3) final memory is the new CAS value: corrected compare matched
	!    and exactly one commit occurred (bench also checks AW count=1)
	ldx	[%l2+16], %l1
	setx	0x0123456789abcdef, %l6, %g2
	cmp	%l1, %g2
	bne	%xcc, bad
	 nop

	ta	0x00
	 nop
bad:	ta	0x01
	 nop

	.align 8
	.section .drambuf,"aw",@progbits
	.global ecc_victim
ecc_victim:
	.xword	0x1122334455667788

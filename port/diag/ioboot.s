! =====================================================================
! ioboot (round 31): purpose-designed real-boot validation diag.
!
! All other diags execute their text from the RED IO window because the
! injection bench answers those fetches fast; in the real-IO (RTL_IOBDG)
! configuration the SAME bytes are served by the serial ROM over
! jbi_ssi at ~1.4M time units per instruction (measured, pass-2) -
! fp_cmp-in-ROM is structurally infeasible (~days of wall time) and so
! is any real product.  Real systems boot a small ROM stub and jump to
! DRAM; this diag proves exactly that end-to-end:
!
!   .vectors/.boot (SPI-served, RED page): the shared t1boot_min.s
!      preamble - trap table, boot_main register init, jump to main.
!      Kept minimal by construction; measured cost ~20-40 instructions.
!
!   main (.dramtext, PA 0x0f0100000, L2-served): this file.  Proves
!      DRAM execution, does a DRAM data round-trip through the real
!      memory path, then writes the canonical verdict word to
!      thread_status_mem (PA ff_f0020000, IO space; the bench verdict
!      snoop catches it at PCX issue) and halts.
!
! Injection-mode behavior is unchanged-valid (the same PA store is what
! every frozen-lane diag writes); the frozen lanes themselves do NOT
! use this diag, so nothing in the regression baseline moves.
!
! step codes in %l7: 0x11 entered main (DRAM), 0x21 DRAM data round
! trip verified, 0x31 verdict written.
! =====================================================================
#define THREAD_MASK 0xff
	.section .text
	.global main
main:
	! Pre-main runs in the IO window: exactly the ifill_l2-proven recipe.
	! Enable the icache/dcache before jumping to cacheable DRAM text -
	! without IC enable the L2-space ifetch traps (measured: tt handler
	! entry right after boot_main's jmp, both injection and real modes).
	mov	1, %g2
	stxa	%g2, [%g0] 0x45		! LSU CR: IC|DC|IM|DM enable
	set	0xf0100000, %g1		! PA 0x0f0100000, zero-high canonical VA
	jmp	%g1
	 nop

	.section .dramtext
	.global dram_body
dram_body:
	! ---- real-mode thread bring-up (pass 3 centerpiece) ------------
	! Silicon truth: POR wakes exactly ONE thread (iobdg_ctrl
	! firstthr_int -> first available core, thread 0).  Threads 1-3
	! come up only via software dispatch to the IOB interrupt vector
	! dispatch register INT_VEC_DIS (PA 0x9800000800, iobdg_ctrl
	! creg_intvecdisp, IOB_MAN_CSR window 0x98, 8B writes):
	!   data[17:16] = 2'b01  -> UCB_RESET_VEC (wake a reset thread)
	!   data[12:8]  = cputhr index {cpu[2:0],thr[1:0]} - core0 -> tid
	!   data[5:0]   = trap type; IOB_POR_TT=1 -> they enter the RED
	!                 POR slot and flow through boot_main exactly like
	!                 thread 0 did, arriving here fully initialised.
	! In injection mode the write terminates in the bench/L2 with no
	! IOBDG to consume it - harmless no-op, threads already run.
	rd	%asr26, %g1
	srl	%g1, 0x8, %g1
	and	%g1, 0x3, %l6			! tid in low 2 bits
	brnz	%l6, body_common
	 nop
	! tid 0 only: dispatch RESET_VEC wake to threads 1,2,3
	setx	0x9800000800, %l1, %l0		! INT_VEC_DIS
	set	0x10101, %l1			! type=RESET_VEC thr=1 tt=POR
	stx	%l1, [%l0]
	set	0x10201, %l1			! thr=2
	stx	%l1, [%l0]
	set	0x10301, %l1			! thr=3
	stx	%l1, [%l0]
	membar	#Sync
body_common:
	mov	0x11, %l7

	! ---- DRAM data round trip through the real memory path --------
	! scratch: 0x0f0200000 + tid*8 - per-thread (woken threads race
	! otherwise), DRAM window untouched by image or verdict
	setx	0x0f0200000, %l1, %l0
	sllx	%l6, 3, %l1
	add	%l0, %l1, %l0
	setx	0xc0de0003deadbeef, %l1, %l2
	stx	%l2, [%l0]
	membar	#Sync
	ldx	[%l0], %l3
	nop
	cmp	%l3, %l2
	bne	%xcc, fail
	 nop
	mov	0x21, %l7

	! ---- verdict: one-hot TID at thread_status_mem -----------------
	rd	%asr26, %g1
	srl	%g1, 0x8, %g1
	and	%g1, 0x1f, %g1		! thread id
	or	%g0, 0x1, %g3
	sll	%g3, %g1, %g3		! one-hot
	setx	0xfffff0020000, %g1, %g2
	stx	%g3, [%g2]		! upper32 zero => PASS
	membar	#Sync
	mov	0x31, %l7

	! ---- halt (same drain-then-stop idiom as proc_good_trap) ------
1:	rd	%asr26, %g1
	wr	%g1, 0x1, %asr26
	nop
	ba	1b
	 nop

fail:
	! upper32 nonzero => FAIL; park the step code for forensics
	rd	%asr26, %g1
	srl	%g1, 0x8, %g1
	and	%g1, 0x1f, %g1
	or	%g0, 0x1, %g3
	sll	%g3, %g1, %g3
	setx	0xfffff0020000, %g1, %g2
	sllx	%l7, 32, %l1
	or	%l1, %g3, %l1
	stx	%l1, [%g2]
	membar	#Sync
1:	rd	%asr26, %g1
	wr	%g1, 0x1, %asr26
	nop
	ba	1b
	 nop

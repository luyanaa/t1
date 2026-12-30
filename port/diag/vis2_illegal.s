! =====================================================================
! Unsupported VIS2 OPF must still trap (illegal_instruction) in the
! T1_VIS2_SUBSET build.  Negative vehicle: tb_diag should report
! DIAG FAIL (bad trap), proving the unsupported OPF was not executed.
! =====================================================================
#ifndef THREAD_MASK
#define THREAD_MASK 1
#endif
	.section .text
	.global main
main:
	wr	%g0, 4, %fprs		! FPRS.FEF
	rdpr	%pstate, %g1
	or	%g1, 0x10, %g1		! PSTATE.PEF
	wrpr	%g1, 0, %pstate
	! op=2 rd=g3 rs1=g1 rs2=g2 op3=0x36 opf=0x00c (unsupported)
	.word	0x87b04182
	ta	0x00
	 nop

// ---------------------------------------------------------------------
// port/env/lsu_stb_trace.v - observation-only LSU/STB transaction tracer.
//
// NOT RTL.  Compiled into the full-chip bench only.  It reads the original
// T1 store-buffer / PCX / CPX signals through hierarchical (XMR) probes
// and NEVER drives, forces or releases anything inside design/.
//
// Enable (does not change the default regression):
//   make cmp-diag EXTRA_DEFS=-DLSU_STB_TRACE \
//        EXTRA_ENV_SRC=port/env/lsu_stb_trace.v ...
//
// Output:
//   [LST] text trace in CMP_LOG  - change-detected lifecycle snapshots
//   /grid/t1/port/build/lsu_stb_trace.vcd - waveforms of the sampled mirrors
//
// Wire bundle below follows the 8-step store lifecycle from the audit:
//   1 allocation (cam_wvld / wptr)   2 STB state (vld/ack)
//   3 PCX issue (rq_for_stb/grant/squash)
//   4 PCX bus + SCTAG arrival
//   5 CPX ST_ACK (L2 outbound -> core inbound)
//   6 CPX decode (cpx_st_ack_tid / lsu_tlu_cpx_*)
//   7 dequeue (st_ack_dq_stb / dfqptr)
//   8 next store (inflight_issue_g / stbcnt)
// ---------------------------------------------------------------------
`timescale 1ps/1ps
`include "iop.h"

`ifdef LSU_STB_TRACE
module lsu_stb_trace;

   wire clk = cmp_top.iop.cmp_gclk;

   // ---- XMR probes: LSU STB, thread 0 (mem_2st THREAD_MASK=0x1) ----
   wire [7:0] w_stb_vld  = cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_vld;
   wire [7:0] w_stb_ack  = cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ack;
   wire [7:0] w_stb_ced  = cmp_top.iop.sparc0.lsu.stb_ctl0.stb_state_ced;
   wire [7:0] w_ackptr   = cmp_top.iop.sparc0.lsu.stb_ctl0.dec_ackptr;
   wire [7:0] w_rptr_pcx = cmp_top.iop.sparc0.lsu.stb_ctl0.dec_rptr_pcx;
   wire [7:0] w_rptr_dfq = cmp_top.iop.sparc0.lsu.stb_ctl0.dec_rptr_dfq;
   wire [7:0] w_inflight = cmp_top.iop.sparc0.lsu.stb_ctl0.inflight_issue_g;
   wire [3:0] w_wptr     = cmp_top.iop.sparc0.lsu.stb_ctl0.stb_wptr;
   wire [3:0] w_dfqptr   = cmp_top.iop.sparc0.lsu.stb_ctl0.stb_rptr_dfq;
   wire       w_validpcx = cmp_top.iop.sparc0.lsu.stb_ctl0.valid_entry_for_pcx;
   wire       w_pick     = cmp_top.iop.sparc0.lsu.stb_ctl0.pick_inflight_iss_g;
   wire       w_stvld    = cmp_top.iop.sparc0.lsu.stb_ctl0.st_vld_rq_d2;
   wire       w_squash   = cmp_top.iop.sparc0.lsu.stb_ctl0.pcx_req_squash_d2;
   wire       w_incrdfq  = cmp_top.iop.sparc0.lsu.stb_ctl0.incr_dfq_ptr;
   wire       w_dqstb    = cmp_top.iop.sparc0.lsu.stb_ctl0.st_ack_dq_stb;
   wire       w_cam      = cmp_top.iop.sparc0.lsu.stb_cam_wvld_m[0];
   wire [3:0] w_stbcnt   = cmp_top.iop.sparc0.lsu.lsu_ifu_stbcnt0;
   wire       w_stbfull  = cmp_top.iop.sparc0.lsu.lsu_ffu_stb_full0;
   wire [3:0] w_rqforstb = cmp_top.iop.sparc0.lsu.pcx_rq_for_stb;
   wire [3:0] w_rqfd1    = cmp_top.iop.sparc0.lsu.pcx_rq_for_stb_d1;
   wire [4:0] w_grant    = cmp_top.iop.sparc0.lsu.pcx_spc_grant_px;
   wire       w_cack     = cmp_top.iop.sparc0.lsu.cpx_st_ack_tid0;
   wire [3:0] w_lsuack   = cmp_top.iop.sparc0.lsu.lsu_st_ack_dq_stb;
   wire       w_lcvld    = cmp_top.iop.sparc0.lsu.lsu_tlu_cpx_vld;
   wire [3:0] w_lcreq    = cmp_top.iop.sparc0.lsu.lsu_tlu_cpx_req;
   wire       w_rawced   = cmp_top.iop.sparc0.lsu.ld_rawp_st_ced_w2;
   wire [2:0] w_rawid    = cmp_top.iop.sparc0.lsu.ld_rawp_st_ackid_w2;

   // ---- XMR probes: PCX / CPX buses (145b container, PCX zero-extends) ----
   wire [144:0] w_pcx = cmp_top.iop.spc0_pcx_data_pa;
   wire [144:0] w_spx = cmp_top.iop.sctag0.pcx_sctag_data_px2;
   wire [144:0] w_iop = cmp_top.iop.pcx_iob_data_px2;
   wire [144:0] w_l2c = cmp_top.iop.sctag0_cpx_data_ca;
   // st_diff64's second store goes to a different L2 partition; watching
   // only sctag0 under-counts its ST_ACK.  Probe all four.
   wire [144:0] w_l2c1 = cmp_top.iop.sctag1_cpx_data_ca;
   wire [144:0] w_l2c2 = cmp_top.iop.sctag2_cpx_data_ca;
   wire [144:0] w_l2c3 = cmp_top.iop.sctag3_cpx_data_ca;
   // CCX-side output to sparc0, UPSTREAM of the bench's
   // "force cmp_top.iop.sparc0.cpx_spc_data_cx2" point.  Comparing this
   // with w_crc proves whether a real CCX packet was clobbered.
   wire [144:0] w_ccx = cmp_top.iop.cpx_spc0_data_cx2_buf1;
   wire         w_ccxrdy = cmp_top.iop.cpx_spc0_data_rdy_cx2_buf1;
   wire [144:0] w_crc = cmp_top.iop.sparc0.cpx_spc_data_cx2;
   wire         w_crdy = cmp_top.iop.sparc0.cpx_spc_data_rdy_cx2;
   wire         w_ior  = cmp_top.iop.pcx_iob_data_rdy_px2;
   wire [7:0]   w_l2creq = cmp_top.iop.sctag0_cpx_req_cq;

   // ---- sampled mirrors (1-cycle delayed; these go into the VCD) ----
   reg [7:0] d_stb_vld, d_stb_ack, d_stb_ced, d_ackptr, d_rptr_pcx,
             d_rptr_dfq, d_inflight, d_l2creq;
   reg [3:0] d_wptr, d_dfqptr, d_stbcnt, d_rqforstb, d_rqfd1, d_lsuack,
             d_lcreq;
   reg [4:0] d_grant, d_pcxrq, d_spxrq, d_l2crq, d_crcrq, d_ioprq;
   reg [2:0] d_rawid;
   // full-packet fingerprints: catching back-to-back packets needs a
   // *content* change, not just a vld rising edge (the bench holds CPX
   // vld high for several cycles per packet).
   reg [109:0] d_pcxfull, d_spxfull, d_iopfull;
   reg [71:0]  d_ccxfull;
   reg [78:0]  d_l2cfull;
   reg [71:0]  d_crcfull;
   // bench responder internals (cmp_top is the top module)
   wire [3:0] b_q_cnt  = cmp_top.q_cnt;
   wire [3:0] b_q_hold = cmp_top.q_hold;
   wire [2:0] b_q_head = cmp_top.q_head;
   wire [4:0] b_q_idle = cmp_top.q_idle_ct;
   wire       b_st_pend = cmp_top.st_pend;
   wire       b_l2st_q  = cmp_top.l2st_q;
   // bench responder gate under test
   wire [3:0] b_sa_busy = cmp_top.st_ack_busy;
   wire       b_sa_act  = cmp_top.l2_st_ack;
   wire [7:0] b_rq0 = cmp_top.iop.sctag0_cpx_req_cq;
   wire [7:0] b_rq1 = cmp_top.iop.sctag1_cpx_req_cq;
   wire       b_vld0 = cmp_top.iop.sctag0_cpx_data_ca[`CPX_VLD];
   wire [3:0] b_typ0 = cmp_top.iop.sctag0_cpx_data_ca[143:140];
   reg [3:0]  d_b_q_cnt, d_b_q_hold;
   reg [2:0]  d_b_q_head;
   reg [4:0]  d_b_q_idle;
   reg        d_b_st_pend, d_b_l2st_q;
   reg [39:0] d_pcxpa;
   reg [1:0] d_pcxthr, d_crthr;
   reg d_validpcx, d_pick, d_stvld, d_squash, d_incrdfq, d_dqstb, d_cam,
       d_stbfull, d_cack, d_lcvld, d_rawced, d_crdy, d_ior,
       d_pcxv, d_spxv, d_l2cv, d_crcv, d_iopv;

   integer cyc;
   // $time is in ps (explicit 1ps/1ps above, matching cmp_top_env.v).
   // Window starts just before the first reset fetch and covers the store
   // sequence + enough post-store cycles to see the STB stall.
   reg  trace_win;   // computed in the always block: $time in a continuous
                     // assign is NOT re-evaluated as simulation time advances

   initial begin
      cyc = 0;
      d_stb_vld=0; d_stb_ack=0; d_stb_ced=0; d_ackptr=0; d_rptr_pcx=0;
      d_rptr_dfq=0; d_inflight=0; d_l2creq=0;
      d_wptr=0; d_dfqptr=0; d_stbcnt=0; d_rqforstb=0; d_rqfd1=0;
      d_lsuack=0; d_lcreq=0; d_grant=0; d_pcxrq=0; d_spxrq=0;
      d_l2crq=0; d_crcrq=0; d_ioprq=0; d_rawid=0; d_pcxpa=0;
      d_pcxthr=0; d_crthr=0;
      d_validpcx=0; d_pick=0; d_stvld=0; d_squash=0; d_incrdfq=0;
      d_dqstb=0; d_cam=0; d_stbfull=0; d_cack=0; d_lcvld=0;
      d_rawced=0; d_crdy=0; d_ior=0;       d_pcxv=0; d_spxv=0; d_l2cv=0;
      d_crcv=0; d_iopv=0;
      d_pcxfull=0; d_spxfull=0; d_iopfull=0; d_ccxfull=0; d_l2cfull=0; d_crcfull=0;
      d_b_q_cnt=0; d_b_q_hold=0; d_b_q_head=0; d_b_q_idle=0;
      d_b_st_pend=0; d_b_l2st_q=0;
      // VCD is opt-in (+lst_vcd): dumping a 145b bus every cycle slows the
      // full-chip sim by 3-5x and long diags hit CMP_TIMEOUT before reaching
      // the store sequence.  The text trace carries all lifecycle evidence.
      if ($test$plusargs("lst_vcd")) begin
         $dumpfile("/grid/t1/port/build/lsu_stb_trace.vcd");
         $dumpvars(0, lsu_stb_trace);
         $dumpoff;
         #4600000 $dumpon;
         #1400000 $dumpoff;
      end
      $display("[LST] monitor armed: window 4600000..6000000 ps (VCD=+lst_vcd)");
   end

   // ---- change-detected lifecycle snapshots -------------------------
   always @(posedge clk) begin
      cyc = cyc + 1;
      trace_win = ($time >= 4600000) && ($time <= 6000000);

      if (trace_win) begin
         // (1) allocation + (2) STB state
         if ({w_cam, w_wptr, w_stb_vld, w_stb_ack, w_stb_ced, w_inflight} !==
             {d_cam, d_wptr, d_stb_vld, d_stb_ack, d_stb_ced, d_inflight})
            $display("[LST] t=%0t ALLOC/STB cam=%b wp=%h vld=%h ack=%h ced=%h infl=%h",
                     $time, w_cam, w_wptr, w_stb_vld, w_stb_ack, w_stb_ced, w_inflight);

         // (7) pointers / dequeue
         if ({w_ackptr, w_rptr_pcx, w_rptr_dfq, w_dfqptr, w_incrdfq, w_dqstb} !==
             {d_ackptr, d_rptr_pcx, d_rptr_dfq, d_dfqptr, d_incrdfq, d_dqstb})
            $display("[LST] t=%0t PTR     ackptr=%h rpcx=%h rdfq=%h dfqptr=%h incr=%b dq=%b",
                     $time, w_ackptr, w_rptr_pcx, w_rptr_dfq, w_dfqptr, w_incrdfq, w_dqstb);

         // (3) PCX issue + (8) next-store gating
         if ({w_rqforstb, w_rqfd1, w_stvld, w_squash, w_validpcx, w_pick,
              w_grant, w_stbcnt, w_stbfull} !==
             {d_rqforstb, d_rqfd1, d_stvld, d_squash, d_validpcx, d_pick,
              d_grant, d_stbcnt, d_stbfull})
            $display("[LST] t=%0t ISSUE   rq=%h rqd1=%h stvld=%b squash=%b valid=%b pick=%b grant=%h stbcnt=%h full=%b",
                     $time, w_rqforstb, w_rqfd1, w_stvld, w_squash, w_validpcx,
                     w_pick, w_grant, w_stbcnt, w_stbfull);

         // (5)+(6) CPX decode / STB ack
         if ({w_cack, w_lsuack, w_lcvld, w_lcreq, w_rawced, w_rawid} !==
             {d_cack, d_lsuack, d_lcvld, d_lcreq, d_rawced, d_rawid})
            $display("[LST] t=%0t ACK     cack=%b lsuack=%h lcvld=%b lcreq=%h rawced=%b rawid=%h",
                     $time, w_cack, w_lsuack, w_lcvld, w_lcreq, w_rawced, w_rawid);

         // (4) PCX bus: one line per valid packet (rising vld)
         if (w_pcx[`PCX_VLD] === 1'b1 &&
             {w_pcx[`PCX_VLD],w_pcx[`PCX_RQ_HI:`PCX_RQ_LO],w_pcx[`PCX_AD_HI:`PCX_AD_LO],w_pcx[63:0]} !== d_pcxfull)
            $display("[LST] t=%0t PCX     rq=%h pa=%h thr=%b sz=%h data=%h",
                     $time, w_pcx[`PCX_RQ_HI:`PCX_RQ_LO],
                     w_pcx[`PCX_AD_HI:`PCX_AD_LO], w_pcx[`PCX_TH_HI:`PCX_TH_LO],
                     w_pcx[`PCX_SZ_HI:`PCX_SZ_LO], w_pcx[63:0]);
         if (w_spx[`PCX_VLD] === 1'b1 &&
             {w_spx[`PCX_VLD],w_spx[`PCX_RQ_HI:`PCX_RQ_LO],w_spx[`PCX_AD_HI:`PCX_AD_LO],w_spx[63:0]} !== d_spxfull)
            $display("[LST] t=%0t SCTAG   rq=%h pa=%h thr=%b",
                     $time, w_spx[`PCX_RQ_HI:`PCX_RQ_LO],
                     w_spx[`PCX_AD_HI:`PCX_AD_LO], w_spx[`PCX_TH_HI:`PCX_TH_LO]);
         if (w_ior === 1'b1 &&
             {w_ior,w_iop[122:118],w_iop[103:64],w_iop[63:0]} !== d_iopfull)
            $display("[LST] t=%0t IOBPCX  rq=%h pa=%h data=%h",
                     $time, w_iop[122:118], w_iop[103:64], w_iop[63:0]);
         if (w_l2c[`CPX_VLD] === 1'b1 &&
             {w_l2c[`CPX_VLD],w_l2c[143:140],w_l2c[`CPX_TH_HI:`CPX_TH_LO],w_l2c[63:0],w_l2creq} !== d_l2cfull)
            $display("[LST] t=%0t L2CPX   type=%h thr=%b req=%h data=%h",
                     $time, w_l2c[143:140], w_l2c[`CPX_TH_HI:`CPX_TH_LO],
                     w_l2creq, w_l2c[63:0]);
         if (w_ccx[`CPX_VLD] === 1'b1 &&
             {w_ccx[`CPX_VLD],w_ccx[143:140],w_ccx[`CPX_TH_HI:`CPX_TH_LO],w_ccxrdy,w_ccx[63:0]} !== d_ccxfull)
            $display("[LST] t=%0t CCXCPX  type=%h thr=%b rdy=%b data=%h",
                     $time, w_ccx[143:140], w_ccx[`CPX_TH_HI:`CPX_TH_LO],
                     w_ccxrdy, w_ccx[63:0]);
         if (w_crc[`CPX_VLD] === 1'b1 &&
             {w_crc[`CPX_VLD],w_crc[143:140],w_crc[`CPX_TH_HI:`CPX_TH_LO],w_crdy,w_crc[63:0]} !== d_crcfull)
            $display("[LST] t=%0t CORECpx type=%h thr=%b rdy=%b data=%h",
                     $time, w_crc[143:140], w_crc[`CPX_TH_HI:`CPX_TH_LO],
                     w_crdy, w_crc[63:0]);
         if (w_l2creq !== d_l2creq)
            $display("[LST] t=%0t L2REQ   req=%h (real L2 -> CCX CPX request vector)",
                     $time, w_l2creq);
         if (w_l2c1[`CPX_VLD] === 1'b1 && w_l2c1[143:140] === 4'b0100)
            $display("[LST] t=%0t L2ACK1  type=4 (sctag1 ST_ACK)", $time);
         if (w_l2c2[`CPX_VLD] === 1'b1 && w_l2c2[143:140] === 4'b0100)
            $display("[LST] t=%0t L2ACK2  type=4 (sctag2 ST_ACK)", $time);
         if (w_l2c3[`CPX_VLD] === 1'b1 && w_l2c3[143:140] === 4'b0100)
            $display("[LST] t=%0t L2ACK3  type=4 (sctag3 ST_ACK)", $time);
         if ({b_q_cnt,b_q_hold,b_q_head,b_q_idle,b_st_pend,b_l2st_q} !==
             {d_b_q_cnt,d_b_q_hold,d_b_q_head,d_b_q_idle,d_b_st_pend,d_b_l2st_q})
            $display("[LST] t=%0t BENCH   q_cnt=%h q_hold=%h q_head=%h idle=%h st_pend=%b l2st=%b",
                     $time, b_q_cnt, b_q_hold, b_q_head, b_q_idle, b_st_pend, b_l2st_q);
         if (b_sa_busy !== 4'b0 || b_sa_act === 1'b1)
            $display("[LST] t=%0t SABUSY  busy=%h act=%b rq0=%h rq1=%h vld0=%b typ0=%h",
                     $time, b_sa_busy, b_sa_act, b_rq0, b_rq1, b_vld0, b_typ0);

         // heartbeat: proves the monitor is alive and shows a stuck state
         if ((cyc % 100) == 0)
            $display("[LST] t=%0t HB      vld=%h ack=%h wp=%h dfq=%h infl=%h stbcnt=%h cack=%b dq=%b L2req=%h corev=%b",
                     $time, w_stb_vld, w_stb_ack, w_wptr, w_dfqptr, w_inflight,
                     w_stbcnt, w_cack, w_dqstb, w_l2creq, w_crc[`CPX_VLD]);
      end

      // ---- sample all mirrors (non-blocking = 1 cycle behind) ----
      d_stb_vld<=w_stb_vld; d_stb_ack<=w_stb_ack; d_stb_ced<=w_stb_ced;
      d_ackptr<=w_ackptr; d_rptr_pcx<=w_rptr_pcx; d_rptr_dfq<=w_rptr_dfq;
      d_inflight<=w_inflight; d_wptr<=w_wptr; d_dfqptr<=w_dfqptr;
      d_validpcx<=w_validpcx; d_pick<=w_pick; d_stvld<=w_stvld;
      d_squash<=w_squash; d_incrdfq<=w_incrdfq; d_dqstb<=w_dqstb;
      d_cam<=w_cam; d_stbcnt<=w_stbcnt; d_stbfull<=w_stbfull;
      d_rqforstb<=w_rqforstb; d_rqfd1<=w_rqfd1; d_grant<=w_grant;
      d_cack<=w_cack; d_lsuack<=w_lsuack; d_lcvld<=w_lcvld;
      d_lcreq<=w_lcreq; d_rawced<=w_rawced; d_rawid<=w_rawid;
      d_l2creq<=w_l2creq; d_crdy<=w_crdy; d_ior<=w_ior;
      d_pcxrq<=w_pcx[`PCX_RQ_HI:`PCX_RQ_LO]; d_pcxpa<=w_pcx[`PCX_AD_HI:`PCX_AD_LO];
      d_pcxthr<=w_pcx[`PCX_TH_HI:`PCX_TH_LO];
      d_spxrq<=w_spx[`PCX_RQ_HI:`PCX_RQ_LO];
      d_ioprq<=w_iop[122:118];
      d_ccxfull<={w_ccx[`CPX_VLD],w_ccx[143:140],w_ccx[`CPX_TH_HI:`CPX_TH_LO],w_ccxrdy,w_ccx[63:0]};
      d_l2crq<=w_l2c[143:140]; d_crcrq<=w_crc[143:140];
      d_crthr<=w_crc[`CPX_TH_HI:`CPX_TH_LO];
      d_pcxfull<={w_pcx[`PCX_VLD],w_pcx[`PCX_RQ_HI:`PCX_RQ_LO],w_pcx[`PCX_AD_HI:`PCX_AD_LO],w_pcx[63:0]};
      d_spxfull<={w_spx[`PCX_VLD],w_spx[`PCX_RQ_HI:`PCX_RQ_LO],w_spx[`PCX_AD_HI:`PCX_AD_LO],w_spx[63:0]};
      d_iopfull<={w_ior,w_iop[122:118],w_iop[103:64],w_iop[63:0]};
      d_l2cfull<={w_l2c[`CPX_VLD],w_l2c[143:140],w_l2c[`CPX_TH_HI:`CPX_TH_LO],w_l2c[63:0],w_l2creq};
      d_crcfull<={w_crc[`CPX_VLD],w_crc[143:140],w_crc[`CPX_TH_HI:`CPX_TH_LO],w_crdy,w_crc[63:0]};
      d_b_q_cnt<=b_q_cnt; d_b_q_hold<=b_q_hold; d_b_q_head<=b_q_head;
      d_b_q_idle<=b_q_idle; d_b_st_pend<=b_st_pend; d_b_l2st_q<=b_l2st_q;
      d_pcxv<=w_pcx[`PCX_VLD]; d_spxv<=w_spx[`PCX_VLD];
      d_l2cv<=w_l2c[`CPX_VLD]; d_crcv<=w_crc[`CPX_VLD]; d_iopv<=w_ior;
   end

endmodule
`endif

// =====================================================================
// port/rtl/t1_sctag_arb.v - channel-0 sctag arbiter between t1_iob
// (FBID 0) and the TSB TTE L2 target (FBID 1).
//
// IOB requests always win the shared request/address port.  A TSB read
// is issued only when IOB is not using the sctag address/request port
// (no rd_req/wr_req/scbuf write beat).  Acknowledgements and returned
// data beats are routed by FBID / request-source pipeline, so the two
// clients never see each other's completion or data.
// =====================================================================
module t1_sctag_arb (
   input              clk,
   input              rst_l,

   // IOB sctag client
   input  [39:5]      iob_dram_addr,
   input              iob_dram_rd_req,
   input  [2:0]       iob_dram_rd_req_id,
   input              iob_dram_rd_dummy_req,
   input              iob_dram_wr_req,
   input              iob_scbuf_data_vld_r5,
   input  [63:0]      iob_scbuf_wr_data_r5,
   output             iob_dram_rd_ack,
   output             iob_dram_wr_ack,
   output             iob_data_vld_r0,
   output [1:0]       iob_chunk_id_r0,
   output [2:0]       iob_rd_req_id_r0,
   output [127:0]     iob_data_r2,
   output [127:0]     iob_data_corr_r2,
   output [27:0]      iob_ecc_r2,
   output             iob_mecc_err_r2,
   output             iob_secc_err_r2,

   // TSB L2 target client (read-only, FBID 1)
   input  [39:5]      tsb_dram_addr,
   input              tsb_dram_rd_req,
   output             tsb_dram_rd_gnt,
   output             tsb_dram_rd_ack,
   output             tsb_data_vld_r0,
   output [1:0]       tsb_chunk_id_r0,
   output [127:0]     tsb_data_r2,
   output [127:0]     tsb_data_corr_r2,
   output             tsb_mecc_err_r2,
   output             tsb_secc_err_r2,

   // downstream t1_axi_mem channel-0 sctag
   output [39:5]      dram_addr,
   output             dram_rd_req,
   output [2:0]       dram_rd_req_id,
   output             dram_rd_dummy_req,
   output             dram_wr_req,
   output             scbuf_data_vld_r5,
   output [63:0]      scbuf_wr_data_r5,
   input              dram_rd_ack,
   input              dram_wr_ack,
   input              dram_data_vld_r0,
   input  [1:0]       dram_chunk_id_r0,
   input  [2:0]       dram_rd_req_id_r0,
   input  [127:0]     dram_data_r2,
   input  [127:0]     dram_data_corr_r2,
   input  [27:0]      dram_ecc_r2,
   input              dram_mecc_err_r2,
   input              dram_secc_err_r2
);

   wire iob_busy = iob_dram_rd_req | iob_dram_wr_req |
                   iob_scbuf_data_vld_r5;
   wire sel_tsb = tsb_dram_rd_req && !iob_busy;

   assign tsb_dram_rd_gnt = sel_tsb;

   assign dram_addr           = sel_tsb ? tsb_dram_addr : iob_dram_addr;
   assign dram_rd_req         = iob_dram_rd_req | sel_tsb;
   assign dram_rd_req_id      = iob_dram_rd_req ? iob_dram_rd_req_id : 3'd1;
   assign dram_rd_dummy_req   = iob_dram_rd_req ? iob_dram_rd_dummy_req : 1'b0;
   assign dram_wr_req         = iob_dram_wr_req;
   assign scbuf_data_vld_r5   = iob_scbuf_data_vld_r5;
   assign scbuf_wr_data_r5    = iob_scbuf_wr_data_r5;

   // Track which client issued a read request each cycle; t1_l2mem_axi_ch
   // returns rd_ack one cycle after accepting rd_req.
   reg src_tsb_q, src_any_q;
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         src_tsb_q <= 1'b0;
         src_any_q <= 1'b0;
      end else begin
         src_tsb_q <= sel_tsb;
         src_any_q <= iob_dram_rd_req | sel_tsb;
      end
   end

   assign iob_dram_rd_ack = dram_rd_ack & src_any_q & ~src_tsb_q;
   assign tsb_dram_rd_ack = dram_rd_ack & src_any_q &  src_tsb_q;
   assign iob_dram_wr_ack = dram_wr_ack;

   // t1_l2mem_axi_ch presents data_vld_r0/chunk_id_r0/rd_req_id_r0 at
   // fill stage r0 and the matching data/ecc/error at stage r2, three
   // cycles later (IOB delays its own dv/chunk copy by 3 FFs to align).
   // The TSB target takes vld/chunk/data together, so align its vld and
   // chunk_id here; also pipeline the source ID 3 cycles so the r2 ECC
   // flags are attributed to the client that actually owns that beat.
   wire data_is_tsb_r0 = (dram_rd_req_id_r0 == 3'd1);
   wire data_is_iob_r0 = (dram_rd_req_id_r0 == 3'd0);

   reg [2:0] rd_id_d1, rd_id_d2, rd_id_d3;
   reg       tsb_vld_d1, tsb_vld_d2, tsb_vld_d3;
   reg [1:0] tsb_ck_d1, tsb_ck_d2, tsb_ck_d3;
   always @(posedge clk or negedge rst_l) begin
      if (!rst_l) begin
         rd_id_d1   <= 3'd0;
         rd_id_d2   <= 3'd0;
         rd_id_d3   <= 3'd0;
         tsb_vld_d1 <= 1'b0;
         tsb_vld_d2 <= 1'b0;
         tsb_vld_d3 <= 1'b0;
         tsb_ck_d1  <= 2'd0;
         tsb_ck_d2  <= 2'd0;
         tsb_ck_d3  <= 2'd0;
      end else begin
         rd_id_d1   <= dram_rd_req_id_r0;
         rd_id_d2   <= rd_id_d1;
         rd_id_d3   <= rd_id_d2;
         tsb_vld_d1 <= dram_data_vld_r0 & data_is_tsb_r0;
         tsb_vld_d2 <= tsb_vld_d1;
         tsb_vld_d3 <= tsb_vld_d2;
         tsb_ck_d1  <= dram_chunk_id_r0;
         tsb_ck_d2  <= tsb_ck_d1;
         tsb_ck_d3  <= tsb_ck_d2;
      end
   end

   wire data_is_tsb_r2 = (rd_id_d3 == 3'd1);
   wire data_is_iob_r2 = (rd_id_d3 == 3'd0);

   assign iob_data_vld_r0    = dram_data_vld_r0 & data_is_iob_r0;
   assign iob_chunk_id_r0    = dram_chunk_id_r0;
   assign iob_rd_req_id_r0   = dram_rd_req_id_r0;
   assign iob_data_r2        = dram_data_r2;
   assign iob_data_corr_r2   = dram_data_corr_r2;
   assign iob_ecc_r2         = dram_ecc_r2;
   assign iob_mecc_err_r2    = dram_mecc_err_r2 & data_is_iob_r2;
   assign iob_secc_err_r2    = dram_secc_err_r2 & data_is_iob_r2;

   assign tsb_data_vld_r0    = tsb_vld_d3;
   assign tsb_chunk_id_r0    = tsb_ck_d3;
   assign tsb_data_r2        = dram_data_r2;
   assign tsb_data_corr_r2   = dram_data_corr_r2;
   assign tsb_mecc_err_r2    = dram_mecc_err_r2 & data_is_tsb_r2;
   assign tsb_secc_err_r2    = dram_secc_err_r2 & data_is_tsb_r2;

endmodule

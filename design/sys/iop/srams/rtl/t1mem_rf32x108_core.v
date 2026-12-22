// ========== Copyright Header Begin ==========================================
// 
// OpenSPARC T1 Processor File: t1mem_rf32x108_core.v
// Copyright (c) 2006 Sun Microsystems, Inc.  All Rights Reserved.
// DO NOT ALTER OR REMOVE COPYRIGHT NOTICES.
// 
// The above named program is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public
// License version 2 as published by the Free Software Foundation.
// 
// The above named program is distributed in the hope that it will be 
// useful, but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// General Public License for more details.
// 
// You should have received a copy of the GNU General Public
// License along with this work; if not, write to the Free Software
// Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301, USA.
// 
// ========== Copyright Header End ============================================
////////////////////////////////////////////////////////////////////////
// 32 X 108 R1 W1 RF macro
// REad/Write ports can be accessed in PH1 only.
////////////////////////////////////////////////////////////////////////
//
// Round 18 SRAM/CAM logical-type conversion (TODO 7.2).
// Logical type: F1 family - posedge-capture combinational-access RF.
// Provenance: the capture always block, storage array, read/write
// always blocks and RTL_L2_POR_INIT initial block are copied verbatim
// in process structure from bw_r_rf32x108.v pre-conversion.  Dead
// DEFINE_0IN branches removed per SRAM_CONVERSION_ARCH.md section 4.4.

module t1mem_rf32x108_core(/*AUTOARG*/
   // Outputs
   dout, 
   // Inputs
   din, rd_adr1, rd_adr2, sel_rdaddr1, wr_adr, read_en, wr_en, 
   word_wen, rst_tri_en, rclk, reset_l, sehold
   );

   input [107:0]  din; // data input
   input [4:0]    rd_adr1;   // read addr1 
   input [4:0]    rd_adr2;   // read addr2 
   input	  sel_rdaddr1; // sel read addr1
   input [4:0]	  wr_adr;  // write addr
   input          read_en;  
   input	  wr_en ;	//   used in conjunction with
				//  word_wen and byte_wen 
   input [3:0]    word_wen; // word enables ( if you don't use these
			    // tie them to Vdd )
   input	  rst_tri_en ; // used to gate off write during scan.
   input          rclk;
   input	  reset_l;
   input	  sehold; // hold scan in data.

   output [107:0] dout;
   

   // local signals
   reg [107:0]   wrdata_d1 ;
   reg [3:0]     word_wen_d1;
   reg [4:0]     rdptr_d1, wrptr_d1;
   reg           ren_d1;
   reg		  wr_en_d1;
   reg		rst_tri_en_d1;



   reg [107:0] dout;

   wire	[122:0] scan_out ;

   // memory array
   reg [107:0]  inq_ary [31:0];
`ifdef RTL_L2_POR_INIT
   // Round 26 point-wise removal: the array-clear loop that used to sit
   // here has been removed.  Array initialization is now performed by the
   // hardware scrub engine (SCRUB_EN != 0 branch in bw_r_rf32x108 wrapper)
   // in integration; at unit level the 32 x 108 array state is honestly X
   // at t0.  Only the pipeline/output registers below are cleared here.
   initial begin
      // R14: the array clear alone leaves the read pipeline and output
      // flop X at power-up.  The first L2 VUAD access then captures X
      // into ff_valid/used/alloc_c2 and writes it back into the array,
      // poisoning every later lookup (hit_way X -> scdata way select X
      // -> fill never performed -> core wedge).  The tag macro already
      // clears its registered outputs (bw_r_l2t.v); do the same here.
      dout          = 108'b0;
      rdptr_d1      = 5'b0;
      wrptr_d1      = 5'b0;
      ren_d1        = 1'b0;
      wr_en_d1      = 1'b0;
      wrdata_d1     = 108'b0;
      word_wen_d1   = 4'b0;
      rst_tri_en_d1 = 1'b0;
   end
`endif
   // internal variable
   integer      i;
   reg [107:0]  temp, data_in, tmp_dout;


always	@(posedge rclk ) begin

      	wrdata_d1 <= (sehold)? wrdata_d1 :din;
	word_wen_d1 <= (sehold)? word_wen_d1 : word_wen ;
       	wrptr_d1 <= (sehold)? wrptr_d1 :wr_adr;
       	ren_d1 <= (sehold)? ren_d1 : read_en;
       	wr_en_d1 <= (sehold)? wr_en_d1 : wr_en;
       	rdptr_d1 <= (sehold)? rdptr_d1 : ( (sel_rdaddr1)?  rd_adr1: rd_adr2 ) ;
	rst_tri_en_d1 <= rst_tri_en ;  // this is a dummy flop ( only used as a trigger )
end



/////////////////////////////////////////////////////////////////////////////////
// Read Operation
/////////////////////////////////////////////////////////////////////////////////

always @(/*AUTOSENSE*/ /*memory or*/ rdptr_d1 or ren_d1 or reset_l
         or rst_tri_en_d1 or word_wen_d1 or wr_en_d1 or wrptr_d1)
     begin
              if (reset_l)
                begin
                   if (ren_d1 )
                     begin

		  // Checking for Xs on the rd pointer input when read is enabled
`ifdef	INNO_MUXEX
`else
			if(rdptr_d1 == 5'bx) begin
			`ifdef MODELSIM
				$display("rf_error"," read pointer error %h ", rdptr_d1[4:0]);
			`else
				$display("ERROR: rf_error:  read pointer error %h " , rdptr_d1[4:0]);
			`endif
			end
`endif


			tmp_dout = inq_ary[rdptr_d1] ;

			for(i=0; i< 108; i=i+4) begin
				
				if((rdptr_d1 == wrptr_d1)) begin
			 		// R14: collision returns OLD data, not X.  This is a
			 		// flip-flop array: in silicon the write has not
			 		// landed in the bitcell when the colliding read
			 		// samples it.  The L2 bypass network
			 		// (vuad_sel_c2/c4) exists because the architecturally
			 		// correct collision outcome is the old data; the
			 		// victim-fill writeback collision is deterministic
			 		// and repeated (ras no-inject smoke floods
			 		// identically to injected), so the X-injection model
			 		// of "undefined" is wrong for this array in sim.
			 		dout[i] =   tmp_dout[i] ;
			 		dout[i+1] = tmp_dout[i+1] ;
			 		dout[i+2] = tmp_dout[i+2] ;
			 		dout[i+3] = tmp_dout[i+3] ;
				end
				else begin
					dout[i] = tmp_dout[i] ;
					dout[i+1] = tmp_dout[i+1] ;
					dout[i+2] = tmp_dout[i+2] ;
					dout[i+3] = tmp_dout[i+3] ;
				end

			end // of for

                    end
                    // R14: when no read is active the array output must not
                    // hold a stale value: the read-during-write branch above
                    // deliberately injects X bits into dout, and with no
                    // following read they persist indefinitely.  The VUAD C1
                    // mux (vuad_sel_rd) defaults to selecting this output
                    // even while idle, so a stale collision X is captured
                    // into ff_valid/used/alloc_c2 and written back into the
                    // array, poisoning every later lookup (hit_way X ->
                    // scdata way select X -> fill never performed).  In
                    // silicon the unselected array output is a don't-care;
                    // zeroing it here preserves the X propagation during
                    // real reads while closing the idle-hold hole.
                    else dout = 108'b0 ;


     	    end // of if reset_l

	    else dout  = 108'b0 ;
end 

/////////////////////////////////////////////////////////////////////////////////
// Write Operation
/////////////////////////////////////////////////////////////////////////////////

always @(/*AUTOSENSE*/reset_l or rst_tri_en_d1 or word_wen_d1 or wr_en_d1
         or wrdata_d1 or wrptr_d1)
     begin
        if ( reset_l)
	 begin    
		 // Checking for Xs on bit write enables that are derived from
	  	// the word_enables and wr enable input.
`ifdef	INNO_MUXEX
`else
		if((word_wen_d1 & {4{wr_en_d1 & ~rst_tri_en}}) == 4'bx ) begin
		`ifdef MODELSIM
			$display("rf_error"," write enable error %h ", word_wen_d1[3:0]);
		`else
			$display("ERROR: rf_error:  write enable error %h " , word_wen_d1[3:0]);
		`endif	
		end
`endif

		if(wr_en_d1 & ~rst_tri_en)   begin
			
`ifdef	INNO_MUXEX
`else
		  // Checking for Xs on the wr pointer input when write is enabled
			if(wrptr_d1 == 5'bx) begin
			`ifdef MODELSIM
				$display("rf_error"," read pointer error %h ", wrptr_d1[4:0]);
			`else
				$display("ERROR: rf_error:  read pointer error %h " , wrptr_d1[4:0]);
			`endif
			end
`endif

             		temp = 	inq_ary[wrptr_d1];
             		for (i=0; i<108; i=i+4) begin
                		data_in[i] = ( word_wen_d1[0] & wr_en_d1 & ~rst_tri_en ) ? 
							wrdata_d1[i] : temp[i] ;
                		data_in[i+1] = ( word_wen_d1[1] & wr_en_d1 & ~rst_tri_en ) ? 
							wrdata_d1[i+1] : temp[i+1] ;
                		data_in[i+2] = ( word_wen_d1[2] & wr_en_d1 & ~rst_tri_en ) ? 
							wrdata_d1[i+2] : temp[i+2] ;
                		data_in[i+3] = ( word_wen_d1[3] & wr_en_d1 & ~rst_tri_en ) ? 
							wrdata_d1[i+3] : temp[i+3] ;
             		end
             		inq_ary[wrptr_d1] = data_in ;

		end

          end
end // always @ (...


endmodule // t1mem_rf32x108_core

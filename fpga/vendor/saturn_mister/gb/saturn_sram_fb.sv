`timescale 1ns/1ps
// VDP1 framebuffers (2 x 128K x 16) in the Game Bub asynchronous SRAM.
// Bit 17 of the SRAM address = buffer number (0 = FB0, 1 = FB1).
//
// clk_mem = 2 x clk_sys, same MMCM, phase aligned (114.583 / 57.29 MHz).
// One dot = 8 clk_sys = 16 clk_mem cycles, one SRAM word = 2 cycles,
// one idle cycle at every change of bus direction (board-proven pin layer of
// sram_tester.sv / 3DO sram_sec.sv).
//
// Slot counter cnt: 0 in the clk_mem cycle that follows the clk_sys edge at
// which DCE_R is sampled (OUT_X / OUT_RX of VDP1 just changed).
//   cnt 0,1   display read (fixed slot, only while VTIM_N = 1)
//   cnt 2     turnaround (or a draw read at 2,3: no turnaround needed)
//   cnt 3..14 up to 6 writes (erase FIFO first, then draw queue)
//   cnt 15    turnaround
// With VTIM_N = 0 there is no display read: 8 writes per dot.
//
// Clients:
//   display : address = {FB_SEL, A of the displayed port}, data to *_Q of
//             that port at clk_mem edge m5 (m0 = DCE_R edge) -> VDP1.VOUTO
//             holds the word after clk_sys edge 3 (see spec).
//   erase   : WE pulses on the displayed port, sampled at clk_sys edges,
//             FIFO, no back-pressure (max 4 per dot, capacity >= 6).
//   draw/CPU: WE / RD on the drawn port, queue with FB_DRAW_RDY.
//             Read data in a holding register, FB_DRAW_RVALID (level).
//             CPU accesses use FB_RDY (existing VDP1 handshake).
module saturn_sram_fb #(
	parameter int DQL = 2,          // log2 depth of the draw queue
	parameter int EQL = 3           // log2 depth of the erase FIFO
)(
	input              clk_sys,
    input clk_free, core_ce,
	input              clk_mem,
	input              rst,            // synchronous to clk_sys, several cycles

	input              DCE_R,          // from VDP2 (clk_sys)
	input              VTIM_N,         // from VDP2: 1 = display lines (display read enabled)
	input              FB_SEL,         // VDP1.FB_SEL_O: 1 = FB0 drawn / FB1 displayed
	input              FB_SHOW,        // rev2 r2.14 (VDP1.FB_SHOW_O): 1 = the display read takes the drawn buffer; erase and draw as FB_SEL says

	input      [17: 1] FB0_A,
	input      [15: 0] FB0_D,
	input      [ 1: 0] FB0_WE,
	input              FB0_RD,
	output     [15: 0] FB0_Q,
	input      [17: 1] FB1_A,
	input      [15: 0] FB1_D,
	input      [ 1: 0] FB1_WE,
	input              FB1_RD,
	output     [15: 0] FB1_Q,

	output             FB_RDY,         // CPU accesses (VDP1.FB_RDY)
	output             FB_DRAW_RDY,    // the draw queue takes one more access
	output             FB_DRAW_RVALID, // the last draw-port read is in *_Q

	output             sram_ceN,
	output             sram_weN,
	output             sram_oeN,
	output     [ 1: 0] sram_writeMaskN,
	output     [17: 0] sram_address,
	input      [15: 0] sram_dataIn,
	output     [15: 0] sram_dataOut,
	output             sram_dataDir,

	output reg         dbg_eq_ovf = 0,     // sticky: erase FIFO overflow
	output reg         dbg_dq_ovf = 0,     // sticky: draw queue overflow
	output reg         dbg_disp_miss = 0,  // sticky: display slot not available
	output reg [127:0] dbg_cnt = '0        // GB-242 probe: free-running {draw requested, draw executed, erase requested, erase executed}
);
	// ---------------- pin layer (sram_tester.sv) ----------------
	reg [17:0] p_addr = '0;
	reg [15:0] p_data = '0;
	reg [ 1:0] p_mask = 2'b11;
	reg        p_oe_n = 1, p_dir = 0, p_we1 = 1, p_we2 = 1;
	(* IOB = "TRUE" *) reg [17:0] o_addr = '0;
	(* IOB = "TRUE" *) reg [15:0] o_data = '0;
	(* IOB = "TRUE" *) reg [ 1:0] o_mask = 2'b11;
	(* IOB = "TRUE" *) reg        o_oe_n = 1;
	(* IOB = "TRUE" *) reg [15:0] i_data = '0;
	reg o_dir = 0;
	always @(posedge clk_mem) begin
		o_addr <= p_addr; o_data <= p_data; o_mask <= p_mask;
		o_oe_n <= p_oe_n; o_dir  <= p_dir;  i_data <= sram_dataIn;
	end
	ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) we_oddr (
		.Q(sram_weN), .C(clk_mem), .CE(1'b1), .D1(p_we1), .D2(p_we2), .R(1'b0), .S(1'b0));
	assign sram_ceN        = 1'b0;
	assign sram_oeN        = o_oe_n;
	assign sram_writeMaskN = o_mask;
	assign sram_address    = o_addr;
	assign sram_dataOut    = o_data;
	assign sram_dataDir    = o_dir;

	// ---------------- clk_sys phase ----------------
	// sys_last = 1 in the clk_mem cycle whose closing edge is also a clk_sys edge.
	reg t_sys = 0, t_mem = 0;
	// GB-209: t_sys toggles on the (gated) core clock. During a swallowed core period t_mem == t_sys
	// for two extra clk_mem cycles; adv_m (core_ce registered once on clk_mem) is 0 on exactly those
	// two closing edges, so sys_last marks only cycles that end at a real core edge.
	// With GATE_EN = 0, core_ce is constant 1: identical to gb194.
	reg adv_m = 1'b1;
	always @(posedge clk_sys) t_sys <= ~t_sys;
	always @(posedge clk_mem) t_mem <= t_sys;
	always @(posedge clk_mem) adv_m <= core_ce;
	wire sys_last = (t_mem == t_sys) && adv_m;

	// ---------------- VDP1 ports by role ----------------
	wire [16:0] drw_a  = FB_SEL ? FB0_A  : FB1_A;
	wire [15:0] drw_d  = FB_SEL ? FB0_D  : FB1_D;
	wire [ 1:0] drw_we = FB_SEL ? FB0_WE : FB1_WE;
	wire        drw_rd = FB_SEL ? FB0_RD : FB1_RD;
	wire [16:0] dsp_a  = FB_SEL ? FB1_A  : FB0_A;
	wire [15:0] dsp_d  = FB_SEL ? FB1_D  : FB0_D;
	wire [ 1:0] dsp_we = FB_SEL ? FB1_WE : FB0_WE;
	wire [17:0] drw_addr = {~FB_SEL, drw_a};   // buffer tagged here, at enqueue time
	wire [17:0] dsp_addr = { FB_SEL, dsp_a};

	// A read on the draw port starts at the rising edge of its RD
	// (one clk_sys pulse for drawing, a level for CPU reads).
	reg  drw_rd_d = 0;
	wire rd_start = drw_rd & ~drw_rd_d;
	reg  rd_busy  = 0;

	// ---------------- draw queue ----------------
	localparam int DQW = 1 + 2 + 18 + 16;
	reg  [DQW-1:0] dq_mem [0:(1<<DQL)-1];
	reg  [DQL:0]   dq_wp = '0, dq_rp = '0;
	wire [DQL:0]   dq_cnt   = dq_wp - dq_rp;
	wire           dq_empty = (dq_cnt == '0);
	wire           dq_full  = dq_cnt[DQL];
	wire [DQW-1:0] dq_head  = dq_mem[dq_rp[DQL-1:0]];
	wire           dq_h_rd  = dq_head[36];
	wire [ 1:0]    dq_h_we  = dq_head[35:34];
	wire [17:0]    dq_h_a   = dq_head[33:16];
	wire [15:0]    dq_h_d   = dq_head[15:0];
	wire           dq_push  = sys_last && (rd_start || |drw_we);
	reg            dq_pop;

	// ---------------- erase FIFO ----------------
	localparam int EQW = 2 + 18 + 16;
	reg  [EQW-1:0] eq_mem [0:(1<<EQL)-1];
	reg  [EQL:0]   eq_wp = '0, eq_rp = '0;
	wire [EQL:0]   eq_cnt   = eq_wp - eq_rp;
	wire           eq_empty = (eq_cnt == '0);
	wire           eq_full  = eq_cnt[EQL];
	wire [EQW-1:0] eq_head  = eq_mem[eq_rp[EQL-1:0]];
	wire           eq_push  = sys_last && |dsp_we;
	reg            eq_pop;

	always @(posedge clk_mem) begin
		if (sys_last) drw_rd_d <= drw_rd;
		if (dq_push) begin
			dq_mem[dq_wp[DQL-1:0]] <= {rd_start, rd_start ? 2'b00 : drw_we, drw_addr, drw_d};
			dq_wp <= dq_wp + 1'd1;
			if (dq_full) dbg_dq_ovf <= 1;
		end
		if (dq_pop) dq_rp <= dq_rp + 1'd1;
		if (eq_push) begin
			eq_mem[eq_wp[EQL-1:0]] <= {dsp_we, dsp_addr, dsp_d};
			eq_wp <= eq_wp + 1'd1;
			if (eq_full) dbg_eq_ovf <= 1;
		end
		if (eq_pop) eq_rp <= eq_rp + 1'd1;
		if (rst) begin
			dq_wp <= '0; dq_rp <= '0; eq_wp <= '0; eq_rp <= '0; drw_rd_d <= 0;
			dbg_dq_ovf <= 0; dbg_eq_ovf <= 0;
		end
	end

	// ---------------- slot scheduler ----------------
	localparam [1:0] T_NONE = 2'd0, T_DISP = 2'd1, T_DRAW = 2'd2;
	localparam [1:0] S_DISP = 2'd0, S_ERASE = 2'd1, S_DRAW = 2'd2;

	reg [3:0] cnt = '0;
	reg       ph = 0;            // second cycle of a word
	reg       cur_we = 0;
	reg       last_we = 0;       // direction of the last access
	reg       turn_ok = 1;       // an idle cycle has passed since the last access

	wire disp_en = VTIM_N;
	wire ok_wr   = !disp_en || (cnt <= 4'd13);   // a write + turnaround ends before cnt 0
	wire ok_rd   = !disp_en || (cnt <= 4'd14);

	reg        op_v, op_we;
	reg [17:0] op_addr;
	reg [15:0] op_data;
	reg [ 1:0] op_be;
	reg [ 1:0] op_src;
	always_comb begin
		op_v = 0; op_we = 0; op_addr = dsp_addr; op_data = dq_h_d; op_be = 2'b11; op_src = S_DISP;
		if (disp_en && cnt == 4'd0) begin
			op_v = 1;                                           // display read, fixed slot
			op_addr = {FB_SEL ^ FB_SHOW, dsp_a};                // rev2 r2.14: from the drawn buffer while FB_SHOW
		end else if (!dq_empty && dq_h_rd && !last_we && ok_rd) begin
			op_v = 1; op_addr = dq_h_a; op_src = S_DRAW;        // draw read while the bus is in read direction
		end else if (!eq_empty) begin
			op_v = ok_wr; op_we = 1; op_src = S_ERASE;
			op_addr = eq_head[33:16]; op_data = eq_head[15:0]; op_be = eq_head[35:34];
		end else if (!dq_empty) begin
			op_src = S_DRAW; op_addr = dq_h_a;
			if (dq_h_rd) op_v = ok_rd;
			else begin op_v = ok_wr; op_we = 1; op_be = dq_h_we; end
		end
	end
	wire need_gap = (op_we != last_we) && !turn_ok;
	wire take     = op_v && !ph && !need_gap;
	always_comb begin
		dq_pop = take && (op_src == S_DRAW);
		eq_pop = take && (op_src == S_ERASE);
	end

	reg [ 1:0] tg [0:3];         // read tags, tg[3] : i_data holds the word
	reg [15:0] disp_q = '0, draw_q = '0;
	initial begin tg[0] = T_NONE; tg[1] = T_NONE; tg[2] = T_NONE; tg[3] = T_NONE; end

	always @(posedge clk_mem) begin
		// GB-209: saturate at 15, so an 18-cycle dot (swallowed core edge) does not wrap into a second
		// display slot. At a fixed clock the dot is 16 cycles and the counter never reaches the hold.
		cnt <= (sys_last && DCE_R) ? 4'd0 : (cnt == 4'd15) ? 4'd15 : cnt + 4'd1;

		tg[3] <= tg[2]; tg[2] <= tg[1]; tg[1] <= tg[0]; tg[0] <= T_NONE;
		if (tg[3] == T_DISP) disp_q <= i_data;
		if (tg[3] == T_DRAW) begin draw_q <= i_data; rd_busy <= 0; end
		if (dq_push && rd_start) rd_busy <= 1;

		if (rst) begin
			ph <= 0; last_we <= 0; turn_ok <= 1; rd_busy <= 0;
			tg[0] <= T_NONE; tg[1] <= T_NONE; tg[2] <= T_NONE; tg[3] <= T_NONE;
			p_we1 <= 1; p_we2 <= 1; p_oe_n <= 1; p_dir <= 0; p_mask <= 2'b11;
			dbg_disp_miss <= 0;
		end else if (ph) begin
			if (cur_we) begin p_we1 <= 0; p_we2 <= 1; end        // WE rises mid 2nd cycle
			ph <= 0;
		end else if (!take) begin
			// idle / turnaround: nobody drives the bus, address held
			p_we1 <= 1; p_we2 <= 1; p_oe_n <= 1; p_dir <= 0; p_mask <= 2'b11;
			turn_ok <= 1;
		end else begin
			cur_we <= op_we; last_we <= op_we; turn_ok <= 0; ph <= 1;
			p_addr <= op_addr;
			if (op_we) begin
				p_data <= op_data; p_mask <= ~op_be; p_dir <= 1; p_oe_n <= 1;
				p_we1 <= 1; p_we2 <= 0;                          // WE falls mid 1st cycle
			end else begin
				p_oe_n <= 0; p_mask <= 2'b00; p_dir <= 0; p_we1 <= 1; p_we2 <= 1;
				tg[0] <= (op_src == S_DISP) ? T_DISP : T_DRAW;
			end
		end
		if (!rst && disp_en && cnt == 4'd0 && !take) dbg_disp_miss <= 1;
		// GB-242 probe: writes the core asked for and writes that reached the SRAM
		if (dq_push && |drw_we)                        dbg_cnt[127:96] <= dbg_cnt[127:96] + 32'd1;
		if (take && op_we && op_src == S_DRAW)         dbg_cnt[ 95:64] <= dbg_cnt[ 95:64] + 32'd1;
		if (eq_push)                                   dbg_cnt[ 63:32] <= dbg_cnt[ 63:32] + 32'd1;
		if (take && op_we && op_src == S_ERASE)        dbg_cnt[ 31: 0] <= dbg_cnt[ 31: 0] + 32'd1;
	end

	// ---------------- to VDP1 ----------------
	assign FB0_Q = FB_SEL ? draw_q : disp_q;
	assign FB1_Q = FB_SEL ? disp_q : draw_q;
	assign FB_DRAW_RDY    = !dq_full;
	assign FB_DRAW_RVALID = !rd_busy && !rd_start;
	assign FB_RDY         = FB_DRAW_RDY && FB_DRAW_RVALID;
endmodule

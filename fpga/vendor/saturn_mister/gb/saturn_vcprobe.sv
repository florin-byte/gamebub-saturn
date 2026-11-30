// GB-279 diagnostics (DIAG = 1 only): when do a game's manual VDP1 requests arrive, and how long does the CPU
// wait for memory around them? Passive: it only looks at signals that already reach the top level.
//
// A game such as Virtua Cop 2 writes, from its V-blank OUT handler on the last line of the vertical blank,
// FBCR = 0003 (frame change), next field FBCR = 0002 (erase), and PTMR = 0000 ("no start"). On the console all of
// them arrive before the VDP1's change point at the start of the first shown line. Here they can arrive after it.
//
// Reference point: the end of the vertical blank (rising VBL_N). An event is
//   early  if it comes in the last WIN core clocks before the reference (margin = clocks left),
//   late   if it comes in the first WIN core clocks after it (lateness = clocks after),
//   far    otherwise (requests of another habit, or a stage loading).
// The margin of an early event is measured against the length of the previous field.
//
// Statistics are kept per window of 2^WLOG fields and handed over whole at the window's end, so what the host
// reads when the core is stopped is a complete window of play, not a partial one. The reset clears the running
// counts but not the handed-over words: the host reads them after it has halted (and so reset) the core.
//
// Words (32 bits each), q[i]:
//    0  {window number [11:0], field length in core clocks [19:0]}
//    1  {change late, change early}          2  {change far, erase far}
//    3  {erase late, erase early}            4  {no-start late, no-start early}
//    5  {no-start far, hand starts (PTMR = 0001 written)}
//    6  {change: largest lateness, smallest margin}
//    7  {erase:  largest lateness, smallest margin}
//    8  {no-start: largest lateness, smallest margin}      (0xFFFF margin = none seen)
//    9  core clocks with the CPU waiting for memory, vertical blank      10  core clocks, vertical blank
//   11  the same waiting, shown lines                                     12  core clocks, shown lines
//   13  waiting between a change request and the no-start write after it  14  core clocks between them
//   15  {such pairs counted, fields in the window}
module saturn_vcprobe #(
	parameter int WIN  = 16384,     // about 4.5 lines of 3640 core clocks
	parameter int WLOG = 9          // 512 fields = 8.5 s
)(
	input              clk,         // core clock
	input              rst,
	input              vbl_n,
	input              mem_wait_n,  // 0 = the CPU waits for RAM-H / RAM-L
	input      [15:0]  v1f,         // GB_V1F: [4] FBCR.FCM, [3] FBCR.FCT, [2:1] PTMR.PTM
	output reg [31:0]  q [16]
);
	wire       fcm = v1f[4], fct = v1f[3];
	wire [1:0] ptm = v1f[2:1];
	reg        vbl_d = 0, fcm_d = 0, fct_d = 0;
	reg  [1:0] ptm_d = '0;
	reg [19:0] since = '0, flen = '0;       // core clocks since the reference; length of the previous field
	reg [WLOG-1:0] fld = '0;
	reg [11:0] seq = '0;

	// kinds: 0 change, 1 erase, 2 no-start
	reg [15:0] n_late [3], n_early [3], n_far [3], mx_late [3], mn_early [3];
	reg [15:0] n_hand = '0, n_pair = '0;
	reg [31:0] w_vbl = '0, t_vbl = '0, w_act = '0, t_act = '0, w_tail = '0, t_tail = '0;
	reg        tail = 0;                    // between a change request and the no-start write
	reg [14:0] tail_len = '0;
	reg [31:0] tail_w = '0;

	wire ref_edge = vbl_n & ~vbl_d;
	wire ev_chg = fcm & fct & ~fct_d & fcm_d | fcm & fct & ~fcm_d;       // FBCR becomes x3
	wire ev_er  = fcm & ~fct & fct_d & fcm_d | fcm & ~fct & ~fcm_d;      // FBCR becomes x2
	wire ev_p0  = (ptm == 2'b00) & (ptm_d != 2'b00);
	wire ev_p1  = (ptm == 2'b01) & (ptm_d != 2'b01);
	wire [2:0] ev = {ev_p0, ev_er, ev_chg};
	wire        is_late  = since < 20'(WIN);
	wire [19:0] left     = flen - since;                                   // clocks to the next reference
	wire        is_early = (flen > since) && (left <= 20'(WIN));

	integer k;
	initial for (k = 0; k < 16; k = k + 1) q[k] = '0;
	always @(posedge clk) begin
		vbl_d <= vbl_n; fcm_d <= fcm; fct_d <= fct; ptm_d <= ptm;
		if (rst) begin
			since <= '0; flen <= '0; fld <= '0; seq <= '0; tail <= 0; tail_len <= '0; tail_w <= '0;
			n_hand <= '0; n_pair <= '0; w_vbl <= '0; t_vbl <= '0; w_act <= '0; t_act <= '0; w_tail <= '0; t_tail <= '0;
			for (k = 0; k < 3; k = k + 1) begin
				n_late[k] <= '0; n_early[k] <= '0; n_far[k] <= '0; mx_late[k] <= '0; mn_early[k] <= '1;
			end
			// q is not cleared: the host halts the core (which resets it) before it reads the words
		end else begin
			if (~&since) since <= since + 20'd1;
			if (!vbl_n) begin t_vbl <= t_vbl + 32'd1; if (!mem_wait_n) w_vbl <= w_vbl + 32'd1; end
			else        begin t_act <= t_act + 32'd1; if (!mem_wait_n) w_act <= w_act + 32'd1; end

			for (k = 0; k < 3; k = k + 1) if (ev[k]) begin
				if (is_late) begin
					n_late[k] <= n_late[k] + 16'd1;
					if (since[15:0] > mx_late[k]) mx_late[k] <= since[15:0];
				end else if (is_early) begin
					n_early[k] <= n_early[k] + 16'd1;
					if (left[15:0] < mn_early[k]) mn_early[k] <= left[15:0];
				end else n_far[k] <= n_far[k] + 16'd1;
			end
			if (ev_p1) n_hand <= n_hand + 16'd1;

			// the handler's tail: change request -> no-start write, if it follows within 2*WIN clocks
			if (ev_chg) begin tail <= 1; tail_len <= '0; tail_w <= '0; end
			else if (tail) begin
				tail_len <= tail_len + 15'd1;
				if (!mem_wait_n) tail_w <= tail_w + 32'd1;
				if (ev_p0) begin
					tail <= 0; n_pair <= n_pair + 16'd1;
					t_tail <= t_tail + 32'(tail_len); w_tail <= w_tail + tail_w;
				end else if (tail_len == 15'(2 * WIN - 1)) tail <= 0;
			end

			if (ref_edge) begin
				since <= '0; flen <= since + 20'd1; fld <= fld + 1'd1;
				if (&fld) begin                       // the window is complete: hand it over and start a new one
					seq <= seq + 12'd1;
					q[0]  <= {seq, since + 20'd1};
					q[1]  <= {n_late[0], n_early[0]};   q[2] <= {n_far[0], n_far[1]};
					q[3]  <= {n_late[1], n_early[1]};   q[4] <= {n_late[2], n_early[2]};
					q[5]  <= {n_far[2], n_hand};
					q[6]  <= {mx_late[0], mn_early[0]}; q[7] <= {mx_late[1], mn_early[1]};
					q[8]  <= {mx_late[2], mn_early[2]};
					q[9]  <= w_vbl; q[10] <= t_vbl; q[11] <= w_act; q[12] <= t_act;
					q[13] <= w_tail; q[14] <= t_tail;
					q[15] <= {n_pair, 16'(1 << WLOG)};
					n_hand <= '0; n_pair <= '0; w_vbl <= '0; t_vbl <= '0; w_act <= '0; t_act <= '0; w_tail <= '0; t_tail <= '0;
					for (k = 0; k < 3; k = k + 1) begin
						n_late[k] <= '0; n_early[k] <= '0; n_far[k] <= '0; mx_late[k] <= '0; mn_early[k] <= '1;
					end
				end
			end
		end
	end
endmodule

// GB-279: saturn_vcprobe against a hand-made raster. Fields of 1000 core clocks, the vertical blank is the last
// 100 of each, WIN = 64, a window of 4 fields.
// Run: bash run.sh (builds this bench with the probe module and prints PASS or the failing checks).
`timescale 1ns/1ps
module tb_vcprobe;
	logic clk = 0;
	always #5 clk = ~clk;
	logic rst = 1, vbl_n = 1, wait_n = 1;
	logic fcm = 0, fct = 0;
	logic [1:0] ptm = 2'b10;
	wire [15:0] v1f = {11'd0, fcm, fct, ptm, 1'b0};
	wire [31:0] q [16];
	saturn_vcprobe #(.WIN(64), .WLOG(2)) dut (.clk(clk), .rst(rst), .vbl_n(vbl_n), .mem_wait_n(wait_n), .v1f(v1f), .q(q));

	int t = 0;            // clock within the field: 0 = the reference (end of the vertical blank)
	int field = 0;
	int errors = 0;
	task automatic check(input string what, input logic [31:0] got, input logic [31:0] want);
		if (got !== want) begin $display("FAIL %s: got %08x, want %08x", what, got, want); errors++; end
		else $display("ok   %s = %08x", what, got);
	endtask

	// The first window (fields 0..3) starts at the reset and is not checked. The second one is fields 4..7:
	//   every field: the CPU waits in clocks 100..109 (shown) and 950..954 (blank)
	//   field 4: change at clock 970 (30 early), no-start at clock 990 (10 early), waits 975..978 in between
	//   field 5: erase at clock 20 of the field (20 late)
	//   field 6: change at clock 5 (5 late), no-start at clock 45 (45 late), hand start at clock 500
	//   field 7: erase at clock 500 (far)
	always @(negedge clk) begin
		vbl_n  <= !(t >= 900);
		wait_n <= !((t >= 100 && t < 110) || (t >= 950 && t < 955) || (field == 4 && t >= 975 && t < 979));
		if (field == 4 && t == 970) begin fcm <= 1; fct <= 1; end
		if (field == 4 && t == 990) ptm <= 2'b00;
		if (field == 5 && t == 20)  fct <= 0;
		if (field == 5 && t == 600) ptm <= 2'b10;
		if (field == 6 && t == 5)   fct <= 1;
		if (field == 6 && t == 45)  ptm <= 2'b00;
		if (field == 6 && t == 500) ptm <= 2'b01;
		if (field == 7 && t == 500) fct <= 0;
		if (t == 999) begin t <= 0; field <= field + 1; end else t <= t + 1;
	end

	initial begin
		repeat (20) @(posedge clk);
		rst = 0;
		wait (field == 9);
		repeat (10) @(posedge clk);
		// the host reads after it has halted the core: the words must survive the reset
		rst = 1;
		repeat (20) @(posedge clk);
		// the second window handed over
		check("field length", {12'd0, q[0][19:0]}, 32'd1000);
		check("change late/early", q[1], {16'd1, 16'd1});
		check("change far / erase far", q[2], {16'd0, 16'd1});
		check("erase late/early", q[3], {16'd1, 16'd0});
		check("no-start late/early", q[4], {16'd1, 16'd1});
		check("no-start far / hand starts", q[5], {16'd0, 16'd1});
		check("pairs / fields", q[15], {16'd2, 16'd4});
		check("clocks in the blank", q[10], 32'd400);
		check("clocks shown", q[12], 32'd3599);            // the clock of the hand-over itself is not counted
		check("waiting in the blank", q[9], 32'd24);        // 4 x 5 + the 4 between the first pair
		check("waiting shown", q[11], 32'd40);
		$display("change:   largest lateness %0d, smallest margin %0d", q[6][31:16], q[6][15:0]);
		$display("erase:    largest lateness %0d, smallest margin %0d", q[7][31:16], q[7][15:0]);
		$display("no-start: largest lateness %0d, smallest margin %0d", q[8][31:16], q[8][15:0]);
		$display("tail: %0d clocks waiting of %0d between change and no-start", q[13], q[14]);
		// measured values within two clocks of the stimulus (edge detection and the reference's own delay)
		if (!(q[6][31:16] inside {[4:8]}  && q[6][15:0] inside {[28:32]})) begin $display("FAIL change extremes"); errors++; end
		if (!(q[7][31:16] inside {[19:23]} && q[7][15:0] == 16'hFFFF))      begin $display("FAIL erase extremes"); errors++; end
		if (!(q[8][31:16] inside {[44:48]} && q[8][15:0] inside {[8:12]}))  begin $display("FAIL no-start extremes"); errors++; end
		if (!(q[14] inside {[58:62]} && q[13] == 32'd4)) begin $display("FAIL tail"); errors++; end
		if (errors == 0) $display("PASS"); else $display("FAILED: %0d", errors);
		$finish;
	end
endmodule

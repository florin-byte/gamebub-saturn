// GB-279: the arbiter and the SDRAM controller together, with a CPU on the RAM-H port that fills cache lines the
// way the SH-2 does (four longs of a 16-byte half, the demanded one first), writes, and reads back.
// Checked: every long read against a shadow copy, the tag queue (dbg_tag_err), lost CPU writes, the SDRAM's
// open / closed banks. Measured: clocks (114.58 MHz) from a read that misses the cache to its data.
// Plusargs: +long=0|1 long reads off / on, +vdp=0|1|2 the VDP2 idle / reading (with a short pause every 256
// epochs, as the horizontal blank gives the refresh) / changing at random, +n=<reads>.
// Run: bash run_long.sh
`timescale 1ns/1ps

module sdram_model (
	input             clk,
	input             cs_n, ras_n, cas_n, we_n,
	input      [ 1:0] ba,
	input      [12:0] a,
	input      [ 1:0] dqm,
	input      [15:0] dq_o,
	input             dq_oe,
	output reg [15:0] dq_i = '0
);
	logic [15:0] mem [int unsigned];
	function automatic [15:0] dflt(input int unsigned i);
		dflt = 16'((i * 32'd7919) ^ (i >> 8) ^ 32'h0000A517);
	endfunction
	function automatic [15:0] rdw(input int unsigned i);
		rdw = mem.exists(i) ? mem[i] : dflt(i);
	endfunction
	logic [12:0] row [4];
	bit          open [4];
	int          close_at [4];      // clock at which an auto-precharge closes the bank (-1: none)
	logic [15:0] pend [5];
	bit          pv [5];
	int          t = 0, errors = 0;
	wire [2:0]   cmd = {ras_n, cas_n, we_n};
	int unsigned ix;
	initial begin
		for (int i = 0; i < 4; i++) begin open[i] = 0; close_at[i] = -1; end
		for (int i = 0; i < 5; i++) pv[i] = 0;
	end
	// the pins are registers loaded at the rising edge: look at them, and drive DQ, at the falling edge
	always @(negedge clk) begin
		t = t + 1;
		for (int i = 0; i < 4; i++) if (close_at[i] >= 0 && t >= close_at[i]) begin open[i] = 0; close_at[i] = -1; end
		if (pv[0] && dq_oe) begin $display("MODEL: DQ driven by both sides at clock %0d", t); errors++; end
		dq_i = pv[0] ? pend[0] : 16'hxxxx;
		for (int i = 0; i < 4; i++) begin pend[i] = pend[i + 1]; pv[i] = pv[i + 1]; end
		pv[4] = 0;
		if (!cs_n) begin
			ix = {8'd0, ba, row[ba], a[8:0]};
			case (cmd)
				3'b011: begin   // ACT
					if (open[ba]) begin $display("MODEL: ACT on open bank %0d at clock %0d", ba, t); errors++; end
					row[ba] = a; open[ba] = 1;
				end
				3'b101: begin   // READ, burst 2, CL3
					if (!open[ba]) begin $display("MODEL: READ on closed bank %0d at clock %0d", ba, t); errors++; end
					pend[2] = rdw(ix); pv[2] = 1; pend[3] = rdw(ix ^ 1); pv[3] = 1;
					if (a[10]) close_at[ba] = t + 2;
				end
				3'b100: begin   // WRITE, one word
					if (!open[ba]) begin $display("MODEL: WRITE on closed bank %0d at clock %0d", ba, t); errors++; end
					if (!dq_oe) begin $display("MODEL: WRITE without data at clock %0d", t); errors++; end
					mem[ix] = {dqm[1] ? rdw(ix)[15:8] : dq_o[15:8], dqm[0] ? rdw(ix)[7:0] : dq_o[7:0]};
					if (a[10]) close_at[ba] = t + 2;
				end
				3'b010: begin   // PRECHARGE
					for (int i = 0; i < 4; i++) if (a[10] || ba == 2'(i)) begin open[i] = 0; close_at[i] = -1; end
				end
				3'b001: for (int i = 0; i < 4; i++)
					if (open[i]) begin $display("MODEL: REF with bank %0d open at clock %0d", i, t); errors++; end
				default: ;
			endcase
		end
	end
endmodule

module tb_long;
	logic clk = 0;
	always #1 clk = ~clk;

	int  cfg_long = 1, cfg_vdp = 0, cfg_n = 20000, cfg_rhc = 0;
	logic init = 1, rst = 1, vrd = 0, long_en = 1;
	wire  ready;

	// SDRAM pins
	wire        cs_n, ras_n, cas_n, we_n, dq_oe;
	wire [ 1:0] ba, dqm;
	wire [12:0] a;
	wire [15:0] dq_o, dq_i;
	// generic port
	wire        g_req, g_we, g_burst2, g_long, g_ack, g_rvalid, g_rlong, g_alng;
	wire [24:1] g_addr;
	wire [15:0] g_wdata, g_rdata;
	wire [ 1:0] g_be;
	wire [15:0] sync_late;
	wire        scsp_overrun, ref_overdue, dbg_tag_err;
	wire [31:0] rh_write_lost, rh_write_noedge;

	// CPU side
	logic [19:2] ramh_addr = '0;
	logic [31:0] ramh_din = '0;
	logic [ 3:0] ramh_wr = '0;
	logic        ramh_rd = 0;
	wire  [31:0] ramh_dout;
	wire         ramh_busy;

	sdram_model mem (.clk(clk), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .ba(ba), .a(a), .dqm(dqm),
		.dq_o(dq_o), .dq_oe(dq_oe), .dq_i(dq_i));

	saturn_sdram #(.SCSP_BANK3(1), .CL2(0), .CLK_HZ(114_583_000)) ctl (
		.clk(clk), .clk_sdram(clk), .init(init), .ready(ready), .core_ce(1'b1), .g2_en(1'b1), .sync(1'b0),
		.sync_late(sync_late),
		.addr_a0(17'h01234), .addr_a1(16'h2345), .din_a(64'd0), .wr_a(8'd0), .rd_a(vrd),
		.addr_b0(17'h05678), .addr_b1(16'h6789), .din_b(64'd0), .wr_b(8'd0), .rd_b(vrd),
		.dout_a0(), .dout_a1(), .dout_b0(), .dout_b1(),
		.ch2addr(19'd0), .ch2din(16'd0), .ch2wr(2'd0), .ch2rd(1'b0), .ch2dout(), .ch2rdy(), .ch2rfs(1'b1),
		.g_req(g_req), .g_we(g_we), .g_addr(g_addr), .g_wdata(g_wdata), .g_be(g_be), .g_burst2(g_burst2),
		.g_long(g_long), .g_ack(g_ack), .g_rdata(g_rdata), .g_rvalid(g_rvalid), .g_rlong(g_rlong), .g_alng(g_alng),
		.ref_overdue(ref_overdue), .dbg_ref_debt(), .dbg_ref_max(), .dbg_vbl(1'b0),
		.dbg_ep_vbl(), .dbg_idle_vbl(), .dbg_ep_act(), .dbg_idle_act(),
		.scsp_rd_late(), .scsp_latency_max(), .scsp_overrun(scsp_overrun),
		.SDRAM_CLK(), .SDRAM_CKE(), .SDRAM_nCS(cs_n), .SDRAM_nRAS(ras_n), .SDRAM_nCAS(cas_n), .SDRAM_nWE(we_n),
		.SDRAM_DQM(dqm), .SDRAM_BA(ba), .SDRAM_A(a), .SDRAM_DQ_IN(dq_i), .SDRAM_DQ_OUT(dq_o), .SDRAM_DQ_OE(dq_oe));

	saturn_mem_arbiter arb (
		.clk(clk), .rst(rst), .sdram_ready(ready),
		.ramh_addr(ramh_addr), .ramh_din(ramh_din), .ramh_wr(ramh_wr), .ramh_rd(ramh_rd), .ramh_burst(1'b0),
		.ramh_rfs(1'b0), .rhc_cfg(3'(cfg_rhc)), .ramh_dout(ramh_dout), .ramh_busy(ramh_busy),
		.raml_addr(21'd0), .raml_din(16'd0), .raml_wr(2'd0), .raml_rd(1'b0), .raml_dout(), .raml_busy(),
		.vdp1vram_addr(18'd0), .vdp1vram_din(16'd0), .vdp1vram_wr(2'd0), .vdp1vram_rd(1'b0), .vdp1vram_blen(9'd0),
		.vdp1vram_bdir(1'b0), .vdp1vram_pfa(18'd0), .vdp1vram_pft(1'b0), .vdp1vram_dout(), .vdp1vram_busy(),
		.cdram_addr(18'd0), .cdram_din(16'd0), .cdram_wr(2'd0), .cdram_rd(1'b0), .cdram_dout(), .cdram_busy(),
		.ring_rd(1'b0), .ring_addr(18'd0), .ring_dout(), .ring_busy(),
		.cart_addr(25'd0), .cart_din(16'd0), .cart_wr(2'd0), .cart_rd(1'b0), .cart_dout(), .cart_busy(),
		.host_boost(1'b0), .host_vdp(1'b0), .host_req(1'b0), .host_we(1'b0), .host_addr(23'd0), .host_wdata(16'd0),
		.host_be(2'd0), .host_rdata(), .host_rdata_n(), .host_ack(),
		.g_req(g_req), .g_we(g_we), .g_addr(g_addr), .g_wdata(g_wdata), .g_be(g_be), .g_burst2(g_burst2),
		.g_long(g_long), .g_ack(g_ack), .g_rdata(g_rdata), .g_rvalid(g_rvalid), .g_rlong(g_rlong), .g_alng(g_alng),
		.long_en(long_en),
		.gb_diag(), .rh_write_lost(rh_write_lost), .rh_write_noedge(rh_write_noedge), .dbg_tag_err(dbg_tag_err));

	// ---------------------------------------------------------------- the CPU
	logic [31:0] sh [int unsigned];             // shadow of RAM-H, by long index
	int unsigned rng = 32'd279;
	function automatic int unsigned rnd();
		rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng;
	endfunction
	function automatic [31:0] want(input [17:0] l);
		int unsigned w = 32'h0080_0000 | 32'h0008_0000 | {13'd0, l, 1'b0};   // bank 2, RAM-H at word 0x80000
		want = sh.exists(32'(l)) ? sh[32'(l)] : {mem.dflt(w), mem.dflt(w | 1)};
	endfunction

	int errors = 0, reads = 0, writes = 0, misses = 0, hits = 0;
	longint miss_clk = 0;
	int miss_max = 0, miss_min = 1_000_000;
	int hist [8];

	task automatic cpu_read(input [17:0] l, input bit first);
		int n = 0;
		logic [31:0] q;
		ramh_addr = l; ramh_rd = 1;
		repeat (2) @(posedge clk);
		n = 2;
		while (ramh_busy) begin repeat (2) @(posedge clk); n += 2; if (n > 20000) begin $display("FAIL: read of %05x never ends", l); $finish; end end
		q = ramh_dout;
		if (q !== want(l)) begin
			errors++;
			if (errors <= 10) $display("FAIL: long %05x read %08x, want %08x (first %0d, %0d clocks)", l, q, want(l), first, n);
		end
		reads++;
		if (n > 2) begin
			if (!first) begin errors++; if (errors <= 10) $display("FAIL: long %05x of a filled half waited %0d clocks", l, n); end
			misses++; miss_clk += n; if (n > miss_max) miss_max = n; if (n < miss_min) miss_min = n;
			hist[(n / 8 > 7) ? 7 : n / 8]++;
		end else hits++;
		ramh_rd = 0;
		repeat (2) @(posedge clk);
	endtask

	// one SH-2 line fill: the four longs of a 16-byte half, the demanded one first, upward, wrapping
	task automatic cpu_fill(input [17:0] l);
		for (int k = 0; k < 4; k++) cpu_read({l[17:2], 2'(l[1:0] + 2'(k))}, k == 0);
	endtask

	task automatic cpu_write(input [17:0] l, input [31:0] d, input [3:0] be);
		logic [31:0] o;
		while (ramh_busy) repeat (2) @(posedge clk);
		o = want(l);
		for (int b = 0; b < 4; b++) if (be[b]) o[8*b +: 8] = d[8*b +: 8];
		sh[32'(l)] = o;
		ramh_addr = l; ramh_din = d; ramh_wr = be;
		repeat (2) @(posedge clk);
		ramh_wr = '0;
		repeat (2) @(posedge clk);
		writes++;
	endtask

	// the VDP2: idle, reading in every epoch, or changing every few hundred clocks
	always @(posedge clk) begin
		case (cfg_vdp)
			0: vrd <= 0;
			1: if (ctl.sl == 4'd9) begin vcnt <= vcnt + 8'd1; vrd <= (vcnt[7:3] != 5'd0); end
			default: if (ctl.sl == 4'd9 && (rnd() & 32'h3F) == 0) vrd <= ~vrd;
		endcase
	end

	logic [7:0]  vcnt = '0;
	logic [17:0] last = 18'h00400, l;
	int unsigned r;
	initial begin
		void'($value$plusargs("long=%d", cfg_long));
		void'($value$plusargs("vdp=%d", cfg_vdp));
		void'($value$plusargs("n=%d", cfg_n));
		void'($value$plusargs("rhc=%d", cfg_rhc));   // rhc_cfg: 0 = 64 KB, 6 = 32 KB
		long_en = (cfg_long != 0);
		for (int i = 0; i < 8; i++) hist[i] = 0;
		repeat (16) @(posedge clk);
		init = 0;
		wait (ready);
		repeat (8) @(posedge clk);
		rst = 0;
		repeat (1200) @(posedge clk);            // the cache's first sweep
		while (reads < cfg_n) begin
			r = rnd();
			// the first 4 KB of RAM-H are on chip (not through the cache): stay above them
			case (r[3:0])
				4'd0, 4'd1: l = last + 18'd4;                                   // the next half: the prefetch
				4'd2:       l = {last[17:3], ~last[2], last[1:0]};              // the other half of the line
				4'd3:       l = last;                                           // again: a hit
				4'd4, 4'd5: l = 18'h00400 + 18'(r[19:4] & 16'h3FFF);            // a 64 KB area: hits and conflicts
				default:    l = 18'h00400 + 18'((r >> 4) % 32'd260000);         // anywhere: a miss
			endcase
			if (l < 18'h00400) l = 18'h00400;
			if (r[31:29] == 3'd0) begin
				// a write: into the line just read, into the half the prefetch is fetching, or elsewhere
				case (r[28:27])
					2'd0:    cpu_write(last, rnd(), 4'hF);
					2'd1:    cpu_write(last + 18'd4 + 18'(r[25:24]), rnd(), 4'(r[23:20] | 4'd1));
					2'd2:    cpu_write(l, rnd(), 4'(r[23:20] | 4'd8));
					default: begin cpu_write(l, rnd(), 4'hF); cpu_write(l + 18'd1, rnd(), 4'h3); end
				endcase
			end else if (r[31:29] == 3'd1) cpu_read(l, 1);                   // a single long (a data access)
			else cpu_fill(l);
			last = l;
			if (r[26]) repeat (int'(r[25:20])) @(posedge clk);
		end
		repeat (400) @(posedge clk);
		if (dbg_tag_err)      begin $display("FAIL: dbg_tag_err"); errors++; end
		if (rh_write_lost != 0) begin $display("FAIL: %0d CPU writes lost", rh_write_lost); errors++; end
		if (scsp_overrun || sync_late != 0 || ref_overdue) begin $display("FAIL: controller flags"); errors++; end
		if (mem.errors != 0)  begin $display("FAIL: %0d SDRAM protocol errors", mem.errors); errors++; end
		$display("RESULT rhc=%0d long=%0d vdp=%0d reads=%0d writes=%0d hits=%0d misses=%0d miss_clocks mean=%0.1f min=%0d max=%0d (core clocks mean %0.1f) long_reads=%0d",
			cfg_rhc, cfg_long, cfg_vdp, reads, writes, hits, misses, misses ? real'(miss_clk) / misses : 0.0, miss_min, miss_max,
			misses ? real'(miss_clk) / misses / 2.0 : 0.0, n_long);
		$display("HIST clocks 0-7:%0d 8-15:%0d 16-23:%0d 24-31:%0d 32-39:%0d 40-47:%0d 48-55:%0d 56+:%0d",
			hist[0], hist[1], hist[2], hist[3], hist[4], hist[5], hist[6], hist[7]);
		if (errors == 0) $display("PASS"); else $display("FAILED: %0d", errors);
		$finish;
	end

	int n_long = 0;
	always @(posedge clk) if (ctl.g_rd_c && ctl.g_lgo && ctl.run && ctl.adv) n_long <= n_long + 1;
endmodule

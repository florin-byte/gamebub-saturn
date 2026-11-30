// fpga/vendor/saturn_mister/gb/saturn_mem_arbiter.sv
// Saturn memory arbiter for GameBub: all "slow" clients of the MiSTer core
// (ddram.sv replacement) -> the ONE generic port of saturn_sdram.sv.
//
// Clocking: the whole arbiter runs on clk = clk_ram = 2 x clk_sys (synchronous,
// phase aligned), exactly like ddram.sv on MiSTer.  Clients live on clk_sys:
//   client -> arbiter : client outputs are sampled by clk_ram registers
//   arbiter -> client : busy/dout are clk_ram registers (or a mux of them)
// Every path is a plain single clk_ram period path for STA: no multicycle or
// false-path constraints, no async FIFOs, no toggle synchronisers.  Levels
// (busy, host_ack) are used towards clk_sys, never one-cycle clk_ram pulses.
// The generic port is in the same domain as the controller: no crossing.
//
// Generic address space (byte addresses, g_addr[23] = bank select, bank 2/3):
//   0x000000 1 MiB    bank 2  SCSP (own controller port, rows 0..1023) - reserved
//   0x100000 1 MiB    bank 2  RAMH
//   0x200000 1 MiB    bank 2  RAML
//   0x300000 512 KiB  bank 2  BIOS ROM
//   0x380000 64 KiB   bank 2  backup SRAM (window 512 KiB)
//   0x400000 512 KiB  bank 2  VDP1 VRAM
//   0x480000 512 KiB  bank 2  CD block RAM
//   0x500000 512 KiB  bank 2  CD sector ring (128 x 2352 = 301056 bytes used)
//   0x580000 2.5 MiB  bank 2  free
//   0x800000 8 MiB    bank 3  cartridge (ROM / DRAM 1M / 4M / backup cart)
// Host port: host_addr[23:1] = this map, direct.
//
// All reads are burst-2 (the controller always reads a pair): one access
// returns {word[a], word[a^1]} = one 32-bit long for RAMH or one 16-bit pair
// for the 16-bit clients (pair buffer).
//
// GB-206: CD RAM is picked before everything except the host quota (see pick).
// Priority (index 0 highest): RAMH, VDP1 VRAM, CD ring, CD RAM, RAML/BIOS/SRAM,
// cart, host; index 7 = RAMH line prefetch (idle filler only).  Starvation
// guard: after STARVE_MAX grants that bypassed somebody, one grant is given
// round-robin.
// Host quota guarantees a requesting host one of every HOST_SLOT grants.
// The starvation guard alone cannot sustain CD ring refill (176400 words/s).
// Timing: the pick is pipelined (request snapshot -> one-hot pick -> grant
// qualified by the live request).  Decision latency is 2 clk (1 clk_sys) more
// than a combinational pick; no grant in the two cycles after a grant.
// SPDX-License-Identifier: GPL-3.0-or-later

// ---------------------------------------------------------------------------
// small synchronous FIFO, LUTRAM, asynchronous read (first word falls through)
// ---------------------------------------------------------------------------
module saturn_arb_fifo #(
	parameter int W = 54,
	parameter int L = 3
) (
	input            clk,
	input            rst,
	input  [W-1:0]   d,
	input            wr,
	input            rd,
	output [W-1:0]   q,
	output           empty,
	output           full
);
	(* ram_style = "distributed" *) reg [W-1:0] mem [2**L];
	reg [L-1:0] ra = '0, wa = '0;
	reg [L:0]   n = '0;
	wire do_wr = wr & ~n[L];
	wire do_rd = rd & (n != 0);
	always @(posedge clk) begin
		if (do_wr) mem[wa] <= d;
		if (rst) begin
			ra <= '0; wa <= '0; n <= '0;
		end else begin
			if (do_wr) wa <= wa + 1'd1;
			if (do_rd) ra <= ra + 1'd1;
			n <= n + (L+1)'(do_wr) - (L+1)'(do_rd);
		end
	end
	assign q     = mem[ra];
	assign empty = (n == 0);
	assign full  = n[L];
endmodule

// ---------------------------------------------------------------------------
// 16-bit client front end: rising-edge rd / wr (as ddram.sv), one write
// register, one 2-word pair buffer.  addr = word address.
// ---------------------------------------------------------------------------
module saturn_arb_c16 #(
	parameter int AW = 18
) (
	input             clk,
	input             rst,
	input             flush,         // pair buffer no longer trusted (host write)
	input  [AW-1:0]   addr,
	input  [15:0]     din,
	input  [ 1:0]     wr,
	input             rd,
	output [15:0]     dout,
	output            busy,
	// to the arbiter
	output            op_req,
	output            op_we,
	output [AW-1:0]   op_addr,
	output [15:0]     op_wdata,
	output [ 1:0]     op_be,
	input             op_gnt,
	input             ret,           // read pair returned
	input  [31:0]     ret_data       // {word[even], word[odd]}
);
	reg          rd_old = 0, wr_old = 0;
	reg          rd_pend = 0, rd_fly = 0, rd_busy = 0, wr_pend = 0;
	reg          pb_v = 0, pb_kill = 0, sel = 0;
	reg [AW-1:1] pb_tag = '0;
	reg [31:0]   pb = '0;
	reg [AW-1:0] wa = '0;
	reg [15:0]   wd = '0;
	reg [ 1:0]   wbe = '0;

	wire rd_edge = rd & ~rd_old;
	wire wr_edge = (|wr) & ~wr_old;
	wire tag_eq  = (addr[AW-1:1] == pb_tag);
	wire hit     = pb_v & tag_eq;

	assign dout     = sel ? pb[15:0] : pb[31:16];
	assign busy     = rd_busy | wr_pend;
	assign op_req   = wr_pend | rd_pend;
	assign op_we    = wr_pend;                       // a pending write goes first
	assign op_addr  = wr_pend ? wa : {pb_tag, 1'b0};
	assign op_wdata = wd;
	assign op_be    = wbe;

	always @(posedge clk) begin
		rd_old <= rd;
		wr_old <= |wr;

		if (ret) begin                               // data always reaches the client
			rd_fly <= 0; rd_busy <= 0; pb_kill <= 0;
			pb   <= ret_data;
			pb_v <= ~pb_kill;                        // ... but is not kept if killed
		end
		if (op_gnt) begin
			if (wr_pend) wr_pend <= 0;
			else begin rd_pend <= 0; rd_fly <= 1; end
		end
		if (rd_edge) begin
			sel <= addr[0];
			if (!hit) begin
				rd_busy <= 1; rd_pend <= 1; pb_v <= 0; pb_tag <= addr[AW-1:1];
			end
		end
		if (wr_edge) begin
			wa <= addr; wd <= din; wbe <= wr; wr_pend <= 1;
			if (tag_eq) begin
				if (pb_v) begin                      // keep the pair buffer coherent
					if (!addr[0]) begin
						if (wr[1]) pb[31:24] <= din[15:8];
						if (wr[0]) pb[23:16] <= din[ 7:0];
					end else begin
						if (wr[1]) pb[15: 8] <= din[15:8];
						if (wr[0]) pb[ 7: 0] <= din[ 7:0];
					end
				end else if (rd_pend | rd_fly) begin // read of this pair under way
					pb_v    <= 0;
					pb_kill <= ~ret;
				end
			end
		end
		if (flush) begin
			pb_v <= 0;
			if (rd_fly && !ret) pb_kill <= 1;
		end
		if (rst) begin
			rd_pend <= 0; rd_fly <= 0; rd_busy <= 0; wr_pend <= 0;
			pb_v <= 0; pb_kill <= 0;
		end
	end
endmodule

// ---------------------------------------------------------------------------
// GB-253: 16-bit client front end with a 32-byte line (8 pairs), for RAM-L /
// BIOS / backup RAM (ddram.sv and both Pocket ports have a 32-byte line there;
// saturn_arb_c16 has one pair).  Same client contract as saturn_arb_c16.
// A miss fetches the demanded pair first and releases the client when it has
// arrived; the other pairs of the line follow one at a time, in address order
// from the demanded one, while the client does not need the port.  One read
// in flight at most.  A write updates a valid pair in place; a write to a pair
// that is in flight makes that word arrive discarded.
// ---------------------------------------------------------------------------
module saturn_arb_c16l #(
	parameter int AW = 18
) (
	input             clk,
	input             rst,
	input             flush,         // line no longer trusted (host write)
	input  [AW-1:0]   addr,
	input  [15:0]     din,
	input  [ 1:0]     wr,
	input             rd,
	output [15:0]     dout,
	output            busy,
	// to the arbiter
	output            op_req,
	output            op_we,
	output [AW-1:0]   op_addr,
	output [15:0]     op_wdata,
	output [ 1:0]     op_be,
	input             op_gnt,
	input             ret,           // read pair returned
	input  [31:0]     ret_data       // {word[even], word[odd]}
);
	reg          rd_old = 0, wr_old = 0;
	reg          rd_busy = 0, wr_pend = 0;
	reg          fly = 0, kill = 0;        // one read in flight; its data must be dropped
	reg  [ 2:0]  fly_p = '0;
	reg          ln_tv = 0;
	reg [AW-1:4] ln_tag = '0;
	reg  [ 7:0]  ln_v = '0;
	reg  [ 2:0]  idx = '0;                 // pair of the last read edge
	reg          sel = 0;
	reg [31:0]   lb [8];
	reg [AW-1:0] wa = '0;
	reg [15:0]   wd = '0;
	reg [ 1:0]   wbe = '0;

	wire rd_edge = rd & ~rd_old;
	wire wr_edge = (|wr) & ~wr_old;
	wire tag_eq  = ln_tv & (addr[AW-1:4] == ln_tag);
	wire [2:0] ap = addr[3:1];
	wire hit     = tag_eq & ln_v[ap] & ~flush;

	// next pair to fetch: the demanded one, then upwards (wrapping) from it
	logic       nx_v;
	logic [2:0] nx_p;
	always_comb begin
		nx_v = 0; nx_p = idx;
		for (int j = 7; j >= 0; j--)
			if (!ln_v[idx + 3'(j)]) begin nx_v = 1; nx_p = idx + 3'(j); end
	end
	wire rd_want = ln_tv & nx_v & ~fly & ~wr_pend & ~wr_edge & ~rd_edge;

	wire [31:0] lq = lb[idx];
	assign dout     = sel ? lq[15:0] : lq[31:16];
	assign busy     = rd_busy | wr_pend;
	assign op_req   = wr_pend | rd_want;
	assign op_we    = wr_pend;                       // a pending write goes first
	assign op_addr  = wr_pend ? wa : {ln_tag, nx_p, 1'b0};
	assign op_wdata = wd;
	assign op_be    = wbe;

	// line RAM write: a returned pair, else the in-place update of a CPU write
	wire        w_ret = ret & fly & ~kill;
	wire        w_upd = wr_edge & tag_eq & ln_v[ap] & ~w_ret;
	wire [31:0] wold  = lb[ap];
	logic [31:0] wnew;
	always_comb begin
		wnew = wold;
		if (!addr[0]) begin
			if (wr[1]) wnew[31:24] = din[15:8];
			if (wr[0]) wnew[23:16] = din[ 7:0];
		end else begin
			if (wr[1]) wnew[15: 8] = din[15:8];
			if (wr[0]) wnew[ 7: 0] = din[ 7:0];
		end
	end

	always @(posedge clk) begin
		rd_old <= rd;
		wr_old <= |wr;

		if (w_ret)      lb[fly_p] <= ret_data;
		else if (w_upd) lb[ap]    <= wnew;

		if (ret && fly) begin
			fly <= 0; kill <= 0;
			if (!kill) ln_v[fly_p] <= 1;
		end
		if (op_gnt) begin
			if (wr_pend) wr_pend <= 0;
			else begin fly <= 1; fly_p <= nx_p; kill <= 0; end
		end
		// the client is released when the pair it asked for is valid
		if (rd_busy && ln_tv && ln_v[idx]) rd_busy <= 0;

		if (rd_edge) begin
			sel <= addr[0]; idx <= ap;
			if (!hit) begin
				rd_busy <= 1;
				if (!tag_eq || flush) begin          // another line (or this one, flushed now): start it afresh
					ln_tag <= addr[AW-1:4]; ln_tv <= 1; ln_v <= '0;
					if (fly && !(ret)) kill <= 1;
				end
			end
		end
		if (wr_edge) begin
			wa <= addr; wd <= din; wbe <= wr; wr_pend <= 1;
			if (tag_eq) begin
				// a returned pair has the line RAM in this clk: the written pair is fetched again later
				if (ln_v[ap] && w_ret) ln_v[ap] <= 0;
				// the pair is on its way with the old data
				if (fly && fly_p == ap) begin
					if (ret) ln_v[ap] <= 0;
					else kill <= 1;
				end
			end
		end
		if (flush) begin
			ln_v <= '0;
			if (fly && !ret) kill <= 1;
			// nothing is fetched again unless a read waits for it (or starts in this clk): dout keeps the
			// result of the last read until the next read edge
			if (!rd_busy && !rd_edge) ln_tv <= 0;
		end
		if (rst) begin
			rd_busy <= 0; wr_pend <= 0; fly <= 0; kill <= 0;
			ln_tv <= 0; ln_v <= '0;
		end
	end
endmodule

// ---------------------------------------------------------------------------
// arbiter
// ---------------------------------------------------------------------------
module saturn_mem_arbiter #(
	parameter bit RAMH_PREFETCH = 1'b1,   // GB-248: fetch the next 16-byte half of RAM-H after a demand fill, in idle slots
	parameter int STARVE_MAX    = 7,      // 1..15
	parameter int HOST_SLOT     = 4       // 0 = off, 2..15 = host quota
) (
	input              clk,              // clk_ram = 2 x clk_sys
	input              rst,              // core-client reset; host and CD ring stay alive
	input              sdram_ready,      // saturn_sdram.ready

	// RAMH (CPU bus, 32-bit), semantics of ddram.sv ramh_*
	input      [19:2]  ramh_addr,
	input      [31:0]  ramh_din,
	input      [ 3:0]  ramh_wr,
	input              ramh_rd,
	input              ramh_burst,       // RAMH_BURST: SCU sequential access hint
	input              ramh_rfs,         // RAMH_RFS: unused, the controller refreshes by itself
	input      [ 2:0]  rhc_cfg,          // RAM-H cache: [0] prefetch off, [2:1] 0 = 64 KB, 1 = 4 KB, 2 = two lines, 3 = 32 KB
	output     [31:0]  ramh_dout,
	output             ramh_busy,

	// RAML / BIOS / backup SRAM, raml_addr as built in the emu top
	input      [21:1]  raml_addr,
	input      [15:0]  raml_din,
	input      [ 1:0]  raml_wr,
	input              raml_rd,
	output     [15:0]  raml_dout,
	output             raml_busy,

	// VDP1 VRAM
	input      [18:1]  vdp1vram_addr,
	input      [15:0]  vdp1vram_din,
	input      [ 1:0]  vdp1vram_wr,
	input              vdp1vram_rd,
	input      [ 8:0]  vdp1vram_blen,
	input              vdp1vram_bdir,    // rev2 fix2: with a length: the VDP1 reads that row from its end
	input      [18:1]  vdp1vram_pfa,     // rev2 fix3: the next command's line, named by ...
	input              vdp1vram_pft,     // ... a toggle of this
	output     [15:0]  vdp1vram_dout,
	output             vdp1vram_busy,

	// CD block RAM
	input      [18:1]  cdram_addr,
	input      [15:0]  cdram_din,
	input      [ 1:0]  cdram_wr,
	input              cdram_rd,
	output     [15:0]  cdram_dout,
	output             cdram_busy,

	// CD sector ring, read side (drive -> FIFO); ring_addr = gb_cd_ring
	// head_base + word index in the sector (0..1175).  The write side is the
	// host port (FileRead lands at host address 0x500000 + slot * 2352).
	input              ring_rd,
	input      [17:0]  ring_addr,
	output     [15:0]  ring_dout,
	output             ring_busy,

	// cartridge
	input      [25:1]  cart_addr,
	input      [15:0]  cart_din,
	input      [ 1:0]  cart_wr,
	input              cart_rd,
	output     [15:0]  cart_dout,
	output             cart_busy,

	// host (HostV0 bridge), 16-bit, 4-phase: raise host_req with stable
	// we/addr/wdata/be, wait for host_ack, drop host_req, wait for !host_ack.
	input host_boost,
	input host_vdp,                      // GB-232: this host read addresses a VDP2 bank (g_addr[24])
	input              host_req,
	input              host_we,
	input      [23:1]  host_addr,
	input      [15:0]  host_wdata,
	input      [ 1:0]  host_be,
	output reg [15:0]  host_rdata,       // word[addr]
	output reg [15:0]  host_rdata_n,     // word[addr ^ 1] (free second word)
	output reg         host_ack,

	// saturn_sdram.sv generic port
	output reg         g_req,
	output reg         g_we,
	output reg [24:1]  g_addr,
	output reg [15:0]  g_wdata,
	output reg [ 1:0]  g_be,
	output             g_burst2,
	output reg         g_long = 0,       // GB-279: this read may be a long read (the four pairs of a RAM-H half)
	input              g_ack,
	input              g_alng,           // GB-279: with g_ack: the accepted read is meant to be long
	input      [15:0]  g_rdata,
	input              g_rvalid,
	input              g_rlong,          // GB-279: with g_rvalid: the word belongs to a long read (8 words)
	input              long_en,          // GB-279: 1 = RAM-H fills ask for long reads

	output reg [767:0] gb_diag,
    output reg [31:0] rh_write_lost=0, rh_write_noedge=0,
	output reg         dbg_tag_err       // sticky: read data without a tag
);
	localparam int NC = 8;
	localparam [2:0] C_RAMH = 3'd0, C_VRAM = 3'd1, C_RING = 3'd2, C_CDR = 3'd3,
	                 C_RAML = 3'd4, C_CART = 3'd5, C_HOST = 3'd6, C_PF = 3'd7;
	localparam [2:0] T_DROP = 3'd7;      // tag of a read whose core client was reset

	initial begin
		g_req = 0; g_we = 0; g_addr = '0; g_wdata = '0; g_be = '0;
		host_ack = 0; host_rdata = '0; host_rdata_n = '0; dbg_tag_err = 0;
	end

	assign g_burst2 = 1'b1;

	// ------------------------------------------------------------ requests
	logic [NC-1:0] rq, rq_we;
	logic [22:0]   rq_a   [NC];
	logic [15:0]   rq_d   [NC];
	logic [ 1:0]   rq_be  [NC];
	logic [11:0]   rq_aux [NC];          // rev2 fix3: 12 bits (bit 11: the VDP1 line buffer)
	wire  [NC-1:0] gnt;

	// returned read pair (one register after the second g_rvalid)
	reg         ret_v = 0;
	reg  [ 2:0] ret_cli = '0;
	reg  [11:0] ret_aux = '0;
	reg  [31:0] ret_d = '0;
	// GB-279: a long read returns four pairs for one tag. ret_lng: the pair is one of them (ret_aux[1:0] counts
	// up from the tag's, wrapping). ret_last: the last pair of its read (always set for an ordinary read).
	reg         ret_lng = 0, ret_last = 1;

	// host-write flushes per region
	reg fl_ramh = 0, fl_raml = 0, fl_vram = 0, fl_cdr = 0, fl_ring = 0, fl_cart = 0;

	// ============================================================ RAMH
	// write FIFO (8 longs) + GB-248: a 2-way set-associative read cache in block RAM (1024 sets, 32-byte
	// lines, valid per 16-byte half = 64 KB since GB-279; 32 KB since GB-253) in place of the single 16-byte line buffer. Same client
	// contract: a read is a rising edge of ramh_rd; busy is honoured for the first long of an SH-2 line
	// fill only, the other three longs of that 16-byte half follow at a fixed cadence and are answered
	// from the cache (data one clk after the edge). A miss fills the whole 16-byte half (four generic
	// reads, the demanded long first) before busy falls. After a demand fill the next half is fetched
	// in idle generic slots (C_PF). CPU writes go to the FIFO and update a cached long in place; a write
	// into the half being filled restarts that fill. Host writes, reset and a configuration change clear
	// every valid bit (1024-clk sweep).
	//
	// One sequencer does every tag access, one per clk: lookups read the set in S_IDLE and act on the
	// registered entry one clk later, so nothing ever reads a tag entry in the clk it is written.
	// rhc_cfg: [0] next-half prefetch off, [2:1] sets used: 0 = 1024 (64 KB), 1 = 64 (4 KB), 2 = 1 (two lines),
	// 3 = 512 (32 KB, the size before GB-279).
	reg         rh_rd_old = 0, rh_wr_old = 0;
	wire        rh_rd_edge = ramh_rd & ~rh_rd_old;
	wire        rh_wr_edge = (|ramh_wr) & ~rh_wr_old;

	wire [53:0] rh_fq;
	wire        rh_fe, rh_ff;
	wire [19:2] rh_fa;
	wire [ 3:0] rh_fbe;
	wire [31:0] rh_fd;
	assign {rh_fa, rh_fbe, rh_fd} = rh_fq;
	reg         rh_hi_done = 0;
	wire        rh_wop    = ~rh_fe;
	wire        rh_w_lo   = rh_hi_done | ~|rh_fbe[3:2];       // this op = low word
	wire        rh_w_last = rh_w_lo | ~|rh_fbe[1:0];
	wire        rh_pop    = gnt[C_RAMH] & rh_wop & rh_w_last;

	saturn_arb_fifo #(.W(54), .L(3)) rh_fifo (
		.clk(clk), .rst(rst), .d({ramh_addr, ramh_wr, ramh_din}), .wr(rh_wr_edge),
		.rd(rh_pop), .q(rh_fq), .empty(rh_fe), .full(rh_ff));

	// ---- configuration
	reg  [ 2:0] rc_cfg = 3'b000;
	wire [ 9:0] rc_msk = (rc_cfg[2:1] == 2'd0) ? 10'h3FF : (rc_cfg[2:1] == 2'd1) ? 10'h03F :
	                     (rc_cfg[2:1] == 2'd3) ? 10'h1FF : 10'h000;
	wire        rc_pfen = RAMH_PREFETCH & ~rc_cfg[0];

	// ---- data: 16384 x 32 = {way, set[9:0], long[2:0]}, four block RAMs per byte lane (GB-279: 64 KB)
	(* ram_style = "block" *) reg [7:0] rcd0 [16384];
	(* ram_style = "block" *) reg [7:0] rcd1 [16384];
	(* ram_style = "block" *) reg [7:0] rcd2 [16384];
	(* ram_style = "block" *) reg [7:0] rcd3 [16384];
	reg  [31:0] rc_q = '0;

	// ---- tags: per set {v1[1:0], tag1[14:0], v0[1:0], tag0[14:0]} (tag = the line, addr[19:5]) + LRU bit
	(* ram_style = "distributed" *) reg [33:0] rct [1024];
	(* ram_style = "distributed" *) reg        rcl [1024];
	initial for (int i = 0; i < 1024; i++) begin rct[i] = '0; rcl[i] = 1'b0; end
	reg  [33:0] t_q = '0;
	reg         l_q = 0;

	// ---- last hit ("current line"): hits in it need no lookup
	reg         cur_v = 0, cur_way = 0;
	reg  [14:0] cur_line = '0;
	reg  [ 1:0] cur_hv = '0;

	// ---- CPU read
	reg  [19:2] rd_a = '0;             // address of the last read edge
	reg         rd_m4 = 0;             // GB-253: it was answered from the on-chip first 4 KB
	wire        m4_rd;
	reg  [ 9:0] rd_sq = '0;            // its set, with the mask of the hit that answers it
	reg         rd_req = 0;            // lookup pending
	reg         rd_wait = 0;           // waits for the demand fill
	reg         rd_rel = 0;            // cur_* now describe the line: release busy
	reg         rh_busy_r = 0;

	// ---- CPU write -> cache update
	reg         wu_req = 0;            // lookup pending
	reg  [19:2] wu_a = '0;
	reg  [ 3:0] wu_be = '0;
	reg  [31:0] wu_d = '0;
	reg         upd_v = 0;             // data write pending
	reg         upd_way = 0;
	wire        wu_pend = wu_req | upd_v;

	// ---- fill engine (one fill at a time)
	reg         f_act = 0;             // set up, its tag entry not yet marked valid
	reg         f_pf = 0;              // prefetch (nobody waits for it)
	reg  [14:0] f_line = '0;
	reg         f_half = 0;
	reg  [ 9:0] f_set = '0;
	reg         f_way = 0;
	reg  [33:0] f_ent = '0;            // the set's tag entry as written at set-up
	reg  [ 3:0] f_iss = '0, f_got = '0;
	reg  [ 1:0] f_first = '0;
	reg         fe_req = 0;            // all four longs are in: mark the half valid
	// GB-279: a fill request asks for a long read. If the controller accepts it as one (g_alng with g_ack, an
	// epoch without VDP2 access) it returns four longs from one row opening, the asked one first, then upward,
	// wrapping, and nothing more is asked for; a long the fill already has comes a second time. Otherwise the
	// fill goes on pair by pair, exactly as before. No request is granted between a long request's grant and
	// its accept. A long read that comes back as an ordinary one (the epoch of its READ had VDP2 access after
	// all) is marked in its tag (aux bit 2): the longs still missing are asked for again.
	reg         f_lq = 0;              // a long read is under way for this fill
	reg         f_wack = 0;            // a request of this fill that asks for a long read waits for its accept
	// RAM-H reads return in the order of their grants, so the reads of a dropped or restarted fill are
	// exactly the next rh_drop returns (GB-249: a wrapping generation number let old words into a new fill).
	reg  [ 2:0] rh_infl = '0;          // RAM-H reads granted and not yet returned (GB-279: to their last pair)
	reg  [ 2:0] rh_drop = '0;          // of those, the oldest rh_drop belong to a dropped fill

	// ---- prefetch request
	reg         pf_req = 0;
	reg  [14:0] pf_line = '0;
	reg         pf_half = 0;

	// ---- sequencer
	localparam [2:0] Q_IDLE = 3'd0, Q_SWEEP = 3'd1, Q_W2 = 3'd2, Q_R2 = 3'd3, Q_P2 = 3'd4, Q_X3 = 3'd5;
	// A read / prefetch lookup takes two clks after the tag read (timing, first GB-248 build: -0.29 ns from the
	// tag compare through the way choice into the tag RAM): Q_R2 / Q_P2 register the two tag compares, Q_X3
	// decides and writes. t_q is held outside Q_IDLE, so Q_X3 still sees the entry.
	reg         k_pf = 0, k_e0 = 0, k_e1 = 0, k_half = 0, k_cur = 0;
	reg  [14:0] k_line = '0;
	reg  [ 9:0] k_set = '0;
	reg  [ 2:0] sq = Q_SWEEP;
	reg  [ 9:0] sw_i = '0;
	reg         sweep_req = 1;

	wire [14:0] a_line = ramh_addr[19:5];
	// no hit while the cache is about to be cleared (a host write to RAM-H was granted, fl_ramh one clk later,
	// a new configuration) or while a CPU write waits for its lookup
	wire        rh_hwr  = gnt[C_HOST] & host_we & (host_addr[23:20] == 4'h1);
	wire        rh_stale = sweep_req | fl_ramh | rh_hwr | (rhc_cfg != rc_cfg) | (sq == Q_SWEEP);
	wire        rh_fast = cur_v & (a_line == cur_line) & cur_hv[ramh_addr[4]] & ~wu_pend & ~rh_stale;

	// data read port: the live address at a read edge, the latched one afterwards
	wire [19:2] rc_ra  = rh_rd_edge ? ramh_addr : rd_a;
	wire [13:0] rc_rad = {cur_way, rh_rd_edge ? (ramh_addr[14:5] & rc_msk) : rd_sq, rc_ra[4:2]};

	// tag read address for the lookup chosen in Q_IDLE
	wire        go_w  = wu_req;
	wire        go_fe = fe_req & ~wu_req & ~rh_wr_edge;
	wire        go_r  = rd_req & ~wu_req & ~fe_req;
	wire        go_p  = pf_req & ~wu_req & ~fe_req & ~rd_req & ~rd_wait & ~f_act & ~rh_rd_edge & ~rh_wr_edge;
	wire [ 9:0] wu_set = wu_a[14:5] & rc_msk;
	wire [ 9:0] rd_set = rd_a[14:5] & rc_msk;
	wire [ 9:0] pf_set = pf_line[9:0] & rc_msk;
	wire [ 9:0] t_ra = go_w ? wu_set : go_r ? rd_set : pf_set;

	// decode of the registered tag entry
	wire [14:0] t_tag0 = t_q[14:0],  t_tag1 = t_q[31:17];
	wire [ 1:0] t_v0   = t_q[16:15], t_v1   = t_q[33:32];

	// fill requests: the demanded long first
	logic [1:0] f_k;
	always_comb begin
		f_k = f_first;
		for (int j = 3; j >= 0; j--)
			if (!f_iss[f_first + 2'(j)]) f_k = f_first + 2'(j);
	end
	wire        f_want = f_act & ~(&f_iss) & ~rh_wop & ~rh_wr_edge & ~f_wack;
	wire        f_lrq  = long_en & ~f_lq;              // GB-279: ask for a long read

	assign rq[C_RAMH]     = ~rst & (rh_wop | (f_want & ~f_pf));
	assign rq_we[C_RAMH]  = rh_wop;
	assign rq_a[C_RAMH]   = rh_wop ? {4'h1, rh_fa, rh_w_lo} : {4'h1, f_line, f_half, f_k, 1'b0};
	assign rq_d[C_RAMH]   = rh_w_lo ? rh_fd[15:0] : rh_fd[31:16];
	assign rq_be[C_RAMH]  = rh_w_lo ? rh_fbe[1:0] : rh_fbe[3:2];
	assign rq_aux[C_RAMH] = {9'd0, f_lrq, f_k};

	assign rq[C_PF]       = ~rst & f_want & f_pf;
	assign rq_we[C_PF]    = 1'b0;
	assign rq_a[C_PF]     = {4'h1, f_line, f_half, f_k, 1'b0};
	assign rq_d[C_PF]     = '0;
	assign rq_be[C_PF]    = '0;
	assign rq_aux[C_PF]   = {9'd0, f_lrq, f_k};

	wire        rh_rgnt   = (gnt[C_RAMH] & ~rh_wop) | gnt[C_PF];
	wire        rh_ret    = ret_v && ret_cli == C_RAMH;
	wire        rh_ret_ok = rh_ret && rh_drop == 3'd0 && f_act;
	wire        rh_ret_l  = rh_ret & ret_last;         // GB-279: a read is over at its last pair
	wire [ 2:0] rh_infl_n = rh_infl + 3'(rh_rgnt) - 3'(rh_ret_l);   // in flight after this clk
	wire [ 1:0] rh_retk   = ret_aux[1:0];

	// data write port: a fill long, else the pending CPU update
	wire        rc_wf  = rh_ret_ok;
	wire        rc_wu  = upd_v & ~rc_wf;
	wire [13:0] rc_wad = rc_wf ? {f_way, f_set, f_half, rh_retk} : {upd_way, wu_set, wu_a[4:2]};
	wire [31:0] rc_wd  = rc_wf ? ret_d : wu_d;
	wire [ 3:0] rc_wbe = rc_wf ? 4'hF : (rc_wu ? wu_be : 4'h0);

	wire [14:0] rd_line = rd_a[19:5];
	wire        rd_half = rd_a[4];
	wire        w_hit0  = (t_tag0 == wu_a[19:5]) & t_v0[wu_a[4]];
	wire        w_hit1  = (t_tag1 == wu_a[19:5]) & t_v1[wu_a[4]];

	// Q_X3: the decision from the registered compares k_e0 / k_e1 and the held entry
	wire        x_hit0 = k_e0 & t_v0[k_half];
	wire        x_hit1 = k_e1 & t_v1[k_half];
	wire        x_hit  = x_hit0 | x_hit1;
	// way for a new line: the way that already holds it, else an empty way, else the LRU way
	wire        x_pick = (k_e0 && t_v0 != 2'b00) ? 1'b0 : (k_e1 && t_v1 != 2'b00) ? 1'b1 :
	                     (t_v0 == 2'b00) ? 1'b0 : (t_v1 == 2'b00) ? 1'b1 : l_q;
	// a prefetch never takes the way of the current line (unless that way already holds the prefetched line)
	wire        x_way  = (k_pf && k_cur && cur_way == x_pick && !(x_pick ? k_e1 : k_e0)) ? ~x_pick : x_pick;
	wire        x_keep = x_way ? k_e1 : k_e0;          // the way holds the line: its valid halves stay
	// the entry after way x_way has been claimed for k_line
	logic [33:0] x_ent;
	always_comb begin
		x_ent = t_q;
		if (!x_way) begin x_ent[14:0]  = k_line; if (!x_keep) x_ent[16:15] = 2'b00; end
		else        begin x_ent[31:17] = k_line; if (!x_keep) x_ent[33:32] = 2'b00; end
	end
	wire        x_join = f_act && f_line == k_line && f_half == k_half;   // the running fill is this very half
	wire        x_rdok = (rd_line == k_line) && (rd_half == k_half) && !rh_rd_edge;   // the read is still the one looked up
	wire        x_rmiss = !k_pf && x_rdok && !x_join && !x_hit;
	wire        x_pgo   = k_pf && !x_hit && !rd_req && !rh_rd_edge;

	// the fill's entry with its half marked valid
	logic [33:0] f_done;
	always_comb begin
		f_done = f_ent;
		if (!f_way) f_done[15 + 32'(f_half)] = 1'b1;
		else        f_done[32 + 32'(f_half)] = 1'b1;
	end

	// tag / LRU write, decided by the sequencer
	logic        t_we, l_we, l_wd;
	logic [ 9:0] t_wa;
	logic [33:0] t_wd;
	always_comb begin
		t_we = 0; t_wa = sw_i; t_wd = '0; l_we = 0; l_wd = 0;
		case (sq)
			Q_SWEEP: begin t_we = 1; t_wa = sw_i; t_wd = '0; end
			Q_IDLE:  if (!sweep_req && go_fe) begin
				t_we = 1; t_wa = f_set; t_wd = f_done;
				l_we = ~f_pf; l_wd = ~f_way;
			end
			Q_X3: begin
				t_wa = k_set;
				if (!k_pf && x_rdok && !x_join && x_hit) begin l_we = 1; l_wd = x_hit0; end   // LRU = the other way
				else if (x_rmiss | x_pgo) begin t_we = 1; t_wd = x_ent; end
			end
			default: ;
		endcase
	end

	always @(posedge clk) begin
		rh_rd_old <= ramh_rd;
		rh_wr_old <= |ramh_wr;

		if (gnt[C_RAMH] && rh_wop) rh_hi_done <= ~rh_w_last;

		// memories
		rc_q <= {rcd3[rc_rad], rcd2[rc_rad], rcd1[rc_rad], rcd0[rc_rad]};
		if (rc_wbe[3]) rcd3[rc_wad] <= rc_wd[31:24];
		if (rc_wbe[2]) rcd2[rc_wad] <= rc_wd[23:16];
		if (rc_wbe[1]) rcd1[rc_wad] <= rc_wd[15: 8];
		if (rc_wbe[0]) rcd0[rc_wad] <= rc_wd[ 7: 0];
		if (sq == Q_IDLE) begin t_q <= rct[t_ra]; l_q <= rcl[t_ra]; end
		if (t_we) rct[t_wa] <= t_wd;
		if (l_we) rcl[t_wa] <= l_wd;

		// fill bookkeeping
		rh_infl <= rh_infl_n;
		if (rh_ret_l && rh_drop != 3'd0) rh_drop <= rh_drop - 3'd1;
		if (rh_rgnt) begin
			f_iss[f_k] <= 1;
			if (f_lrq) f_wack <= 1;
		end
		// GB-279: the accept of that request (it is the one in the issue register: nothing was granted since)
		if (g_ack && f_wack) begin
			f_wack <= 0;
			if (g_alng) begin f_iss <= 4'hF; f_lq <= 1; end
		end
		if (rh_ret_ok) begin
			f_got[rh_retk] <= 1;
			if (&(f_got | (4'd1 << rh_retk))) fe_req <= 1;
			// GB-279: the long read came back as an ordinary one: the longs still missing are asked for again
			if (f_lq && ret_aux[2] && !ret_lng) begin f_iss <= f_got | (4'd1 << rh_retk); f_lq <= 0; end
		end
		if (rc_wu) upd_v <= 0;

		// busy falls one clk after cur_* took the line (the data RAM is read with the new way then);
		// a pending cache update goes first
		if (rd_rel && !upd_v && !rh_stale) begin rd_rel <= 0; rh_busy_r <= 0; end

		// sequencer
		case (sq)
			Q_SWEEP: begin
				sw_i <= sw_i + 10'd1;
				if (sw_i == 10'h3FF) sq <= Q_IDLE;
			end
			Q_IDLE: begin
				if (sweep_req) begin
					sq <= Q_SWEEP; sw_i <= '0; sweep_req <= 0; rc_cfg <= rhc_cfg;
					cur_v <= 0; pf_req <= 0; wu_req <= 0; upd_v <= 0;
					f_act <= 0; fe_req <= 0; rh_drop <= rh_infl_n;
					// a read that waits for a fill, or whose hit is not released yet, is looked up again
					if (rd_wait | rd_rel) begin rd_wait <= 0; rd_rel <= 0; rd_req <= 1; rh_busy_r <= 1; end
				end else if (go_w) sq <= Q_W2;
				else if (go_fe) begin
					// the half is valid from now on
					f_act <= 0; fe_req <= 0;
					if (!f_pf) begin
						if (rd_wait && rd_line == f_line && rd_half == f_half) begin
							cur_v <= 1; cur_line <= f_line; cur_way <= f_way;
							cur_hv <= f_way ? f_done[33:32] : f_done[16:15];
							rd_wait <= 0; rd_rel <= 1; rd_sq <= f_set;
						end
						pf_req  <= rc_pfen;
						pf_line <= f_half ? f_line + 15'd1 : f_line;
						pf_half <= ~f_half;
					end else if (cur_v && cur_line == f_line && cur_way == f_way) cur_hv[f_half] <= 1;
				end else if (go_r) sq <= Q_R2;
				else if (go_p) sq <= Q_P2;
			end
			Q_W2: begin
				sq <= Q_IDLE; wu_req <= 0;
				if (w_hit0 | w_hit1) begin upd_v <= 1; upd_way <= w_hit1; end
			end
			Q_R2: begin
				sq <= Q_X3; k_pf <= 0;
				k_e0 <= (t_tag0 == rd_line); k_e1 <= (t_tag1 == rd_line);
				k_line <= rd_line; k_half <= rd_half; k_set <= rd_set;
				k_cur <= cur_v && (cur_line[9:0] & rc_msk) == rd_set;
			end
			Q_P2: begin
				sq <= Q_X3; k_pf <= 1; pf_req <= 0;
				k_e0 <= (t_tag0 == pf_line); k_e1 <= (t_tag1 == pf_line);
				k_line <= pf_line; k_half <= pf_half; k_set <= pf_set;
				k_cur <= cur_v && (cur_line[9:0] & rc_msk) == pf_set;
			end
			Q_X3: begin
				sq <= Q_IDLE;
				if (!k_pf) begin
					if (x_rdok) begin
						rd_req <= 0;
						if (x_join) begin
							f_pf <= 0; rd_wait <= 1;                       // the prefetch becomes the demand fill
						end else if (x_hit) begin
							cur_v <= 1; cur_line <= k_line; cur_way <= x_hit1;
							cur_hv <= x_hit1 ? t_v1 : t_v0;
							rd_rel <= 1; rd_sq <= k_set;
						end else begin
							// miss: claim a way and fill the half (a running fill of something else is dropped)
							if (k_cur && cur_way == x_way) cur_v <= 0;
							f_act <= 1; f_pf <= 0; fe_req <= 0; pf_req <= 0;
							f_line <= k_line; f_half <= k_half; f_set <= k_set; f_way <= x_way;
							f_ent <= x_ent;
							f_iss <= '0; f_got <= '0; f_first <= rd_a[3:2]; rh_drop <= rh_infl_n; f_lq <= 0; f_wack <= 0;
							rd_wait <= 1;
						end
					end
				end else if (x_pgo) begin
					f_act <= 1; f_pf <= 1; fe_req <= 0;
					f_line <= k_line; f_half <= k_half; f_set <= k_set; f_way <= x_way;
					f_ent <= x_ent;
					f_iss <= '0; f_got <= '0; f_first <= 2'd0; f_lq <= 0; f_wack <= 0;
					// GB-279: a long read returns a long its fill already had; that pair can still be on its way
					// when the fill is complete and the prefetch is set up
					rh_drop <= rh_infl_n;
				end
			end
			default: sq <= Q_IDLE;
		endcase

		// CPU write: the FIFO takes it. A write into the half being filled restarts the fill (its longs
		// may be older than the write); otherwise the cached long is updated after a lookup.
		if (rh_wr_edge) begin
			if (f_act && f_line == ramh_addr[19:5] && f_half == ramh_addr[4]) begin
				f_iss <= '0; f_got <= '0; fe_req <= 0; rh_drop <= rh_infl_n; f_lq <= 0; f_wack <= 0;
			end
			if (sq != Q_SWEEP && !sweep_req) begin
				if (wu_pend) sweep_req <= 1;                           // cannot queue two: start from empty
				else begin wu_req <= 1; wu_a <= ramh_addr; wu_be <= ramh_wr; wu_d <= ramh_din; end
			end
		end

		// CPU read
		if (rh_rd_edge) begin
			rd_a <= ramh_addr; rd_sq <= ramh_addr[14:5] & rc_msk;
			rd_m4 <= m4_rd;
			if (!rh_fast && !m4_rd) begin
				rh_busy_r <= 1; rd_req <= 1; rd_wait <= 0; rd_rel <= 0;
			end
		end

		if (rhc_cfg != rc_cfg) sweep_req <= 1;                         // rc_cfg follows when the sweep starts
		if (fl_ramh) sweep_req <= 1;
		if (rst) begin
			sweep_req <= 1; cur_v <= 0;
			rd_req <= 0; rd_wait <= 0; rd_rel <= 0; rh_busy_r <= 0;
			wu_req <= 0; upd_v <= 0; pf_req <= 0; fe_req <= 0;
			f_act <= 0;
			rh_hi_done <= 0;
			// the tag queue turns every RAM-H read in flight into T_DROP while rst is high: none returns
			rh_infl <= '0; rh_drop <= '0;
		end
		if (!sdram_ready) begin rh_infl <= '0; rh_drop <= '0; end           // the tag queue is emptied too
	end

	// ---- GB-253: the first 4 KB of RAM-H on chip, as ddram.sv's ramh_ram (and both Pocket ports): the BIOS
	// interrupt dispatcher and its vector table live there. Every CPU write still goes to the SDRAM through the
	// FIFO; a write into the region is also written here at its edge, and a read of the region is answered from
	// here without busy. A host write into the region updates the word here too; if it comes in the clk of a CPU
	// write the copy is given up (m4_bad) and the region is served by the cache like the rest.
	(* ram_style = "block" *) reg [31:0] m4 [1024];
	reg  [31:0] m4_q = '0;
	reg         m4_bad = 0;
	wire        m4_cw  = rh_wr_edge & (ramh_addr[19:12] == 8'd0);
	wire        m4_hw  = gnt[C_HOST] & host_we & (host_addr[23:12] == 12'h100);
	assign      m4_rd  = ~m4_bad & (ramh_addr[19:12] == 8'd0);
	wire [ 9:0] m4_wa  = m4_cw ? ramh_addr[11:2] : host_addr[11:2];
	wire [31:0] m4_wd  = m4_cw ? ramh_din : {host_wdata, host_wdata};
	wire [ 3:0] m4_we  = m4_cw ? ramh_wr : m4_hw ? (host_addr[1] ? {2'b00, host_be} : {host_be, 2'b00}) : 4'h0;
	wire [ 9:0] m4_ra  = rh_rd_edge ? ramh_addr[11:2] : rd_a[11:2];
	always @(posedge clk) begin
		for (int i = 0; i < 4; i++) if (m4_we[i]) m4[m4_wa][8*i +: 8] <= m4_wd[8*i +: 8];
		m4_q <= m4[m4_ra];
		if (m4_cw & m4_hw) m4_bad <= 1;
		if (!sdram_ready) m4_bad <= 0;
	end

	assign ramh_dout = rd_m4 ? m4_q : rc_q;
	assign ramh_busy = rh_busy_r | rh_ff;

	// ============================================================ VDP1 VRAM
	// write FIFO (8 words) + row cache 256 x 32 bit (= ddram cache3, 128 x 64),
	// filled pair by pair; a read is released as soon as its pair is in.
	reg         vr_rd_old = 0, vr_wr_old = 0;
	wire        vr_rd_edge = vdp1vram_rd & ~vr_rd_old;
	wire        vr_wr_edge = (|vdp1vram_wr) & ~vr_wr_old;

	wire [35:0] vr_fq;
	wire        vr_fe, vr_ff;
	wire [18:1] vr_fa;
	wire [ 1:0] vr_fbe;
	wire [15:0] vr_fd;
	assign {vr_fa, vr_fbe, vr_fd} = vr_fq;
	wire        vr_wop = ~vr_fe;

	saturn_arb_fifo #(.W(36), .L(3)) vr_fifo (
		.clk(clk), .rst(rst), .d({vdp1vram_addr, vdp1vram_wr, vdp1vram_din}), .wr(vr_wr_edge),
		.rd(gnt[C_VRAM] & vr_wop), .q(vr_fq), .empty(vr_fe), .full(vr_ff));

	reg         vc_valid = 0, vc_act = 0, vc_burst = 0;
	reg  [18:1] vc_ra = '0, vc_lo = '0, vc_hi = '0;
	reg  [ 8:0] vc_rb = '0;
	reg  [17:0] vc_iss = '0, vc_avl = '0, vc_end = '0;    // pair indexes (one spare bit)
	reg  [ 2:0] vc_gen = '0;
	reg         vr_wait = 0, vr_lsb = 0;
	reg  [18:2] vr_want = '0;
	reg  [ 1:0] vr_new = '0;
	reg  [18:1] vr_a = '0;
	reg  [ 8:0] vr_bl = '0;
	reg  [18:0] vr_te = '0;                               // last word of the burst
	reg  [17:0] vr_tc = '0;                               // last pair the cache can hold
	reg         vc_down = 0, vr_dn = 0, vr_pre = 0;      // rev2 fix2: the range is fetched from its end; the waiting read has a length (a pre-read)
	reg  [17:0] vc_top = '0;                              // rev2 fix2: the first pair of a range fetched from its end

	wire        va_rng = (vdp1vram_addr >= vc_lo) && (vdp1vram_addr <= vc_hi);
	wire        v_hit  = vc_valid && ((|vdp1vram_blen)
	                     ? (vc_burst && vdp1vram_addr == vc_ra && vdp1vram_blen == vc_rb)
	                     : va_rng);
	// rev2 fix2: a range fetched from its end fills from vc_top down and vc_avl is then its lowest pair in; a pre-read
	// (a read with a length: the VDP1 does not use its word) of such a range needs any pair in.
	wire        v_avl  = vc_down ? ((|vdp1vram_blen) ? (vc_avl <= vc_top) : ({1'b0, vdp1vram_addr[18:2]} >= vc_avl))
	                             : ({1'b0, vdp1vram_addr[18:2]} < vc_avl);
	wire        vr_in  = vc_down ? (vr_pre ? (vc_avl <= vc_top) : ({1'b0, vr_want} >= vc_avl))
	                             : ({1'b0, vr_want} < vc_avl);

	// range of a new fetch (from registered values, second set-up cycle)
	logic [18:1] vn_lo, vn_hi;
	always_comb begin
		if (|vr_bl) begin
			vn_lo = vr_a;
			vn_hi = vr_te[18] ? 18'h3FFFF : vr_te[17:0];
			if ({1'b0, vn_hi[18:2]} > vr_tc) vn_hi = {vr_tc[16:0], 1'b1};   // at most 256 pairs
		end else begin
			vn_lo = {vr_a[18:5], 4'h0};                    // 16-word line = one VDP1 command
			vn_hi = {vr_a[18:5], 4'hF};
		end
	end

	wire        vc_ret_ok = ret_v && ret_cli == C_VRAM && !ret_aux[11] && ret_aux[10:8] == vc_gen;
	// rev2 fix3: the line buffer: the next command's 16-word line, named by the VDP1 (vdp1vram_pft toggles), fetched
	// pair by pair (pairs 0-7 in order) after the main range's own fetch, read like the main range.
	reg         lb_valid = 0, lb_act = 0, pf_old = 0, vr_lb = 0;
	reg  [18:5] lb_line = '0;
	reg  [ 2:0] lb_iss = '0, lb_gen = '0;
	reg  [ 3:0] lb_avl = '0;                              // pairs in (0..8)
	wire        pf_edge   = vdp1vram_pft != pf_old;
	wire        lb_hit    = lb_valid && (vdp1vram_addr[18:5] == lb_line);
	wire        lb_ret_ok = ret_v && ret_cli == C_VRAM && ret_aux[11] && ret_aux[10:8] == lb_gen;
	(* ram_style = "distributed" *) reg [31:0] lb_mem [8];
	reg  [31:0] lb_q = '0;
	(* ram_style = "block" *) reg [31:0] vc_mem [256];
	reg  [31:0] vc_q = '0;
	always @(posedge clk) begin
		if (vc_ret_ok) vc_mem[ret_aux[7:0]] <= ret_d;
		vc_q <= vc_mem[vdp1vram_addr[9:2]];
		if (lb_ret_ok) lb_mem[ret_aux[2:0]] <= ret_d;
		lb_q <= lb_mem[vdp1vram_addr[4:2]];
	end

	assign rq[C_VRAM]     = ~rst & (vr_wop | vc_act | lb_act);
	assign rq_we[C_VRAM]  = vr_wop;
	assign rq_a[C_VRAM]   = vr_wop ? {5'b01000, vr_fa} : vc_act ? {5'b01000, vc_iss[16:0], 1'b0} : {5'b01000, lb_line, lb_iss, 1'b0};
	assign rq_d[C_VRAM]   = vr_fd;
	assign rq_be[C_VRAM]  = vr_fbe;
	assign rq_aux[C_VRAM] = vc_act ? {1'b0, vc_gen, vc_iss[7:0]} : {1'b1, lb_gen, 5'd0, lb_iss};

	always @(posedge clk) begin
		vr_rd_old <= vdp1vram_rd;
		vr_wr_old <= |vdp1vram_wr;

		if (gnt[C_VRAM] && !vr_wop) begin
			if (vc_act) begin
				vc_iss <= vc_down ? vc_iss - 18'd1 : vc_iss + 18'd1;
				if ((vc_down ? vc_iss - 18'd1 : vc_iss + 18'd1) == vc_end) vc_act <= 0;
			end else begin   // rev2 fix3: a line buffer pair
				lb_iss <= lb_iss + 3'd1;
				if (lb_iss == 3'd7) lb_act <= 0;
			end
		end
		if (lb_ret_ok) lb_avl <= lb_avl + 4'd1;
		if (vc_ret_ok) vc_avl <= vc_down ? vc_avl - 18'd1 : vc_avl + 18'd1;

		if (vr_wait && (vr_lb ? (lb_valid && {1'b0, vr_want[4:2]} < lb_avl) : (vc_valid && vr_in))) vr_wait <= 0;
		// a waiting read lost its fetch (write/flush in the range): fetch its line
		if (vr_wait && (vr_lb ? !lb_valid : !vc_valid) && vr_new == 2'd0) begin
			vr_a <= {vr_want, vr_lsb}; vr_bl <= '0; vr_new <= 2'd1; vr_dn <= 0; vr_lb <= 0;
			vc_valid <= 0; vc_act <= 0; vc_gen <= vc_gen + 3'd1;
		end

		case (vr_new)
			2'd1: begin
				vr_te  <= {1'b0, vr_a} + 19'(vr_bl) - 19'd1;
				vr_tc  <= {1'b0, vr_a[18:2]} + 18'd255;
				vr_new <= 2'd2;
			end
			2'd2: begin
				vc_lo <= vn_lo; vc_hi <= vn_hi;
				vc_iss <= vr_dn ? {1'b0, vn_hi[18:2]} : {1'b0, vn_lo[18:2]};
				vc_avl <= vr_dn ? {1'b0, vn_hi[18:2]} + 18'd1 : {1'b0, vn_lo[18:2]};
				vc_end <= vr_dn ? {1'b0, vn_lo[18:2]} - 18'd1 : {1'b0, vn_hi[18:2]} + 18'd1;
				vc_down <= vr_dn; vc_top <= {1'b0, vn_hi[18:2]};
				vc_burst <= |vr_bl; vc_ra <= vr_a; vc_rb <= vr_bl;
				vc_valid <= 1; vc_act <= 1;
				vr_new <= 2'd0;
			end
			default: ;
		endcase

		if (vr_rd_edge) begin
			vr_lsb  <= vdp1vram_addr[1];
			vr_want <= vdp1vram_addr[18:2];
			vr_pre  <= |vdp1vram_blen;
			vr_lb   <= 0;
			if (v_hit) begin
				if (!v_avl) vr_wait <= 1;
			end else if (!(|vdp1vram_blen) && lb_hit) begin   // rev2 fix3: from the line buffer
				vr_lb <= 1;
				if (!({1'b0, vdp1vram_addr[4:2]} < lb_avl)) vr_wait <= 1;
			end else begin
				vr_wait <= 1;
				vr_a <= vdp1vram_addr; vr_bl <= vdp1vram_blen; vr_new <= 2'd1; vr_dn <= vdp1vram_bdir & (|vdp1vram_blen);
				vc_valid <= 0; vc_act <= 0; vc_gen <= vc_gen + 3'd1;
			end
		end

		// write into the cached range (ddram: dirty) or host write: drop the cache
		pf_old <= vdp1vram_pft;
		if (pf_edge && !(lb_valid && lb_line == vdp1vram_pfa[18:5]) && !(vr_wait && vr_lb)
		    && !(vc_valid && vc_lo <= {vdp1vram_pfa[18:5], 4'h0} && vc_hi >= {vdp1vram_pfa[18:5], 4'hF})) begin
			lb_line <= vdp1vram_pfa[18:5]; lb_valid <= 1; lb_act <= 1; lb_iss <= '0; lb_avl <= '0; lb_gen <= lb_gen + 3'd1;
		end
		if ((vr_wr_edge && lb_valid && vdp1vram_addr[18:5] == lb_line) || fl_vram) begin
			lb_valid <= 0; lb_act <= 0; lb_gen <= lb_gen + 3'd1;
		end
		if ((vr_wr_edge && vc_valid && va_rng) || fl_vram) begin
			vc_valid <= 0; vc_act <= 0; vc_gen <= vc_gen + 3'd1;
		end
		if (rst) begin
			vc_valid <= 0; vc_act <= 0; vc_gen <= vc_gen + 3'd1;
			vr_wait <= 0; vr_new <= 2'd0;
			lb_valid <= 0; lb_act <= 0; lb_gen <= lb_gen + 3'd1; vr_lb <= 0;
		end
	end

	assign vdp1vram_dout = vr_lb ? (vr_lsb ? lb_q[15:0] : lb_q[31:16]) : (vr_lsb ? vc_q[15:0] : vc_q[31:16]);
	assign vdp1vram_busy = vr_wait | vr_ff;

	// ============================================================ 16-bit clients
	wire [22:0] raml_ga = raml_addr[21] ? {4'h2, raml_addr[19:1]} :                 // RAML
	                      raml_addr[20] ? {5'b00111, 3'b000, raml_addr[15:1]} :     // backup SRAM
	                                      {5'b00110, raml_addr[18:1]};              // BIOS
	wire [22:0] raml_oa;
	saturn_arb_c16l #(.AW(23)) c_raml (
		.clk(clk), .rst(rst), .flush(fl_raml),
		.addr(raml_ga), .din(raml_din), .wr(raml_wr), .rd(raml_rd),
		.dout(raml_dout), .busy(raml_busy),
		.op_req(rq[C_RAML]), .op_we(rq_we[C_RAML]), .op_addr(raml_oa),
		.op_wdata(rq_d[C_RAML]), .op_be(rq_be[C_RAML]),
		.op_gnt(gnt[C_RAML]), .ret(ret_v && ret_cli == C_RAML), .ret_data(ret_d));
	assign rq_a[C_RAML]   = raml_oa;
	assign rq_aux[C_RAML] = '0;

	wire [17:0] cdr_oa;
	saturn_arb_c16 #(.AW(18)) c_cdram (
		.clk(clk), .rst(rst), .flush(fl_cdr),
		.addr(cdram_addr), .din(cdram_din), .wr(cdram_wr), .rd(cdram_rd),
		.dout(cdram_dout), .busy(cdram_busy),
		.op_req(rq[C_CDR]), .op_we(rq_we[C_CDR]), .op_addr(cdr_oa),
		.op_wdata(rq_d[C_CDR]), .op_be(rq_be[C_CDR]),
		.op_gnt(gnt[C_CDR]), .ret(ret_v && ret_cli == C_CDR), .ret_data(ret_d));
	assign rq_a[C_CDR]   = {5'b01001, cdr_oa};
	assign rq_aux[C_CDR] = '0;

	wire [17:0] ring_oa;
	// The ring serves disc mount while core clients are held in reset.
	saturn_arb_c16 #(.AW(18)) c_ring (
		.clk(clk), .rst(~sdram_ready), .flush(fl_ring),
		.addr(ring_addr), .din(16'd0), .wr(2'b00), .rd(ring_rd),
		.dout(ring_dout), .busy(ring_busy),
		.op_req(rq[C_RING]), .op_we(rq_we[C_RING]), .op_addr(ring_oa),
		.op_wdata(rq_d[C_RING]), .op_be(rq_be[C_RING]),
		.op_gnt(gnt[C_RING]), .ret(ret_v && ret_cli == C_RING), .ret_data(ret_d));
	assign rq_a[C_RING]   = {5'b01010, ring_oa};
	assign rq_aux[C_RING] = '0;

	// gamebub-rev2, 2026-11-26: the cartridge's address carries its SDRAM bank (cart_addr[23]): the RAM
	// cartridges are in bank 2 (saturn_gb_top.sv), the others in bank 3 as before.
	wire [22:0] cart_oa;
	saturn_arb_c16 #(.AW(23)) c_cart (
		.clk(clk), .rst(rst), .flush(fl_cart),
		.addr(cart_addr[23:1]), .din(cart_din), .wr(cart_wr), .rd(cart_rd),
		.dout(cart_dout), .busy(cart_busy),
		.op_req(rq[C_CART]), .op_we(rq_we[C_CART]), .op_addr(cart_oa),
		.op_wdata(rq_d[C_CART]), .op_be(rq_be[C_CART]),
		.op_gnt(gnt[C_CART]), .ret(ret_v && ret_cli == C_CART), .ret_data(ret_d));
	assign rq_a[C_CART]   = cart_oa;
	assign rq_aux[C_CART] = '0;

	// ============================================================ host
	reg h_fly = 0;
	assign rq[C_HOST]     = host_req & ~host_ack & ~h_fly;
	assign rq_we[C_HOST]  = host_we;
	assign rq_a[C_HOST]   = host_addr;
	assign rq_d[C_HOST]   = host_wdata;
	assign rq_be[C_HOST]  = host_be;
	assign rq_aux[C_HOST] = '0;

	wire h_wgnt = gnt[C_HOST] & host_we;
	always @(posedge clk) begin
		if (!host_req) host_ack <= 0;
		if (gnt[C_HOST]) begin
			if (host_we) host_ack <= 1;      // queued in order before any later access
			else         h_fly <= 1;
		end
		if (ret_v && ret_cli == C_HOST) begin
			host_rdata <= ret_d[31:16]; host_rdata_n <= ret_d[15:0];
			host_ack <= 1; h_fly <= 0;
		end
		// a host write makes the cache of its region stale
		fl_ramh <= h_wgnt && host_addr[23:20] == 4'h1;
		fl_raml <= h_wgnt && host_addr[23:21] == 3'b001;       // RAML, BIOS, SRAM
		fl_vram <= h_wgnt && host_addr[23:19] == 5'b01000;
		fl_cdr  <= h_wgnt && host_addr[23:19] == 5'b01001;
		fl_ring <= h_wgnt && host_addr[23:19] == 5'b01010;
		fl_cart <= h_wgnt;                  // any host write: the cartridge may be in either bank
		if (!sdram_ready) begin h_fly <= 0; host_ack <= 0; end
	end

	// ============================================================ pick + issue
	// t   : rq_s <= live requests (reads masked while the tag queue is full)
	// t+1 : pk   <= one-hot pick(rq_s, guard, host quota)      registers only
	// t+2 : gnt   = pk & live request & iss_ok                 client-local
	//       g_*  <= payload of the picked client (one-hot AND-OR, live)
	// t+3 : guard / quota / tag push from gnt_d                registers only
	reg  [2:0] tq_n = '0;
	wire       tq_full = tq_n[2];
	reg  [3:0] sv_cnt = '0;
	reg  [2:0] sv_rr = '0;
	reg  [3:0] hq_cnt = '0;              // grants since the last host grant (saturating)
	wire       guard  = (sv_cnt == 4'(STARVE_MAX));
	wire       hq_due = (HOST_SLOT != 0) && (hq_cnt >= (host_boost ? 4'd1 : 4'(HOST_SLOT - 1)));

	function automatic logic [NC-1:0] first1(input logic [NC-1:0] v);
		first1 = '0;
		for (int i = NC - 1; i >= 0; i--)
			if (v[i]) begin first1 = '0; first1[i] = 1'b1; end
	endfunction

	// ---- stage 1: request snapshot
	wire [NC-1:0] rq_ok = rq & (rq_we | {NC{~tq_full}});     // live
	reg  [NC-1:0] rq_s = '0;

	// ---- stage 2: one-hot pick, from registers only
	logic [6:0]    rr_th, rr_m;
	logic [NC-1:0] pk_nx;
	logic          use_ht, use_rr;
	always_comb begin
		for (int i = 0; i < 7; i++) rr_th[i] = (3'(i) >= sv_rr);
		rr_m   = rq_s[6:0] & rr_th;            // first requester at or after sv_rr, cyclic
		use_ht = hq_due & rq_s[C_HOST];        // quota overrides priority and guard
		use_rr = guard & (|rq_s[6:0]);
		if (use_ht)      begin pk_nx = '0; pk_nx[C_HOST] = 1'b1; end
		// GB-206: CD block RAM first. On the real Saturn the CD block DRAM is a separate
		// bus; the SH7034 DMAC ignores a new DREQ0 while the previous request waits, so a
		// CD RAM access longer than one CD word (~5.7 us at 2x) drops a sector word.
		else if (rq_s[C_CDR]) begin pk_nx = '0; pk_nx[C_CDR] = 1'b1; end
		else if (use_rr) pk_nx = (|rr_m) ? first1({1'b0, rr_m}) : first1({1'b0, rq_s[6:0]});
		else             pk_nx = first1(rq_s);
	end

	reg  [NC-1:0] pk = '0, gnt_d = '0;
	reg           pk_ht = 0, pk_gd = 0, pk_byp = 0;      // context of pk
	reg           gd_ht = 0, gd_gd = 0, gd_byp = 0;      // context of gnt_d
	reg           gd_we = 0;                             // gnt_d was a write
	reg           blk = 0;                               // grant two cycles ago

	// ---- stage 3: grant = pick & live request; payload of the picked client
	wire can_iss = ~g_req | g_ack;       // issue register free (or freed in this cycle)
	wire any_d   = |gnt_d;
	wire iss_ok  = can_iss & ~any_d & ~blk & sdram_ready;
	assign gnt   = pk & rq_ok & {NC{iss_ok}};

	logic        mx_we;
	logic [22:0] mx_a;
	logic [15:0] mx_d;
	logic [ 1:0] mx_be;
	logic [11:0] mx_aux;
	always_comb begin
		mx_we = 1'b0; mx_a = '0; mx_d = '0; mx_be = '0; mx_aux = '0;
		for (int i = 0; i < NC; i++) begin
			mx_we  |= pk[i] & rq_we[i];
			mx_a   |= {23{pk[i]}} & rq_a[i];
			mx_d   |= {16{pk[i]}} & rq_d[i];
			mx_be  |= { 2{pk[i]}} & rq_be[i];
			mx_aux |= {12{pk[i]}} & rq_aux[i];
		end
	end

	logic [2:0] rr_nx;                   // round-robin start after gnt_d (6 -> 0)
	always_comb begin
		rr_nx = 3'd0;
		for (int i = 0; i < 6; i++) if (gnt_d[i]) rr_nx = 3'(i + 1);
	end

	always @(posedge clk) begin
		rq_s   <= rq_ok & {NC{sdram_ready}};
		pk     <= pk_nx;
		pk_ht  <= use_ht | rq_s[C_CDR];   // GB-206: the CD RAM override, like the host quota, keeps the guard state
		pk_gd  <= guard;
		pk_byp <= |(rq_s[6:0] & ~pk_nx[6:0]);
		gnt_d  <= gnt;
		gd_ht  <= pk_ht;
		gd_gd  <= pk_gd;
		gd_byp <= pk_byp;
		gd_we  <= mx_we;
		blk    <= any_d;

		// g_we/g_addr/g_wdata/g_be are don't-care while g_req = 0
		if (can_iss) begin
			g_req   <= |gnt;
			g_we    <= mx_we;
			g_addr  <= {gnt[C_HOST] & host_vdp & ~mx_we, mx_a};
			g_wdata <= mx_d;
			g_be    <= mx_be;
			g_long  <= rh_rgnt & f_lrq;
		end

		// bookkeeping, one cycle after the grant (blk hides the delay)
		if (any_d) begin
			if (gnt_d[C_HOST]) hq_cnt <= '0;
			else if (~&hq_cnt) hq_cnt <= hq_cnt + 4'd1;

			if (gd_ht) begin
				// Quota grants preserve the starvation guard state.
			end else if (gd_gd) begin
				sv_cnt <= '0;
				if (!gnt_d[C_PF]) sv_rr <= rr_nx;
			end else if (gd_byp) sv_cnt <= sv_cnt + 4'd1;
			else sv_cnt <= '0;
		end
		if (!sdram_ready) begin
			g_req <= 0; sv_cnt <= '0; sv_rr <= '0; hq_cnt <= '0;
			rq_s <= '0; pk <= '0; gnt_d <= '0; blk <= 0;
		end
	end

	// ============================================================ read tags
	// reads return in the order of acceptance = order of issue
	// The tag is pushed one cycle after the grant (data is back much later).
	reg  [14:0] tq [4];
	reg  [ 1:0] tq_w = '0, tq_r = '0;
	reg         rv_ph = 0;
	reg  [15:0] rw0 = '0;
	reg  [ 1:0] lq = '0;                 // GB-279: pairs of the long read at the head already returned
	wire        lq_end = ~g_rlong | (lq == 2'd3);
	wire        tq_pop = g_rvalid & rv_ph & (tq_n != 0) & lq_end;
	wire [14:0] tq_head = tq[tq_r];

	// Host and ring tags survive core reset, including a concurrent push/pop.
	function automatic logic tag_core(input [2:0] t);
		tag_core = (t != C_HOST) && (t != C_RING);
	endfunction
	logic [2:0] pk_cli;                  // client code of pk; C_PF -> C_RAMH
	always_comb begin
		pk_cli = C_RAMH;
		for (int i = 1; i < 7; i++) if (pk[i]) pk_cli = 3'(i);
	end
	reg  [ 2:0] tp_cli = '0;
	reg  [11:0] tp_aux = '0;
	wire        tp_v   = any_d & ~gd_we;                 // a read was granted last cycle
	wire [ 2:0] tp_tag = (rst && tag_core(tp_cli)) ? T_DROP : tp_cli;

	always @(posedge clk) begin
		ret_v <= 0;
		tp_cli <= (rst && tag_core(pk_cli)) ? T_DROP : pk_cli;
		tp_aux <= mx_aux;
		// Do not overwrite the tag pushed in this cycle with its old slot value.
		if (rst) begin
			for (int i = 0; i < 4; i++)
				if (tag_core(tq[i][14:12]) && !(tp_v && tq_w == 2'(i)))
					tq[i][14:12] <= T_DROP;
		end
		if (tp_v) begin
			tq[tq_w] <= {tp_tag, tp_aux};
			tq_w <= tq_w + 2'd1;
		end
		if (g_rvalid) begin
			if (!rv_ph) begin rw0 <= g_rdata; rv_ph <= 1; end
			else begin
				rv_ph <= 0;
				if (tq_n != 0) begin
					ret_v   <= (tq_head[14:12] != T_DROP) && !(rst && tag_core(tq_head[14:12]));
					ret_cli <= tq_head[14:12];
					ret_aux <= g_rlong ? {tq_head[11:2], tq_head[1:0] + lq} : tq_head[11:0];
					ret_d   <= {rw0, g_rdata};
					ret_lng <= g_rlong; ret_last <= lq_end;
					if (lq_end) begin tq_r <= tq_r + 2'd1; lq <= '0; end
					else lq <= lq + 2'd1;
				end else dbg_tag_err <= 1;
			end
		end
		tq_n <= tq_n + 3'(tp_v) - 3'(tq_pop);

		if (!sdram_ready) begin          // the controller forgets everything too
			tq_w <= '0; tq_r <= '0; tq_n <= '0; rv_ph <= 0; ret_v <= 0; lq <= '0;
		end
	end

	// unused
	wire _unused = &{1'b0, ramh_rfs, ramh_burst, cart_addr[25:24]};

// GB-199: retain counters across core resets, like existing arbiter probes.
reg [24:0] rh_prev_addr=0;
reg [31:0] rh_prev_data=0;
reg [3:0] rh_prev_mask=0;
always @(posedge clk) begin
    rh_prev_addr<=ramh_addr;rh_prev_data<=ramh_din;rh_prev_mask<=ramh_wr;
    if(!rst && rh_wr_edge && rh_ff) rh_write_lost<=rh_write_lost+1'b1;
    if(!rst && |ramh_wr && rh_wr_old &&
       (ramh_addr!=rh_prev_addr || ramh_din!=rh_prev_data || ramh_wr!=rh_prev_mask))
        rh_write_noedge<=rh_write_noedge+1'b1;
end

always @* gb_diag=768'd0;

endmodule

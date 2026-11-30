// Saturn SDRAM controller for GameBub (Artix-7, one x16 SDR SDRAM, 4 banks,
// 13-bit row, 9-bit column, 32 MiB).
//
//   clk        clk_ram = 2 x clk_sys (114.583 MHz), synchronous to clk_sys
//   clk_sdram  same frequency, separate MMCM output, static phase set at top
//              level. Board window 0x085..0x147 steps of 25.97 ps -> centre
//              0x0E6 = 230 steps = 5.97 ns (~246 deg at 114.583 MHz).
//
// Pin layer = sdram_tester.sv: command/address/DQ-out/DQM in IOB registers,
// DQ-in in IOB registers, read word used CL+1 cycles after the READ leaves
// the IOB (CL3 default; with CL2 one fabric stage is added so the observable
// timing does not change).
//
// Mode register: burst 2 (reads), single-location write, CL. Every READ is a
// burst-2 with auto-precharge: column c, then c^1.
//
// Schedule: sl = st_num delayed by one cycle = the slot whose command is
// loaded into the IOB at this edge (same edge at which sdram1.sv loads its
// command register from state[0]).
//
//   bank 0 = VDP2 A, bank 1 = VDP2 B (address mapping as sdram1.sv)
//   SCSP_BANK3=1: SCSP uses bank 3, rows 0x1c00..0x1dff for the 512 KiB core (generic addresses 0xf00000..0xf7ffff).
//   bank 2 = SCSP (first 512 Kwords: row = addr[19:10], col = addr[9:1])
//            + generic port with addr[23] = 0
//   bank 3 = generic port with addr[23] = 1
//   generic: bank = {1, addr[23]}, row = addr[22:10], col = addr[9:1];
//            addr[24] is ignored.
//
// GB-255: the SCSP and the generic port have separate contexts (sst / cst): a generic access never holds
// the SCSP's state. They share the command bus (one command per clk: the SCSP wins a slot), the DQ bus
// (a generic WRITE waits while a READ's first word is due at its slot) and, only if both use the same
// bank, that bank. With SCSP_BANK3 = 1 the SCSP is alone in bank 3 except for the cartridge.
// The generic port reads twice per epoch when g2_en is high: ACT @5 / READ @8 and ACT @13 / READ @0.
// GB-276: a VDP2 write uses only the halves of its epoch that have a byte enable (a 16- or 32-bit write of the
// CPU is one half: words 0 / 1 in slots 0..7, words 2 / 3 in slots 8..15). In the other half no write row is
// opened and nothing is driven on DQ, and the generic port and the SCSP use that half as they use a half of an
// epoch without a VDP2 write. Before, the generic port stood still for the whole epoch.
// GB-279: with g_long a generic read is a long read where the schedule has room: in an epoch without VDP2
// access the READ at slot 0 / 8 is followed by three more on the same open row at slots 2, 4 and 6 (the next
// three word pairs of the same group of eight words, wrapping), only the last with auto-precharge. Eight words
// come back on DQ in eight consecutive clocks (slots 3..7 and 0..2 of the next half), each with g_rlong high.
// One row opening then carries eight words instead of two; the bank limit is two openings per epoch (tRC).
// g_alng, with g_ack, says that the accepted read is meant to be long: the epoch of its ACT has no VDP2 access.
// Without it the read is an ordinary one of two words, as before. An ACT at slot 13 has its READ in the next
// epoch: if that one has VDP2 access after all, the read is an ordinary one too (g_rlong low on its words) and
// the caller asks for the other pairs again.
// A generic READ never runs in a half with VDP2 write data (its data would meet the write data): its row
// stays open until the next half without. In the SCSP's bank the generic port still needs a whole epoch
// without a VDP2 write (its row must not stay open there).
// SCSP is a fixed-deadline client: nothing that can block it (generic access in its bank,
// refresh) starts while an SCSP request is pending. SCSP request is accepted
// (pend cleared, ch2rdy high) at its ACT; read data follows at ACT+8/+10.
// Generic port: hold req/we/addr/wdata/be/burst2 stable until ack (one-cycle
// pulse at accept). Read data: rvalid pulses once (twice with burst2: addr,
// then addr^1), in the order of acceptance.
module saturn_sdram #(
	parameter int CLK_HZ      = 114_583_000,
	parameter bit SCSP_BANK3 = 1'b0, // GB-199 A/B relocation switch
	parameter bit CL2         = 1'b0,        // CAS latency 2 instead of 3
	parameter int SCSP_QMIN   = 12,          // GB-209: core-time floor before a newest SCSP read is published
	parameter int T_PWRUP_US  = 200,
	parameter int INIT_REFS   = 8,           // 1..15
	parameter int T_RP_NS     = 18,
	parameter int T_RCD_NS    = 18,
	parameter int T_RC_NS     = 66,
	parameter int T_RAS_NS    = 42,
	parameter int T_WR_NS     = 15,
	parameter int T_RFC_NS    = 80,
	parameter int T_MRD_CK    = 2,
	parameter int T_REFI_NS   = 7200,  // GB-209: core-time interval; 7.8 us spec held down to a 0.93x core clock
	// GB-256: the same interval in real time at the slowest core clock (7200 / 0.932), and the device limit
	// (W9825G6KH: 8K refresh cycles / 64 ms; AUTO REFRESH in bursts is allowed)
	parameter int T_REFI_MAX_NS = 7730,
	parameter int T_REF_ALL_NS  = 64_000_000,
	parameter int REF_ROWS      = 8192
)(
	input              clk,
	input              clk_sdram,
	input              init,           // level: hold high to (re)initialise
	output             ready,          // init done
	input              core_ce,        // GB-209: BUFGCE enable of clk_core (1 = the next core edge happens)
	input              g2_en,          // GB-255: second generic read per epoch (ACT @13, READ @0)
    output reg [15:0] sync_late=0,
	input              sync,           // DCE_R, as sdram1.sv

	// VDP2 (identical to sdram1.sv)
	input      [17:1]  addr_a0,
	input      [16:1]  addr_a1,
	input      [63:0]  din_a,
	input      [ 7:0]  wr_a,
	input              rd_a,
	output     [31:0]  dout_a0,
	output     [31:0]  dout_a1,
	input      [17:1]  addr_b0,
	input      [16:1]  addr_b1,
	input      [63:0]  din_b,
	input      [ 7:0]  wr_b,
	input              rd_b,
	output     [31:0]  dout_b0,
	output     [31:0]  dout_b1,

	// SCSP (identical to sdram1.sv ch2)
	input      [19:1]  ch2addr,
	input      [15:0]  ch2din,
	input      [ 1:0]  ch2wr,
	input              ch2rd,
	output     [15:0]  ch2dout,
	output             ch2rdy,
	input              ch2rfs,         // SCSP memory cycle is idle

	// generic port (arbiter)
	input              g_req,
	input              g_we,
	input      [24:1]  g_addr,
	input      [15:0]  g_wdata,
	input      [ 1:0]  g_be,
	input              g_burst2,
	input              g_long,         // GB-279: a long read if the epoch allows it (reads only)
	output reg         g_ack,
	output reg         g_alng = 0,     // GB-279: with g_ack: this read is meant to be a long read
	output reg [15:0]  g_rdata,
	output reg         g_rvalid,
	output reg         g_rlong = 0,    // GB-279: with g_rvalid: this word belongs to a long read (8 words)

	// debug
	output reg         ref_overdue,    // sticky: more than REF_LIM refreshes owed (the 64 ms of a row may be exceeded)
	output     [11:0]  dbg_ref_debt,
	output reg [11:0]  dbg_ref_max = '0,   // GB-256: largest number of refreshes owed since init
	// GB-279 diagnostics: schedule epochs of the last field, and how many of them had no VDP2 access
	input              dbg_vbl,        // 1 = vertical blank (level, from the core clock domain)
	output reg [15:0]  dbg_ep_vbl = '0, dbg_idle_vbl = '0,   // in the vertical blank
	output reg [19:0]  dbg_ep_act = '0, dbg_idle_act = '0,   // in the shown lines
	output reg [31:0] scsp_rd_late=0, scsp_latency_max=0,
	output reg         scsp_overrun,   // sticky: request edge before previous completion

	// pins
	output             SDRAM_CLK,
	output             SDRAM_CKE,
	output             SDRAM_nCS,
	output             SDRAM_nRAS,
	output             SDRAM_nCAS,
	output             SDRAM_nWE,
	output     [ 1:0]  SDRAM_DQM,
	output     [ 1:0]  SDRAM_BA,
	output     [12:0]  SDRAM_A,
	input      [15:0]  SDRAM_DQ_IN,
	output     [15:0]  SDRAM_DQ_OUT,
	output             SDRAM_DQ_OE
);
	// ---------------------------------------------------------------- timing
	localparam int CLK_KHZ_UP = (CLK_HZ + 999) / 1000;
	localparam int CLK_KHZ_DN = CLK_HZ / 1000;

	function automatic int cyc(input int ns);
		cyc = (ns * CLK_KHZ_UP + 999_999) / 1_000_000;
		if (cyc < 1) cyc = 1;
	endfunction

	localparam int RP_C   = cyc(T_RP_NS);
	localparam int RCD_C  = cyc(T_RCD_NS);
	localparam int RC_C   = cyc(T_RC_NS);
	localparam int RAS_C  = cyc(T_RAS_NS);
	localparam int DAL_C  = cyc(T_WR_NS + T_RP_NS);   // last write data -> next ACT
	localparam int RFC_C  = cyc(T_RFC_NS);
	localparam int MRD_C  = (T_MRD_CK < 1) ? 1 : T_MRD_CK;
	localparam int PWR_C  = (CLK_KHZ_UP * T_PWRUP_US) / 1000 + 1;
	localparam int REFI_C = (T_REFI_NS * CLK_KHZ_DN) / 1_000_000;
	localparam int REF_LIM = (T_REF_ALL_NS - REF_ROWS * T_REFI_MAX_NS) / T_REFI_MAX_NS;   // GB-256, see ref_debt
	localparam int RDP_C  = 2 + RP_C;                 // READ (burst 2, AP) -> next ACT
`ifdef GB187_INJ_REF7
	localparam int REF_SLOT = 7;                      // injected fault
`else
	localparam int REF_SLOT = 3;                      // REF only @3 of a VDP2-idle period; tRFC ends by slot 13
`endif

	generate
		// fixed VDP2 schedule: ACT 1/2, CAS 4(5)/6, next ACT 9/10
		if (RCD_C > 3)  begin : g_chk_rcd $error("saturn_sdram: tRCD > 3 cycles breaks the VDP2 schedule"); end
		if (RDP_C > 5)  begin : g_chk_rp  $error("saturn_sdram: READ+2+tRP > 5 cycles breaks the VDP2 schedule"); end
		if (DAL_C > 4)  begin : g_chk_dal $error("saturn_sdram: tWR+tRP > 4 cycles breaks the VDP2 write schedule"); end
		if (RC_C > 8)   begin : g_chk_rc  $error("saturn_sdram: tRC > 8 cycles"); end
		if (RAS_C > 5)  begin : g_chk_ras $error("saturn_sdram: tRAS > 5 cycles"); end
`ifndef GB187_INJ_REF7
		if (REF_SLOT + RFC_C > 13) begin : g_chk_rfc $error("saturn_sdram: REF@3 + tRFC must end by slot 13 (SCSP deadline)"); end
`endif
		if (REFI_C < 64 || REFI_C > 4000) begin : g_chk_refi $error("saturn_sdram: refresh interval out of range"); end
		if (REF_LIM < 16 || REF_LIM > 4000) begin : g_chk_rlim $error("saturn_sdram: refresh debt limit out of range"); end
		if (INIT_REFS < 1 || INIT_REFS > 15 || PWR_C > 1_000_000) begin : g_chk_init $error("saturn_sdram: init parameters out of range"); end
	endgenerate

	localparam [2:0] NOP = 3'b111, ACT = 3'b011, RD = 3'b101, WR = 3'b100,
	                 PRE = 3'b010, REF = 3'b001, LMR = 3'b000;
	localparam [2:0] CL = CL2 ? 3'd2 : 3'd3;

	// ---------------------------------------------------------------- pins
	(* IOB = "TRUE" *) reg        cs_n = 1;
	(* IOB = "TRUE" *) reg        ras_n = 1, cas_n = 1, we_n = 1;
	(* IOB = "TRUE" *) reg [ 1:0] ba = '0;
	(* IOB = "TRUE" *) reg [12:0] a = '0;
	(* IOB = "TRUE" *) reg [ 1:0] dqm = '0;
	(* IOB = "TRUE" *) reg [15:0] dq_o = '0;
	(* IOB = "TRUE" *) reg [15:0] dq_i = '0;
	reg dq_oe = 0;
	reg [15:0] dq_d = '0;

	assign SDRAM_CKE = 1'b1;
	assign SDRAM_nCS = cs_n;
	assign {SDRAM_nRAS, SDRAM_nCAS, SDRAM_nWE} = {ras_n, cas_n, we_n};
	assign SDRAM_DQM = dqm;
	assign SDRAM_BA = ba;
	assign SDRAM_A = a;
	assign SDRAM_DQ_OUT = dq_o;
	assign SDRAM_DQ_OE = dq_oe;

	ODDR #(.DDR_CLK_EDGE("OPPOSITE_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) clk_oddr (
		.Q(SDRAM_CLK), .C(clk_sdram), .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(1'b0));

	// ---------------------------------------------------------------- init
	reg        init_done = 0, run = 0;
	reg [19:0] pwr = '0;
	reg        pwr_ok = 0;
	reg [ 1:0] ip = '0;
	reg [ 3:0] ic = '0;
	reg [ 3:0] in_left = '0;
	assign ready = init_done;

	// ---------------------------------------------------------------- core time (GB-209)
	// adv = 0 on exactly the two clk_ram edges of a swallowed core period. Everything that
	// counts clk_ram cycles relative to a core event advances only on adv; the pin layer
	// (IOB registers, CAS tag pipeline tg, DQM mask, refresh timer) stays in real time.
	// With GATE_EN = 0 core_ce is constant 1 and this logic is pruned.
	(* max_fanout = 48 *) reg adv = 1'b1;
`ifdef GB209_MUT_ADV
	always @(posedge clk) adv <= 1'b1;            // bench mutation: ignore swallowed edges (must fail)
`else
	always @(posedge clk) adv <= core_ce;
`endif

	// ---------------------------------------------------------------- schedule counter (as sdram1.sv)
	reg [3:0] st_num = '0, sl = '0;
	// GB-255 timing: sl[2:0] == 0 / 3 / 5 as registers (the slot decode fed the SCSP / generic command choice and,
	// through it, the address registers at the pins: -0.058 ns in the first build)
	reg       sl_0 = 1'b1, sl_3 = 1'b0, sl_5 = 1'b0;
	reg sync_seen=0;
	reg       sync_old = 0;
	always @(posedge clk) begin
		if (!init_done) begin st_num <= 4'd0; sync_seen <= 0; end
		else if (adv) begin
			sync_old <= sync;
			// The epoch starts at slot 8: 8..15, 0..7.
			st_num   <= st_num + 4'd1;
			if (!sync && sync_old) begin
				st_num <= 4'd8; sync_seen <= 1;
				if (sync_seen && st_num != 4'd7) sync_late <= sync_late + 16'd1;  // must stay 0
			end
		end
		if (adv) begin
			sl <= st_num;
			sl_0 <= (st_num[2:0] == 3'd0); sl_3 <= (st_num[2:0] == 3'd3); sl_5 <= (st_num[2:0] == 3'd5);
		end
		run <= init_done;
	end

	// VDP2 request: stage 1 sampled exactly where sdram1.sv samples
	// (st_num == 15), stage 2 one cycle later (sl == 15) for the decode by sl.
	reg [16:1] i_ra01[2], i_ra23[2], w_ra01[2], w_ra23[2];
	reg [17:1] i_wa[2], w_wa[2];
	reg [63:0] i_din[2], w_din[2];
	reg [ 7:0] i_wr[2], w_wr[2];
	reg        i_rd[2], w_rd[2];
	reg  [1:0] w_wh = '0;          // GB-276: the served VDP2 write has a byte enable in half 0 (slots 0..7) / half 1
	wire [7:0] i_wsel = (|i_wr[0]) ? i_wr[0] : i_wr[1];
	always @(posedge clk) begin
		if (!init_done) begin
			i_wr <= '{8'd0, 8'd0}; i_rd <= '{1'b0, 1'b0};
			w_wr <= '{8'd0, 8'd0}; w_rd <= '{1'b0, 1'b0}; w_wh <= '0;
		end else if (adv) begin
			if (st_num == 4'd15) begin
				i_ra01 <= '{addr_a0[16:1], addr_a1[16:1]};
				i_ra23 <= '{addr_b0[16:1], addr_b1[16:1]};
				i_wa   <= '{addr_a0, addr_b0};
				i_din  <= '{din_a, din_b};
				i_wr   <= '{wr_a, wr_b};
				i_rd   <= '{rd_a & ~|wr_a, rd_b & ~|wr_b};
			end
			if (sl == 4'd15 && run) begin
				w_ra01 <= i_ra01; w_ra23 <= i_ra23; w_wa <= i_wa;
				w_din  <= i_din;  w_wr   <= i_wr;   w_rd <= i_rd;
				w_wh   <= {|i_wsel[3:0], |i_wsel[7:4]};
			end
		end
	end

	wire        h    = sl[3];
	wire        wr0  = |w_wr[0];
	wire        wr1  = |w_wr[1];
	wire        rd0  = w_rd[0];
	wire        rd1  = w_rd[1];
	wire        vdp_wr   = wr0 | wr1;
	wire        wr_h     = h ? w_wh[1] : w_wh[0];      // GB-276: this half carries VDP2 write data (implies vdp_wr)
	wire        vdp_idle = ~(wr0 | wr1 | rd0 | rd1);
	wire [18:0] ra01 = {2'b00, h, w_ra01[h]};          // = sdram1 ADDR[19:1]
	wire [18:0] ra23 = {2'b00, h, w_ra23[h]};
	wire        wsel = ~wr0;                           // which write is served
	wire [14:0] wblk = w_wa[wsel][17:3];
	wire [63:0] wdin = w_din[wsel];
	wire [ 7:0] wben = w_wr[wsel];
	wire [15:0] wd_w0 = h ? wdin[31:16] : wdin[63:48];
	wire [15:0] wd_w1 = h ? wdin[15: 0] : wdin[47:32];
	wire [ 1:0] wb_w0 = h ? wben[3:2] : wben[7:6];
	wire [ 1:0] wb_w1 = h ? wben[1:0] : wben[5:4];
	// GB-237: a bank read at slot 6 starts its auto-precharge at slot 0 of the next half, so its next
	// ACT must not be earlier than slot 2 (tRP 15 ns = 2 cycles). The bank read last at slot 6 is the
	// "late" bank and keeps the pair ACT @2 / READ @6; the other one uses ACT @1 / READ @4. A write to
	// the late bank opens its row at slot 2 (tRCD = 2 cycles) and moves the read of the other bank to
	// slot 6, which swaps the roles. sdram1.sv opens every write row at slot 1.
	reg         vswap = 0;                             // 1: bank A is the late bank
	wire        lbk  = ~vswap;                         // late bank
	wire        ebk  = vswap;                          // early bank
	wire        wbk  = ~wr0;                           // bank being written
	wire        ord  = wr0 ? rd1 : rd0;                // a write half also reads the other bank
	wire        w_late = (wbk == lbk);
	wire        rd_e = ebk ? rd1 : rd0;
	wire        rd_l = lbk ? rd1 : rd0;
	wire        s1_w = wr_h & ~w_late;                 // slot 1: ACT for the write (GB-276: only in a half with data)
	wire        s1_r = vdp_wr ? (w_late & ord) : rd_e; // slot 1: ACT for a read
	wire        s1_b = vdp_wr ? (w_late ? ~wbk : wbk) : ebk;
	wire        s2_w = wr_h & w_late;
	wire        s2_r = vdp_wr ? (~w_late & ord) : rd_l;
	wire        s2_b = vdp_wr ? (w_late ? wbk : ~wbk) : lbk;
	wire        s6_r = vdp_wr ? ord : rd_l;            // slot 6: READ
	wire        s6_b = vdp_wr ? ~wbk : lbk;
	wire [18:0] s1ra = s1_b ? ra23 : ra01;
	wire [18:0] s2ra = s2_b ? ra23 : ra01;
	wire [18:0] s4ra = ebk ? ra23 : ra01;
	wire [18:0] s6ra = s6_b ? ra23 : ra01;

	// ---------------------------------------------------------------- read tags
	localparam [1:0] K_VDP = 2'd0, K_SCSP = 2'd1, K_GEN = 2'd2;
	typedef struct packed {
		bit       v;
		bit [1:0] kind;
		bit [1:0] idx;     // VDP2: {bank[0], half}
		bit       last;    // VDP2: second word
	} tag_t;
	tag_t tg[5];
	tag_t tg_nx;
	wire [15:0] dq_c = CL2 ? dq_d : dq_i;

	reg [31:0] dout[4];
	reg [15:0] rbuf;
	reg [15:0] dout2;
	assign {dout_a0, dout_a1, dout_b0, dout_b1} = {dout[0], dout[1], dout[2], dout[3]};
	assign ch2dout = dout2;

	// GB-209: read data is captured in real time (tg) and published in core time (vt).
	tag_t       vt[5];
	tag_t       vt_nx;
	reg  [31:0] stg[4];
	reg  [15:0] stg2;
	wire        rt_hit = vt[4].v && (tg[4] == vt[4]);   // no stall since the READ: data is on dq_c now
	reg         s_gen = 0, c_gen = 0, s_wait = 0;      // SCSP request generation, its copy at accept, held publish
	reg  [ 3:0] s_age = '1;                            // core-time cycles since the newest SCSP read request
	wire        s_ripe = (s_age >= 4'(SCSP_QMIN));
	wire        s_rd_edge;                             // a new SCSP read request (used on adv only)

	// ---------------------------------------------------------------- SCSP / generic contexts (GB-255: separate)
	localparam [1:0] C_IDLE = 2'd0, C_WW = 2'd1, C_RW = 2'd2, C_RL = 2'd3;   // C_RL: GB-279, a long read under way
	localparam bit   SB = SCSP_BANK3;           // the SCSP's bank among 2 / 3
	// generic
	reg [ 1:0] cst = C_IDLE;
	reg        c_bk, c_b2;
	reg        c_gv = 0;           // GB-232: generic read of a VDP2 bank (0 / 1)
	reg        c_long = 0;         // GB-279: the accepted read asked for a long read
	reg [ 1:0] c_n = '0;           // GB-279: READs of the long read still to go
	reg [ 8:0] c_col;
	reg [15:0] c_dat;
	reg [ 1:0] c_be;
	reg [ 2:0] rcd = '0;
	// SCSP
	reg [ 1:0] sst = C_IDLE;
	reg [ 8:0] s_col;
	reg [15:0] s_dat;
	reg [ 1:0] s_be;
	reg [ 2:0] s_rcd = '0;
	reg        rdq = 0;            // a READ went out at slot 0 of this half: its first word is on DQ at slot 3
	// GB-255 timing: g_rdy = (rcd == 0), s_rdy = (s_rcd == 0) as registers (one LUT level less on the way to the
	// address registers at the pins: -0.032 ns in the third build)
	reg        g_rdy = 1'b1, s_rdy = 1'b1;
	reg [ 3:0] bbusy[2];           // bank 2 / 3: precharge in progress
	reg [ 3:0] vbusy = '0;         // bank 0 / 1: precharge in progress
	reg [ 3:0] rfc = '0;

	reg        old_rd2 = 0, old_wr2 = 0;
	assign     s_rd_edge = ch2rd && !old_rd2;
	reg [ 1:0] s_wr_pend = '0;
	reg        s_rd_pend = 0;
	reg [19:1] s_addr;
	reg [15:0] s_din;
	reg [ 1:0] s_msk = '0;
	wire       s_any = s_rd_pend | (|s_wr_pend);
	assign ch2rdy = ~s_any;                    // "accepted" (as sdram1.sv), not "data valid"
	wire       unused_rfs = &{1'b0, ch2rfs};   // kept in the interface, no longer used
`ifdef GB187_INJ_PRIO
	wire       s_gate = 1'b0;                  // injected fault: generic ignores a pending SCSP request
`else
	wire       s_gate = s_any;
`endif

	wire s_wr_req = |s_wr_pend;
	wire s_rd_req = s_rd_pend & ~|s_wr_pend;
	wire g_wr_req = g_req &  g_we & ~g_ack;
	wire g_rd_req = g_req & ~g_we & ~g_ack;
	wire gb       = g_addr[23];
	wire gv       = g_addr[24];   // GB-232: bank = {1'b0, gb} (host dump of the VDP2 VRAM, reads only)

	// ---------------------------------------------------------------- refresh
	reg [11:0] ref_tmr = '0;
	// GB-256: every owed refresh is kept (12 bits) and repaid in the VDP2-idle epochs. The cap of 8 dropped
	// the ninth: one scanline of VDP2 traffic is 7..8 intervals, so the flag fired although the horizontal
	// blanking has room for ten times that. A row is refreshed every REF_ROWS refreshes = REF_ROWS * T_REFI,
	// plus at most the debt; REF_LIM (above) is the debt that still keeps that inside T_REF_ALL_NS at the slowest core.
	reg [11:0] ref_debt = '0;
	reg        ref_want = 0;       // = (ref_debt != 0), as a register (it gates the generic port)
	// GB-276: a generic READ at slot 0 of an idle epoch (its ACT was in the epoch before) keeps its bank busy over
	// slot 3, so that epoch has no refresh. With write epochs now open to the generic port, epochs that alternate
	// write / idle could go on like that. From REF_HI owed refreshes on, no read is started in an epoch with a
	// VDP2 write (every read started there has its READ in the next epoch): the port is then as it was before
	// GB-276, never slower. REF_LIM - REF_HI intervals are left for what could always delay a refresh.
	localparam int REF_HI = 64;
	reg        ref_hi = 0;         // = (ref_debt >= REF_HI), as a register
	assign dbg_ref_debt = ref_debt;
	wire ref_inc = (ref_tmr == 12'(REFI_C - 1));
	wire ref_go  = adv & run & vdp_idle & ref_want & ~s_any & (sl == 4'(REF_SLOT))
	             & (cst == C_IDLE) & (sst == C_IDLE) & (bbusy[0] == 0) & (bbusy[1] == 0) & (vbusy == 0) & (rfc == 0);
	// SCSP: never gated by VDP2 writes, refresh debt or a generic access in the other bank.
	wire g_open_sb   = (cst != C_IDLE) & (c_bk == SB) & ~c_gv;      // generic row open in the SCSP's bank
	wire can_start_s = run & (sst == C_IDLE) & (rfc == 0) & (bbusy[SB] == 0) & ~g_open_sb;
	// Generic: in the SCSP's bank never while an SCSP request is pending or running.
	wire g_same      = (gb == SB) & ~gv;
	wire can_start_g = run & (cst == C_IDLE) & (rfc == 0) & ~wr_h & ~(vdp_idle & ref_want)
	                 & ~(g_same & (vdp_wr | s_gate | (sst != C_IDLE)));
	// One command per clk: what the SCSP issues in this slot (it wins), then what the generic port may issue.
	// A started generic WRITE always goes out at its slot 3 (a WRITE that missed it could wait through epochs
	// with VDP2 writes, row open): nothing may take that slot or the DQ bus from it. (GB-276: if the counter
	// re-aligns into a half with VDP2 write data, which sync_late counts and must not happen, the WRITE waits
	// for the next slot 3 of a half without; the row is never in the SCSP's bank.) The schedule counter can
	// repeat a slot when it re-aligns, so the slot-0 conditions also look at what the previous clk started.
	wire g_wr_due = sl_3 & (cst == C_WW) & g_rdy & ~wr_h & ~rdq;
	// GB-255 (Codex review): when the counter repeats slot 0 / 8, whatever the first of the two started owns
	// slot 3 and the DQ bus of this half. g_new = a generic WRITE row was opened in the previous clk.
	wire g_new   = (cst == C_WW) & ~g_rdy;
	wire s_act_w = sl_0 & s_wr_req & can_start_s & ~g_new & ~rdq;
	wire s_wr_c  = sl_3 & (sst == C_WW) & s_rdy;
	// the SCSP read ACT leaves slot 3 to a generic WRITE and takes slot 5 (free then: a generic WRITE is only in a
	// half without VDP2 write data); READ @0/8 either way
	wire s_act_r = ((sl_3 & ~g_wr_due) | (sl_5 & ~wr_h)) & s_rd_req & can_start_s;
	wire s_rd_c  = sl_0 & (sst == C_RW) & s_rdy & ~g_new & ~rdq;
	wire s_cmd   = s_act_w | s_wr_c | s_act_r | s_rd_c;
	wire g_act_w = sl_0 & can_start_g & g_wr_req & ~gv & (bbusy[gb] == 0) & ~s_cmd & ~rdq & (sst != C_WW);
	wire g_wr_c  = g_wr_due & ~s_wr_c;
	// the VDP2-bank read of the host (gv) must end inside the idle epoch it started in: first window only.
	// A second-window read can wait with its row open, so it is not used in the SCSP's bank (g_same).
	wire g_act_r = sl_5 & (~sl[3] | (g2_en & ~gv & ~g_same)) & can_start_g & g_rd_req & (bbusy[gb] == 0)
	             & (~gv | vdp_idle) & ~s_cmd & ~(ref_hi & vdp_wr);
	wire g_rd_c  = sl_0 & (cst == C_RW) & g_rdy & ~wr_h & (sl[3] | ~c_gv) & ~s_cmd & ~rdq & (sst != C_WW);
	// GB-279: the READ at slot 0 / 8 starts a long read if this epoch has no VDP2 access (w_* of the epoch are
	// valid from slot 0). Its other three READs take slots 2, 4 and 6: the VDP2 has no command there in such an
	// epoch, the SCSP never has one at an even slot other than 0 / 8, and the generic port and the refresh need
	// cst = C_IDLE. Their words are on DQ at slots 5..7 and 0..2 of the next half: a write drives DQ at slot 3
	// or later, an SCSP read's words are at slots 3 and 4, the VDP2's at 7 / 0 and 1 / 2 after its own READs.
	// asked for, not in the SCSP's bank (the row would stay open too long) and the epoch of the ACT is idle
	wire g_lask  = g_long & ~gv & ~g_same & vdp_idle;
	wire g_lgo   = c_long & vdp_idle;
	wire g_lr_c  = (cst == C_RL) & ~sl[0] & ~sl_0 & vdp_idle;

    // Passive probes: count each blocked read once; latency ends at dout2 latch.
    reg [31:0] scsp_age=0;
    reg scsp_measuring=0, scsp_blocked=0;
    reg [3:0] generic_wr_recovery[2];
    initial begin generic_wr_recovery[0]=0;generic_wr_recovery[1]=0;end
    always @(posedge clk) begin
        for(integer i=0;i<2;i=i+1)
            if(generic_wr_recovery[i]!=0) generic_wr_recovery[i]<=generic_wr_recovery[i]-1'b1;
        if(run && g_wr_c)
            generic_wr_recovery[c_bk]<=4'(DAL_C-1);
        if(scsp_measuring && !(&scsp_age)) scsp_age<=scsp_age+1'b1;
        if(init_done && ch2rd && !old_rd2) begin
            scsp_measuring<=1;scsp_age<=0;scsp_blocked<=0;
        end
        if(run && s_rd_req && !scsp_blocked &&
           (sl[2:0]==3 || (sl[2:0]==5 && !wr_h)) && !can_start_s &&
           ((cst==C_WW && c_bk==SB) || generic_wr_recovery[SCSP_BANK3]!=0)) begin
            scsp_rd_late<=scsp_rd_late+1'b1;scsp_blocked<=1;
        end
        if(tg[4].v && tg[4].kind==K_SCSP && scsp_measuring) begin
            if(scsp_age+1>scsp_latency_max) scsp_latency_max<=scsp_age+1;
            scsp_measuring<=0;
        end
        if(init) begin
            scsp_rd_late<=0;scsp_latency_max<=0;scsp_measuring<=0;scsp_age<=0;scsp_blocked<=0;
            generic_wr_recovery[0]<=0;generic_wr_recovery[1]<=0;
        end
    end

	// ---------------------------------------------------------------- main
	always @(posedge clk) begin
		dq_i <= SDRAM_DQ_IN;
		dq_d <= dq_i;
		{ras_n, cas_n, we_n} <= NOP;
		cs_n   <= ~pwr_ok;
		dq_oe  <= 0;
		dqm    <= 2'b00;
		g_ack  <= 0;
		g_alng <= 0;
		g_rvalid <= 0;

		tg[0] <= tg_nx; tg_nx <= '0;
		tg[1] <= tg[0]; tg[2] <= tg[1]; tg[3] <= tg[2]; tg[4] <= tg[3];

		// GB-209: the core-time tag pipeline and the minimum-time counters advance with the core
		// (a stall only lengthens every SDRAM interval, which keeps every constraint legal).
		if (adv) begin
			vt[0] <= vt_nx; vt_nx <= '0;
			vt[1] <= vt[0]; vt[2] <= vt[1]; vt[3] <= vt[2]; vt[4] <= vt[3];
			if (rcd      != 0) rcd      <= rcd - 3'd1;
			if (s_rcd    != 0) s_rcd    <= s_rcd - 3'd1;
			if (rcd      == 3'd1) g_rdy <= 1;
			if (s_rcd    == 3'd1) s_rdy <= 1;
			if (bbusy[0] != 0) bbusy[0] <= bbusy[0] - 4'd1;
			if (bbusy[1] != 0) bbusy[1] <= bbusy[1] - 4'd1;
			if (vbusy    != 0) vbusy    <= vbusy - 4'd1;
			if (rfc      != 0) rfc      <= rfc - 4'd1;
			if (!(&s_age)) s_age <= s_age + 4'd1;
		end

		// refresh debt: +1 every T_REFI, -1 per AUTO REFRESH. GB-209: counted in core time, so the
		// refresh slots fall on the same core cycles at any core clock (lockstep with the fixed clock);
		// T_REFI_NS is 7200 so that the slowest core (53.375 / 57.29 = 0.932) still refreshes every <= 7.73 us.
		if (adv) begin
			ref_tmr <= ref_inc ? 12'd0 : ref_tmr + 12'd1;
			if (ref_inc && !ref_go) begin
				if (!(&ref_debt)) begin
					ref_debt <= ref_debt + 12'd1; ref_want <= 1;
					if (ref_debt >= 12'(REF_HI - 1)) ref_hi <= 1;
					if (ref_debt >= dbg_ref_max) dbg_ref_max <= ref_debt + 12'd1;
				end
				if (ref_debt >= 12'(REF_LIM)) ref_overdue <= 1;
			end else if (!ref_inc && ref_go) begin
				ref_debt <= ref_debt - 12'd1; ref_want <= (ref_debt != 12'd1);
				if (ref_debt <= 12'(REF_HI)) ref_hi <= 0;
			end
		end

		if (adv) begin old_rd2 <= ch2rd; old_wr2 <= |ch2wr; end
		s_msk <= {s_msk[0], 1'b0};

		// read data, real time: the tag reaches tg[4] together with its word in dq_c (capture)
		if (tg[4].v) begin
			case (tg[4].kind)
				K_VDP: begin
					if (!tg[4].last) rbuf <= dq_c;
					else             stg[tg[4].idx] <= {rbuf, dq_c};
				end
`ifdef GB209_MUT_TG
				K_SCSP: begin stg2 <= dq_c; dout2 <= dq_c; end   // bench mutation: real-time publish (must fail)
`else
				K_SCSP: stg2 <= dq_c;
`endif
				default: begin g_rdata <= dq_c; g_rvalid <= 1; g_rlong <= tg[4].idx[0]; end
			endcase
		end
		// core time: publish to VDP2 / SCSP when the same tag reaches vt[4]. A word of the newest
		// SCSP read is held until SCSP_QMIN core-time cycles after its request (margin for the
		// SCSP's previous-window latch); an older generation is published at once.
		if (adv) begin
			if (vt[4].v && vt[4].kind == K_VDP && vt[4].last)
				dout[vt[4].idx] <= rt_hit ? {rbuf, dq_c} : stg[vt[4].idx];
			if (vt[4].v && vt[4].kind == K_SCSP) begin
				// a request edge in this same clock makes this word an older generation: publish now
				if (vt[4].idx[0] != s_gen || s_ripe || (init_done && !init && s_rd_edge)) dout2 <= rt_hit ? dq_c : stg2;
				else s_wait <= 1;
			end else if (s_wait && s_ripe) begin dout2 <= stg2; s_wait <= 0; end
		end

		if (init) begin
			scsp_overrun <= 0; s_msk <= '0;
			init_done <= 0; pwr <= '0; pwr_ok <= 0; ip <= '0; ic <= '0;
			cst <= C_IDLE; rcd <= '0; bbusy[0] <= '0; bbusy[1] <= '0; vbusy <= '0; rfc <= '0;
			sst <= C_IDLE; s_rcd <= '0; rdq <= 0; g_rdy <= 1; s_rdy <= 1;
			s_wr_pend <= '0; s_rd_pend <= 0;
			ref_debt <= '0; ref_want <= 0; ref_hi <= 0; ref_overdue <= 0; ref_tmr <= '0; dbg_ref_max <= '0;
			tg[0] <= '0; tg[1] <= '0; tg[2] <= '0; tg[3] <= '0; tg[4] <= '0; tg_nx <= '0;
			vt[0] <= '0; vt[1] <= '0; vt[2] <= '0; vt[3] <= '0; vt[4] <= '0; vt_nx <= '0;
			s_wait <= 0; s_age <= '1;
		end
		else if (!init_done) begin
			ref_debt <= '0; ref_want <= 0; ref_hi <= 0; ref_tmr <= '0;
			if (!pwr_ok) begin                       // T_PWRUP_US of DESELECT
				pwr <= pwr + 20'd1;
				if (pwr == 20'(PWR_C)) begin pwr_ok <= 1; ic <= '0; ip <= '0; end
			end else begin
				ic <= ic + 4'd1;
				case (ip)
					2'd0: begin                          // PRE ALL, tRP
						if (ic == 4'd0) begin {ras_n, cas_n, we_n} <= PRE; a <= 13'b0_0100_0000_0000; end
						if (ic == 4'(RP_C - 1)) begin ic <= '0; in_left <= 4'(INIT_REFS); ip <= 2'd1; end
					end
					2'd1: begin                          // INIT_REFS x (REF, tRFC)
						if (ic == 4'd0) {ras_n, cas_n, we_n} <= REF;
						if (ic == 4'(RFC_C - 1)) begin
							ic <= '0; in_left <= in_left - 4'd1;
							if (in_left == 4'd1) ip <= 2'd2;
						end
					end
					default: begin                       // LMR: single write, CL, burst 2; tMRD
						if (ic == 4'd0) begin
							{ras_n, cas_n, we_n} <= LMR; ba <= 2'b00;
							a <= {3'b000, 1'b1, 2'b00, CL, 1'b0, 3'b001};
						end
						if (ic == 4'(MRD_C - 1)) begin ic <= '0; ip <= '0; init_done <= 1; end
					end
				endcase
			end
		end
		else if (run && adv) begin
			// ------------------------------------------------ VDP2, fixed slots
			case (sl[2:0])
				3'd1: if (s1_w | s1_r) begin
					{ras_n, cas_n, we_n} <= ACT;
					ba <= {1'b0, s1_b};
					a  <= s1_w ? {4'b0000, wblk[14:6]} : {2'b00, s1ra[18:8]};
				end
				3'd2: if (s2_w | s2_r) begin
					{ras_n, cas_n, we_n} <= ACT;
					ba <= {1'b0, s2_b};
					a  <= s2_w ? {4'b0000, wblk[14:6]} : {2'b00, s2ra[18:8]};
				end
				3'd4: begin
					if (vdp_wr) begin                    // write word 0 (GB-276: nothing in a half without data)
						if (wr_h) begin
							{ras_n, cas_n, we_n} <= WR;
							ba <= {1'b0, wbk};
							a  <= {2'b00, 1'b0, 1'b0, 1'b0, wblk[5:0], h, 1'b0};
							dq_o <= wd_w0; dq_oe <= 1; dqm <= ~wb_w0;
						end
					end else if (rd_e) begin             // early bank: burst 2, auto-precharge
						{ras_n, cas_n, we_n} <= RD;
						ba <= {1'b0, ebk};
						a  <= {2'b00, 1'b1, 1'b0, 1'b0, s4ra[7:0]};
						tg[0] <= '{v: 1'b1, kind: K_VDP, idx: {ebk, h}, last: 1'b0};
						tg_nx <= '{v: 1'b1, kind: K_VDP, idx: {ebk, h}, last: 1'b1};
						vt[0] <= '{v: 1'b1, kind: K_VDP, idx: {ebk, h}, last: 1'b0};
						vt_nx <= '{v: 1'b1, kind: K_VDP, idx: {ebk, h}, last: 1'b1};
						vbusy <= 4'(RDP_C - 1);
					end
				end
				3'd5: if (wr_h) begin                   // write word 1, auto-precharge
					{ras_n, cas_n, we_n} <= WR;
					ba <= {1'b0, wbk};
					a  <= {2'b00, 1'b1, 1'b0, 1'b0, wblk[5:0], h, 1'b1};
					dq_o <= wd_w1; dq_oe <= 1; dqm <= ~wb_w1;
					vbusy <= 4'(DAL_C - 1);
				end
				3'd6: if (s6_r) begin                   // late bank, or the bank displaced by a write
					{ras_n, cas_n, we_n} <= RD;
					ba <= {1'b0, s6_b};
					a  <= {2'b00, 1'b1, 1'b0, 1'b0, s6ra[7:0]};
					tg[0] <= '{v: 1'b1, kind: K_VDP, idx: {s6_b, h}, last: 1'b0};
					tg_nx <= '{v: 1'b1, kind: K_VDP, idx: {s6_b, h}, last: 1'b1};
					vt[0] <= '{v: 1'b1, kind: K_VDP, idx: {s6_b, h}, last: 1'b0};
					vt_nx <= '{v: 1'b1, kind: K_VDP, idx: {s6_b, h}, last: 1'b1};
					vbusy <= 4'(RDP_C - 1);
					vswap <= ~s6_b;
				end
				default: ;
			endcase

			// ------------------------------------------------ SCSP / generic, free slots
			// GB-255: two contexts, one command per clk (s_cmd / g_* above).
			if (sl_3) rdq <= 0;
			// SCSP write: ACT @0/8, WRITE-AP @3/11. Accepted at ACT.
			if (s_act_w) begin
				{ras_n, cas_n, we_n} <= ACT; ba <= SB ? 2'd3 : 2'd2; a <= {SB ? 3'b111 : 3'b000, s_addr[19:10]};
				sst <= C_WW; s_col <= s_addr[9:1];
				s_dat <= s_din; s_be <= s_wr_pend; s_wr_pend <= '0; s_rcd <= 3'(RCD_C - 1); s_rdy <= 0;
			end
			if (s_wr_c) begin
				{ras_n, cas_n, we_n} <= WR; ba <= {1'b1, SB};
				a <= {2'b00, 1'b1, 1'b0, s_col};
				dq_o <= s_dat; dq_oe <= 1; dqm <= ~s_be;
				bbusy[SB] <= 4'(DAL_C - 1);
				sst <= C_IDLE;
			end
			// SCSP read: ACT @3/11, or @5/13 in a half without VDP2 write data; READ @0/8; accepted at ACT.
			if (s_act_r) begin
				{ras_n, cas_n, we_n} <= ACT; ba <= SB ? 2'd3 : 2'd2; a <= {SB ? 3'b111 : 3'b000, s_addr[19:10]};
				sst <= C_RW; s_col <= s_addr[9:1];
				s_rd_pend <= 0; s_rcd <= 3'(RCD_C - 1); s_rdy <= 0; c_gen <= s_gen;
			end
			if (s_rd_c) begin
				{ras_n, cas_n, we_n} <= RD; ba <= {1'b1, SB};
				a <= {2'b00, 1'b1, 1'b0, s_col};
				tg[0] <= '{v: 1'b1, kind: K_SCSP, idx: {1'b0, c_gen}, last: 1'b0};
				tg_nx <= '0;
				vt[0] <= '{v: 1'b1, kind: K_SCSP, idx: {1'b0, c_gen}, last: 1'b0};
				vt_nx <= '0;
				bbusy[SB] <= 4'(RDP_C - 1);
				sst <= C_IDLE; rdq <= 1;
				s_msk[0] <= 1;
			end
			// generic write: ACT @0/8, WRITE-AP @3/11
			if (g_act_w) begin
				{ras_n, cas_n, we_n} <= ACT; ba <= {1'b1, gb}; a <= g_addr[22:10];
				cst <= C_WW; c_bk <= gb; c_col <= g_addr[9:1]; c_gv <= 0;
				c_dat <= g_wdata; c_be <= g_be; g_ack <= 1; rcd <= 3'(RCD_C - 1); g_rdy <= 0;
			end
			if (g_wr_c) begin
				{ras_n, cas_n, we_n} <= WR; ba <= {1'b1, c_bk};
				a <= {2'b00, 1'b1, 1'b0, c_col};
				dq_o <= c_dat; dq_oe <= 1; dqm <= ~c_be;
				bbusy[c_bk] <= 4'(DAL_C - 1);
				cst <= C_IDLE;
			end
			// generic read: ACT @5 / READ @8 and, with g2_en, ACT @13 / READ @0; words used 5 and 6 cycles later.
			// The READ waits for a half without VDP2 write data (w_wh of the new epoch is latched at slot 0).
			if (g_act_r) begin
				{ras_n, cas_n, we_n} <= ACT; ba <= {~gv, gb}; a <= g_addr[22:10];
				cst <= C_RW; c_bk <= gb; c_col <= g_addr[9:1]; c_gv <= gv; c_long <= g_lask; g_alng <= g_lask;
				c_b2 <= g_burst2; g_ack <= 1; rcd <= 3'(RCD_C - 1); g_rdy <= 0;
			end
			if (g_rd_c) begin
				{ras_n, cas_n, we_n} <= RD; ba <= {~c_gv, c_bk};
				a <= {2'b00, ~g_lgo, 1'b0, c_col};              // GB-279: no auto-precharge while more READs follow
				tg[0] <= '{v: 1'b1, kind: K_GEN, idx: {1'b0, g_lgo}, last: 1'b0};
				tg_nx <= '{v: c_b2 | g_lgo, kind: K_GEN, idx: {1'b0, g_lgo}, last: 1'b1};
				vt[0] <= '{v: 1'b1, kind: K_GEN, idx: {1'b0, g_lgo}, last: 1'b0};
				vt_nx <= '{v: c_b2 | g_lgo, kind: K_GEN, idx: {1'b0, g_lgo}, last: 1'b1};
				rdq <= 1;
				if (g_lgo) begin cst <= C_RL; c_n <= 2'd3; c_col[2:1] <= c_col[2:1] + 2'd1; end
				else begin bbusy[c_bk] <= 4'(RDP_C - 1); cst <= C_IDLE; end
			end
			// GB-279: the second to fourth READ of a long read, slots 2 / 4 / 6
			if (g_lr_c) begin
				{ras_n, cas_n, we_n} <= RD; ba <= {1'b1, c_bk};
				a <= {2'b00, (c_n == 2'd1), 1'b0, c_col};
				tg[0] <= '{v: 1'b1, kind: K_GEN, idx: 2'd1, last: 1'b0};
				tg_nx <= '{v: 1'b1, kind: K_GEN, idx: 2'd1, last: 1'b1};
				vt[0] <= '{v: 1'b1, kind: K_GEN, idx: 2'd1, last: 1'b0};
				vt_nx <= '{v: 1'b1, kind: K_GEN, idx: 2'd1, last: 1'b1};
				c_n <= c_n - 2'd1; c_col[2:1] <= c_col[2:1] + 2'd1;
				if (c_n == 2'd1) begin bbusy[c_bk] <= 4'(RDP_C - 1); cst <= C_IDLE; end
			end

			// ------------------------------------------------ refresh (VDP2-idle period, slot 3)
			if (ref_go) begin
				{ras_n, cas_n, we_n} <= REF;
				rfc <= 4'(RFC_C - 1);
			end
		end

		// Mask the unused second SCSP burst word before VDP2 writes (real time, as the CAS pipeline).
		if (run && init_done && !init && s_msk[1]) dqm <= 2'b11;

		// SCSP request edges, core time, evaluated last: a new edge wins over an accept in the same
		// clock (the ACT above still uses the old s_addr / s_din / s_wr_pend).
		if (init_done && !init && adv) begin
			if (|ch2wr && !old_wr2) begin s_wr_pend <= ch2wr; s_addr <= ch2addr; s_din <= ch2din; if (s_any) scsp_overrun <= 1; end
			if (s_rd_edge) begin
				s_rd_pend <= 1; s_addr <= ch2addr; if (s_any) scsp_overrun <= 1;
				s_gen <= ~s_gen; s_age <= '0;                  // the previous read is now an older generation
				if (s_wait) begin dout2 <= stg2; s_wait <= 0; end
			end
		end
	end

	// GB-279 diagnostics. One count per epoch, taken at the slot where a refresh would start (vdp_idle is
	// settled there). Handed over at the end of the vertical blank. No effect on the schedule.
	reg        dv = 0, dv_d = 0;
	reg [15:0] c_ep_vbl = '0, c_idle_vbl = '0;
	reg [19:0] c_ep_act = '0, c_idle_act = '0;
	always @(posedge clk) begin
		dv <= dbg_vbl; dv_d <= dv;
		if (adv && run && sl == 4'(REF_SLOT)) begin
			if (dv) begin c_ep_vbl <= c_ep_vbl + 16'd1; if (vdp_idle) c_idle_vbl <= c_idle_vbl + 16'd1; end
			else    begin c_ep_act <= c_ep_act + 20'd1; if (vdp_idle) c_idle_act <= c_idle_act + 20'd1; end
		end
		if (dv_d && !dv) begin
			dbg_ep_vbl <= c_ep_vbl; dbg_idle_vbl <= c_idle_vbl; dbg_ep_act <= c_ep_act; dbg_idle_act <= c_idle_act;
			c_ep_vbl <= '0; c_idle_vbl <= '0; c_ep_act <= '0; c_idle_act <= '0;
		end
	end
endmodule

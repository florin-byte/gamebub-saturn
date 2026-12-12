// Saturn core top for Game Bub rev2 (GB-189/192).
// Replaces saturn_gb_shell + saturn_gb_machine + memory mocks.
//
//   clk_sys    57.2917 MHz (platform system clock)
//   clk_ram    2 x clk_sys, same MMCM, phase aligned
//   clk_sdram  = clk_ram frequency, static phase 245 deg (forwarded SDRAM clock only)
//
// Host address space (HostV0 MemoryInterface, 32-bit accesses, 4-byte aligned):
//   0x0000_0000 + reg     register block (see localparams R_*)
//   0x1000_0000 + byte    SDRAM window = saturn_mem_arbiter host port map
//                         (BIOS 0x300000, backup RAM 0x380000, CD ring 0x500000,
//                          cartridge 0x800000). Host data is little-endian
//                         (dataWrite[7:0] = lowest byte address). Memory words are
//                         big-endian {b0,b1} everywhere except the CD ring, which
//                         is {b1,b0} (what gb_saturn_cdd expects).
// SPDX-License-Identifier: GPL-3.0-or-later
module saturn_gb_top #(
	parameter bit SCSP_BANK3=1, // GB-255: the SCSP RAM is in SDRAM bank 3 (alone there except for the cartridge).
	parameter bit DIAG=0,       // GB-265: 1 = build the passive diagnostics (saturn_diag, the 0x400 window). 0 = the window
	                            // reads zero and synthesis drops the probes that only fed it.
	parameter bit SNDCAP=0,     // GB-253: 1 = build the capture buffer (saturn_sndcap, four block RAM tiles: sound,
	                            // VDP2 write journal, frame journal). 0 = its tiles hold the RAM-H cache; 0x9000 reads zero.
	parameter bit GATE_EN=1, // GB-209: dot clock per DOTSEL/PAL, SDRAM scheduler in core time (ctrl[18] switches it at run time).
    parameter int GAP_DELAY=3,
    parameter int PROBE_TIMEOUT_BIT=27,
	parameter int DIAG_SNAP0_MS=500, DIAG_SNAP1_MS=2000, DIAG_SNAP2_MS=10000,
	parameter int          VID_W         = 352,
	parameter int          VID_H         = 240,
	parameter int          RST_HOLD_LOG2 = 21,            // core reset stretch (clk_sys cycles)
	parameter bit          SDRAM_CL2     = 1'b0,
	parameter logic [31:0] CORE_ID       = 32'h5341_5431  // "SAT1"
) (
	input             clk_sys,
    input clk_core,
    output core_ce,
	input             clk_ram,
	input             clk_sdram,
	input             diag_pll_locked,
	// GB-234: fine phase shift of the SDRAM clock (MMCM PSEN / PSINCDEC / PSDONE, PSCLK = clk_sys)
	output reg        ps_en = 0,
	output reg        ps_incdec = 0,
	input             ps_done,
	input             reset,              // platform reset, synchronous to clk_sys

	// HostV0 memory interface (level / done)
	input             host_enable,
	input             host_write,
	input      [31:0] host_address,
	input      [31:0] host_wdata,
	output reg [31:0] host_rdata,
	output reg        host_done,

	input             host_cmd_request,
	output            host_cmd_busy,
	output reg        host_cmd_done,
	output reg        host_cmd_error,

	// HostV0 core -> host command channel (words / results at standard HostV0 0xF000_1000)
	output            core_cmd_request,
	input             core_cmd_done,
	input             core_cmd_error,

	// [0]up [1]down [2]left [3]right [4]a [5]b [6]x [7]y [8]start [9]l [10]r [11]select
	input      [11:0] buttons,
	// gamebub-rev2 (2026-11-27): pad 1's second shoulder pair {R2, L2} (a controller's; the handheld has none),
	// and a second pad for the Saturn's port 2: its buttons as above, its second shoulder pair, and whether
	// a pad is there (the framework's input slot 1).
	input      [ 1:0] buttons_lr2,
	input      [11:0] buttons2,
	input      [ 1:0] buttons2_lr2,
	input             pad2_on,

	// SDRAM pins (pin polarity, active low where *_n)
	output            sdram_clk,
	output            sdram_cke,
	output            sdram_cs_n,
	output            sdram_ras_n,
	output            sdram_cas_n,
	output            sdram_we_n,
	output     [ 1:0] sdram_dqm,
	output     [ 1:0] sdram_ba,
	output     [12:0] sdram_a,
	input      [15:0] sdram_dq_in,
	output     [15:0] sdram_dq_out,
	output            sdram_dq_oe,

	// SRAM pins
	output            sram_ce_n,
	output            sram_we_n,
	output            sram_oe_n,
	output     [ 1:0] sram_mask_n,
	output     [17:0] sram_a,
	input      [15:0] sram_dq_in,
	output     [15:0] sram_dq_out,
	output            sram_dq_dir,

	// video: one video_de pulse per pixel, VID_W per line, VID_H lines per frame
	output [2:0] video_mode,
    output [1:0] video_filter,
	output [7:0] video_crt,
	output reg [ 7:0] video_r,
	output reg [ 7:0] video_g,
	output reg [ 7:0] video_b,
	output reg        video_de,
	output reg        video_hblank,
	output reg        video_vblank,

	output reg [15:0] audio_l = '0,
	output reg [15:0] audio_r = '0,
	output reg        audio_valid = 0      // GB-207/209: one free clk_sys pulse per SCSP sample (44.1 kHz)
);
	// ================================================================ core wires
	wire [24:0] MEM_A;
	wire [31:0] MEM_DI, MEM_DO;
	wire        ROM_CS_N, SRAM_CS_N, RAML_CS_N, RAMH_CS_N, RAMH_BURST, RAMH_RFS;
	wire [ 3:0] MEM_DQM_N;
	wire        MEM_RD_N, MEM_WAIT_N;

	wire [18:1] VDP1_VRAM_A;
	wire [15:0] VDP1_VRAM_D, VDP1_VRAM_Q;
	wire [ 1:0] VDP1_VRAM_WE;
	wire        VDP1_VRAM_RD, VDP1_VRAM_RDY;
	wire [ 8:0] VDP1_VRAM_BLEN;
	wire        VDP1_VRAM_BDIR;   // rev2 r2.15 (F3)
	wire [18:1] VDP1_VRAM_PFA;    // rev2 r2.15 (F4)
	wire        VDP1_VRAM_PFT;

	wire [17:1] VDP1_FB0_A, VDP1_FB1_A;
	wire [15:0] VDP1_FB0_D, VDP1_FB1_D, VDP1_FB0_Q, VDP1_FB1_Q;
	wire [ 1:0] VDP1_FB0_WE, VDP1_FB1_WE;
	wire        VDP1_FB0_RD, VDP1_FB1_RD;
	wire        VDP1_FB_RDY, VDP1_FB_MODE3;
	wire        VDP1_FB_SEL, VDP1_FB_DRAW_RDY, VDP1_FB_DRAW_RVALID;
	wire        VDP1_FB_SHOW;        // rev2 r2.14: the screen's dots come from the buffer that is being drawn

	wire [18:1] VDP2_RA0_A, VDP2_RB0_A;
	wire [16:1] VDP2_RA1_A, VDP2_RB1_A;
	wire [63:0] VDP2_RA_D, VDP2_RB_D;
	wire [ 7:0] VDP2_RA_WE, VDP2_RB_WE;
	wire        VDP2_RA_RD, VDP2_RB_RD;
	wire [31:0] VDP2_RA0_Q, VDP2_RA1_Q, VDP2_RB0_Q, VDP2_RB1_Q;

	wire [18:1] SCSP_RAM_A;
	wire [15:0] SCSP_RAM_D, SCSP_RAM_Q;
	wire [ 1:0] SCSP_RAM_WE;
	wire        SCSP_RAM_RD, SCSP_RAM_CS, SCSP_RAM_RFS, SCSP_RAM_RDY;

	wire        SMPC_DOTSEL;
	wire [ 6:0] SMPC_PDR1O, SMPC_DDR1, SMPC_PDR2O, SMPC_DDR2;

	wire        CD_CDATA, CD_HDATA, CD_COMCLK, CD_COMREQ_N, CD_COMSYNC_N, CD_DEMP;
	wire [17:0] CD_DATA;
	wire        CD_CK, CD_AUDIO;
	wire [18:1] CD_RAM_A;
	wire [15:0] CD_RAM_D, CD_RAM_Q;
	wire [ 1:0] CD_RAM_WE;
	wire        CD_RAM_RD, CD_RAM_CS, CD_RAM_RDY;

	wire [25:1] CART_MEM_A;
	wire [15:0] CART_MEM_D, CART_MEM_Q;
	wire [ 1:0] CART_MEM_WE;
	wire        CART_MEM_RD, CART_MEM_RDY;

	wire [ 7:0] R, G, B;
	wire        DCLK, HS_N, VS_N, HBL_N, VBL_N, FIELD, INTERLACE, DCE_R, DCE_F;
	wire [ 1:0] HRES, VRES;
	wire [15:0] SOUND_L, SOUND_R;

	// ================================================================ registers
	localparam [9:0] R_ID = 10'h000, R_CTRL = 10'h001, R_STATUS = 10'h002, R_CMD = 10'h003,
	                 R_RTC0 = 10'h004, R_RTC1 = 10'h005, R_RTC2 = 10'h006, R_PAD = 10'h007,
	                 R_DBG = 10'h008, R_RSEC = 10'h009, R_CDST = 10'h00A, R_CDSEC = 10'h00B,
	                 R_GID0 = 10'h00C, R_GID1 = 10'h00D, R_GID2 = 10'h00E, R_GID3 = 10'h00F,
	                 R_AREA = 10'h010, R_PSH = 10'h011,
	                 R_FILM = 10'h012,  // rev2 r2.12, read only: {film flag, frames left out for a film}
	                 R_FIX  = 10'h013,  // rev2 r2.13: [0] = 1: VDP1 late change / erase requests are left to wait (as r2.12); r2.15: [8]-[11] = 1: F1-F4 off, [14] = 1: the start wait off; [15] = 1: VDP2 late V-blank fix off
	                 R_V1L  = 10'h014,  // rev2 r2.13, read only: the VDP1's counts of late requests (VDP1.sv GB_V1L)
	                 R_CRT  = 10'h015;  // rev4 CRT filter + aspect (0x54): [1:0] scanlines, [3:2] mask, [4] mask pattern, [5] blur, [7:6] aspect

	reg  [19:0] ctrl;
	reg  [ 7:0] crt_cfg;
	reg  [31:0] rtc_lo, rtc_hi;
	reg         rtc_x;
	reg  [12:0] pad_ovr;
	reg  [15:0] fix_off;                 // rev2 r2.13: R_FIX (r2.15: 16 bits)
	wire [31:0] gb_v1l;
	reg  [15:0] dbg_en;                  // [12:11] capture buffer mode (only with SNDCAP): 0 sound, 1 VDP2 write journal, 2 frame journal
	                                     // [12] without SNDCAP: GB-255 second generic SDRAM read per epoch off
	                                     // [15:13] RAM-H cache: [13] prefetch off, [15:14] 0 = 32 KB, 1 = 4 KB, 2 = two lines, 3 = 16 KB
	reg  [31:0] core_res [3];
	reg cmd_disc_insert;


	// GB-191: standard commandHost words at F0000000, distinct from commandCore.
	reg [31:0] host_cmd [4];
	reg setup_complete, bios_loaded, bios_writing, focused;
	reg [19:0] bios_bytes;
	reg [4:0] halt_wait;
	assign host_cmd_busy = host_cmd_request && !host_cmd_done && !host_cmd_error;
	// B_TOC / B_TOCCLR (A2): DiscGetToc (0x8400: file 0, table at 0x1400) before every
	// mount. Firmware that does not know the request answers with an error (or not at
	// all): toc_ok stays 0 and the drive reports one data track, as before.
	// B_SWAP: a disc change while the core runs waits for the ring's request to end.
	localparam [2:0] B_IDLE=0, B_PROBE=1, B_CLEAR=2, B_MOUNT=3, B_TOC=4, B_TOCCLR=5, B_SWAP=6;
	localparam [31:0] TOC_HOST_ADDR = 32'h0000_1400;       // 512 words, up to 0x1BFF
	reg [2:0] boot_state;
	reg boot_wanted, boot_mounted, boot_error, probe_has_disc, fw_silent;
	reg toc_ok, swap_req;
	// GB-282: firmware without DiscGetToc (the stock one) loads Game.cue, a file that depends on file 0, as
	// file CUE_FILE_ID; gb_cue_toc reads it and writes the same table. A table from the firmware wins.
	localparam [31:0] CUE_FILE_ID = 32'd10;
	reg  cue_loading = 0, cue_taken = 0, cue_start = 0, cue_stop = 0, cue_stb = 0, cue_fin = 0, ring_mounted_d = 0;
	wire cue_rdy, cue_valid, cue_ok, cue_we;
	wire [8:0]  cue_wa;
	wire [31:0] cue_wd;
	reg [28:0] boot_timer;
	wire ring_req;
	wire toc_owner   = boot_state == B_TOC || boot_state == B_TOCCLR;
	wire probe_owner = boot_state == B_PROBE || boot_state == B_CLEAR || toc_owner;
	assign core_cmd_request = boot_state == B_PROBE || boot_state == B_TOC || (!probe_owner && ring_req);
	wire [31:0] probe_word [6];
	assign probe_word[0] = toc_owner ? 32'h8400 : 32'h400;
	assign probe_word[1] = 32'd0;
	assign probe_word[2] = toc_owner ? TOC_HOST_ADDR : 32'd0;
	assign probe_word[3] = 32'd0;
	assign probe_word[4] = 32'd0;
	assign probe_word[5] = 32'd0;

	reg         sram_dirty;

	wire        ctl_run     = ctrl[0];
	// GB-234: SDRAM clock phase, signed steps of 1/56 VCO period from the static phase. Not reset by the
	// platform reset: the MMCM keeps its shift until the FPGA is configured again.
	reg signed [7:0] ps_tgt = 8'sd0, ps_cur = 8'sd0;
	reg        ps_busy = 0;
	always @(posedge clk_sys) begin
		ps_en <= 0;
		if (!ps_busy && ps_cur != ps_tgt) begin
			ps_en <= 1; ps_incdec <= (ps_tgt > ps_cur); ps_busy <= 1;
		end
		if (ps_busy && ps_done) begin
			ps_busy <= 0; ps_cur <= ps_incdec ? ps_cur + 8'sd1 : ps_cur - 8'sd1;
		end
	end
	wire        ctl_sres    = ctrl[1];
	wire        ctl_hold    = ctrl[2];
	wire        ctl_palauto = ctrl[3];
	wire        ctl_fast    = ctrl[4];
	wire        ctl_blur    = ctrl[5];
	wire        ctl_timeset = ctrl[6];
	wire        ctl_noseek  = ctrl[7];
	wire [ 2:0] ctl_region  = ctrl[10:8];
	wire [ 2:0] ctl_cart    = (ctrl[13:11] < 3'd6) ? ctrl[13:11] : 3'd0;

	// ================================================================ core clock gating
    wire core_tick;
    wire [127:0] clock_gaps;
    wire [31:0] clock_ticks;
    saturn_gap #(.GATE_EN(GATE_EN),.GAP_DELAY(GAP_DELAY)) gap_gen(
        .clk(clk_sys),.reset(reset),.dot(DCE_R),.pal(PAL),.dotsel(SMPC_DOTSEL),
        .enable(ctrl[18]),.ce(core_ce),.tick(core_tick),.gaps(clock_gaps),.ticks(clock_ticks));

    // ================================================================ resets
	wire [15:0] sdram_sync_late;
	wire sdram_ready;
	reg  [RST_HOLD_LOG2-1:0] rst_cnt = '1;
	reg  rst_sys = 1'b1;
	always @(posedge clk_core) begin
		if (reset || !ctl_run || !sdram_ready) begin rst_cnt <= '1; rst_sys <= 1'b1; end
		else if (rst_cnt != 0) rst_cnt <= rst_cnt - 1'd1;
		else rst_sys <= 1'b0;
	end

	// Arbiter core-client reset pulse. Host and CD ring remain available
	// during the pulse (GB-191). Core writes not yet granted are dropped.
	reg  [7:0] arb_cnt = 8'hFF;
	reg        rst_sys_d = 1'b0;
	always @(posedge clk_core) begin
		rst_sys_d <= rst_sys;
		if (reset || (rst_sys && !rst_sys_d)) arb_cnt <= 8'hFF;
		else if (arb_cnt != 0) arb_cnt <= arb_cnt - 8'd1;
	end
	wire arb_rst = (arb_cnt != 0);

	// ================================================================ clock enables
	localparam [26:0] SYS_HZ   = 27'd57_291_667;
	localparam [26:0] SCSP2_HZ = 27'd45_158_400;       // 2 x 22.5792 MHz
	reg         phase = 0;
	reg  [26:0] scsp_acc = '0, smpc_acc = '0, cd_acc = '0;
	reg         scsp_div = 0;
	reg  [ 7:0] cdd_div = '0;
	wire [26:0] sys_hz_eff = !ctrl[18] || !GATE_EN ? SYS_HZ :
        PAL ? (SMPC_DOTSEL ? 27'd56875000 : 27'd53375000) :
              (SMPC_DOTSEL ? 27'd57272727 : 27'd53693175);
    wire        scsp_2x = (scsp_acc >= sys_hz_eff);
	wire        smpc_ov = (smpc_acc >= SCSP2_HZ);
	wire        cd_ov   = (cd_acc   >= SCSP2_HZ);
	always @(posedge clk_core) begin
		phase    <= ~phase;
		scsp_acc <= scsp_acc + SCSP2_HZ - (scsp_2x ? sys_hz_eff : 27'd0);
		if (scsp_2x) begin
			scsp_div <= ~scsp_div;
			smpc_acc <= smpc_acc + 27'd4_000_000  - (smpc_ov ? SCSP2_HZ : 27'd0);
			cd_acc   <= cd_acc   + 27'd40_000_000 - (cd_ov   ? SCSP2_HZ : 27'd0);
			cdd_div  <= cdd_div + 8'd1;                 // 45158400 / 256 = 176400
		end
	end
	wire SYS_CE_R  = phase;
	wire SYS_CE_F  = ~phase;
	wire SCSP_CE   = scsp_2x & scsp_div;
	wire SMPC_CE   = scsp_2x & smpc_ov;
	wire CD_CE     = scsp_2x & cd_ov;
	wire CDD_2X_CE = scsp_2x & (cdd_div == 8'd0);

	// ================================================================ region
	wire [127:0] game_id;
	wire [  7:0] area_symbol;
	wire [3:0] cd_area_code = area_symbol == "J" ? 4'h1 :
	                          area_symbol == "T" ? 4'h2 :
	                          area_symbol == "U" ? 4'h4 :
	                          area_symbol == "B" ? 4'h5 :
	                          area_symbol == "K" ? 4'h6 :
	                          area_symbol == "A" ? 4'hA :
	                          area_symbol == "E" ? 4'hC :
	                          area_symbol == "L" ? 4'hD : 4'h1;
	wire [3:0] area_code = ctl_region == 3'd0 ? 4'h1 :
	                       ctl_region == 3'd1 ? 4'h2 :
	                       ctl_region == 3'd2 ? 4'h4 :
	                       ctl_region == 3'd3 ? 4'h5 :
	                       ctl_region == 3'd4 ? 4'h6 :
	                       ctl_region == 3'd5 ? 4'hA :
	                       ctl_region == 3'd6 ? 4'hC : cd_area_code;
	wire       PAL = ctl_palauto & (area_code >= 4'hA);

	// ================================================================ pad (port 1: digital pad)
	wire b_sel = buttons[11];
	wire s_up    = buttons[0] | pad_ovr[0];
	wire s_down  = buttons[1] | pad_ovr[1];
	wire s_left  = buttons[2] | pad_ovr[2];
	wire s_right = buttons[3] | pad_ovr[3];
	wire s_a     = buttons[7] | pad_ovr[4];              // Y
	wire s_b     = buttons[5] | pad_ovr[5];              // B
	wire s_c     = buttons[4] | pad_ovr[6];              // A
	// gamebub-rev2: L2 / R2 are the pair that the layout leaves to Select + L / Select + R.
	wire s_x     = (buttons[9]  & (b_sel == ctrl[17])) | (buttons_lr2[0] &  ctrl[17]) | pad_ovr[7];  // L
	wire s_y     = buttons[6] | pad_ovr[8];              // X
	wire s_z     = (buttons[10] & (b_sel == ctrl[17])) | (buttons_lr2[1] &  ctrl[17]) | pad_ovr[9];  // R
	wire s_l     = (buttons[9]  & (b_sel != ctrl[17])) | (buttons_lr2[0] & ~ctrl[17]) | pad_ovr[10]; // Select + L, or L2
	wire s_r     = (buttons[10] & (b_sel != ctrl[17])) | (buttons_lr2[1] & ~ctrl[17]) | pad_ovr[11]; // Select + R, or R2
	wire s_start = buttons[8] | pad_ovr[12];

	wire [6:0] p1_line = SMPC_PDR1O | ~SMPC_DDR1;        // undriven lines are pulled up
	reg  [3:0] p1_nib;
	always_comb begin
		p1_nib = 4'hF;
		if (SMPC_DDR1[6:5] == 2'b10)
			p1_nib = p1_line[6] ? {~s_l, 3'b100} : ~{s_right, s_left, s_down, s_up};
		else if (SMPC_DDR1[6:5] == 2'b11) case (p1_line[6:5])                              // {TH, TR}
			2'b00:   p1_nib = ~{s_r, s_x, s_y, s_z};
			2'b01:   p1_nib = ~{s_right, s_left, s_down, s_up};
			2'b10:   p1_nib = ~{s_start, s_a, s_c, s_b};
			default: p1_nib = {~s_l, 3'b100};
		endcase
	end
	reg [6:0] SMPC_PDR1I = 7'h7F;
	always @(posedge clk_core) SMPC_PDR1I <= {p1_line[6:4], p1_nib};

	// ================================================================ pad 2 (port 2: digital pad, when one is connected)
	// gamebub-rev2 (2026-11-27): the framework's input slot 1 as a second digital pad, with port 1's logic.
	// Without a pad the port reads as before (nothing connected).
	wire b2_sel = buttons2[11];
	wire t_up    = buttons2[0];
	wire t_down  = buttons2[1];
	wire t_left  = buttons2[2];
	wire t_right = buttons2[3];
	wire t_a     = buttons2[7];                          // Y
	wire t_b     = buttons2[5];                          // B
	wire t_c     = buttons2[4];                          // A
	wire t_x     = (buttons2[9]  & (b2_sel == ctrl[17])) | (buttons2_lr2[0] &  ctrl[17]);  // L
	wire t_y     = buttons2[6];                          // X
	wire t_z     = (buttons2[10] & (b2_sel == ctrl[17])) | (buttons2_lr2[1] &  ctrl[17]);  // R
	wire t_l     = (buttons2[9]  & (b2_sel != ctrl[17])) | (buttons2_lr2[0] & ~ctrl[17]);  // Select + L, or L2
	wire t_r     = (buttons2[10] & (b2_sel != ctrl[17])) | (buttons2_lr2[1] & ~ctrl[17]);  // Select + R, or R2
	wire t_start = buttons2[8];

	wire [6:0] p2_line = SMPC_PDR2O | ~SMPC_DDR2;        // undriven lines are pulled up
	reg  [3:0] p2_nib;
	always_comb begin
		p2_nib = 4'hF;
		if (SMPC_DDR2[6:5] == 2'b10)
			p2_nib = p2_line[6] ? {~t_l, 3'b100} : ~{t_right, t_left, t_down, t_up};
		else if (SMPC_DDR2[6:5] == 2'b11) case (p2_line[6:5])                              // {TH, TR}
			2'b00:   p2_nib = ~{t_r, t_x, t_y, t_z};
			2'b01:   p2_nib = ~{t_right, t_left, t_down, t_up};
			2'b10:   p2_nib = ~{t_start, t_a, t_c, t_b};
			default: p2_nib = {~t_l, 3'b100};
		endcase
	end
	reg [6:0] SMPC_PDR2I = 7'h7F;
	always @(posedge clk_core) SMPC_PDR2I <= pad2_on ? {p2_line[6:4], p2_nib} : 7'h7F;

	// ================================================================ Saturn core
	// NOTE: VDP1_FB_SEL / VDP1_FB_DRAW_RDY / VDP1_FB_DRAW_RVALID are added by the
	// GB-192 patch of the core top (VDP1.FB_SEL_O / FB_DRAW_RDY / FB_DRAW_RVALID).
	wire [255:0] gb_msh,gb_ssh,gb_smpc;
	wire [34:0] gb_scsp;     // GB-227 SCSP sample word tap
	wire [90:0] gb_vdp2w;    // GB-232 VDP2 VRAM write commits
	wire [15:0] gb_vdp1f;    // GB-242 frame journal taps
	wire        gb_film;     // rev2 r2.12: VDP2: a VRAM bank of a film is the CPU's
	wire        film_show;   // the capture sends this frame to the screen
	wire [15:0] film_skips;  // frames the capture left out for a film
	wire [223:0] gb_v1x;     // rev2 r2.14, read only at 0x78..0x8C: the VDP1's further counts of late requests (VDP1.sv GB_V1X); r2.15: 0x90
	localparam [9:0] R_V1X0 = 10'h01E, R_V1X1 = 10'h01F, R_V1X2 = 10'h020, R_V1X3 = 10'h021, R_V1X4 = 10'h022, R_V1X5 = 10'h023, R_V1X6 = 10'h024;
	wire [95:0] gb_spc;
	wire [31:0] gb_spr;
	wire [127:0] fb_cnt;
	wire [63:0] gb_cdloss;   // GB-206 CD word loss probe
    wire [127:0] gb_scu;
	wire [31:0] gb_resets,gb_video;
	wire [767:0] gb_arb;
	Saturn #(.RAMH_SLOW(1)) saturn (
        .GB_MSH(gb_msh), .GB_SSH(gb_ssh), .GB_SCU(gb_scu), .GB_SMPC(gb_smpc), .GB_RESETS(gb_resets), .GB_VIDEO(gb_video), .GB_CDLOSS(gb_cdloss), .GB_VDP1F(gb_vdp1f), .GB_LATE_EN(~fix_off[0]), .GB_V2LATE_EN(~fix_off[15]), .GB_V1L(gb_v1l), .GB_FILM(gb_film), .GB_FILM_SHOW(film_show), .GB_SPC(gb_spc), .GB_SPR(gb_spr), .GB_SCSP(gb_scsp), .GB_VDP2W(gb_vdp2w),
		.CLK(clk_core),
		.RST_N(~rst_sys),
		.EN(~ctl_hold),
		.SYS_CE_F(SYS_CE_F),
		.SYS_CE_R(SYS_CE_R),
		.SRES_N(~(reset | ctl_sres)),
		.GB_VFIX(~fix_off[11:8]), .GB_ASD(~fix_off[14]),   // rev2 r2.15: on unless R_FIX says off
		.GB_V1X(gb_v1x), .GB_LATE_OPT(fix_off[2:1]),   // rev2 r2.14: R_FIX [1] = 1 the early change one field only, [2] = 1 the habit forgotten after a field without a request (6 = the rule as r2.13)
		.PAL(PAL),

		.MEM_A(MEM_A),
		.MEM_DI(MEM_DI),
		.MEM_DO(MEM_DO),
		.ROM_CS_N(ROM_CS_N),
		.SRAM_CS_N(SRAM_CS_N),
		.RAML_CS_N(RAML_CS_N),
		.RAMH_CS_N(RAMH_CS_N),
		.RAMH_BURST(RAMH_BURST),
		.RAMH_RFS(RAMH_RFS),
		.MEM_DQM_N(MEM_DQM_N),
		.MEM_RD_N(MEM_RD_N),
		.MEM_WAIT_N(MEM_WAIT_N),

		.VDP1_VRAM_A(VDP1_VRAM_A),
		.VDP1_VRAM_D(VDP1_VRAM_D),
		.VDP1_VRAM_Q(VDP1_VRAM_Q),
		.VDP1_VRAM_WE(VDP1_VRAM_WE),
		.VDP1_VRAM_RD(VDP1_VRAM_RD),
		.VDP1_VRAM_BLEN(VDP1_VRAM_BLEN),
		.VDP1_VRAM_BDIR(VDP1_VRAM_BDIR),
		.VDP1_VRAM_PFA(VDP1_VRAM_PFA),
		.VDP1_VRAM_PFT(VDP1_VRAM_PFT),
		.VDP1_VRAM_RDY(VDP1_VRAM_RDY),
		.VDP1_FB0_A(VDP1_FB0_A),
		.VDP1_FB0_D(VDP1_FB0_D),
		.VDP1_FB0_Q(VDP1_FB0_Q),
		.VDP1_FB0_WE(VDP1_FB0_WE),
		.VDP1_FB0_RD(VDP1_FB0_RD),
		.VDP1_FB1_A(VDP1_FB1_A),
		.VDP1_FB1_D(VDP1_FB1_D),
		.VDP1_FB1_Q(VDP1_FB1_Q),
		.VDP1_FB1_WE(VDP1_FB1_WE),
		.VDP1_FB1_RD(VDP1_FB1_RD),
		.VDP1_FB_RDY(VDP1_FB_RDY),
		.VDP1_FB_MODE3(VDP1_FB_MODE3),
		.VDP1_FB_SEL(VDP1_FB_SEL),
		.VDP1_FB_SHOW(VDP1_FB_SHOW),
		.VDP1_FB_DRAW_RDY(VDP1_FB_DRAW_RDY),
		.VDP1_FB_DRAW_RVALID(VDP1_FB_DRAW_RVALID),

		.VDP2_RA0_A(VDP2_RA0_A),
		.VDP2_RA1_A(VDP2_RA1_A),
		.VDP2_RA_D(VDP2_RA_D),
		.VDP2_RA_WE(VDP2_RA_WE),
		.VDP2_RA_RD(VDP2_RA_RD),
		.VDP2_RA0_Q(VDP2_RA0_Q),
		.VDP2_RA1_Q(VDP2_RA1_Q),
		.VDP2_RB0_A(VDP2_RB0_A),
		.VDP2_RB1_A(VDP2_RB1_A),
		.VDP2_RB_D(VDP2_RB_D),
		.VDP2_RB_WE(VDP2_RB_WE),
		.VDP2_RB_RD(VDP2_RB_RD),
		.VDP2_RB0_Q(VDP2_RB0_Q),
		.VDP2_RB1_Q(VDP2_RB1_Q),

		.SCSP_CE(SCSP_CE),
		.SCSP_RAM_A(SCSP_RAM_A),
		.SCSP_RAM_D(SCSP_RAM_D),
		.SCSP_RAM_WE(SCSP_RAM_WE),
		.SCSP_RAM_RD(SCSP_RAM_RD),
		.SCSP_RAM_CS(SCSP_RAM_CS),
		.SCSP_RAM_Q(SCSP_RAM_Q),
		.SCSP_RAM_RFS(SCSP_RAM_RFS),
		.SCSP_RAM_RDY(SCSP_RAM_RDY),

		.SMPC_CE(SMPC_CE),
		.TIME_SET(ctl_timeset),
		.RTC({rtc_x, rtc_hi, rtc_lo}),
		.SMPC_AREA(area_code),
		.SMPC_DOTSEL(SMPC_DOTSEL),
		.SMPC_PDR1I(SMPC_PDR1I),
		.SMPC_PDR1O(SMPC_PDR1O),
		.SMPC_DDR1(SMPC_DDR1),
		.SMPC_PDR2I(SMPC_PDR2I),
		.SMPC_PDR2O(SMPC_PDR2O),
		.SMPC_DDR2(SMPC_DDR2),

		.CD_CE(CD_CE),
		.CD_CDATA(CD_CDATA),
		.CD_HDATA(CD_HDATA),
		.CD_COMCLK(CD_COMCLK),
		.CD_COMREQ_N(CD_COMREQ_N),
		.CD_COMSYNC_N(CD_COMSYNC_N),
		.CD_DEMP(CD_DEMP),
		.CD_D(CD_DATA[15:0]),
		.CD_CK(CD_CK),
		.CD_AUDIO(CD_AUDIO),
		.CD_RAM_A(CD_RAM_A),
		.CD_RAM_D(CD_RAM_D),
		.CD_RAM_WE(CD_RAM_WE),
		.CD_RAM_RD(CD_RAM_RD),
		.CD_RAM_CS(CD_RAM_CS),
		.CD_RAM_Q(CD_RAM_Q),
		.CD_RAM_RDY(CD_RAM_RDY),

		.CART_MODE(ctl_cart),
		.CART_MEM_A(CART_MEM_A),
		.CART_MEM_D(CART_MEM_D),
		.CART_MEM_WE(CART_MEM_WE),
		.CART_MEM_RD(CART_MEM_RD),
		.CART_MEM_Q(CART_MEM_Q),
		.CART_MEM_RDY(CART_MEM_RDY),

		.R(R),
		.G(G),
		.B(B),
		.DCLK(DCLK),
		.HS_N(HS_N),
		.VS_N(VS_N),
		.HBL_N(HBL_N),
		.VBL_N(VBL_N),
		.FIELD(FIELD),
		.INTERLACE(INTERLACE),
		.HRES(HRES),
		.VRES(VRES),
		.DCE_R(DCE_R),
		.DCE_F(DCE_F),
		.SOUND_L(SOUND_L),
		.SOUND_R(SOUND_R),

		.FAST(ctl_fast),
		.BLUR_MESH(ctl_blur),
		.SCRN_EN(dbg_en[7:0]),
		.SND_EN(dbg_en[10:8]),
		.DBG_PAUSE(1'b0),
		.DBG_BREAK(1'b0),
		.DBG_RUN(1'b0),
		.DBG_EXT(8'h00)
	);

	// GB-207: SOUND_L/R change once per SCSP sample = 512 SCSP_CE (32 slots x 16 CE).
	// Sample them at a fixed phase of that period and mark it, so the platform side can
	// re-time 44.1 kHz onto its 48 kHz output (AudioRateAdapter) instead of sample-and-hold.
	// GB-209: the sample event is a toggle in clk_core and is edge-detected on the free clk_sys, so a
	// swallowed core edge cannot stretch it into two samples (gated-to-free pulse rule).
	reg [8:0] snd_ce_cnt = '0;
	reg       snd_tgl = 0, snd_tgl_d = 0;
	always @(posedge clk_core) begin
		if (SCSP_CE) begin
			snd_ce_cnt <= snd_ce_cnt + 9'd1;
			if (snd_ce_cnt == 9'd0) begin audio_l <= SOUND_L; audio_r <= SOUND_R; snd_tgl <= ~snd_tgl; end
		end
	end
	always @(posedge clk_sys) begin
		snd_tgl_d   <= snd_tgl;
		audio_valid <= snd_tgl != snd_tgl_d;
	end

	// ================================================================ SDRAM controller
	wire        g_req, g_we, g_burst2, g_ack, g_rvalid;
	wire        g_long, g_rlong, g_alng;     // GB-279: long generic read (a RAM-H half from one row opening)
	wire [24:1] g_addr;
	wire [15:0] g_wdata, g_rdata;
	wire [ 1:0] g_be;
	wire        ref_overdue, scsp_overrun;
	wire [11:0] dbg_ref_debt, dbg_ref_max;
	// GB-279 diagnostics (host registers 0x0C0..0x108, read only, zero without DIAG)
	wire [15:0] dbg_ep_vbl, dbg_idle_vbl;
	wire [19:0] dbg_ep_act, dbg_idle_act;
	wire [31:0] vcp_q [16];
    wire [31:0] scsp_rd_late,scsp_latency_max,rh_write_lost,rh_write_noedge;

	saturn_sdram #(.SCSP_BANK3(SCSP_BANK3),.CL2(SDRAM_CL2)) sdram (
		.scsp_rd_late(scsp_rd_late),.scsp_latency_max(scsp_latency_max),
		.clk(clk_ram),
		.clk_sdram(clk_sdram),
		.init(reset),
		.ready(sdram_ready),
		.sync(DCE_R), .core_ce(core_ce) /* GB-209: core-time scheduler */, .sync_late(sdram_sync_late),
		.g2_en(~dbg_en[12]),          // GB-255: second generic read per epoch (R_DBG[12] = 1 turns it off)

		.addr_a0(VDP2_RA0_A[17:1]),
		.addr_a1(VDP2_RA1_A[16:1]),
		.din_a(VDP2_RA_D),
		.wr_a(VDP2_RA_WE),
		.rd_a(VDP2_RA_RD),
		.dout_a0(VDP2_RA0_Q),
		.dout_a1(VDP2_RA1_Q),
		.addr_b0(VDP2_RB0_A[17:1]),
		.addr_b1(VDP2_RB1_A[16:1]),
		.din_b(VDP2_RA_D),                 // as the MiSTer emu top (sdram1.din_b = VDP2_RA_D)
		.wr_b(VDP2_RB_WE),
		.rd_b(VDP2_RB_RD),
		.dout_b0(VDP2_RB0_Q),
		.dout_b1(VDP2_RB1_Q),

		.ch2addr({1'b0, SCSP_RAM_A}),
		.ch2din(SCSP_RAM_D),
		.ch2wr(SCSP_RAM_WE & {2{SCSP_RAM_CS}}),
		.ch2rd(SCSP_RAM_RD & SCSP_RAM_CS),
		.ch2dout(SCSP_RAM_Q),
		.ch2rdy(SCSP_RAM_RDY),
		.ch2rfs(SCSP_RAM_RFS),

		.g_req(g_req), .g_we(g_we), .g_addr(g_addr), .g_wdata(g_wdata), .g_be(g_be),
		.g_burst2(g_burst2), .g_ack(g_ack), .g_rdata(g_rdata), .g_rvalid(g_rvalid),
		.g_long(g_long), .g_rlong(g_rlong), .g_alng(g_alng),

		.ref_overdue(ref_overdue),
		.dbg_ref_debt(dbg_ref_debt),
		.dbg_ref_max(dbg_ref_max),
		.dbg_vbl(~VBL_N), .dbg_ep_vbl(dbg_ep_vbl), .dbg_idle_vbl(dbg_idle_vbl),
		.dbg_ep_act(dbg_ep_act), .dbg_idle_act(dbg_idle_act),
		.scsp_overrun(scsp_overrun),

		.SDRAM_CLK(sdram_clk),
		.SDRAM_CKE(sdram_cke),
		.SDRAM_nCS(sdram_cs_n),
		.SDRAM_nRAS(sdram_ras_n),
		.SDRAM_nCAS(sdram_cas_n),
		.SDRAM_nWE(sdram_we_n),
		.SDRAM_DQM(sdram_dqm),
		.SDRAM_BA(sdram_ba),
		.SDRAM_A(sdram_a),
		.SDRAM_DQ_IN(sdram_dq_in),
		.SDRAM_DQ_OUT(sdram_dq_out),
		.SDRAM_DQ_OE(sdram_dq_oe)
	);

	// ================================================================ arbiter
	// RAMH write data / strobes registered on clk_ram, as the MiSTer emu top.
	reg  [31:0] ramh_din;
	reg  [ 3:0] ramh_wr;
	always @(posedge clk_ram) begin
		ramh_din <= game_id[127:64] == "T-16804G" && MEM_A[19:0] == 20'h1746C &&
                    MEM_DO == 32'h5A015E01 ? 32'h5A115E01 : MEM_DO;
		ramh_wr  <= {4{~RAMH_CS_N}} & ~MEM_DQM_N;
	end
	wire [21:1] raml_addr = {~RAML_CS_N, ~SRAM_CS_N, ROM_CS_N & SRAM_CS_N & MEM_A[19], MEM_A[18:1]};
	wire [31:0] ramh_do;
	wire [15:0] raml_do, vdp1vram_do, cdram_do, cart_do, ring_dout;
	wire        ramh_busy, raml_busy, vdp1vram_busy, cdram_busy, cart_busy, ring_busy;

	reg         ring_rd = 0;
	wire [17:0] cdd_rd_addr;

	reg         hp_req = 0, hp_we = 0;
	reg  [23:1] hp_addr = '0;
	reg         hp_vdp = 0;          // GB-232: host read of the VDP2 VRAM (0x1100_0000 + VRAM byte address)
	reg  [15:0] hp_wdata = '0;
	wire [15:0] hp_rdata, hp_rdata_n;
	wire        hp_ack;
	wire        dbg_tag_err;

    // gamebub-rev2, 2026-11-26: the RAM cartridges (DRAM 1M / 4M) are in SDRAM bank 2, in the four areas the
    // arbiter's map leaves free there, and no longer in bank 3 beside the SCSP's RAM:
    //   cartridge 0x000000..0x0FFFFF -> 0x000000 (1 MiB, the SCSP's old place, unused with SCSP_BANK3)
    //   cartridge 0x100000..0x37FFFF -> 0x580000 (2.5 MiB)
    //   cartridge 0x380000..0x3EFFFF -> 0x390000 (448 KiB above the 64 KiB backup memory)
    //   cartridge 0x3F0000..0x3FFFFF -> 0x570000 (the last 64 KiB of the CD ring's window; the ring ends at 0x549800)
    // In bank 3 a generic access waits for the SCSP, and the one generic port waits with it. With X-Men vs.
    // Street Fighter (4M cartridge) the diagnostics counted 91,682 late SCSP reads and 96 CD RAM busy runs of
    // over 256 clocks (the longest 922: lost CD words) in 70 s; without cartridge traffic both are 0. Before that,
    // at offset 0x400000 of bank 3, the 4M cartridge's last megabyte fell on the megabyte kept for the SCSP's
    // RAM and was unmapped. The ROM, 6M DEV and backup cartridges stay in bank 3 as Florin has them.
    wire        cart_dram = ctl_cart == 3'd2 || ctl_cart == 3'd3;
    wire [2:0]  cart_top = CART_MEM_A[21:19], cart_mid = CART_MEM_A[18:16];
    wire [6:0]  cart_dram_hi = cart_top <= 3'd1 ? {1'b0, cart_top, cart_mid}
                             : cart_top != 3'd7 ? {{1'b0, cart_top} + 4'd9, cart_mid}
                             : cart_mid != 3'd7 ? {4'd7, cart_mid + 3'd1}
                             :                    {4'd10, 3'd7};
    // Byte offsets within the arbiter's 8 MiB cartridge bank (bank 3). Translate
    // before c_cart tags are formed; backup remains isolated at 0x800000.
    wire [25:1] cart_b3_addr = ctl_cart == 3'd1 || ctl_cart == 3'd4
        ? 25'(22'h100000 + CART_MEM_A[22:1]) : CART_MEM_A;
    wire cart_unmapped = !cart_dram && ((ctl_cart == 3'd4 && CART_MEM_A[22:1] >= 22'h300000)
        || (SCSP_BANK3 && cart_b3_addr[22:20] == 3'b111));
    // [23] = the SDRAM bank of the generic port (0: bank 2, 1: bank 3), [22:1] = the word in it
    wire [25:1] cart_mapped_addr = cart_dram ? {2'b00, 1'b0, cart_dram_hi, CART_MEM_A[15:1]}
                                             : {2'b00, 1'b1, cart_b3_addr[22:1]};

	(* ASYNC_REG="TRUE" *) reg [1:0] boost_sync=0;
    always @(posedge clk_ram) boost_sync <= {boost_sync[0],prefetch_busy && ctrl[19]};
    saturn_mem_arbiter arbiter (
		.clk(clk_ram),
		.rst(arb_rst),
		.sdram_ready(sdram_ready),

		.ramh_addr(MEM_A[19:2]),
		.ramh_din(ramh_din),
		.ramh_wr(ramh_wr),
		.ramh_rd(~RAMH_CS_N & ~MEM_RD_N),
		.ramh_burst(RAMH_BURST),
		.ramh_rfs(RAMH_RFS),
		.rhc_cfg(dbg_en[15:13]),
		.ramh_dout(ramh_do),
		.ramh_busy(ramh_busy),

		.raml_addr(raml_addr),
		.raml_din(MEM_DO[15:0]),
		.raml_wr({2{~SRAM_CS_N | ~RAML_CS_N}} & ~MEM_DQM_N[1:0]),
		.raml_rd((~ROM_CS_N | ~SRAM_CS_N | ~RAML_CS_N) & ~MEM_RD_N),
		.raml_dout(raml_do),
		.raml_busy(raml_busy),

		.vdp1vram_addr(VDP1_VRAM_A),
		.vdp1vram_din(VDP1_VRAM_D),
		.vdp1vram_wr(VDP1_VRAM_WE),
		.vdp1vram_rd(VDP1_VRAM_RD),
		.vdp1vram_blen(VDP1_VRAM_BLEN),
		.vdp1vram_bdir(VDP1_VRAM_BDIR),
		.vdp1vram_pfa(VDP1_VRAM_PFA),
		.vdp1vram_pft(VDP1_VRAM_PFT),
		.vdp1vram_dout(vdp1vram_do),
		.vdp1vram_busy(vdp1vram_busy),

		.cdram_addr(CD_RAM_A),
		.cdram_din(CD_RAM_D),
		.cdram_wr(CD_RAM_WE & {2{CD_RAM_CS}}),
		.cdram_rd(CD_RAM_RD & CD_RAM_CS),
		.cdram_dout(cdram_do),
		.cdram_busy(cdram_busy),

		.ring_rd(ring_rd),
		.ring_addr(cdd_rd_addr),
		.ring_dout(ring_dout),
		.ring_busy(ring_busy),

		.cart_addr(cart_mapped_addr),
		.cart_din(CART_MEM_D),
		.cart_wr(CART_MEM_WE & {2{!cart_unmapped}}),
		.cart_rd(CART_MEM_RD && !cart_unmapped),
		.cart_dout(cart_do),
		.cart_busy(cart_busy),

		.host_req(hp_req), .host_boost(boost_sync[1]), .host_vdp(hp_vdp),
		.host_we(hp_we),
		.host_addr(hp_addr),
		.host_wdata(hp_wdata),
		.host_be(2'b11),
		.host_rdata(hp_rdata),
		.host_rdata_n(hp_rdata_n),
		.host_ack(hp_ack),

		.g_req(g_req), .g_we(g_we), .g_addr(g_addr), .g_wdata(g_wdata), .g_be(g_be),
		.g_burst2(g_burst2), .g_ack(g_ack), .g_rdata(g_rdata), .g_rvalid(g_rvalid),
		.g_long(g_long), .g_rlong(g_rlong), .g_alng(g_alng), .long_en(~fix_off[12]),   // R_FIX [12] = 1: no long reads

		.gb_diag(gb_arb),.rh_write_lost(rh_write_lost),.rh_write_noedge(rh_write_noedge),
		.dbg_tag_err(dbg_tag_err)
	);

	assign MEM_DI        = !RAMH_CS_N ? ramh_do : {16'h0000, raml_do};
	assign MEM_WAIT_N    = !RAMH_CS_N ? ~ramh_busy : ~raml_busy;
	assign VDP1_VRAM_Q   = vdp1vram_do;
	assign VDP1_VRAM_RDY = ~vdp1vram_busy;
	assign CD_RAM_Q      = cdram_do;
	assign CD_RAM_RDY    = ~cdram_busy;
	assign CART_MEM_Q    = cart_unmapped ? 16'hffff : cart_do;
	assign CART_MEM_RDY  = cart_unmapped || ~cart_busy;

	// ================================================================ VDP1 framebuffers (SRAM)
	wire dbg_eq_ovf, dbg_dq_ovf, dbg_disp_miss;
	saturn_sram_fb sram_fb (
		.clk_sys(clk_core), .clk_free(clk_sys), .core_ce(core_ce),
		.clk_mem(clk_ram),
		.rst(rst_sys),
		.DCE_R(DCE_R),
		.VTIM_N(1'b1),                     // display slot always reserved (safe; see spec 1.5)
		.FB_SEL(VDP1_FB_SEL),
		.FB_SHOW(VDP1_FB_SHOW),
		.FB0_A(VDP1_FB0_A), .FB0_D(VDP1_FB0_D), .FB0_WE(VDP1_FB0_WE), .FB0_RD(VDP1_FB0_RD), .FB0_Q(VDP1_FB0_Q),
		.FB1_A(VDP1_FB1_A), .FB1_D(VDP1_FB1_D), .FB1_WE(VDP1_FB1_WE), .FB1_RD(VDP1_FB1_RD), .FB1_Q(VDP1_FB1_Q),
		.FB_RDY(VDP1_FB_RDY),
		.FB_DRAW_RDY(VDP1_FB_DRAW_RDY),
		.FB_DRAW_RVALID(VDP1_FB_DRAW_RVALID),
		.sram_ceN(sram_ce_n),
		.sram_weN(sram_we_n),
		.sram_oeN(sram_oe_n),
		.sram_writeMaskN(sram_mask_n),
		.sram_address(sram_a),
		.sram_dataIn(sram_dq_in),
		.sram_dataOut(sram_dq_out),
		.sram_dataDir(sram_dq_dir),
		.dbg_eq_ovf(dbg_eq_ovf),
		.dbg_dq_ovf(dbg_dq_ovf),
		.dbg_disp_miss(dbg_disp_miss),
		.dbg_cnt(fb_cnt)
	);

	// ================================================================ CD drive + sector ring
	wire [1023:0] ring_diag;
    wire [511:0] drive_diag;
    wire [127:0] cd_log_entry;
    wire cd_log_event, fill_sample;
    reg [15:0] time_ms=0,time_subms=0;
    always @(posedge clk_sys) begin
        if(time_subms==16'd57291) begin time_subms<=0;time_ms<=time_ms+1'b1;end
        else time_subms<=time_subms+1'b1;
        if(reset) begin time_ms<=0;time_subms<=0;end
    end
    wire        disc_ready, cdd_mount_fail;
	wire ring_raw_ok, ring_iso_ok, ring_fmt_iso, fmt_set, fmt_iso_i, hdr_sega, prefetch_busy;
	wire        ring_mount, ring_mounted, ring_fail, ring_seek, ring_pop, ring_head_valid;
	wire [23:0] ring_sectors, ring_seek_lba, ring_head_lba;
	wire [17:0] ring_head_base;
	wire [15:0] ring_err_cnt, cdd_stat_wait;
	wire [31:0] cdd_stat_sectors;
	wire [31:0] ring_cmd [6];
	wire        cdd_rd_req;
	reg         cdd_rd_ack = 0;
	reg  [15:0] cdd_rd_data = '0;

	gb_saturn_cdd cdd (
		.CLK(clk_core),
		.RST_N(~reset),
		.CORE_RST_N(~rst_sys),
		.CDD_CE(CDD_2X_CE),
		.CD_CDATA(CD_CDATA),
		.CD_HDATA(CD_HDATA),
		.CD_COMCLK(CD_COMCLK),
		.CD_COMREQ_N(CD_COMREQ_N),
		.CD_COMSYNC_N(CD_COMSYNC_N),
		.CD_DATA(CD_DATA),
		.CD_CK(CD_CK),
		.CD_AUDIO(CD_AUDIO),
		.disc_insert(cmd_disc_insert),
		.toc_clk(clk_sys),
		.toc_we(toc_we | cue_we),
		.toc_wa(cue_we ? cue_wa : toc_wa),
		.toc_wd(cue_we ? cue_wd : host_wdata),
		.toc_ok(toc_ok | cue_ok),
		.hack_noseek(ctl_noseek),
		.disc_ready(disc_ready),
		.mount_fail(cdd_mount_fail),
		.game_id(game_id),
		.area_symbol(area_symbol),
		.ring_mount(ring_mount),
		.ring_mounted(ring_mounted),
        .ring_raw_ok(ring_raw_ok), .ring_iso_ok(ring_iso_ok),
        .fmt_set(fmt_set), .fmt_iso_i(fmt_iso_i), .hdr_sega(hdr_sega),
		.ring_fail(ring_fail),
		.ring_sectors(ring_sectors),
		.ring_seek(ring_seek),
		.ring_seek_lba(ring_seek_lba),
		.ring_pop(ring_pop),
		.ring_head_lba(ring_head_lba),
		.ring_head_valid(ring_head_valid),
		.ring_head_base(ring_head_base),
		.rd_req(cdd_rd_req),
		.rd_addr(cdd_rd_addr),
		.rd_data(cdd_rd_data),
		.rd_ack(cdd_rd_ack),
		.fill_sample(fill_sample), .diag(drive_diag), .log_event(cd_log_event), .log_entry(cd_log_entry),
        .stat_wait(cdd_stat_wait),
		.stat_sectors(cdd_stat_sectors)
	);

	gb_cue_toc cue_toc (
		.clk(clk_sys), .rst(reset),
		.start(cue_start), .stb(cue_stb), .data(host_wdata), .rdy(cue_rdy), .stop(cue_stop),
		.fin(cue_fin), .sectors(ring_sectors),
		.valid(cue_valid), .ok(cue_ok),
		.toc_we(cue_we), .toc_wa(cue_wa), .toc_wd(cue_wd)
	);

	gb_cd_ring #(.RING_HOST_ADDR(32'h1050_0000), .FILE_ID(32'd0)) ring (
		.clk(clk_core),
		.rst(reset),
		.mount(ring_mount),
        .fmt_set(fmt_set), .fmt_iso_i(fmt_iso_i), .fmt_iso(ring_fmt_iso),
        .raw_ok(ring_raw_ok), .iso_ok(ring_iso_ok), .prefetch_busy(prefetch_busy),
		.mounted(ring_mounted),
		.mount_fail(ring_fail),
		.sectors(ring_sectors),
		.seek(ring_seek),
		.seek_lba(ring_seek_lba),
		.pop(ring_pop),
		.head_lba(ring_head_lba),
		.head_valid(ring_head_valid),
		.head_base(ring_head_base),
		.core_cmd_words(ring_cmd),
		.core_req(ring_req),
		.core_done(core_cmd_done && !probe_owner),
		.core_error(core_cmd_error && !probe_owner),
		.core_res(core_res),
		.time_ms(time_ms), .fill_sample(fill_sample), .err_cnt(ring_err_cnt), .diag(ring_diag)
	);

	// cdd rd_req/rd_ack  <->  arbiter ring_rd (rising edge) / ring_busy (level).
	// ring_rd rises at a clk_sys edge; the arbiter sees the edge half a clk_sys
	// cycle later, so ring_busy / ring_dout are meaningful from the next edge on
	// (one more cycle of margin is spent in state 1).
	reg [1:0] rr_st = '0;
	always @(posedge clk_core) begin
		cdd_rd_ack <= 0;
		if (reset) begin rr_st <= 2'd0; ring_rd <= 0; end
		else case (rr_st)
			2'd0: if (cdd_rd_req && !cdd_rd_ack) begin ring_rd <= 1; rr_st <= 2'd1; end
			2'd1: rr_st <= 2'd2;
			2'd2: if (!ring_busy) begin
				cdd_rd_data <= ring_dout; cdd_rd_ack <= 1; ring_rd <= 0; rr_st <= 2'd3;
			end
			default: rr_st <= 2'd0;
		endcase
	end

	// ================================================================ host: registers + SDRAM bridge
	wire bk_change = (~SRAM_CS_N & ~MEM_DQM_N[0]) | (CART_MEM_WE[0] & (ctl_cart == 3'd5));
	reg  bk_change_d = 0;

	wire [31:0] status = {7'd0, boot_error, area_code, PAL, INTERLACE, VRES, HRES,
	                      dbg_disp_miss, dbg_dq_ovf, dbg_eq_ovf, dbg_tag_err, scsp_overrun, ref_overdue,
	                      SMPC_DOTSEL, rst_sys, sram_dirty, ring_fail, ring_mounted,
	                      cdd_mount_fail, disc_ready, sdram_ready};

	wire [9:0] reg_idx = host_address[11:2];
	reg [31:0] reg_q;
	always_comb begin
		case (reg_idx)
			R_ID:      reg_q = CORE_ID;
			R_CTRL:    reg_q = {12'd0, ctrl};
			R_STATUS:  reg_q = status;
			R_RTC0:    reg_q = rtc_lo;
			R_RTC1:    reg_q = rtc_hi;
			R_RTC2:    reg_q = {31'd0, rtc_x};
			R_PAD:     reg_q = {19'd0, pad_ovr};
			R_DBG:     reg_q = {16'd0, dbg_en};
			R_PSH:     reg_q = {23'd0, ps_busy, ps_cur};
			R_FILM:    reg_q = {15'd0, gb_film, film_skips};
			R_FIX:     reg_q = {16'd0, fix_off};
			R_V1L:     reg_q = gb_v1l;
			R_CRT:     reg_q = {24'd0, crt_cfg};
			R_RSEC:    reg_q = {cue_ok, cue_valid, cue_loading, 5'd0, ring_sectors};   // GB-282: the cue sheet's state
			R_CDST:    reg_q = {cdd_stat_wait, ring_err_cnt};
			R_CDSEC:   reg_q = cdd_stat_sectors;
			R_V1X0:    reg_q = gb_v1x[ 31:  0];   // rev2 r2.14: {late changes, late erases} carried out
			R_V1X1:    reg_q = gb_v1x[ 63: 32];   // {late and left to wait, waiting requests lost to the next one}
			R_V1X2:    reg_q = gb_v1x[ 95: 64];   // {late changes with rows of an erased buffer shown, changes while a drawing ran}
			R_V1X3:    reg_q = gb_v1x[127: 96];   // {shown fields without a request, late requests r2.13 would have left}
			R_V1X4:    reg_q = gb_v1x[159:128];   // {early changes taken back, fields begun with an erased buffer, early-written requests, habit count}
			R_V1X6:    reg_q = gb_v1x[223:192];   // rev2 r2.15: {drawing starts that found a drawing running, hand starts (14 bits), start-wait habit (2 bits)}
			R_V1X5:    reg_q = gb_v1x[191:160];   // {late erases after line 90, requests that speak against the habit, latest line of a late change with erased rows, latest line of a late request}
			R_GID0:    reg_q = game_id[127:96];
			R_GID1:    reg_q = game_id[95:64];
			R_GID2:    reg_q = game_id[63:32];
			R_GID3:    reg_q = game_id[31:0];
			R_AREA:    reg_q = {24'd0, area_symbol};
			10'h030:   reg_q = vcp_q[0];
			10'h031:   reg_q = vcp_q[1];
			10'h032:   reg_q = vcp_q[2];
			10'h033:   reg_q = vcp_q[3];
			10'h034:   reg_q = vcp_q[4];
			10'h035:   reg_q = vcp_q[5];
			10'h036:   reg_q = vcp_q[6];
			10'h037:   reg_q = vcp_q[7];
			10'h038:   reg_q = vcp_q[8];
			10'h039:   reg_q = vcp_q[9];
			10'h03A:   reg_q = vcp_q[10];
			10'h03B:   reg_q = vcp_q[11];
			10'h03C:   reg_q = vcp_q[12];
			10'h03D:   reg_q = vcp_q[13];
			10'h03E:   reg_q = vcp_q[14];
			10'h03F:   reg_q = vcp_q[15];
			10'h040:   reg_q = {dbg_idle_vbl, dbg_ep_vbl};
			10'h041:   reg_q = {12'd0, dbg_ep_act};
			10'h042:   reg_q = {12'd0, dbg_idle_act};
			default:   reg_q = 32'd0;
		endcase
	end

	wire sel_host_cmd = (host_address[31:4] == (32'hF000_0000 >> 4));
	wire sel_core_cmd = (host_address[31:5] == (32'hF000_1000 >> 5));
	// GB-239: 0x2000..0x200F is the trace configuration window (saturn_trace cfg_write). The register index is
	// host_address[11:2], so without this exclusion a write there also hit R_ID..R_CMD (0x2004 = R_CTRL).
	wire sel_tcfg = host_address >= 32'h2000 && host_address < 32'h2010;
	wire sel_reg = (host_address[31:28] == 4'h0) && !sel_tcfg;
	wire sel_mem = (host_address[31:28] == 4'h1);
	wire sel_toc = host_address >= TOC_HOST_ADDR && host_address < TOC_HOST_ADDR + 32'h800;
	wire [31:0] toc_off = host_address - TOC_HOST_ADDR;
	wire [8:0]  toc_wa  = toc_off[10:2];
	wire h_le    = (host_address[23:19] == 5'b01010);            // CD ring: {b1,b0}
	wire [15:0] h_wd0 = h_le ? host_wdata[15:0]  : {host_wdata[ 7: 0], host_wdata[15: 8]};
	wire [15:0] h_wd1 = h_le ? host_wdata[31:16] : {host_wdata[23:16], host_wdata[31:24]};

	localparam [1:0] H_IDLE = 2'd0, H_REQ = 2'd1, H_DROP = 2'd2, H_DIAG = 2'd3;
	reg [ 1:0] hst = H_IDLE;
    reg dump_loading = 0;
    wire sel_trace = host_address >= 32'h4000 && host_address < 32'h9000;
    wire [31:0] trace_q;
    reg [1:0] diag_sel = 0;
    // GB-227: sound capture, 16 header words and 4096 entries of two words at 0x9000.
    wire sel_snd = host_address >= 32'h9000 && host_address < 32'h11040;
    wire [31:0] snd_q;
    reg snd_rearm_tgl = 0;   // a toggle: the core clock may swallow the edge of a pulse
    always @(posedge clk_sys)
        if (hst==H_IDLE && host_enable && host_write && host_address==32'h2000 && host_wdata[0] && !dump_loading)
            snd_rearm_tgl <= ~snd_rearm_tgl;
    generate if (SNDCAP) begin : g_sndcap
    saturn_sndcap sound_capture (
        .clk(clk_core), .reset(reset), .run(ctl_run && !rst_sys), .rearm_tgl(snd_rearm_tgl),
        .wd(gb_scsp), .smp_tgl(snd_tgl), .l(audio_l), .r(audio_r), .mode(dbg_en[12:11]), .vw(gb_vdp2w),
        .vbl(~VBL_N), .v1f(gb_vdp1f), .spc(gb_spc), .spr(gb_spr), .fbc(fb_cnt),
        .rclk(clk_sys), .read_index(14'((host_address-32'h9000)>>2)), .read_data(snd_q)
    );
    end else begin : g_nosndcap
        assign snd_q = 32'd0;
    end endgenerate
    // GB-248: the CPU trace recorder (saturn_trace, two block RAM tiles) is out: its tiles hold the RAM-H cache.
    // The 0x2000 window still re-arms the capture buffer; the 0x4000 window reads zero.
    assign trace_q = 32'd0;
	reg        h_second = 0, h_le_r = 0;
	wire       toc_we = hst == H_IDLE && host_enable && !host_done && host_write && sel_toc && !dump_loading;
	reg [15:0] h_w1 = '0;

	always @(posedge clk_sys) begin
		host_done       <= 0;
		if (core_ce) cmd_disc_insert <= 0;
		// GB-282: the image is mounted, its size is known: finish the table made from the cue sheet,
		// unless the firmware gave one
		cue_start <= 0; cue_stop <= 0; cue_stb <= 0; cue_fin <= 0;
		ring_mounted_d <= ring_mounted;
		if (ring_mounted && !ring_mounted_d && cue_valid && !toc_ok) cue_fin <= 1;

		bk_change_d <= bk_change;
		if (bk_change && !bk_change_d) sram_dirty <= 1;

		if (reset) begin
			hst <= H_IDLE; hp_req <= 0; h_second <= 0;
			ctrl <= 20'h47748;                                    // region auto, time_set, core held
			crt_cfg <= 8'h36;                                     // 4:3, bilinear, MG mask 25%, scanlines 75%
			rtc_lo <= '0; rtc_hi <= '0; rtc_x <= 0;
			pad_ovr <= '0; dbg_en <= 16'h07FF; fix_off <= 16'd0;
			core_res[0] <= '0; core_res[1] <= '0; core_res[2] <= '0;
			sram_dirty <= 0;
			for (integer i=0; i<4; i=i+1) host_cmd[i] <= 0;
			host_cmd_done <= 0; host_cmd_error <= 0; halt_wait <= 0;
			setup_complete <= 0; bios_loaded <= 0; bios_writing <= 0; bios_bytes <= 0;
			dump_loading <= 0;
			focused <= 0; boot_state <= B_IDLE; boot_wanted <= 0; toc_ok <= 0; swap_req <= 0;
			boot_mounted <= 0; boot_error <= 0; fw_silent <= 0; probe_has_disc <= 0; boot_timer <= 0;
			cue_loading <= 0; cue_taken <= 0;
		end else begin
			// CORE_RUN is acknowledged immediately: the firmware services commandCore
			// only after run_core_command returns (10 ms notification timeout).
			// GetStatus remains HALT while the asynchronous mount holds run low.
			case (boot_state)
				B_PROBE: begin
					boot_timer <= boot_timer + 1'b1;
					if (core_cmd_done || core_cmd_error) begin
						probe_has_disc <= !core_cmd_error && core_res[0] == 0;
						boot_error <= core_res[0] != 0 && core_res[0] != 1;
						boot_state <= B_CLEAR;
					end else if (boot_timer[PROBE_TIMEOUT_BIT]) begin
                        boot_error <= 1; probe_has_disc <= 0; fw_silent <= 1; boot_state <= B_CLEAR;
					end
				end
				B_CLEAR: if (!core_cmd_done && !core_cmd_error) begin
					boot_state <= B_IDLE;
						if (boot_wanted) begin
							if (probe_has_disc) begin
								toc_ok <= 0; boot_state <= B_TOC; boot_timer <= 0;
							end else begin
								ctrl[0] <= 1; boot_mounted <= 1;
							end
						end
					end
					B_TOC: begin
						boot_timer <= boot_timer + 1'b1;
						if (core_cmd_done || core_cmd_error) begin
							toc_ok <= core_cmd_done && !core_cmd_error && core_res[0] == 0;
							boot_state <= B_TOCCLR;
						end else if (boot_timer[PROBE_TIMEOUT_BIT]) boot_state <= B_TOCCLR;
					end
					B_TOCCLR: if (!core_cmd_done && !core_cmd_error) begin
						cmd_disc_insert <= 1; boot_state <= B_MOUNT; boot_timer <= 0;
					end
					B_SWAP: if (!ring_req && !core_cmd_done && !core_cmd_error) begin
						cue_start <= 1;                              // the sheet was the old disc's
						toc_ok <= 0; boot_state <= B_TOC; boot_timer <= 0;
					end
					B_IDLE: if (swap_req) begin
						swap_req <= 0;
						if (boot_mounted) boot_state <= B_SWAP;
					end
				B_MOUNT: begin
					boot_timer <= boot_timer + 1'b1;
					if (disc_ready || cdd_mount_fail || &boot_timer) begin
						boot_error <= !disc_ready; boot_state <= B_IDLE; boot_mounted <= 1;
						ctrl[0] <= boot_wanted;
					end
				end
				default: ;
			endcase

			if (!host_cmd_request) begin host_cmd_done <= 0; host_cmd_error <= 0; end
			else if (halt_wait != 0) begin
				halt_wait <= halt_wait - 1'b1;
				if (halt_wait == 1) host_cmd_done <= 1;
			end else if (!host_cmd_done && !host_cmd_error) begin
				host_cmd_done <= 1;
				case (host_cmd[0][15:0])
					16'h0000: host_cmd[0] <= !sdram_ready ? 1 : !setup_complete ? 2 : ctrl[0] ? 4 : 3;
					16'h0102: begin
						if (bios_loaded) setup_complete <= 1;
						else begin host_cmd_done <= 0; host_cmd_error <= 1; end
					end
					16'h0100: begin
						if (!setup_complete || !bios_loaded) begin host_cmd_done <= 0; host_cmd_error <= 1; end
						else if (boot_state == B_IDLE) begin
							boot_wanted <= 1;
							if (boot_mounted) ctrl[0] <= 1;
							else begin boot_state <= B_PROBE; boot_timer <= 0; end
						end
					end
					16'h0101: begin
						ctrl[0] <= 0; boot_wanted <= 0;
						halt_wait <= 16; host_cmd_done <= 0;
					end
					16'h0200: focused <= host_cmd[1][0];
					16'h0300: begin
						// file 0 (the disc) may change while the core runs
						if (host_cmd[1] == 0) ;
						else if (ctrl[0] || boot_state != B_IDLE) begin host_cmd_done <= 0; host_cmd_error <= 1; end
						else if (host_cmd[1] >= 5 && host_cmd[1] <= 9) dump_loading <= 1;
						else if (host_cmd[1] == CUE_FILE_ID) begin cue_loading <= 1; cue_start <= 1; end
						else if (host_cmd[1] == 1) begin
							bios_loaded <= 0; bios_writing <= 1; bios_bytes <= 0; setup_complete <= 0;
						end
					end
					16'h0301: if (host_cmd[1] == 0) swap_req <= 1;   // new disc: table of contents, tray, mount
					else if (host_cmd[1] >= 5 && host_cmd[1] <= 9) dump_loading <= 0;
					else if (host_cmd[1] == CUE_FILE_ID) begin cue_loading <= 0; cue_stop <= cue_loading; end
                    else if (host_cmd[1] == 1) begin
						bios_writing <= 0;
						bios_loaded <= bios_writing && bios_bytes == 20'h80000 && host_cmd[2] == 32'h80000;
						if (!bios_writing || bios_bytes != 20'h80000 || host_cmd[2] != 32'h80000) begin
							host_cmd_done <= 0; host_cmd_error <= 1;
						end
					end
					16'h0302: begin
						// Also halt on shutdown persistence: prepare_for_power_off does
						// not send CORE_HALT. No live-save claim based on EN/save_hold.
						ctrl[0] <= 0; boot_wanted <= 0;
						host_cmd[0] <= host_cmd[1] == 2 ? 32'h10000 : host_cmd[1] == 3 ? 32'd4096 :
                            // GB-307: the backup cartridge's megabyte is saved whatever cartridge is chosen
                            // (Jeremy O'Brien's fix). With size 0 the official firmware left an empty
                            // cartridge.sav and refused it at the next start (exact_size).
                            host_cmd[1] == 4 ? 32'h100000 :
                            host_cmd[1] == 5 ? 32'h100000 : host_cmd[1] == 6 ? 32'h80000 :
                            host_cmd[1] == 7 ? 32'h5000 :
                            host_cmd[1] == 8 ? 32'h8040 : host_cmd[1] == 9 ? 32'h80000 : 0;   // GB-227 dumps
						halt_wait <= 16; host_cmd_done <= 0;
					end
					16'h0303: ;
					default: begin host_cmd_done <= 0; host_cmd_error <= 1; end
				endcase
			end

			case (hst)
				H_IDLE: if (host_enable && !host_done) begin
					if (host_write && cue_loading && !sel_host_cmd && !sel_core_cmd) begin
						// GB-282: four bytes of the cue sheet, wherever the firmware writes them; the next
						// word waits until the reader has taken these
						if (!cue_taken) begin cue_stb <= 1; cue_taken <= 1; end
						else if (cue_rdy && !cue_stb) begin host_done <= 1; cue_taken <= 0; end
					end else if (host_write && ((dump_loading && !sel_host_cmd && !sel_core_cmd) || sel_trace || sel_snd || (sel_mem && host_address[24]))) begin
                        // Ignore old dump payloads, but keep FILE_WRITE_END command words writable.
                        host_done <= 1;
                    end else if (sel_diag || sel_trace || sel_snd) begin
                        diag_sel <= sel_snd ? 2'd2 : sel_trace ? 2'd1 : 2'd0;
                        hst <= H_DIAG;
                    end else if (sel_mem) begin
						hp_we    <= host_write;
						// GB-232: VRAM word R = byte address / 2: bank = R[17], row = R[16:8], column = R[7:0]
						hp_addr  <= host_address[24] ? {host_address[18], 4'b0000, host_address[17:9], 1'b0, host_address[8:2], 1'b0}
						                             : {host_address[23:2], 1'b0};
						hp_vdp   <= host_address[24];
						hp_wdata <= h_wd0;
						h_w1     <= h_wd1;
						h_le_r   <= h_le;
						h_second <= 0;
						hp_req   <= 1;
						hst      <= H_REQ;
					end else begin
						host_done  <= 1;
						host_rdata <= sel_host_cmd ? host_cmd[host_address[3:2]] :
						              sel_core_cmd && host_address[4:2] < 6 ?
						              (probe_owner ? probe_word[host_address[4:2]] : ring_cmd[host_address[4:2]]) :
						              sel_reg ? reg_q : 32'd0;
						if (sel_host_cmd && host_write) host_cmd[host_address[3:2]] <= host_wdata;
						if (sel_core_cmd && host_write && host_address[4:2] < 3)
							core_res[host_address[3:2]] <= host_wdata;
						if (sel_reg && host_write) begin
							case (reg_idx)
								R_CTRL: begin
									// Generic setting RMW must preserve lifecycle ownership of run.
									ctrl <= {host_wdata[19:1], ctrl[0]};
								end
								R_CMD: begin
									if (host_wdata[0]) begin                 // new disc; before the first mount: no table
										if (boot_mounted) swap_req <= 1; else cmd_disc_insert <= 1;
									end
									if (host_wdata[1]) sram_dirty <= 0;
								end
								R_RTC0: rtc_lo  <= host_wdata;
								R_RTC1: rtc_hi  <= host_wdata;
								R_RTC2: rtc_x   <= host_wdata[0];
								R_PAD:  pad_ovr <= host_wdata[12:0];
								R_DBG:  dbg_en  <= host_wdata[15:0];
								R_PSH:  ps_tgt  <= host_wdata[7:0];
								R_FIX:  fix_off <= host_wdata[15:0];
								R_CRT:  crt_cfg <= host_wdata[7:0];
								default: ;
							endcase
						end
					end
				end

				H_DIAG: begin host_done <= 1; host_rdata <= diag_sel[1] ? snd_q : diag_sel[0] ? trace_q : gb_diag_q; hst <= H_IDLE; end

                H_REQ: if (hp_ack) begin                         // 4-phase: drop req, wait for !ack
					hp_req <= 0;
					if (!hp_we)
						host_rdata <= h_le_r ? {hp_rdata_n, hp_rdata}
						                     : {hp_rdata_n[7:0], hp_rdata_n[15:8], hp_rdata[7:0], hp_rdata[15:8]};
					hst <= H_DROP;
				end

				H_DROP: if (!hp_ack) begin
					if (hp_we && !h_second) begin                // second 16-bit word of the long
						h_second   <= 1;
						hp_addr[1] <= 1'b1;
						hp_wdata   <= h_w1;
						hp_req     <= 1;
						hst        <= H_REQ;
					end else begin
						if (hp_we && bios_writing && hp_addr == ((24'h300000 + bios_bytes) >> 1) + 1)
							bios_bytes <= bios_bytes + 4;
						host_done <= 1;
						hst       <= H_IDLE;
					end
				end

				default: hst <= H_IDLE;
			endcase
		end
	end

	// ================================================================ video capture
    wire hbl=~HBL_N, vbl=~VBL_N;
    wire capture_de;
    assign video_de=capture_de && core_tick;
    wire [15:0] video_bad_line, video_bad_frame;
    wire [127:0] video_frames;
    saturn_video #(.W(VID_W),.H(VID_H)) capture(
        .clk(clk_core),.reset(reset),.dot(DCLK),.hbl(hbl),.vbl(vbl),
        .pal(PAL),.interlace(INTERLACE),.field(FIELD),.onefield(ctrl[16]),
        .film(gb_film & ~dbg_en[11]),.skips(film_skips),   // R_DBG bit 11 = 1: no frame is left out
        .hres(HRES),.vres(VRES),.rgb({R,G,B}),.pixel({video_r,video_g,video_b}),
        .de(capture_de),.hblank(video_hblank),.vblank(video_vblank),.mode(video_mode),
        .bad_line(video_bad_line),.bad_frame(video_bad_frame),.frames(video_frames));
    assign video_filter=ctrl[15:14];
    assign video_crt=crt_cfg;
    assign film_show=~video_vblank;

	// ================================================================ unused
	wire _unused = &{1'b0, VDP1_FB_MODE3, VDP2_RB_D, VDP2_RA0_A[18], VDP2_RB0_A[18], CD_DATA[17:16],
	                 CD_DEMP, SMPC_PDR2O, SMPC_DDR2, HS_N, VS_N, FIELD, DCE_F,
	                 MEM_A[24:20], MEM_A[0], MEM_DQM_N[3:2], host_address[27:24], host_address[1:0]};

// GB-194 PASSIVE DIAGNOSTICS. No writes to this window have any effect.
wire sel_diag = host_address >= 32'h400 && host_address < 32'h1400;
wire [31:0] gb_diag_q;
reg [31:0] gb_status;
reg gb_wait,gb_ce,gb_hbl,gb_vbl,gb_dce,gb_de;
reg [23:0] gb_rgb;
reg [31:0] gb_sound;
always @(posedge clk_sys) begin
    gb_status <= {diag_pll_locked,6'd0,status[24:0]};
    gb_wait<=MEM_WAIT_N;gb_ce<=SMPC_CE && core_tick;
    gb_hbl<=HBL_N;gb_vbl<=VBL_N;gb_dce<=DCE_R && core_tick;
    gb_de<=video_de && core_tick;gb_rgb<={video_r,video_g,video_b};gb_sound<={SOUND_L,SOUND_R};
end
// GB-227: word 0 = ctrl, word 6 = core ticks, words 7..10 = swallowed edges per {PAL, DOTSEL}.
// GB-232: word 5 = wraps of the tick counter, 11 = dbg_en, 12 = SDRAM schedule re-syncs off slot 7 (must be 0),
// 13 = SDRAM clock phase steps (GB-234).
reg [31:0] ticks_hi=0;
reg ticks_msb=0;
always @(posedge clk_sys) begin
    ticks_msb<=clock_ticks[31];
    if(ticks_msb && !clock_ticks[31]) ticks_hi<=ticks_hi+1'b1;
    if(reset) ticks_hi<=0;
end
// GB-253 / GB-256: frame cadence of the last 256 game frames (a game frame = from one VDP1 frame buffer change
// to the next, counted in vertical blankings): how many lasted 1, 2, ... 6, 7 or more video frames. No block RAM.
// Diag words 734 / 735 keep the GB-253 layout (2, 3, other); words 722..724 hold the histogram (GB-256: films
// run at other cadences than 2 / 3) and word 721 the SDRAM refresh debt (now, largest).
reg        cd_vbl_o = 0, cd_sel_o = 0;
reg  [2:0] cd_cnt = 3'd0;
reg  [7:0] cd_wp = 8'd0;
(* ram_style = "distributed" *) reg [2:0] cd_ring [256];
initial for (int i = 0; i < 256; i++) cd_ring[i] = 3'd0;      // 0 = empty
reg  [8:0] cd_n [1:7];                                         // cd_n[7] = 7 or more
initial for (int i = 1; i < 8; i++) cd_n[i] = 9'd0;
wire       cd_vs  = ~VBL_N & ~cd_vbl_o;
wire [2:0] cd_new = (cd_cnt == 3'd0) ? 3'd1 : cd_cnt;
wire [2:0] cd_old = cd_ring[cd_wp];
always @(posedge clk_core) begin
    cd_vbl_o <= ~VBL_N;
    if (cd_vs) begin
        cd_sel_o <= gb_vdp1f[15];
        if (gb_vdp1f[15] != cd_sel_o) begin
            cd_ring[cd_wp] <= cd_new; cd_wp <= cd_wp + 8'd1; cd_cnt <= 3'd1;
            if (cd_new != cd_old) begin
                cd_n[cd_new] <= cd_n[cd_new] + 9'd1;
                if (cd_old != 3'd0) cd_n[cd_old] <= cd_n[cd_old] - 9'd1;
            end
        end else if (cd_cnt != 3'd7) cd_cnt <= cd_cnt + 3'd1;
    end
end
wire [8:0] cd_n2 = cd_n[2], cd_n3 = cd_n[3];
wire [8:0] cd_no = cd_n[1] + cd_n[4] + cd_n[5] + cd_n[6] + cd_n[7];   // at most 256 in all
wire [127:0] gb256_diag = {{5'd0, cd_n[3], cd_n[2], cd_n[1]}, {5'd0, cd_n[6], cd_n[5], cd_n[4]},
                           {16'hCAD2, 7'd0, cd_n[7]}, {4'd0, dbg_ref_max, 4'd0, dbg_ref_debt}};
wire [511:0] platform_diag={{16'hCADE,7'd0,cd_no,7'd0,cd_n3,7'd0,cd_n2},{23'd0,ps_busy,ps_cur},{16'd0,sdram_sync_late},{16'd0,dbg_en},clock_gaps,clock_ticks,ticks_hi,gb256_diag,12'd0,ctrl};
// GB-205: registered sound RAM write strobe/address for the driver-area probe.
reg gb_snd_we=0;
reg [18:1] gb_snd_addr=0;
always @(posedge clk_core) begin
    gb_snd_we<=|SCSP_RAM_WE && SCSP_RAM_CS;
    gb_snd_addr<=SCSP_RAM_A;
end
// GB-206: CD RAM busy-run probe (clk_sys cycles). A run above ~5.7 us loses a CD word
// (SH7034 DMAC ignores DREQ0 while the previous request awaits DACK).
reg cdr_busy_r=0;
reg [15:0] cdr_run=0, cdr_run_max=0;
reg [31:0] cdr_long_runs=0;
always @(posedge clk_core) begin
    cdr_busy_r<=cdram_busy;
    if(cdr_busy_r) begin
        if(~&cdr_run) cdr_run<=cdr_run+16'd1;
        if(cdr_run==16'd256) cdr_long_runs<=cdr_long_runs+1'b1;
    end else cdr_run<=0;
    if(cdr_run>cdr_run_max) cdr_run_max<=cdr_run;
    if(reset || rst_sys) begin cdr_run_max<=0;cdr_long_runs<=0; end
end
generate if (DIAG) begin : g_diag
saturn_diag #(.CORE_ID(CORE_ID),.SNAP0_MS(DIAG_SNAP0_MS),.SNAP1_MS(DIAG_SNAP1_MS),.SNAP2_MS(DIAG_SNAP2_MS)) diag(
    .memory_probes({rh_write_noedge,rh_write_lost,scsp_latency_max,scsp_rd_late}),
    .ctrl_write(hst==H_IDLE && host_enable && sel_reg && host_write && reg_idx==R_CTRL),
    .ctrl_wdata(host_wdata),
    .cd_diag(ring_diag),.drive_diag(drive_diag),.platform_diag(platform_diag),
    .mode_frames(video_frames),.cd_log_entry(cd_log_entry),.cd_log_event(cd_log_event && core_tick),
    .clk(clk_sys),.reset(reset),.rst_sys(rst_sys),.run(ctl_run),.freeze(1'b0),
    .msh(gb_msh),.smpc(gb_smpc),.ssh(gb_ssh),.resets(gb_resets),.video_regs(gb_video),.status(gb_status),.arb(gb_arb),
    .mem_wait_n(gb_wait),.smpc_ce(gb_ce),.hbl(gb_hbl),.vbl(gb_vbl),.dce(gb_dce),.de(gb_de),.rgb(gb_rgb),.sound(gb_sound),
    .snd_we(gb_snd_we),.snd_addr(gb_snd_addr),.cdr_probe({cdr_long_runs,16'd0,cdr_run_max}),.cd_loss(gb_cdloss),
    .read_index(10'((host_address-32'h400)>>2)),.read_data(gb_diag_q)
);
saturn_vcprobe vcprobe(.clk(clk_core),.rst(reset || rst_sys),.vbl_n(VBL_N),.mem_wait_n(MEM_WAIT_N),.v1f(gb_vdp1f),.q(vcp_q));
end else begin : g_nodiag
    assign gb_diag_q = 32'd0;
    for (genvar gi = 0; gi < 16; gi++) begin : g_vcp0 assign vcp_q[gi] = 32'd0; end
end endgenerate
endmodule

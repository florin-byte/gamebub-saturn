// Saturn CD drive for Game Bub: raw image with a table of contents from the
// firmware (DiscGetToc: data and CD-DA tracks) or, without one, a single data track.
// Replaces HPS2CDD (Saturn_MiSTer rtl/hps2cdd.sv) and the drive logic of
// Main_MiSTer support/saturn/saturncdd.cpp:
//  * 12-byte status / command link, FIFO and output pacing: from hps2cdd.sv;
//  * CommandExec / Process / Update: same flags, same priority, one pass per
//    status period. The period is 1176 CDD_CE (2x read) or 2352 CDD_CE
//    (everything else), i.e. the HPS's 6.67 / 13.33 ms locked to the data rate;
//  * sectors come from gb_cd_ring; pregap header, EDC and security ring
//    sectors are made here as DataSectorSend / RingDataSend make them.
// Differences from saturncdd.cpp: a READ whose sector has not arrived keeps
// reporting SEEK (0x22); no final_read sector; drive state is reset with the
// core. lba is saturncdd's: FAD - 150, sector 0 of the file is lba 0.
// Table of contents (A2): 32-bit words as the firmware's DiscImage::toc()
// writes them (0: tracks | BCD << 8, 1: lead-out LBA, 2: lead-out BCD, 3: 0,
// 4+4n: first LBA of track n+1, 5+4n: last, 6+4n: index 1, 7+4n: index 1 BCD
// with bit 31 = audio); LBAs are absolute (FAD). A pregap belongs to its
// track with index 0 and a relative time that counts down, as on a disc
// (saturncdd.cpp reports garbage there). Indexes above 1 are not kept.
// SPDX-License-Identifier: GPL-3.0-or-later
module gb_saturn_cdd #(
	parameter bit BYTE_SWAP    = 1'b0,   // CD_DATA = {byte 2k, byte 2k+1} instead of {2k+1, 2k} [N]
	parameter int OPEN_PERIODS = 32      // tray-open statuses after a disc change (13.3 ms each)
) (
	input              CLK,
	input              RST_N,            // host reset (mount logic, FIFO, feeder)
	input              CORE_RST_N,       // ~rst_sys (link, drive state)
	input              CDD_CE,           // CDD_2X_CE: 176.4 kHz

	output reg         CD_CDATA,
	input              CD_HDATA,
	input              CD_COMCLK,
	output reg         CD_COMREQ_N,
	output reg         CD_COMSYNC_N,
	output reg [17:0]  CD_DATA,
	output reg         CD_CK,
	output reg         CD_AUDIO,

	input              disc_insert,      // pulse: file 0 was selected / changed

	// table of contents: write port (host clock) and "DiscGetToc succeeded"
	input              toc_clk,
	input              toc_we,
	input      [ 8:0]  toc_wa,
	input      [31:0]  toc_wd,
	input              toc_ok,
	input              hack_noseek,      // Road Rash: READ without seek time
	output reg         disc_ready,       // mounted, boot header valid
	output reg         mount_fail,
	output reg [127:0] game_id,          // user bytes 0x20..0x2F of sector 0, first byte in [127:120] [N]
	output reg [ 7:0]  area_symbol,      // user byte 0x40

	output reg         ring_mount,
	input ring_raw_ok, ring_iso_ok,
    output reg fmt_set,
    output reg fmt_iso_i,
    output reg hdr_sega,
    output [511:0] diag,
    output fill_sample,
    output reg log_event=0,
    output reg [127:0] log_entry=0,
	input              ring_mounted,
	input              ring_fail,
	input      [23:0]  ring_sectors,
	output             ring_seek,
	output     [23:0]  ring_seek_lba,
	output reg         ring_pop,
	input      [23:0]  ring_head_lba,
	input              ring_head_valid,
	input      [17:0]  ring_head_base,

	// ring read port of the GB-187 arbiter [N]: req held, one ack per word,
	// rd_data = {byte 2k+1, byte 2k}
	output             rd_req,
	output     [17:0]  rd_addr,
	input      [15:0]  rd_data,
	input              rd_ack,

	output reg [15:0]  stat_wait = '0,   // periods spent waiting for a sector
	output reg [31:0]  stat_sectors = '0
);
    assign fill_sample=io_start && read_pend;
    reg [15:0] edc_bad=0,sync_bad=0,msf_bad=0,fifo_empty_play=0,period_no=0;
    reg sector_edc_bad=0,sector_sync_bad=0,sector_msf_bad=0;
    reg [39:0] last_cmd=40'hffffffffff;
    reg [7:0] last_status=8'hff;
    reg [15:0] aud_secs=0,aud_under=0;   // CD-DA sectors sent; periods a CD-DA sector was late
    reg play_aud=0;
    assign diag={184'd0,toc_sum,aud_under,aud_secs,toc_lead,tv,toc_ntr,area_symbol,game_id,ring_sectors,
        2'd0,hdr_sega,fmt_iso_i,ring_iso_ok,ring_raw_ok,mount_fail,disc_ready,
        fifo_empty_play,msf_bad,sync_bad,edc_bad};
    always @(posedge CLK) begin
        log_event<=0;
        if(CDD_CE && fempty && kind==K_READ) fifo_empty_play<=fifo_empty_play+16'd1;
        if(feed_go) begin play_aud<=feed_aud; if(feed_aud) aud_secs<=aud_secs+16'd1; end
        if(io_start) period_no<=period_no+16'd1;
        if(comm_rdy && ({HOST_COMM[0],HOST_COMM[1],HOST_COMM[2],HOST_COMM[3],HOST_COMM[10]}!=last_cmd || stat[0]!=last_status)) begin
            log_event<=1;
            log_entry<={period_no,HOST_COMM[0],HOST_COMM[1],HOST_COMM[2],HOST_COMM[3],HOST_COMM[10],
                stat[0],stat[1],stat[2],stat[3],lba[23:0],cur_audio,cur_trk,disc_ready,mount_fail,
                lid_open,read_toc,seek_pend,read_pend,speed2x,fmt_iso_i};
            last_cmd<={HOST_COMM[0],HOST_COMM[1],HOST_COMM[2],HOST_COMM[3],HOST_COMM[10]};
            last_status<=stat[0];
        end
        if(!RST_N) begin
            fifo_empty_play<=0;period_no<=0;last_cmd<=40'hffffffffff;last_status<=8'hff;
            aud_secs<=0;play_aud<=0;
        end
    end
	// ------------------------------------------------------------------
	// Serial link to the CD block (hps2cdd.sv, second always block)
	// ------------------------------------------------------------------
	reg  [7:0] HOST_COMM [12];
	reg  [7:0] stat [12];
	reg        io_start, io_done, comm_rdy;
	reg  [7:0] HOST_DATA = '0, CDD_DATA = '0;
	always @(posedge CLK) begin
		reg [ 3:0] BYTE_POS;
		reg [ 2:0] BIT_POS;
		reg        COMCLK_OLD;
		reg        NEXT_BYTE;
		reg [10:0] DELAY_CNT;

		if (io_start)  CD_COMREQ_N <= 1;
		if (NEXT_BYTE) CD_COMREQ_N <= 0;

		COMCLK_OLD <= CD_COMCLK;
		io_done <= 0;
		if (!CORE_RST_N || io_start) BIT_POS <= '0;
		else if (!CD_COMCLK && COMCLK_OLD) {CDD_DATA, CD_CDATA} <= {1'b0, CDD_DATA};
		else if (CD_COMCLK && !COMCLK_OLD) begin
			HOST_DATA   <= {CD_HDATA, HOST_DATA[7:1]};
			CD_COMREQ_N <= 1;
			BIT_POS     <= BIT_POS + 3'd1;
			if (BIT_POS == 3'd7) io_done <= 1;
		end

		NEXT_BYTE <= 0;
		comm_rdy  <= 0;
		if (!CORE_RST_N) begin
			BYTE_POS <= '0; DELAY_CNT <= '0;
			CD_COMREQ_N <= 1; CD_COMSYNC_N <= 1;
		end else if (io_start) begin
			CDD_DATA <= stat[0];
			CD_COMSYNC_N <= 0;
			BYTE_POS <= 4'd0;
			DELAY_CNT <= 11'h3FF;
		end else if (io_done) begin
			HOST_COMM[BYTE_POS] <= HOST_DATA;
			CD_COMSYNC_N <= 1;
			BYTE_POS <= BYTE_POS + 4'd1;
			if (BYTE_POS < 4'd11) begin
				CDD_DATA <= stat[BYTE_POS + 4'd1];
				DELAY_CNT <= 11'h3FF;
			end else if (BYTE_POS == 4'd11) begin
				CDD_DATA <= 8'h00;
				DELAY_CNT <= 11'h3FF;
				comm_rdy <= 1;
			end
		end
		if (DELAY_CNT != 0 && CORE_RST_N && !io_start && !io_done) begin
			DELAY_CNT <= DELAY_CNT - 11'd1;
			NEXT_BYTE <= (DELAY_CNT == 11'd1);
		end
	end

	// ------------------------------------------------------------------
	// Sector FIFO (64 x 18: {2x, audio, word}) and output pacing (hps2cdd.sv)
	// ------------------------------------------------------------------
	(* ram_style = "distributed" *) reg [17:0] fmem [0:63];
	reg  [ 6:0] fwp = '0, frp = '0;
	wire        fempty = fwp == frp;
	wire        ffull  = fwp == {~frp[6], frp[5:0]};
	wire [17:0] fq     = fmem[frp[5:0]];
	reg         ce_div = 0;
	always @(posedge CLK) begin
		if (CDD_CE) ce_div <= ~ce_div;
		CD_CK <= 0;
		if (!RST_N || disc_insert) begin
			ce_div <= 0;
			frp <= '0; CD_DATA <= '0; CD_AUDIO <= 0;
		end else if (!fempty && CDD_CE && (fq[17] || ce_div)) begin
			frp      <= frp + 7'd1;
			CD_DATA  <= {2'b00, fq[15:0]};
			CD_AUDIO <= fq[16];
			CD_CK    <= 1;
		end
	end

	// ------------------------------------------------------------------
	// Drive state (saturncdd.cpp members)
	// ------------------------------------------------------------------
	reg signed [24:0] lba, seek_lba;
	reg  [ 5:0] seek_delay;
	reg         lid_open, read_toc, seek_pend, seek_ring, seek_ring2;
	reg         read_pend, pause_pend, stop_pend;
	reg         ring_time;               // seek_ring_time
	reg  [ 7:0] toc_pos;                 // 0..ntr-1: tracks, ntr: A0, ntr+1: A1, ntr+2: A2
	reg         speed2x;
	reg         cmd_new;
	reg  [ 7:0] open_cnt;

	// ---- table of contents ----
	(* ram_style = "block" *) reg [31:0] toc_mem [0:511];
	reg  [ 6:0] toc_ntr  = '0;           // header fields, written with the table
	reg  [ 7:0] toc_nbcd = '0;
	reg  [23:0] toc_lead = '0;           // lead-out, absolute LBA
	reg  [31:0] toc_sum  = '0;           // sum of the words written (probe)
	always @(posedge toc_clk) if (toc_we) begin
		toc_mem[toc_wa] <= toc_wd;
		toc_sum <= (toc_wa == 9'd0) ? toc_wd : toc_sum + toc_wd;
		if (toc_wa == 9'd0) begin toc_ntr <= toc_wd[6:0]; toc_nbcd <= toc_wd[15:8]; end
		if (toc_wa == 9'd1) toc_lead <= toc_wd[23:0];
	end
	reg  [ 8:0] toc_ra = '0;
	reg  [31:0] toc_q;
	always @(posedge CLK) toc_q <= toc_mem[toc_ra];
	// valid: the request succeeded, 1..99 tracks, the count matches its BCD copy
	wire        tv  = toc_ok && toc_ntr != 7'd0 && toc_ntr <= 7'd99 && toc_lead > 24'd150 &&
	                  toc_nbcd == bcd({1'b0, toc_ntr});
	wire [ 6:0] ntr = tv ? toc_ntr : 7'd1;
	reg  [ 6:0] cur_trk;                 // track of lba, 0-based; ntr in the lead-out
	reg  [23:0] cur_idx1;                // its index 1, absolute LBA
	reg         cur_audio;
	reg  [ 6:0] sc_i, trk_prev;
	reg  [23:0] sc_idx1;
	reg  [ 2:0] ts;
	reg  [31:0] toc_ent;                 // word 7+4n of the entry a TOC status reports
	reg         sd_fix, sd_far;

	wire signed [24:0] toc_end = tv ? $signed({1'b0, toc_lead}) - 25'sd150 : $signed({1'b0, ring_sectors});
	wire        in_lo  = lba >= toc_end;                 // lead-out and beyond
	wire        neg    = lba[24];
	wire [23:0] want   = neg ? 24'd0 : lba[23:0];        // pregap reads sector 0 (ReadData)
	wire        feed_idle;
	wire        sec_rdy = feed_idle && (in_lo || (ring_head_valid && ring_head_lba == want));
	wire signed [24:0] tgt = $signed({1'b0, HOST_COMM[1], HOST_COMM[2], HOST_COMM[3]}) - 25'sd150;

	// CalcSeekDelay without its track-change (+27) and long-seek (+20) terms:
	// D_FIX adds them once the track of the target is known. The tracks compared
	// are those of the last status and of the new lba (saturncdd: lba - 4 and
	// the target, at most 4 sectors away).
	function automatic [5:0] seek_n(input signed [24:0] o, input signed [24:0] n);
		logic signed [25:0] d;
		logic        [25:0] ad;
		logic        [ 5:0] r;
		d  = n - o;
		ad = d[25] ? 26'(-d) : 26'(d);
		if (ad <= 26'd4) r = 6'd2;
		else begin
			r = 6'd4;
			if (!d[25]) for (int k = 5; k <= 13; k++) if (d >= 26'(k * 2000)) r = 6'(k);
		end
		if (d < -26'sd4)          r = r + 6'd2;
		return r;
	endfunction
	function automatic seek_far(input signed [24:0] o, input signed [24:0] n);
		logic signed [25:0] d;
		d = n - o;
		return (d[25] ? 26'(-d) : 26'(d)) > 26'd10000;
	endfunction
	function automatic [7:0] bcd(input [7:0] x);
		bcd = {4'(x / 8'd10), 4'(x % 8'd10)};
	endfunction

	// ------------------------------------------------------------------
	// One pass per status period: CommandExec, Process, send, Update
	// ------------------------------------------------------------------
	typedef enum bit [3:0] { D_WAIT, D_LID, D_CMD, D_PROC, D_MSF, D_STAT, D_SUM, D_UPD, D_SETTLE, D_TRK, D_FIX } dstate_t;
	typedef enum bit [3:0] { K_OPEN, K_TOC, K_SEEK, K_UNDER, K_RING, K_RING2, K_READ, K_IDLE, K_STOP } kind_t;
	dstate_t    dst;
	kind_t      kind;
	reg         fast;                    // this period is a 2x one (time_mode 2)
	reg  [11:0] per_cnt = '0;            // CDD_CE ticks to the next period
	reg  [23:0] pa_v, pr_v;              // abs / rel time being converted
	reg  [ 7:0] pa_m, pa_s, pr_m, pr_s;
	reg         feed_go, feed_gen, feed_pre, feed_spd, feed_aud;
	reg  [23:0] feed_msf;                // BCD M S F of the sector header
	reg  [17:0] feed_base;
	reg         d_seek;
	reg  [23:0] d_seek_lba;
	reg         m_seek;

	assign ring_seek     = d_seek | m_seek;
	assign ring_seek_lba = m_seek ? 24'd0 : d_seek_lba;

	wire signed [24:0] fad_s     = lba + 25'sd150;
	wire signed [24:0] rel_s     = fad_s - $signed({1'b0, cur_idx1});
	wire        [23:0] rel_abs   = rel_s[24] ? 24'(-rel_s) : rel_s[23:0];
	wire        in_gap = rel_s[24];                      // index 0
	wire [8:0]  sc_a   = {sc_i, 2'b00};                  // 4n
	wire [7:0]  toc_a0 = {1'b0, ntr};                    // toc_pos of entry A0
	wire        idle_k = !lid_open && !read_toc && !seek_pend && !seek_ring && !seek_ring2 && !read_pend;
	wire [7:0]  tno    = (lba < toc_end + 25'sd150) ? bcd({1'b0, cur_trk} + 8'd1) : 8'hAA;

	always @(posedge CLK) begin
		bit [11:0] pc;
		bit        tick;
		bit signed [24:0] nl;
		bit [7:0]  sum;
		pc = per_cnt; tick = 0;
		if (CDD_CE) begin
			if (pc == 0) begin pc = 12'd1175; tick = 1; end
			else pc = pc - 12'd1;
		end
		io_start <= 0; feed_go <= 0; ring_pop <= 0; d_seek <= 0;

		if (!CORE_RST_N || disc_insert) begin
			dst <= D_WAIT;
			lid_open <= disc_insert || !disc_ready;
            stop_pend <= !disc_insert && disc_ready;
            open_cnt <= disc_insert ? 8'(OPEN_PERIODS) : 8'd0;
			{read_toc, seek_pend, seek_ring, seek_ring2, read_pend, pause_pend} <= '0;
			ring_time <= 1; toc_pos <= '0; speed2x <= 0; cmd_new <= 0; fast <= 0;
			lba <= '0; seek_lba <= '0; seek_delay <= '0; kind <= K_OPEN;
			cur_trk <= '0; cur_idx1 <= 24'd150; cur_audio <= 0; trk_prev <= '0;
			sd_fix <= 0; sd_far <= 0; ts <= '0;
		end else begin
			case (dst)
				D_WAIT: if (tick) dst <= D_LID;

				// tray: no disc = open (Reset()); a mounted disc closes it and
				// leaves a Stop pending (Load())
				D_LID: begin
					if (!disc_ready) begin
						lid_open <= 1; open_cnt <= 8'(OPEN_PERIODS);
						{read_toc, seek_pend, seek_ring, seek_ring2, read_pend, pause_pend, stop_pend} <= '0;
						ring_time <= 1; lba <= '0; seek_lba <= '0;
					end else if (lid_open) begin
						if (open_cnt == 0) begin lid_open <= 0; stop_pend <= 1; end
						else open_cnt <= open_cnt - 8'd1;
					end
					dst <= D_CMD;
				end

				// CommandExec (checksum not checked, as on MiSTer; the index and
				// track fields of a command are not used: the FAD is)
				D_CMD: begin
					if (cmd_new && disc_ready) begin
						case (HOST_COMM[0])
							8'h00: ;
							8'h02: begin                         // seek security ring
								seek_lba <= tgt; seek_ring <= 1;
								read_pend <= 0; pause_pend <= 0;
								speed2x <= HOST_COMM[10] != 8'd1;
							end
							8'h03: begin                         // read TOC
								toc_pos <= '0; read_toc <= 1;
								speed2x <= HOST_COMM[10] != 8'd1;
							end
							8'h04: begin stop_pend <= 1; read_pend <= 0; end
							8'h06, 8'h09: begin                  // read (4 sectors early) / seek
								nl = (HOST_COMM[0] == 8'h06) ? tgt - 25'sd4 : tgt;
								lba <= nl; seek_lba <= nl;
								read_pend  <= HOST_COMM[0] == 8'h06;
								seek_pend  <= !(HOST_COMM[0] == 8'h06 && hack_noseek);
								seek_delay <= seek_n(lba - 25'sd4, tgt);
								sd_far     <= seek_far(lba - 25'sd4, tgt);
								sd_fix     <= 1;
								trk_prev   <= cur_trk;
								pause_pend <= 0;
								speed2x    <= HOST_COMM[10] != 8'd1;
								if (nl < toc_end) begin          // the ring starts fetching now
									d_seek <= 1;
									d_seek_lba <= nl[24] ? 24'd0 : nl[23:0];
								end
							end
							8'h08: begin pause_pend <= 1; seek_pend <= 0; read_pend <= 0; end
							default: begin seek_pend <= 0; read_pend <= 0; pause_pend <= 0; end
						endcase
					end
					cmd_new <= 0;
                    dst <= D_SETTLE;
				end

				// Allow the ring to apply d_seek before testing its head. This
                // avoids a false underrun on a cached hack_noseek READ.
                D_SETTLE: begin ts <= '0; sc_i <= '0; dst <= D_TRK; end

				// The track of lba: the last one that starts at or before it (the
				// first, in the pregap of the disc), by a scan of the table, three
				// reads per track; then the entry a TOC status reports. toc_q
				// holds toc_mem[toc_ra] two cycles after toc_ra is set.
				D_TRK: case (ts)
					3'd0: begin
						if (!tv || in_lo) begin
							cur_trk   <= in_lo ? ntr : 7'd0;
							cur_idx1  <= in_lo ? toc_end[23:0] + 24'd150 : 24'd150;
							cur_audio <= 0;
							ts <= 3'd5;
						end else begin toc_ra <= 9'd4; ts <= 3'd1; end
					end
					3'd1: begin toc_ra <= 9'd6 + sc_a; ts <= 3'd2; end
					3'd2: begin                                  // toc_q: first LBA of track sc_i
						toc_ra <= 9'd7 + sc_a;
						if (sc_i != 0 && $signed({1'b0, toc_q[23:0]}) > fad_s) ts <= 3'd5;
						else ts <= 3'd3;
					end
					3'd3: begin sc_idx1 <= toc_q[23:0]; ts <= 3'd4; end
					3'd4: begin                                  // toc_q: index 1 BCD, audio
						cur_trk <= sc_i; cur_idx1 <= sc_idx1; cur_audio <= toc_q[31];
						sc_i <= sc_i + 7'd1;
						toc_ra <= 9'd8 + sc_a;                   // first LBA of the next track
						ts <= (sc_i + 7'd1 == ntr) ? 3'd5 : 3'd1;
					end
					3'd5: begin                                  // the entry at toc_pos
						toc_ra <= (toc_pos < toc_a0)  ? 9'd7 + {toc_pos[6:0], 2'b00} :
						          (toc_pos == toc_a0) ? 9'd7 : 9'd3 + {ntr, 2'b00};
						ts <= 3'd6;
					end
					3'd6: ts <= 3'd7;
					default: begin toc_ent <= tv ? toc_q : 32'h0000_0200; dst <= D_FIX; end
				endcase

				D_FIX: begin                                     // rest of CalcSeekDelay
					if (sd_fix) begin
						if (trk_prev != cur_trk) seek_delay <= seek_delay + 6'd27;
						else if (sd_far)         seek_delay <= seek_delay + 6'd20;
					end
					sd_fix <= 0;
					dst <= D_PROC;
				end

                // Process: what this period reports (priority as in saturncdd.cpp)
				D_PROC: begin
					fast <= 0;
					if (lid_open) kind <= K_OPEN;
					else if (read_toc) kind <= K_TOC;
					else if (seek_pend) begin
						kind <= K_SEEK;
						if (seek_delay <= 6'd1) begin
							seek_delay <= '0;
							// a read stays in seek until its first sector is here
							if (!read_pend || sec_rdy) seek_pend <= 0;
							else stat_wait <= stat_wait + 16'(~&stat_wait);
						end else seek_delay <= seek_delay - 6'd1;
					end else if (seek_ring) begin
						kind <= K_RING;
						if (ring_time) ring_time <= 0;
						else begin seek_ring <= 0; seek_ring2 <= 1; ring_time <= 1; end
					end else if (seek_ring2) begin
						kind <= K_RING2;
						if (ring_time) ring_time <= 0;
						else begin seek_ring2 <= 0; ring_time <= 1; end
					end else if (read_pend) begin
						if (sec_rdy) begin kind <= K_READ; fast <= speed2x; end
						else begin
							kind <= K_UNDER; stat_wait <= stat_wait + 16'(~&stat_wait);
							if (cur_audio && !in_lo) aud_under <= aud_under + 16'(~&aud_under);
						end
					end else if (pause_pend) begin kind <= K_IDLE; pause_pend <= 0; end
					else if (stop_pend)      begin kind <= K_STOP; stop_pend <= 0; end
					else kind <= K_IDLE;

					// times to convert: absolute (lead-out for TOC entry A2) and
					// relative (idle / pause: + 150, as the HPS reports it)
					pa_v <= (read_toc && toc_pos == toc_a0 + 8'd2) ? toc_end[23:0] + 24'd150 :
					        fad_s[24] ? 24'd0 : fad_s[23:0];
					pr_v <= idle_k ? rel_abs + 24'd150 : rel_abs;
					{pa_m, pa_s, pr_m, pr_s} <= '0;
					dst <= D_MSF;
				end

				D_MSF: begin
					if (pa_v >= 24'd4500)    begin pa_v <= pa_v - 24'd4500; pa_m <= pa_m + 8'd1; end
					else if (pa_v >= 24'd75) begin pa_v <= pa_v - 24'd75;   pa_s <= pa_s + 8'd1; end
					if (pr_v >= 24'd4500)    begin pr_v <= pr_v - 24'd4500; pr_m <= pr_m + 8'd1; end
					else if (pr_v >= 24'd75) begin pr_v <= pr_v - 24'd75;   pr_s <= pr_s + 8'd1; end
					if (pa_v < 24'd75 && pr_v < 24'd75) dst <= D_STAT;
				end

				D_STAT: begin
					if (!fast) pc = pc + 12'd1176;               // 13.3 ms period
					for (int i = 1; i < 11; i++) stat[i] <= 8'h00;
					case (kind)
						K_OPEN, K_STOP: begin
							stat[0] <= (kind == K_OPEN) ? 8'h80 : 8'h12;
							stat[1] <= 8'h41; stat[2] <= 8'h01; stat[3] <= 8'h01;
						end
						K_TOC: begin
							stat[0] <= 8'h06;
							// each track once, then A0, A1, A2 (saturncdd.cpp); toc_ent
							// is the entry's track (A0: the first, A1: the last)
							stat[1] <= toc_ent[31] ? 8'h01 : 8'h41;
							if (toc_pos < toc_a0) begin                           // a track, at its index 1
								stat[3] <= bcd(toc_pos + 8'd1);
								stat[8] <= toc_ent[23:16]; stat[9] <= toc_ent[15:8]; stat[10] <= toc_ent[7:0];
							end else if (toc_pos == toc_a0) begin                 // first track
								stat[3] <= 8'hA0; stat[8] <= 8'h01;
							end else if (toc_pos == toc_a0 + 8'd1) begin          // last track
								stat[3] <= 8'hA1; stat[8] <= bcd({1'b0, ntr});
							end else begin                                        // lead-out
								stat[1] <= 8'h01;
								stat[3] <= 8'hA2;
								stat[8] <= bcd(pa_m); stat[9] <= bcd(pa_s); stat[10] <= bcd(pa_v[7:0]);
								read_toc <= 0;
							end
							toc_pos <= toc_pos + 8'd1;
						end
						K_RING: begin
							stat[0] <= 8'hB2;
							stat[3] <= fad_s[23:16]; stat[4] <= fad_s[15:8]; stat[5] <= fad_s[7:0];
						end
						K_RING2: begin
							stat[0] <= 8'hB6; stat[1] <= 8'h48; stat[2] <= 8'h5A;
							stat[3] <= fad_s[23:16]; stat[4] <= fad_s[15:8]; stat[5] <= fad_s[7:0];
							stat[6] <= 8'h0A; stat[7] <= 8'h0A; stat[8] <= 8'h09; stat[9] <= 8'h09;
						end
						default: begin                           // seek / underrun / read / idle
							stat[0]  <= (kind == K_READ) ? 8'h36 : (kind == K_IDLE) ? 8'h46 : 8'h22;
							stat[1]  <= (in_lo || cur_audio) ? 8'h01 : 8'h41;
							stat[2]  <= tno;
							stat[3]  <= in_gap ? 8'h00 : 8'h01;
							stat[4]  <= bcd(pr_m); stat[5] <= bcd(pr_s); stat[6]  <= bcd(pr_v[7:0]);
							stat[8]  <= bcd(pa_m); stat[9] <= bcd(pa_s); stat[10] <= bcd(pa_v[7:0]);
						end
					endcase
					dst <= D_SUM;
				end

				D_SUM: begin                                     // SetChecksum, start the exchange
					sum = 8'h00;
					for (int i = 0; i < 11; i++) sum = sum + stat[i];
					stat[11] <= ~sum;
					io_start <= 1;
					dst <= D_UPD;
				end

				D_UPD: begin                                     // Update
					case (kind)
						K_IDLE: begin
							nl = lba + 25'sd1;
							if (nl > seek_lba + 25'sd4) nl = nl - 25'sd4;
							lba <= nl;
						end
						K_READ: begin
							feed_go   <= 1;
							feed_gen  <= in_lo;
							feed_aud  <= cur_audio && !in_lo;
							feed_pre  <= neg;
							feed_spd  <= fast;
							feed_msf  <= {bcd(pa_m), bcd(pa_s), bcd(pa_v[7:0])};
							feed_base <= ring_head_base;
							ring_pop  <= !in_lo && !neg;         // pregap keeps sector 0 at the head
							lba       <= lba + 25'sd1;
							seek_lba  <= lba + 25'sd1;
							stat_sectors <= stat_sectors + 32'd1;
						end
						K_RING, K_RING2: lba <= seek_lba;
						default: ;                               // open, TOC, stop, seek (lba == seek_lba)
					endcase
					dst <= D_WAIT;
				end
                default: dst <= D_WAIT;
			endcase
			if (comm_rdy) cmd_new <= 1;
		end
		per_cnt <= pc;
	end

	// ------------------------------------------------------------------
	// Sector feeder: ring (or generator) -> header / EDC fix-up -> FIFO,
	// and the mount sequence (size, sector 0 -> game_id / area_symbol)
	// ------------------------------------------------------------------
	function automatic [31:0] edc8(input [31:0] c, input [7:0] d);
		logic [31:0] r;
		r = c ^ {24'd0, d};
		for (int i = 0; i < 8; i++) r = r[0] ? (r >> 1) ^ 32'hD8018001 : (r >> 1);
		return r;
	endfunction
	function automatic [22:0] scr8(input [14:0] l);          // {lfsr', mask}: x^15+x+1, LSB first
		logic [14:0] r;
		logic [ 7:0] m;
		r = l;
		for (int i = 0; i < 8; i++) begin m[i] = r[0]; r = {r[1] ^ r[0], r[14:1]}; end
		return {r, m};
	endfunction

	typedef enum bit [1:0] { F_IDLE, F_RD, F_BYTE, F_WR } fstate_t;
	typedef enum bit [2:0] { M_NONE, M_REQ, M_SIZE, M_HEAD, M_CAP, M_FMT } mstate_t;
	fstate_t    f_st = F_IDLE;
	mstate_t    mst  = M_NONE;
	reg  [ 1:0] m_cnt;
    reg f_iso, cap_nosync;
    reg [127:0] gid_iso, hdr_raw, hdr_iso;
    reg [7:0] area_iso;
	reg         cap_go;
	reg         f_gen, f_pre, f_spd, f_cap, f_mode2, f_bsel, f_aud;
	reg  [23:0] f_msf;
	reg  [17:0] f_base;
	reg  [10:0] f_widx;
	reg  [15:0] f_w;                     // raw word {byte 2k+1, byte 2k}
	reg  [ 7:0] f_o0, f_o1;              // fixed-up bytes 2k, 2k+1
	reg  [31:0] f_crc;
	reg  [14:0] f_lfsr;

	assign feed_idle = f_st == F_IDLE;
	assign rd_req    = f_st == F_RD && !rd_ack;
	assign rd_addr   = f_base + 18'(f_widx - ((f_iso && !f_cap) ? 11'd8 : 11'd0));

	wire [11:0] bidx  = {f_widx, f_bsel};
	wire [ 7:0] raw   = f_bsel ? f_w[15:8] : f_w[7:0];
	wire [22:0] scr   = scr8(f_lfsr);
	wire        sync0 = bidx == 12'd0 || bidx == 12'd11;
	logic [7:0] ob;
	always_comb begin
		ob = raw;
		if (f_gen) begin                                     // RingDataSend
			if      (bidx < 12'd12)   ob = sync0 ? 8'h00 : 8'hFF;
			else if (bidx < 12'd24)
				case (bidx)
					12'd12: ob = f_msf[23:16];
					12'd13: ob = f_msf[15:8];
					12'd14: ob = f_msf[7:0];
					12'd15: ob = 8'h02;
					12'd18, 12'd22: ob = 8'h28;
					default: ob = 8'h00;
				endcase
			else if (bidx < 12'd2348) ob = (bidx[0] ? 8'h59 : 8'hA8) ^ scr[7:0];
			else                      ob = 8'h00;
		end else if (!f_aud) begin                           // DataSectorSend (CD-DA: raw words)
			if ((f_pre || (f_iso && !f_cap)) && bidx < 12'd16) begin
				if      (bidx < 12'd12)  ob = sync0 ? 8'h00 : 8'hFF;
				else if (bidx == 12'd12) ob = f_msf[23:16];
				else if (bidx == 12'd13) ob = f_msf[15:8];
				else if (bidx == 12'd14) ob = f_msf[7:0];
				else                     ob = 8'h01;
			end
			if (!f_mode2 && bidx >= 12'd2064) begin
				if (bidx < 12'd2068) ob = f_crc[8 * bidx[1:0] +: 8];
				else                 ob = 8'h00;
			end
		end
	end

	always @(posedge CLK) begin
		ring_mount <= 0; m_seek <= 0; cap_go <= 0; fmt_set <= 0;
		if (!RST_N) begin
			edc_bad<=0;sync_bad<=0;msf_bad<=0;
			f_st <= F_IDLE; mst <= M_NONE; fwp <= '0;
			disc_ready <= 0; mount_fail <= 0; game_id <= '0; area_symbol <= '0;
            f_iso <= 0; cap_nosync <= 0; hdr_sega <= 0; fmt_iso_i <= 0;
		end else begin
			// ---- mount ----
			case (mst)
				M_REQ:  begin m_cnt <= m_cnt - 2'd1; if (m_cnt == 0) mst <= M_SIZE; end   // old "mounted" gone
				M_SIZE: if (ring_fail) begin mount_fail <= 1; mst <= M_NONE; end
				        else if (ring_mounted) begin m_seek <= 1; mst <= M_HEAD; end
				M_HEAD: if (!m_seek && ring_head_valid && ring_head_lba == 24'd0 && feed_idle) begin
					cap_go <= 1; mst <= M_CAP;
				end
				M_CAP: if (!cap_go && feed_idle) begin
                    if (!cap_nosync && ring_raw_ok) begin
                        f_iso <= 0; hdr_sega <= hdr_raw == "SEGA SEGASATURN ";
                        disc_ready <= 1; mst <= M_NONE;
                    end else if (ring_iso_ok) begin
                        f_iso <= 1; fmt_set <= 1; fmt_iso_i <= 1;
                        game_id <= gid_iso; area_symbol <= area_iso;
                        hdr_sega <= hdr_iso == "SEGA SEGASATURN ";
                        m_cnt <= 2'd2; mst <= M_FMT;
                    end else begin mount_fail <= 1; mst <= M_NONE; end
                end
                M_FMT: if (m_cnt != 0) m_cnt <= m_cnt - 1'b1;
                       else begin disc_ready <= 1; mst <= M_NONE; end
				default: ;
			endcase
			if (disc_insert) begin
				disc_ready <= 0; mount_fail <= 0; ring_mount <= 1; m_cnt <= 2'd3; mst <= M_REQ;
			end

			// ---- feeder ----
			case (f_st)
				F_IDLE: if (feed_go || cap_go) begin
					f_cap  <= cap_go;
					f_gen  <= !cap_go && feed_gen;
					f_pre  <= !cap_go && feed_pre;
					f_aud  <= !cap_go && feed_aud;
					f_spd  <= feed_spd;
					f_msf  <= feed_msf;
					f_base <= cap_go ? ring_head_base : feed_base;
					f_widx <= '0; f_bsel <= 0; f_mode2 <= 0;
					f_crc  <= '0; f_lfsr <= 15'd1;
                    sector_edc_bad<=0;sector_sync_bad<=0;sector_msf_bad<=0;
					f_st   <= (!cap_go && (feed_gen || f_iso)) ? F_BYTE : F_RD;
				end
				F_RD: if (rd_ack) begin f_w <= rd_data; f_st <= F_BYTE; end
				F_BYTE: begin
					if(!f_cap && !f_gen && !f_iso && !f_pre && !f_aud) begin
                        if(!f_mode2 && bidx>=2064 && bidx<2068 && raw!=f_crc[8*bidx[1:0]+:8]) sector_edc_bad<=1;
                        if(bidx<12 && raw!=(sync0 ? 8'h00:8'hff)) sector_sync_bad<=1;
                        if((bidx==12 && raw!=f_msf[23:16]) || (bidx==13 && raw!=f_msf[15:8]) ||
                           (bidx==14 && raw!=f_msf[7:0])) sector_msf_bad<=1;
                    end
                    if (f_bsel) f_o1 <= ob; else f_o0 <= ob;
					if (bidx == 12'd15)   f_mode2 <= ob == 8'h02;
					if (bidx <  12'd2064) f_crc   <= edc8(f_crc, ob);
					if (bidx >= 12'd12)   f_lfsr  <= scr[22:8];
					if (f_cap) begin
                        if (bidx < 12'd12 && raw != (sync0 ? 8'h00 : 8'hFF)) cap_nosync <= 1;
                        if (bidx < 12'd16) hdr_iso <= {hdr_iso[119:0],raw};
                        if (bidx >= 12'd16 && bidx < 12'd32) hdr_raw <= {hdr_raw[119:0],raw};
                        if (bidx >= 12'd32 && bidx < 12'd48) gid_iso <= {gid_iso[119:0],raw};
                        if (bidx == 12'd64) area_iso <= raw;
						if (bidx >= 12'd48 && bidx < 12'd64) game_id <= {game_id[119:0], ob};
						if (bidx == 12'd80) area_symbol <= ob;
					end
					f_bsel <= ~f_bsel;
					if (f_bsel) f_st <= F_WR;
				end
				F_WR: if (f_cap || !ffull) begin
					if (!f_cap) begin
						fmem[fwp[5:0]] <= {f_spd, f_aud, BYTE_SWAP ? {f_o0, f_o1} : {f_o1, f_o0}};
						fwp <= fwp + 7'd1;
					end
					f_widx <= f_widx + 11'd1;
					if (f_widx == (f_cap ? 11'd40 : 11'd1175)) begin
                        f_st <= F_IDLE;
                        if(!f_cap) begin
                            edc_bad<=edc_bad+16'(sector_edc_bad);
                            sync_bad<=sync_bad+16'(sector_sync_bad);
                            msf_bad<=msf_bad+16'(sector_msf_bad);
                        end
                    end
					else f_st <= (f_gen || (f_iso && !f_cap && !(f_widx + 11'd1 >= 11'd8 && f_widx + 11'd1 < 11'd1032))) ? F_BYTE : F_RD;
				end
			endcase
			// A disc change cancels queued data and any partially read sector.
			if (disc_insert) begin
				f_st <= F_IDLE; fwp <= '0; cap_go <= 0;
				game_id <= '0; area_symbol <= '0; f_iso <= 0; cap_nosync <= 0;
                gid_iso <= 0; hdr_iso <= 0; hdr_raw <= 0; area_iso <= 0; fmt_iso_i <= 0; hdr_sega <= 0;
			end
		end
	end
endmodule

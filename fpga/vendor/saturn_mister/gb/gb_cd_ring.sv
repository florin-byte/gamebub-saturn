// Read-ahead sector ring for the Saturn CD drive emulation on Game Bub.
// Raw 2352-byte sectors of on-demand file 0 are fetched with HostV0 FileRead
// straight into an SDRAM ring (the host writes land there through the GB-187
// arbiter), BATCH sectors per request, as far ahead as the ring has room.
// Request FSM, timeout and size division: from 3DO_GameBub cdd_emu.sv
// (Q_IDLE/Q_WAIT/Q_CLEAR, OD_SIZE, OD_DIV). LBA 0 = file offset 0 (= FAD 150).
// SPDX-License-Identifier: GPL-3.0-or-later
module gb_cd_ring #(
	parameter int          SLOTS          = 128,           // sectors (power of two)
	parameter int          BATCH          = 8,             // sectors per FileRead
	parameter int          BACK           = 8,             // sectors kept behind the head
	parameter logic [31:0] RING_HOST_ADDR = 32'h4000_0000, // host address of slot 0 [N: GB-187]
	parameter logic [31:0] FILE_ID        = 32'd0
) (
	input              clk,
	input              rst,
	// mount: read the file size
	input fmt_set, fmt_iso_i,
    output reg fmt_iso, raw_ok, iso_ok,
    output prefetch_busy,
    output [1023:0] diag,
    input [15:0] time_ms,
    input fill_sample,
	input              mount,            // pulse
	output reg         mounted,
	output reg         mount_fail,
	output reg [23:0]  sectors,          // file size / 2352 = lead-out LBA
	// consumer
	input              seek,             // pulse: next sector wanted is seek_lba
	input      [23:0]  seek_lba,
	input              pop,              // pulse: head sector taken
	output     [23:0]  head_lba,
	output             head_valid,
	output     [17:0]  head_base,        // ring word address of the head slot
	// HostV0 commandCore
	output     [31:0]  core_cmd_words [6],
	output reg         core_req,
	input              core_done,
	input              core_error,
	input      [31:0]  core_res [3],
	output reg [15:0]  err_cnt           // failed FileReads (retried)
);
	localparam int SW = $clog2(SLOTS);
	localparam [31:0] REQ_FILE_GET_SIZE = 32'h0000_0400;
	localparam [31:0] REQ_FILE_READ     = 32'h0000_0402;

	// ---- core -> host request (cdd_emu.sv) ----
	typedef enum bit [1:0] { Q_IDLE, Q_WAIT, Q_CLEAR } qstate_t;
	qstate_t   qst;
	reg        q_go, q_pend, q_finished, q_failed, q_size;
	reg [27:0] q_timer;                  // ~5 s at 53.7 MHz
	reg [31:0] q_addr, q_off, q_len;
	assign core_cmd_words[0] = q_size ? REQ_FILE_GET_SIZE : REQ_FILE_READ;
	assign core_cmd_words[1] = FILE_ID;
	assign core_cmd_words[2] = q_size ? 32'd0 : q_addr;
	assign core_cmd_words[3] = q_size ? 32'd0 : q_off;
	assign core_cmd_words[4] = 32'd0;
	assign core_cmd_words[5] = q_size ? 32'd0 : q_len;
	wire [31:0] q_want = q_size ? 32'd0 : q_len;
	always @(posedge clk) begin
		q_finished <= 0;
		if (rst) begin
			core_req <= 0; q_pend <= 0; qst <= Q_CLEAR;   // an old answer may still be up
		end else begin
			if (q_go) q_pend <= 1;
			case (qst)
				Q_IDLE: if (q_pend) begin
					q_pend <= 0; core_req <= 1; q_timer <= '0; qst <= Q_WAIT;
				end
				Q_WAIT: begin
					q_timer <= q_timer + 1'd1;
					if (core_done || core_error || &q_timer) begin
						q_failed   <= !core_done || core_error || core_res[0] != 32'd0 ||
						              (q_want != 0 && core_res[1] != q_want);
						q_finished <= 1;
						core_req   <= 0;
						qst <= Q_CLEAR;
					end
				end
				default: if (!core_done && !core_error) qst <= Q_IDLE;
			endcase
		end
	end

    // Temporary CD request probes (remove in phase F). Latency unit: ms.
    reg [15:0] req_cnt=0, req_timeout=0, req_discard=0;
    reg [15:0] lat_min=16'hffff, lat_max=0;
    reg [31:0] lat_sum=0;
    reg [15:0] histogram[8];
    reg [15:0] seek_cnt=0, flush_cnt=0;
    initial for(int i=0;i<8;i++) histogram[i]=0;
    reg [15:0] req_start_ms=0;
    wire [15:0] lat_ms=time_ms-req_start_ms;
    reg [7:0] fill_min=8'hff;
    reg [15:0] fill_hist[4];
    initial for(int i=0;i<4;i++) fill_hist[i]=0;
    wire [7:0] fill=8'(rb_cnt-rd_off);
    wire [1:0] fill_bin=fill==0?0:fill<8?1:fill<32?2:3;
    wire [2:0] lat_bin=lat_ms<5?0:lat_ms<10?1:lat_ms<20?2:lat_ms<40?3:
                       lat_ms<80?4:lat_ms<160?5:lat_ms<320?6:7;
    assign diag={320'd0, sectors_iso,8'd0,sectors_raw,8'd0,
        24'd0,8'(rb_cnt-rd_off), flush_cnt,seek_cnt,
        histogram[7],histogram[6],histogram[5],histogram[4],
        histogram[3],histogram[2],histogram[1],histogram[0],
        lat_sum,lat_max,lat_min,req_discard,req_timeout,err_cnt,req_cnt,
        248'd0,fill_hist[3],fill_hist[2],fill_hist[1],fill_hist[0],fill_min};
    always @(posedge clk) begin
        if(qst==Q_IDLE && q_pend && !q_size) begin req_cnt<=req_cnt+16'd1;req_start_ms<=time_ms;end
        if(fill_sample) begin
            if(fill<fill_min) fill_min<=fill;
            fill_hist[fill_bin]<=fill_hist[fill_bin]+16'd1;
        end
        if(qst==Q_WAIT && !q_size && (core_done || core_error || &q_timer)) begin
            if(&q_timer && !core_done && !core_error) req_timeout<=req_timeout+16'd1;
            if(lat_ms<lat_min) lat_min<=lat_ms;
            if(lat_ms>lat_max) lat_max<=lat_ms;
            lat_sum<=lat_sum+32'(lat_ms);histogram[lat_bin]<=histogram[lat_bin]+16'd1;
        end
        if(q_finished && pf_busy && pf_discard) req_discard<=req_discard+16'd1;
        if(seek) seek_cnt<=seek_cnt+16'd1;
        if(fmt_set || mount || (seek && !(rb_on && seek_lba-rb_lba<=24'(rb_cnt)))) flush_cnt<=flush_cnt+16'd1;
        if(rst) begin
            fill_min<=8'hff;for(int i=0;i<4;i++) fill_hist[i]<=0;
            req_cnt<=0;req_timeout<=0;req_discard<=0;lat_min<=16'hffff;lat_max<=0;lat_sum<=0;
            seek_cnt<=0;flush_cnt<=0;
            for(int i=0;i<8;i++) histogram[i]<=0;
        end
    end

	// ---- ring ----
	// rb_cnt sectors from LBA rb_lba in slots rb_base.. (mod SLOTS); the head is
	// rd_off sectors in (the ones behind it are kept for short backward seeks:
	// a READ starts 4 sectors before its target).
	typedef enum bit [2:0] { R_OFF, R_WAIT, R_SIZE, R_DIV, R_FIN, R_RUN } rstate_t;
	rstate_t     st;
	reg          rb_on;
	reg [23:0]   rb_lba;
	reg [SW-1:0] rb_base;
	reg [SW:0]   rb_cnt, rd_off;
	reg          pf_busy, pf_discard, pf_prep;
	reg [SW:0]   pf_n;
	reg [SW-1:0] pf_slot;
	reg [23:0]   pf_lba;
	reg [31:0]   dv_size, dv_rem;
	reg [23:0]   dv_q, sectors_raw, sectors_iso;
    assign prefetch_busy = pf_busy;
	reg [ 4:0]   dv_bit;

	wire [SW-1:0] head_slot = rb_base + rd_off[SW-1:0];
	assign head_lba   = rb_lba + 24'(rd_off);
	assign head_valid = rb_on && st == R_RUN && rd_off < rb_cnt;
	assign head_base  = fmt_iso ? (18'(head_slot) << 10) : 18'(head_slot) * 18'd1176;

	// next request: at the tail, no wrap, not past the end of the file
	wire [SW-1:0] t_slot = rb_base + rb_cnt[SW-1:0];
	wire [23:0]   t_lba  = rb_lba + 24'(rb_cnt);
	wire [SW:0]   room   = (SW+1)'(SLOTS) - rb_cnt;
	wire [SW:0]   nowrap = (SW+1)'(SLOTS) - {1'b0, t_slot};
	wire [23:0]   left   = (t_lba >= sectors) ? 24'd0 : sectors - t_lba;
	logic [SW:0]  n_req;
	always_comb begin
		n_req = (SW+1)'(BATCH);
		if (room   < n_req) n_req = room;
		if (nowrap < n_req) n_req = nowrap;
		if (left < 24'(n_req)) n_req = left[SW:0];
	end

	always @(posedge clk) begin
		bit          flush;
		bit [23:0]   d, lba;
		bit [SW:0]   cnt, off, drop;
		bit [SW-1:0] base;
		bit [32:0]   r;
		q_go <= 0;
		flush = 0;
		base = rb_base; lba = rb_lba; cnt = rb_cnt; off = rd_off;
		if (rst) begin
			st <= R_OFF; rb_on <= 0; mounted <= 0; mount_fail <= 0;
			pf_busy <= 0; pf_discard <= 0; pf_prep <= 0; q_size <= 0; err_cnt <= '0;
			fmt_iso <= 0; raw_ok <= 0; iso_ok <= 0;
            sectors_raw <= 0; sectors_iso <= 0;
            sectors <= '0; base = '0; cnt = '0; off = '0;
		end else begin
			// a FileRead was answered: its sectors join the ring (a failed one
			// is asked for again)
			if (q_finished && pf_busy) begin
				pf_busy <= 0; pf_discard <= 0;
				if (!pf_discard) begin
					if (q_failed) err_cnt <= err_cnt + 16'(~&err_cnt);
					else cnt = cnt + pf_n;
				end
			end
			if (pop && off < cnt) begin
				if (off < (SW+1)'(BACK)) off = off + 1'd1;
				else begin base = base + 1'd1; lba = lba + 24'd1; cnt = cnt - 1'd1; end
			end
			if (seek && st == R_RUN) begin
				d = seek_lba - lba;
				if (rb_on && d <= 24'(cnt)) begin            // in (or next after) the ring
					if (d > 24'(BACK)) begin
						drop = d[SW:0] - (SW+1)'(BACK);
						base = base + drop[SW-1:0]; lba = lba + 24'(drop); cnt = cnt - drop;
						off  = (SW+1)'(BACK);
					end else off = d[SW:0];
				end else begin
					// restart after the head slot: the sector being sent to the
					// FIFO is not overwritten (the tail comes round to it only
					// after SLOTS-2 sectors)
					flush = 1;
					base  = base + off[SW-1:0] + 1'd1;
					lba   = seek_lba; cnt = '0; off = '0;
					rb_on <= 1;
				end
			end

			case (st)
				R_WAIT: if (!pf_busy && !q_finished) begin
					q_size <= 1; q_go <= 1; st <= R_SIZE;
				end
				R_SIZE: if (q_finished) begin
					q_size <= 0;
					if (q_failed || core_res[2] != 32'd0 || core_res[1] < 32'd2048) begin
						mount_fail <= 1; st <= R_OFF;
					end else begin
						dv_size <= core_res[1]; dv_rem <= '0; dv_q <= '0; dv_bit <= 5'd31;
						st <= R_DIV;
					end
				end
				R_DIV: begin                                  // restoring division by 2352
					r = {dv_rem, dv_size[dv_bit]};
					if (r >= 33'd2352) begin dv_rem <= 32'(r - 33'd2352); dv_q <= {dv_q[22:0], 1'b1}; end
					else               begin dv_rem <= r[31:0];           dv_q <= {dv_q[22:0], 1'b0}; end
					if (dv_bit == 0) st <= R_FIN; else dv_bit <= dv_bit - 5'd1;
				end
				R_FIN: begin
                    raw_ok <= dv_rem == 0; iso_ok <= dv_size[10:0] == 0;
                    sectors_raw <= dv_q; sectors_iso <= {3'd0,dv_size[31:11]};
                    fmt_iso <= dv_rem != 0;
                    if (dv_rem != 0 && dv_size[10:0] != 0) begin mount_fail <= 1; st <= R_OFF; end
                    else begin
                        sectors <= dv_rem == 0 ? dv_q : {3'd0,dv_size[31:11]};
                        mounted <= 1; st <= R_RUN;
                    end
                end
				default: ;
			endcase

			if (fmt_set) begin
                fmt_iso <= fmt_iso_i; sectors <= fmt_iso_i ? sectors_iso : sectors_raw;
                flush = 1; rb_on <= 0; cnt = 0; off = 0;
            end
            if (mount) begin
				st <= R_WAIT; mounted <= 0; mount_fail <= 0; rb_on <= 0;
				cnt = '0; off = '0; flush = 1;
			end

			if (flush) begin
				pf_prep <= 0;
				if (pf_busy && !q_finished) pf_discard <= 1;  // drop the one in flight
			end else if (st == R_RUN && rb_on && !pf_busy && !q_finished && !seek && !pop) begin
				if (!pf_prep) begin                           // 1: what to ask for
					if (n_req != 0) begin
						pf_n <= n_req; pf_slot <= t_slot; pf_lba <= t_lba; pf_prep <= 1;
					end
				end else begin                                // 2: ask
					q_addr <= RING_HOST_ADDR + (fmt_iso ? (32'(pf_slot) << 11) : 32'(pf_slot) * 32'd2352);
					q_off  <= (fmt_iso ? (32'(pf_lba) << 11) : 32'(pf_lba) * 32'd2352);
					q_len  <= (fmt_iso ? (32'(pf_n) << 11) : 32'(pf_n) * 32'd2352);
					q_go   <= 1; pf_busy <= 1; pf_prep <= 0;
				end
			end
		end
		rb_base <= base; rb_lba <= lba; rb_cnt <= cnt; rd_off <= off;
	end
endmodule

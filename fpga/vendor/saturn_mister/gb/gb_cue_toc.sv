// Table of contents from a cue sheet, for firmware that does not know DiscGetToc (the stock firmware).
//
// The firmware loads `Game.cue` (a file that depends on file 0, `Game.bin`) into the core at start, as a
// stream of 32-bit words (lowest byte first). This module reads the text as it arrives and writes the table
// gb_saturn_cdd reads: word 4+4n = first sector of track n+1, 6+4n = its index 1, 7+4n = index 1 as BCD
// minutes / seconds / frames with bit 31 = audio; then, once the size of the image is known (`fin`),
// word 1 = lead-out and word 0 = tracks | BCD << 8. All sectors are absolute (file sector + 150), as in the
// firmware's DiscImage::toc(). Words 2, 3 and 5+4n of that table are not read by the drive and not written.
//
// What it understands: one FILE, TRACK nn AUDIO | MODEx/2352, INDEX 00 and INDEX 01 mm:ss:ff. Keywords in
// any case, spaces or tabs, LF or CR LF, REM and the other commands skipped, bytes above 0x7F (a byte-order
// mark) and NUL (padding of the last word) ignored. Anything it cannot place on a single raw image makes the
// sheet invalid (`valid` = 0) and the drive falls back to one data track: a second FILE, PREGAP / POSTGAP
// (sectors that are not in the file), a sector size other than 2352, a track without INDEX 01, more than
// 99 tracks, a malformed time.
// SPDX-License-Identifier: GPL-3.0-or-later
module gb_cue_toc (
	input             clk,
	input             rst,
	input             start,        // pulse: a new sheet follows (FILE_WRITE_START)
	input             stb,          // pulse: four bytes in `data`, only while `rdy`
	input      [31:0] data,
	output            rdy,          // the last four bytes are done
	input             stop,         // pulse: end of the sheet (FILE_WRITE_END)
	input             fin,          // pulse: write the lead-out and the header (`sectors` is valid)
	input      [23:0] sectors,      // sectors in the image
	output reg        valid = 0,    // the sheet is complete and usable (after `stop`)
	output reg        ok = 0,       // the table is complete (after `fin`)
	output reg        toc_we = 0,
	output reg [ 8:0] toc_wa = '0,
	output reg [31:0] toc_wd = '0
);
	// ---- bytes ----
	reg [31:0] word = '0;
	reg [ 2:0] left = '0;                 // bytes of `word` still to read
	reg        eof_pend = 0;              // `stop` seen: one end of line, then the checks
	wire       step;                      // the parser takes a byte this cycle
	wire       have = left != 0;
	wire [7:0] raw = word[7:0];
	// letters to upper case; NUL and bytes above 0x7F count as a space
	wire [7:0] ch  = (raw == 8'd0 || raw[7]) ? 8'h20 : (raw >= 8'h61 && raw <= 8'h7A) ? raw - 8'h20 : raw;
	wire       is_eol = eof_pend ? !have : (ch == 8'h0A || ch == 8'h0D);
	wire       is_ws  = ch == 8'h20 || ch == 8'h09;
	wire       is_dig = ch >= 8'h30 && ch <= 8'h39;
	wire [3:0] dig    = ch[3:0];

	// ---- line ----
	localparam [3:0] L_START = 0, L_KW = 1, L_SKIP = 2, L_TNUM = 3, L_TTYPE = 4, L_TSIZE = 5,
	                 L_INUM = 6, L_IMSF = 7, L_MUL1 = 8, L_MUL2 = 9, L_EMIT0 = 10, L_EMIT1 = 11, L_EMIT2 = 12,
	                 L_FIN0 = 13, L_FIN1 = 14;
	reg  [3:0] ls = L_START;
	localparam [2:0] K_TRACK = 0, K_INDEX = 1, K_FILE = 2, K_PREGAP = 3, K_POSTGAP = 4;
	reg  [4:0] cand = '0;                 // keywords still matching
	reg  [2:0] kpos = '0;
	function automatic [7:0] kw_char(input [2:0] k, input [2:0] i);
		case (k)
			K_TRACK:   kw_char = i == 0 ? "T" : i == 1 ? "R" : i == 2 ? "A" : i == 3 ? "C" : i == 4 ? "K" : 8'd0;
			K_INDEX:   kw_char = i == 0 ? "I" : i == 1 ? "N" : i == 2 ? "D" : i == 3 ? "E" : i == 4 ? "X" : 8'd0;
			K_FILE:    kw_char = i == 0 ? "F" : i == 1 ? "I" : i == 2 ? "L" : i == 3 ? "E" : 8'd0;
			K_PREGAP:  kw_char = i == 0 ? "P" : i == 1 ? "R" : i == 2 ? "E" : i == 3 ? "G" : i == 4 ? "A" : i == 5 ? "P" : 8'd0;
			default:   kw_char = i == 0 ? "P" : i == 1 ? "O" : i == 2 ? "S" : i == 3 ? "T" : i == 4 ? "G" : i == 5 ? "A" :
			                     i == 6 ? "P" : 8'd0;
		endcase
	endfunction
	function automatic [2:0] kw_len(input [2:0] k);
		kw_len = k == K_FILE ? 3'd4 : k == K_PREGAP ? 3'd6 : k == K_POSTGAP ? 3'd7 : 3'd5;
	endfunction
	// the keywords that go on with this character, and the ones that are complete now
	logic [4:0] cand_next, cand_full;
	always_comb for (int k = 0; k < 5; k++) begin
		cand_next[k] = cand[k] && ch == kw_char(3'(k), kpos);
		cand_full[k] = cand[k] && kpos == kw_len(3'(k));
	end

	// ---- the sheet ----
	reg        bad = 0;                   // something this module cannot place
	reg        file_seen = 0;
	reg        trk_open = 0;              // TRACK seen, its INDEX 01 not yet
	reg        trk_audio = 0;
	reg        idx0_set = 0;
	reg [23:0] idx0 = '0;
	reg [ 6:0] ntr = '0;                  // tracks written
	reg [ 7:0] ntr_bcd = '0;
	// a number being read
	reg [11:0] num = '0;
	reg        num_any = 0;
	// INDEX nn mm:ss:ff
	reg [ 1:0] ikind = '0;                // 0: index 0, 1: index 1, 2: another index (not kept)
	reg [ 1:0] fld = '0;                  // 0: minutes, 1: seconds, 2: frames
	reg [ 6:0] t_m = '0;
	reg [ 5:0] t_s = '0;
	reg [ 7:0] m_bcd = '0, s_bcd = '0, f_bcd = '0;
	reg [ 7:0] d_bcd = '0;                // the last two digits read
	reg        msf_bad = 0;
	reg [18:0] acc = '0;
	reg [23:0] idx1 = '0;

	// index 1 two seconds later (sector + 150), in BCD
	wire [3:0] s_lo2  = s_bcd[3:0] + 4'd2;
	wire       s_c0   = s_bcd[3:0] >= 4'd8;
	wire [3:0] s_lo   = s_c0 ? s_bcd[3:0] - 4'd8 : s_lo2;
	wire [3:0] s_hi1  = s_bcd[7:4] + {3'd0, s_c0};
	wire       s_c1   = s_hi1 == 4'd6;
	wire [3:0] s_hi   = s_c1 ? 4'd0 : s_hi1;
	wire       m_c0   = s_c1 && m_bcd[3:0] == 4'd9;
	wire [3:0] m_lo   = !s_c1 ? m_bcd[3:0] : m_c0 ? 4'd0 : m_bcd[3:0] + 4'd1;
	wire [3:0] m_hi   = m_bcd[7:4] + {3'd0, m_c0};
	wire [23:0] msf2  = {m_hi, m_lo, s_hi, s_lo, f_bcd};

	// a byte is taken in the text states only; the others work on what the line gave
	wire text_state = ls == L_START || ls == L_KW || ls == L_SKIP || ls == L_TNUM || ls == L_TTYPE ||
	                  ls == L_TSIZE || ls == L_INUM || ls == L_IMSF;
	assign step = text_state && (have || eof_pend);
	assign rdy  = text_state && !have && !eof_pend;
	// whether the character that ended an INDEX time was the end of its line
	reg line_ended = 0;
	always @(posedge clk) if (ls == L_IMSF && step) line_ended <= is_eol;

	always @(posedge clk) begin
		toc_we <= 0;
		if (rst || start) begin
			left <= '0; eof_pend <= 0; ls <= L_START; cand <= '0; kpos <= '0;
			bad <= 0; file_seen <= 0; trk_open <= 0; trk_audio <= 0; idx0_set <= 0;
			ntr <= '0; ntr_bcd <= '0; valid <= 0; ok <= 0;
		end else begin
			if (stb && !have) begin word <= data; left <= 3'd4; end
			if (stop) eof_pend <= 1;
			if (step && have) begin word <= {8'd0, word[31:8]}; left <= left - 3'd1; end

			case (ls)
				L_START: if (step) begin
					if (is_eol) begin
						if (eof_pend && !have) begin              // the end: the checks
							eof_pend <= 0;
							valid <= !bad && !trk_open && file_seen && ntr != 0;
						end
					end else if (!is_ws) begin
						for (int k = 0; k < 5; k++) cand[k] <= ch == kw_char(3'(k), 3'd0);
						kpos <= 3'd1; ls <= L_KW;
					end
				end

				L_KW: if (step) begin
					if (is_eol || is_ws) begin
						ls <= is_eol ? L_START : L_SKIP;
						if (cand_full[K_PREGAP] || cand_full[K_POSTGAP]) bad <= 1;
						if (cand_full[K_FILE]) begin
							if (file_seen) bad <= 1;
							file_seen <= 1;
						end
						if (cand_full[K_TRACK]) begin
							if (trk_open || !file_seen || is_eol) bad <= 1;
							trk_open <= 1; idx0_set <= 0; trk_audio <= 0;
							num <= '0; num_any <= 0;
							if (!is_eol) ls <= L_TNUM;
						end
						if (cand_full[K_INDEX]) begin
							num <= '0; num_any <= 0;
							if (is_eol) bad <= 1; else ls <= L_INUM;
						end
					end else begin
						cand <= cand_next;
						if (kpos != 3'd7) kpos <= kpos + 3'd1; else cand <= '0;
					end
				end

				L_SKIP: if (step && is_eol) ls <= L_START;

				// TRACK nn TYPE: the number is not used (tracks are counted), the type is
				L_TNUM: if (step) begin
					if (is_eol) begin bad <= 1; ls <= L_START; end
					else if (is_dig) num_any <= 1;
					else if (is_ws) begin if (num_any) ls <= L_TTYPE; end
					else begin bad <= 1; ls <= L_SKIP; end
				end
				L_TTYPE: if (step) begin
					if (is_eol) begin bad <= 1; ls <= L_START; end
					else if (!is_ws) begin
						if (ch == "A") begin trk_audio <= 1; ls <= L_SKIP; end      // AUDIO
						else if (ch == "/") begin num <= '0; num_any <= 0; ls <= L_TSIZE; end
						// MODE1, MODE2, ...: on to the slash
					end
				end
				L_TSIZE: if (step) begin
					if (is_dig) begin num <= 12'(num * 12'd10 + {8'd0, dig}); num_any <= 1; end
					else begin
						if (!num_any || num != 12'd2352) bad <= 1;
						ls <= is_eol ? L_START : L_SKIP;
					end
				end

				// INDEX nn mm:ss:ff
				L_INUM: if (step) begin
					if (is_eol) begin bad <= 1; ls <= L_START; end
					else if (is_dig) begin num <= 12'(num * 12'd10 + {8'd0, dig}); num_any <= 1; end
					else if (is_ws) begin
						if (num_any) begin
							ikind <= num == 0 ? 2'd0 : num == 12'd1 ? 2'd1 : 2'd2;
							fld <= '0; num <= '0; num_any <= 0; msf_bad <= 0; d_bcd <= '0;
							ls <= L_IMSF;
						end
					end else begin bad <= 1; ls <= L_SKIP; end
				end
				L_IMSF: if (step) begin
					if (is_dig) begin
						num <= 12'(num * 12'd10 + {8'd0, dig}); num_any <= 1;
						d_bcd <= {d_bcd[3:0], dig};
						if (num > 12'd9) msf_bad <= 1;                          // a third digit
					end else if (ch == ":" && fld != 2'd2) begin
						if (!num_any || (fld == 2'd1 && num > 12'd59)) msf_bad <= 1;
						if (fld == 2'd0) begin t_m <= num[6:0]; m_bcd <= d_bcd; end
						else             begin t_s <= num[5:0]; s_bcd <= d_bcd; end
						fld <= fld + 2'd1; num <= '0; num_any <= 0; d_bcd <= '0;
					end else if (!is_eol && is_ws && !num_any && fld == 2'd0) ;     // spaces before the time
					else begin                                                     // the end of the time
						f_bcd <= d_bcd;
						if (ikind == 2'd2) ls <= is_eol ? L_START : L_SKIP;         // INDEX 02 and above
						else if (fld != 2'd2 || !num_any || num > 12'd74 || msf_bad || !(is_eol || is_ws) ||
						         !trk_open || (ikind == 2'd0 && idx0_set)) begin
							bad <= 1; ls <= is_eol ? L_START : L_SKIP;
						end else begin
							acc <= {12'd0, t_m};
							ls <= L_MUL1;                       // the rest of the line: see `line_ended`
						end
					end
				end
				// (minutes * 60 + seconds) * 75 + frames
				L_MUL1: begin acc <= acc * 19'd60 + {13'd0, t_s}; ls <= L_MUL2; end
				L_MUL2: begin acc <= acc * 19'd75 + {7'd0, num}; ls <= L_EMIT0; end
				L_EMIT0: begin
					if (ikind == 2'd0) begin
						idx0 <= {5'd0, acc} + 24'd150; idx0_set <= 1;
						ls <= L_SKIP;
					end else begin
						idx1 <= {5'd0, acc} + 24'd150;
						if (ntr == 7'd99) begin bad <= 1; ls <= L_SKIP; end
						else begin
							// first sector: index 0 if the track has one
							toc_we <= 1; toc_wa <= 9'd4 + {ntr, 2'b00};
							toc_wd <= {8'd0, idx0_set ? idx0 : {5'd0, acc} + 24'd150};
							ls <= L_EMIT1;
						end
					end
				end
				L_EMIT1: begin
					toc_we <= 1; toc_wa <= 9'd6 + {ntr, 2'b00}; toc_wd <= {8'd0, idx1};
					ls <= L_EMIT2;
				end
				L_EMIT2: begin
					toc_we <= 1; toc_wa <= 9'd7 + {ntr, 2'b00}; toc_wd <= {trk_audio, 7'd0, msf2};
					ntr <= ntr + 7'd1;
					ntr_bcd <= ntr_bcd[3:0] == 4'd9 ? {ntr_bcd[7:4] + 4'd1, 4'd0} : ntr_bcd + 8'd1;
					trk_open <= 0;
					ls <= L_SKIP;
				end

				// the image is mounted: lead-out, then the header (which makes the table valid)
				L_FIN0: begin
					toc_we <= 1; toc_wa <= 9'd1; toc_wd <= {8'd0, sectors + 24'd150};
					ls <= L_FIN1;
				end
				L_FIN1: begin
					toc_we <= 1; toc_wa <= 9'd0; toc_wd <= {16'd0, ntr_bcd, 1'b0, ntr};
					ok <= 1;
					ls <= L_START;
				end
				default: ls <= L_START;
			endcase

			// The time of an INDEX ends at the end of its line: that character was taken by L_IMSF, so
			// L_SKIP would wait for the next line's end and lose a line. Go to L_START instead.
			if ((ls == L_EMIT0 && ikind == 2'd0 || ls == L_EMIT2 || ls == L_EMIT0 && ntr == 7'd99) && line_ended)
				ls <= L_START;

			if (fin && valid && ls == L_START && !have && !eof_pend) ls <= L_FIN0;
		end
	end
endmodule

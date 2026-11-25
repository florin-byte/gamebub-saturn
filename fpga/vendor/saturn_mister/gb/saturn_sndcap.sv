// GB-227 passive sound capture (temporary probe, remove in phase F).
// Entries 0..2047: every sample word the SCSP latched from sound RAM, {word address[17:0], data[15:0]}.
// Entries 2048..4095: the output samples, {left[15:0], right[15:0]}.
// Both halves start at the first output sample that is not zero and stop when full.
// Host words (little endian): 16 header words, then two words per entry (bits 31:0, bits 35:32).
// GB-232, mode = 1: the buffer is a ring of the last 1365 VDP2 VRAM write commits, three entries each:
//   {2'b01, WE[7:0], 8'd0, WA[18:1]}, {2'b10, 2'b00, D[63:32]}, {2'b11, 2'b00, D[31:0]}.
// Header word 9 = entry index of the next record, word 10 = commits seen; it stops when the core halts.
// SPDX-License-Identifier: GPL-3.0-or-later
module saturn_sndcap (
    input clk,                 // core clock
    input reset, run,
    input rearm_tgl,           // a change clears the capture and arms it again
    input [34:0] wd,           // {toggle, word address, data}
    input smp_tgl,             // changes with every output sample
    input [15:0] l, r,
    input [1:0] mode,          // 1 = VDP2 write journal, 2 = frame journal (GB-242)
    input vbl,                 // 1 during vertical blanking
    input [15:0] v1f,          // VDP1: {FB_SEL, CEF, BEF, drawing, VBE, TVM[2:0], EOS, DIE, DIL, FCM, FCT, PTM[1:0], 0}
    input [95:0] spc,          // VDP2 sprite dot counters {eligible, not transparent, raw}
    input [31:0] spr,          // {SPCTL, PRISA}
    input [127:0] fbc,         // SRAM frame buffer counters {draw req, draw done, erase req, erase done}
    input [90:0] vw,           // {toggle, WA, WE, D}
    input rclk,                // host clock
    input [13:0] read_index,
    output reg [31:0] read_data
);
    // One simple dual-port 4096 x 36 RAM = four RAMB36.
    (* ram_style="block" *) reg [35:0] mem[4096];
    reg wd_old=0, smp_old=0, rearm_old=0, trig=0, pend=0, we=0;
    reg [31:0] pend_d=0;
    reg [11:0] nr=0, ns=0, wa=0;
    reg [35:0] wdt=0;
    reg [31:0] reads_total=0, pre_samples=0, pre_reads=0;
    wire wd_ev=wd[34]!=wd_old;
    wire smp_ev=smp_tgl!=smp_old;
    wire loud=l!=16'd0 || r!=16'd0;
    reg vw_old=0;
    reg [1:0] jst=0;
    reg [89:0] jl=0;
    reg [11:0] jp=0;
    reg [31:0] jtotal=0;
    // GB-242 frame journal: ten entries per frame, entry tag in bits 35:32.
    //   0 {frame[15:0], v1f at the start of vertical blanking}   1 {swapped, 15'd0, v1f one clock before FB_SEL changed}
    //   2 draw requested  3 draw executed  4 erase requested  5 erase executed (all free running)
    //   6 sprite dots eligible  7 not transparent  8 raw  (free running)   9 {SPCTL, PRISA}
    reg vbl_old=0, swapped=0;
    reg [1:0] mode_q=0;
    reg [15:0] v1f_q=0, pre=0;
    reg [3:0] fst=0;
    reg [31:0] fw[10];
    always @(posedge clk) begin
        wd_old<=wd[34];smp_old<=smp_tgl;rearm_old<=rearm_tgl;
        we<=0;
        vw_old<=vw[90];
        vbl_old<=vbl;v1f_q<=v1f;
        if(run && mode==2'd2) begin
            if(v1f[15]!=v1f_q[15]) begin pre<=v1f_q;swapped<=1;end
            if(vbl && !vbl_old && fst==0) begin
                fw[0]<={jtotal[15:0],v1f};fw[1]<={swapped,15'd0,pre};
                fw[2]<=fbc[127:96];fw[3]<=fbc[95:64];fw[4]<=fbc[63:32];fw[5]<=fbc[31:0];
                fw[6]<=spc[95:64];fw[7]<=spc[63:32];fw[8]<=spc[31:0];fw[9]<=spr;
                fst<=4'd1;jtotal<=jtotal+1'b1;swapped<=0;
            end
            if(fst!=0) begin
                we<=1;wa<=jp+12'(fst-4'd1);wdt<={fst-4'd1,fw[fst-4'd1]};
                if(fst==4'd10) begin fst<=0;jp<=jp==12'd4080 ? 12'd0 : jp+12'd10;end
                else fst<=fst+4'd1;
            end
        end
        if(run && mode==2'd1) begin
            if(vw[90]!=vw_old && jst==0) begin jl<=vw[89:0];jst<=2'd1;jtotal<=jtotal+1'b1;end
            case(jst)
                2'd1: begin we<=1;wa<=jp;wdt<={2'b01,jl[71:64],8'd0,jl[89:72]};jst<=2'd2;end
                2'd2: begin we<=1;wa<=jp+12'd1;wdt<={2'b10,2'b00,jl[63:32]};jst<=2'd3;end
                2'd3: begin we<=1;wa<=jp+12'd2;wdt<={2'b11,2'b00,jl[31:0]};jst<=2'd0;jp<=jp==12'd4092 ? 12'd0 : jp+12'd3;end
                default:;
            endcase
        end
        if(run && mode==2'd0) begin
            if(smp_ev && !trig) begin
                if(loud) trig<=1;
                else pre_samples<=pre_samples+1'b1;
            end
            if(wd_ev) begin
                if(trig) reads_total<=reads_total+1'b1;
                else pre_reads<=pre_reads+1'b1;
            end
            // A single write port: a read entry wins, the sample waits one cycle.
            if(wd_ev && trig && !nr[11]) begin
                we<=1;wa<={1'b0,nr[10:0]};wdt<={2'd0,wd[33:0]};nr<=nr+1'b1;
            end else if(pend && !ns[11]) begin
                we<=1;wa<={1'b1,ns[10:0]};wdt<={4'd0,pend_d};ns<=ns+1'b1;pend<=0;
            end
            if(smp_ev && (trig || loud) && !ns[11]) begin pend<=1;pend_d<={l,r};end
        end
        if(we) mem[wa]<=wdt;
        // GB-245: the record pointer is shared by the journal modes, so a mode change starts a new capture
        mode_q<=mode;
        if(reset || rearm_tgl!=rearm_old || mode!=mode_q) begin
            trig<=0;pend<=0;we<=0;nr<=0;ns<=0;reads_total<=0;pre_samples<=0;pre_reads<=0;
            jst<=0;jp<=0;jtotal<=0;fst<=0;swapped<=0;
        end
    end
    // Synchronous read port; the counters are read while the core is halted.
    reg [35:0] rq;
    reg [13:0] ri;
    always @(posedge rclk) begin
        rq<=mem[12'((read_index-14'd16)>>1)];
        ri<=read_index;
    end
    always @* begin
        read_data=0;
        if(ri>=14'd16) read_data=ri[0] ? {28'd0,rq[35:32]} : rq[31:0];
        else case(ri)
            0:read_data=32'h31434e53; // SNC1
            1:read_data=3;
            2:read_data={28'd0,mode,pend,trig};
            3:read_data={20'd0,nr};
            4:read_data={20'd0,ns};
            5:read_data=reads_total;
            6:read_data=pre_samples;
            7:read_data=pre_reads;
            8:read_data=2048;
            9:read_data={20'd0,jp};
            10:read_data=jtotal;
            default:;
        endcase
    end
endmodule

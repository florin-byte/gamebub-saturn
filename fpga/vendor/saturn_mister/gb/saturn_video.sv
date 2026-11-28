// GB-197 synthetic 352x240 raster. Remove diagnostic counters in phase F.
// SPDX-License-Identifier: GPL-3.0-or-later
//
// rev2 (Retro Bub 0.1.0 r2.10): the game's picture sits in the middle of the raster. A TV shows the
// whole raster (the platform's integer scale of the framebuffer), so a 224-line picture stood at
// its top with 16 black rows below it, and a 320-dot picture at its left with 32 black columns at
// its right.
//  - Columns: the dots of a 320-dot (640-dot) picture go through a delay of 16 (32) dots, so the
//    black dots before the line's first one come first.
//  - Rows: the frame of a 224-line picture begins 8 lines before the picture's first line. That
//    moment comes from the length of the vertical blank two fields ago (the same field of an
//    interlaced picture). Until two blanks have been measured, or when a blank turns out shorter
//    than expected, the frame begins at the first line as before (the picture is then at the top
//    for that frame).
// The scaler's windows in SaturnCore.scala move with the picture.
//
// rev2 (Retro Bub 0.1.0 r2.12, minuitfranck with Claude): film frames. A film player with a 16.7M-color bitmap
// rewrites one VRAM bank while the beam is in the other one and gives the bank it writes to the CPU for that
// time (VDP2.sv, GB_FILM = input film). This core's CPU side is slower than the console's: in the frame after
// the rewrite began the beam meets a bank that is still the CPU's, nothing is fetched and those lines are black
// (the band in the intro film of Baku Baku Animal, the top strip and the lower half of the Capcom logo film of
// Marvel Super Heroes, one frame for each film frame). A frame that begins while a bank is the CPU's is left
// out: no frame goes to the platform, which shows the last complete one once more. Never two frames in a row,
// so a picture that keeps a bank with the CPU still gets every other frame.
module saturn_video #(parameter int W=352, H=240)(
    input clk, reset, dot, hbl, vbl, pal, interlace, field, onefield,
    input film,                         // a VRAM bank of a 16.7M-color bitmap is the CPU's
    input [1:0] hres, vres,
    input [23:0] rgb,
    output reg [23:0] pixel=0,
    output reg de=0, hblank=1, vblank=1,
    output reg [2:0] mode=0,
    output reg [15:0] bad_line=0, bad_frame=0,
    output reg [127:0] frames=0,
    output reg [15:0] skips=0           // frames left out for a film
);
    localparam int HPAD=(W-320)/2;   // black columns on each side of a 320-dot picture
    localparam int VPAD=(H-224)/2;   // black rows above and below a 224-line picture
    reg hq=1, vq=1, armed=0, in_frame=0, in_line=0, half=0, blank_q=1, hires=0;
    reg center=0, early=0, meas=0, fld1=0, fld2=0;
    reg [9:0] slot=0;
    reg [8:0] rows=0, skip=0;
    reg [8:0] vcnt=0, len1=0, len2=0;   // lines of this vertical blank, of the last one, of the one before
    reg [1:0] seen=0;                   // blanks measured since reset (stops at 2)
    // The player hands the VRAM over with two register writes: film counts for the line it was seen in and the next.
    reg film_s=0, film_p=0, dropped=0;
    wire drop=(film | film_s | film_p) & ~dropped;
    reg [23:0] p1=0, acc=0;
    wire [23:0] pix=blank_q ? 24'd0 : p1;
    function automatic [7:0] avg(input [7:0] a,b);
        avg=8'(({1'b0,a}+{1'b0,b}+9'd1)>>1);
    endfunction
    // The dots, late by HPAD of the raster's columns when the picture is centered.
    wire [23:0] cpix;
    generate if(HPAD>0) begin : g_delay
        reg [23:0] dly [0:2*HPAD-1];
        integer i;
        always @(posedge clk) if(dot) begin
            dly[0]<=pix;
            for(i=1;i<2*HPAD;i=i+1) dly[i]<=dly[i-1];
        end
        assign cpix=!center ? pix : hires ? dly[2*HPAD-1] : dly[HPAD-1];
    end else begin : g_nodelay
        assign cpix=pix;
    end endgenerate
    wire [23:0] outpix=hires ? {avg(acc[23:16],cpix[23:16]),avg(acc[15:8],cpix[15:8]),avg(acc[7:0],cpix[7:0])}:cpix;
    wire vrise=vbl && !vq;
    wire [8:0] vpad=vres==2'd0 ? 9'(VPAD) : 9'd0;
    // This line of the vertical blank is VPAD lines before the picture's first one.
    wire can_early=!early && seen==2'd2 && vpad!=0 && rows==0 && len2>=vpad && vcnt==len2-vpad
                   && !(onefield && interlace && fld2);
    always @(posedge clk) begin
        de<=0;
        if(vbl) armed<=1;
        film_s<=film_s | film;
        if(dot) begin
            hq<=hbl; vq<=vbl; p1<=rgb; blank_q<=hbl|vbl;
            if(in_line) begin
                half<=~half; acc<=cpix;
                if(!hires || half) begin
                    pixel<=outpix; de<=1; slot<=slot+1'b1;
                    if(slot==10'(W-1)) begin
                        in_line<=0; rows<=rows-1'b1;
                        if(rows==1) begin
                            in_frame<=0;

                        end
                    end
                end
            end
            if(hq && !hbl) begin
                film_p<=film_s | film; film_s<=0;
                if(vbl && !vrise && can_early) begin
                    early<=1;
                    if(drop) begin dropped<=1; skips<=skips+1'b1; end
                    else begin
                        dropped<=0; hires<=hres[1]; center<=~hres[0]; mode<={pal,vres!=0,hres[0]};
                        rows<=9'(H); in_frame<=1; skip<=0;
                        in_line<=1;slot<=0;half<=0;
                    end
                end else if(!vbl && armed && !early && !(onefield && interlace && field)) begin
                    armed<=0;
                    if(drop) begin dropped<=1; skips<=skips+1'b1; end
                    else begin
                        dropped<=0; hires<=hres[1]; center<=~hres[0]; mode<={pal,vres!=0,hres[0]};
                        rows<=9'(H); in_frame<=1;
                        // The first active line is already here: skip it too.
                        skip<=vres==2 ? 9'((256-H)/2-1) : 9'd0;
                        if(vres!=2) begin in_line<=1;slot<=0;half<=0;end
                    end
                end else if(rows!=0) begin
                    if(skip!=0) skip<=skip-1'b1;
                    else begin in_line<=1;slot<=0;half<=0;end
                end
                if(vbl && !vrise) vcnt<=vcnt+1'b1;
                if(!vbl && meas) begin
                    meas<=0; len2<=len1; len1<=vcnt; fld2<=fld1; fld1<=field;
                    if(seen!=2'd2) seen<=seen+1'b1;
                end
            end
            if(vrise) begin vcnt<=0; early<=0; meas<=1; end
        end
        hblank<=~in_line; vblank<=~in_frame;
        if(reset) begin
            hq<=1;vq<=1;armed<=0;in_frame<=0;in_line<=0;rows<=0;skip<=0;
            center<=0;early<=0;meas<=0;vcnt<=0;len1<=0;len2<=0;seen<=0;fld1<=0;fld2<=0;
            de<=0;hblank<=1;vblank<=1;bad_line<=0;bad_frame<=0;frames<=0;
            film_s<=0;film_p<=0;dropped<=0;skips<=0;
        end
    end
endmodule

// GB-197 synthetic 352x240 raster. Remove diagnostic counters in phase F.
// SPDX-License-Identifier: GPL-3.0-or-later
module saturn_video #(parameter int W=352, H=240)(
    input clk, reset, dot, hbl, vbl, pal, interlace, field, onefield,
    input [1:0] hres, vres,
    input [23:0] rgb,
    output reg [23:0] pixel=0,
    output reg de=0, hblank=1, vblank=1,
    output reg [2:0] mode=0,
    output reg [15:0] bad_line=0, bad_frame=0,
    output reg [127:0] frames=0
);
    reg hq=1, armed=0, in_frame=0, in_line=0, half=0, blank_q=1, hires=0;
    reg [9:0] slot=0;
    reg [8:0] rows=0, skip=0;
    reg [23:0] p1=0, acc=0;
    wire [23:0] pix=blank_q ? 24'd0 : p1;
    function automatic [7:0] avg(input [7:0] a,b);
        avg=8'(({1'b0,a}+{1'b0,b}+9'd1)>>1);
    endfunction
    wire [23:0] outpix=hires ? {avg(acc[23:16],pix[23:16]),avg(acc[15:8],pix[15:8]),avg(acc[7:0],pix[7:0])}:pix;
    always @(posedge clk) begin
        de<=0;
        if(vbl) armed<=1;
        if(dot) begin
            hq<=hbl; p1<=rgb; blank_q<=hbl|vbl;
            if(in_line) begin
                half<=~half; acc<=pix;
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
                if(armed && !vbl && !(onefield && interlace && field)) begin
                    armed<=0; hires<=hres[1]; mode<={pal,vres!=0,hres[0]};
                    rows<=9'(H); in_frame<=1;
                    // The first active line is already here: skip it too.
                    skip<=vres==2 ? 9'((256-H)/2-1) : 9'd0;
                    if(vres!=2) begin in_line<=1;slot<=0;half<=0;end
                end else if(rows!=0) begin
                    if(skip!=0) skip<=skip-1'b1;
                    else begin in_line<=1;slot<=0;half<=0;end
                end
            end
        end
        hblank<=~in_line; vblank<=~in_frame;
        if(reset) begin
            hq<=1;armed<=0;in_frame<=0;in_line<=0;rows<=0;skip<=0;
            de<=0;hblank<=1;vblank<=1;bad_line<=0;bad_frame<=0;frames<=0;
        end
    end
endmodule

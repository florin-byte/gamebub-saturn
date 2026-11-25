// GB-197: one optional swallowed edge per eight core ticks.
// CE is registered on the free clock; BUFGCE removes complete pulses.
// SPDX-License-Identifier: GPL-3.0-or-later
module saturn_gap #(parameter bit GATE_EN=1, parameter int GAP_DELAY=3)(
    input clk, reset, dot, pal, dotsel, enable,
    output ce,
    output reg tick=1,
    output reg [127:0] gaps=0,
    output reg [31:0] ticks=0
);
    reg [15:0] acc=0;
    reg [3:0] pending=0;
    reg seen=0;
    wire [15:0] inc=enable && GATE_EN ? (pal ? (dotsel ? 16'd3841:16'd38472)
                                                           :(dotsel ? 16'd173:16'd35137)):16'd0;
    wire [16:0] sum={1'b0,acc}+{1'b0,inc};
    assign ce=!(GATE_EN && pending[GAP_DELAY]);
    always @(posedge clk) begin
        tick<=ce;
        pending<={pending[2:0],1'b0};
        if(ce) ticks<=ticks+1'b1;
        else gaps[32*{pal,dotsel}+:32]<=gaps[32*{pal,dotsel}+:32]+1'b1;
        if(!dot) seen<=0;
        if(dot && ce && !seen) begin
            seen<=1;acc<=sum[15:0];pending[0]<=sum[16];
        end
        if(reset) begin acc<=0;pending<=0;seen<=0;tick<=1;ticks<=0;gaps<=0;end
    end
endmodule

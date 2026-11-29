// Simulation-only model of the OPPOSITE_EDGE clock forwarder used by the SDRAM clock output.
module ODDR #(
    parameter DDR_CLK_EDGE = "OPPOSITE_EDGE",
    parameter bit INIT = 1'b0,
    parameter SRTYPE = "SYNC"
)(output reg Q = INIT, input C, CE, D1, D2, R, S);
    always @(posedge C or negedge C) begin
        if (R) Q <= 0;
        else if (S) Q <= 1;
        else if (CE) Q <= C ? D1 : D2;
    end
endmodule

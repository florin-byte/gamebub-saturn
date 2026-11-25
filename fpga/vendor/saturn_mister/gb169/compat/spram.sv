// Replacement for the bram.vhd spram entity used by vdp1_fb.sv.
// Same parameter order and port defaults; defaults are now native SV.
// The VHDL implementation bypasses enable, gates writes with cs, and selects
// all-ones when cs is low. The unused enable port is retained for compatibility.
module spram #(
    parameter integer addr_width=8, data_width=8,
    parameter mem_init_file=" ", mem_name="MEM"
) (
    input var logic clock,
    input var logic [addr_width-1:0] address,
    input var logic [data_width-1:0] data='0,
    input var logic enable=1'b1, wren=1'b0,
    output wire [data_width-1:0] q,
    input var logic cs=1'b1
);
    wire [data_width-1:0] q0;
    altsyncram #(
        .width_a(data_width), .widthad_a(addr_width),
        .numwords_a(1<<addr_width), .operation_mode("SINGLE_PORT"),
        .init_file(mem_init_file)
    ) ram (
        .clock0(clock), .address_a(address), .data_a(data),
        .wren_a(wren && cs), .q_a(q0)
    );
    assign q=cs ? q0 : {data_width{1'b1}};
endmodule

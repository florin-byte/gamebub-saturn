// Pin-level regression wrapper. All traffic and checks live in contract.cpp.
module tb_timing(
    input clk, init, core_ce, g2_en,
    input [7:0] wr_a, wr_b, input rd_a, rd_b,
    input [16:0] addr_a0, addr_b0, input [15:0] addr_a1, addr_b1,
    input [63:0] din_a, din_b,
    input [18:0] ch2addr, input [15:0] ch2din, input [1:0] ch2wr, input ch2rd,
    input g_req, g_we, g_long, input [23:0] g_addr, input [15:0] g_wdata, input [1:0] g_be,
    input [15:0] dq_in,
    output ready, cs, ras, cas, we, oe, output [1:0] bank, mask,
    output [12:0] addr, output [15:0] data,
    output g_ack, g_rvalid, g_rlong, output [15:0] g_rdata, ch2dout,
    output ch2rdy, scsp_overrun, output [15:0] sync_late,
    output [31:0] dout_a0, dout_a1, dout_b0, dout_b1,
    output [3:0] slot, output advance, write_half, write_epoch,
    output [31:0] params,
    output gen_read, gen_lread, scsp_read, scsp_write, gen_write, capture, transfer,
    output pub_vdp, pub_scsp, output [1:0] pub_idx
);
    saturn_sdram #(.SCSP_BANK3(1), .CL2(0), .CLK_HZ(114_583_000)) dut (
        .clk(clk), .clk_sdram(clk), .init(init), .ready(ready),
        .core_ce(core_ce), .g2_en(g2_en), .sync(1'b0), .sync_late(sync_late),
        .addr_a0(addr_a0), .addr_a1(addr_a1), .din_a(din_a), .wr_a(wr_a), .rd_a(rd_a),
        .addr_b0(addr_b0), .addr_b1(addr_b1), .din_b(din_b), .wr_b(wr_b), .rd_b(rd_b),
        .dout_a0(dout_a0), .dout_a1(dout_a1), .dout_b0(dout_b0), .dout_b1(dout_b1),
        .ch2addr(ch2addr), .ch2din(ch2din), .ch2wr(ch2wr), .ch2rd(ch2rd),
        .ch2dout(ch2dout), .ch2rdy(ch2rdy), .ch2rfs(1'b1), .scsp_overrun(scsp_overrun),
        .g_req(g_req), .g_we(g_we), .g_addr(g_addr), .g_wdata(g_wdata), .g_be(g_be),
        .g_burst2(1'b1), .g_ack(g_ack), .g_rdata(g_rdata), .g_rvalid(g_rvalid),
`ifndef GB276_BEFORE
        .g_long(g_long), .g_rlong(g_rlong),      // GB-279
`endif
        .SDRAM_nCS(cs), .SDRAM_nRAS(ras), .SDRAM_nCAS(cas), .SDRAM_nWE(we),
        .SDRAM_BA(bank), .SDRAM_A(addr), .SDRAM_DQM(mask),
        .SDRAM_DQ_IN(dq_in), .SDRAM_DQ_OUT(data), .SDRAM_DQ_OE(oe)
    );
    assign slot = dut.sl;
    assign advance = dut.adv;
`ifdef GB276_BEFORE
    assign write_half = dut.vdp_wr;
`else
    assign write_half = dut.wr_h;
`endif
    assign write_epoch = dut.vdp_wr;
    assign params = {4'(dut.RCD_C), 4'(dut.RP_C), 4'(dut.RAS_C),
                     4'(dut.RC_C), 4'(dut.DAL_C), 4'(dut.RFC_C), 8'd0};
    assign capture = dut.adv && dut.st_num == 15 && ready;
    assign transfer = dut.adv && dut.sl == 15 && dut.run;
    assign gen_read = dut.run && dut.adv && dut.g_rd_c;
`ifdef GB276_BEFORE
    assign gen_lread = 1'b0;
    assign g_rlong = 1'b0;
    wire unused_long = g_long;
`else
    assign gen_lread = dut.run && dut.adv && dut.g_lr_c;   // GB-279: READ 2..4 of a long read
`endif
    assign scsp_read = dut.run && dut.adv && dut.s_rd_c;
    assign scsp_write = dut.run && dut.adv && dut.s_wr_c;
    assign gen_write = dut.run && dut.adv && dut.g_wr_c;
    assign pub_vdp = dut.adv && dut.vt[4].v && dut.vt[4].kind == 0 && dut.vt[4].last;
    assign pub_idx = dut.vt[4].idx;
    assign pub_scsp = dut.adv && ((dut.vt[4].v && dut.vt[4].kind == 1 &&
                       (dut.vt[4].idx[0] != dut.s_gen || dut.s_ripe || dut.s_rd_edge)) ||
                       (!(dut.vt[4].v && dut.vt[4].kind == 1) && dut.s_wait && dut.s_ripe));
endmodule

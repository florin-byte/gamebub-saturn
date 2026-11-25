// GB-185: electrical/register-load models, deliberately not memory controllers.
// Both clocks are related MMCM outputs. No asynchronous clock exceptions apply.
module saturn_sdram_mock #(parameter REQUEST_BITS=449) (
    input wire clk, reset,
    input wire [REQUEST_BITS-1:0] requests,
    input wire [15:0] dq_in,
    output reg [12:0] a,
    output reg [1:0] ba,
    output reg [15:0] dq_out,
    output reg [1:0] dqm,
    output reg direction, cke, cs, ras, cas, we,
    output reg [31:0] mem_q, ra0_q, ra1_q, rb0_q, rb1_q,
    output reg [15:0] vdp1_q, scsp_q, cd_q, cart_q,
    output reg [4:0] ready
);
    // Serialize the complete request snapshot over 16 slots. Every request bit
    // reaches a physical output register; no unused address/control bits vanish.
    localparam SLOT_BITS=(REQUEST_BITS+15)/16;
    reg [16*SLOT_BITS-1:0] captured;
    reg [3:0] slot;
    reg [1:0] latency;
    wire [SLOT_BITS-1:0] payload=captured[slot*SLOT_BITS +: SLOT_BITS];
    wire [31:0] word_data={{(32-SLOT_BITS){1'b0}},payload};
    (* IOB = "TRUE" *) reg [15:0] dq_sample;
    always @(posedge clk) dq_sample <= dq_in;
    always @(posedge clk) begin
        if(reset) begin
            slot<=0; captured<=0; latency<=0; ready<=0;
            a<=0; ba<=0; dq_out<=0; dqm<=0;
            direction<=0; cke<=0; cs<=1; ras<=1; cas<=1; we<=1;
            mem_q<=0; ra0_q<=0; ra1_q<=0; rb0_q<=0; rb1_q<=0;
            vdp1_q<=0; scsp_q<=0; cd_q<=0; cart_q<=0;
        end else begin
            if(slot==0) captured<={{(16*SLOT_BITS-REQUEST_BITS){1'b0}},requests};
            slot<=slot+1'b1;
            latency<=latency+1'b1;
            ready<={5{latency==3}};
            {ba,a,dq_out}<=word_data[30:0];
            dqm<=word_data[1:0]; direction<=word_data[2];
            cke<=1; cs<=word_data[3]; ras<=word_data[4];
            cas<=word_data[5]; we<=word_data[6];
            // Separate response storage per logical client, two 16-bit samples
            // per wide response, preserving pin dependence of every input bit.
            case(slot)
              0: mem_q[15:0]<=dq_sample; 1: mem_q[31:16]<=dq_sample;
              2: ra0_q[15:0]<=dq_sample; 3: ra0_q[31:16]<=dq_sample;
              4: ra1_q[15:0]<=dq_sample; 5: ra1_q[31:16]<=dq_sample;
              6: rb0_q[15:0]<=dq_sample; 7: rb0_q[31:16]<=dq_sample;
              8: rb1_q[15:0]<=dq_sample; 9: rb1_q[31:16]<=dq_sample;
              10: vdp1_q<=dq_sample; 11: scsp_q<=dq_sample;
              12: cd_q<=dq_sample; 13: cart_q<=dq_sample;
              default: begin end
            endcase
        end
    end
endmodule

module saturn_sram_mock (
    input wire clk, reset,
    input wire [16:0] a0,a1,
    input wire [15:0] d0,d1,
    input wire [1:0] we0,we1,
    input wire rd0,rd1,
    input wire [15:0] dq_in,
    output reg [15:0] q0,q1,
    output reg ready,
    output reg [17:0] a,
    output reg [15:0] dq_out,
    output reg [1:0] mask_n,
    output reg direction,ce_n,oe_n,we_n
);
    reg [1:0] phase;
    reg [16:0] addr [0:1];
    reg [15:0] data [0:1];
    reg [1:0] mask [0:1];
    reg [1:0] rd;
    (* IOB = "TRUE" *) reg [15:0] dq_sample;
    always @(posedge clk) dq_sample <= dq_in;
    always @(posedge clk) begin
        if(reset) begin
            phase<=0; ready<=0; q0<=0; q1<=0;
            a<=0; dq_out<=0; mask_n<=3;
            direction<=0; ce_n<=1; oe_n<=1; we_n<=1;
            addr[0]<=0; addr[1]<=0; data[0]<=0; data[1]<=0;
            mask[0]<=0; mask[1]<=0; rd<=0;
        end else begin
            phase<=phase+1'b1;
            ready<=phase==3;
            if(!phase[0]) begin
                addr[0]<=a0; addr[1]<=a1;
                data[0]<=d0; data[1]<=d1;
                mask[0]<=we0; mask[1]<=we1; rd<={rd1,rd0};
                a<={phase[1],addr[phase[1]]};
                dq_out<=data[phase[1]];
                mask_n<=~mask[phase[1]];
                direction<=|mask[phase[1]];
                ce_n<=!(rd[phase[1]] || |mask[phase[1]]);
                oe_n<=!rd[phase[1]];
                we_n<=!(|mask[phase[1]]);
            end else begin
                if(phase[1]) q1<=dq_sample; else q0<=dq_sample;
                we_n<=1;
            end
        end
    end
endmodule

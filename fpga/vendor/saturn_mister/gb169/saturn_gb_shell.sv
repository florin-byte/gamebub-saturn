// GB-185 feasibility shell. Memory traffic is deliberately nonfunctional.
module saturn_gb_shell (
    input wire clk_sys,
    input wire clk_ram,
    input wire reset,
    input wire host_write,
    input wire [11:0] host_address,
    input wire [31:0] host_wdata,
    output reg [31:0] host_rdata,
    input wire [11:0] buttons,
    input wire [15:0] sdram_di,
    output wire [12:0] sdram_a,
    output wire [1:0] sdram_ba,
    output wire [15:0] sdram_do,
    output wire [1:0] sdram_dqm,
    output wire sdram_dir,
    output wire sdram_cke,
    output wire sdram_cs,
    output wire sdram_ras,
    output wire sdram_cas,
    output wire sdram_we,
    input wire [15:0] sram_di,
    output wire [17:0] sram_a,
    output wire [15:0] sram_do,
    output wire [1:0] sram_mask,
    output wire sram_dir,
    output wire sram_ce,
    output wire sram_oe,
    output wire sram_we,
    output wire [7:0] red,
    output wire [7:0] green,
    output wire [7:0] blue,
    output wire pixel_ce,
    output wire hblank,
    output wire vblank,
    output wire [15:0] audio_l,
    output wire [15:0] audio_r
);
wire CLK;
wire RST_N;
wire SYS_CE_F;
wire SYS_CE_R;
wire SRES_N;
wire PAL;
wire [24:0] MEM_A;
wire [31:0] MEM_DI;
wire [31:0] MEM_DO;
wire ROM_CS_N;
wire SRAM_CS_N;
wire RAML_CS_N;
wire RAMH_CS_N;
wire RAMH_BURST;
wire RAMH_RFS;
wire [3:0] MEM_DQM_N;
wire MEM_RD_N;
wire MEM_WAIT_N;
wire [17:0] VDP1_VRAM_A;
wire [15:0] VDP1_VRAM_D;
wire [15:0] VDP1_VRAM_Q;
wire [1:0] VDP1_VRAM_WE;
wire VDP1_VRAM_RD;
wire [8:0] VDP1_VRAM_BLEN;
wire VDP1_VRAM_RDY;
wire [17:0] VDP2_RA0_A;
wire [15:0] VDP2_RA1_A;
wire [63:0] VDP2_RA_D;
wire [7:0] VDP2_RA_WE;
wire VDP2_RA_RD;
wire [31:0] VDP2_RA0_Q;
wire [31:0] VDP2_RA1_Q;
wire [17:0] VDP2_RB0_A;
wire [15:0] VDP2_RB1_A;
wire [63:0] VDP2_RB_D;
wire [7:0] VDP2_RB_WE;
wire VDP2_RB_RD;
wire [31:0] VDP2_RB0_Q;
wire [31:0] VDP2_RB1_Q;
wire SCSP_CE;
wire [17:0] SCSP_RAM_A;
wire [15:0] SCSP_RAM_D;
wire [1:0] SCSP_RAM_WE;
wire SCSP_RAM_RD;
wire SCSP_RAM_CS;
wire [15:0] SCSP_RAM_Q;
wire SCSP_RAM_RFS;
wire SCSP_RAM_RDY;
wire SMPC_CE;
wire TIME_SET;
wire [64:0] RTC;
wire [3:0] SMPC_AREA;
wire SMPC_DOTSEL;
wire [6:0] SMPC_PDR1I;
wire [6:0] SMPC_PDR1O;
wire [6:0] SMPC_DDR1;
wire [6:0] SMPC_PDR2I;
wire [6:0] SMPC_PDR2O;
wire [6:0] SMPC_DDR2;
wire CD_CE;
wire CD_CDATA;
wire CD_HDATA;
wire CD_COMCLK;
wire CD_COMREQ_N;
wire CD_COMSYNC_N;
wire CD_DEMP;
wire [15:0] CD_D;
wire CD_CK;
wire CD_AUDIO;
wire [17:0] CD_RAM_A;
wire [15:0] CD_RAM_D;
wire [1:0] CD_RAM_WE;
wire CD_RAM_RD;
wire CD_RAM_CS;
wire [15:0] CD_RAM_Q;
wire CD_RAM_RDY;
wire [2:0] CART_MODE;
wire [24:0] CART_MEM_A;
wire [15:0] CART_MEM_D;
wire [1:0] CART_MEM_WE;
wire CART_MEM_RD;
wire [15:0] CART_MEM_Q;
wire CART_MEM_RDY;
wire [7:0] R;
wire [7:0] G;
wire [7:0] B;
wire DCLK;
wire HS_N;
wire VS_N;
wire HBL_N;
wire VBL_N;
wire FIELD;
wire INTERLACE;
wire [1:0] HRES;
wire [1:0] VRES;
wire DCE_R;
wire DCE_F;
wire [15:0] SOUND_L;
wire [15:0] SOUND_R;
wire [16:0] FB0_EXT_A;
wire [15:0] FB0_EXT_D;
wire [1:0] FB0_EXT_WE;
wire FB0_EXT_RD;
wire [15:0] FB0_EXT_Q;
wire [16:0] FB1_EXT_A;
wire [15:0] FB1_EXT_D;
wire [1:0] FB1_EXT_WE;
wire FB1_EXT_RD;
wire [15:0] FB1_EXT_Q;
wire FB_EXT_RDY;
reg [31:0] control [0:7];
integer i;
always @(posedge clk_sys) begin
  if (reset) begin
    for (i=0;i<8;i=i+1) control[i] <= 0;
    control[6] <= 32'h0000387f;
    control[0] <= 32'h00003ff9; // EN, screens and sound enabled; reset held.
  end else if (host_write && host_address < 32) control[host_address[4:2]] <= host_wdata;
end
assign CLK = clk_sys;
assign RST_N = !reset && control[0][28];
assign SRES_N = !reset && control[0][29];
assign PAL = control[0][30];
assign CART_MODE = control[1][2:0];
assign SMPC_AREA = control[1][6:3];
assign TIME_SET = control[1][7];
assign RTC = {control[4][0],control[3],control[2]};
assign {CD_CDATA,CD_COMREQ_N,CD_COMSYNC_N,CD_CK,CD_AUDIO,CD_D} = control[5][20:0];
reg phase;
reg [26:0] scsp_acc;
reg [25:0] smpc_acc,cd_acc;
reg scsp_div;
wire scsp_2x = scsp_acc >= 27'd57291667;
always @(posedge clk_sys) begin
  if (reset) begin phase<=0; scsp_acc<=0; smpc_acc<=0; cd_acc<=0; scsp_div<=0; end
  else begin
    phase <= !phase;
    scsp_acc <= scsp_acc + 27'd45158400 - (scsp_2x ? 27'd57291667 : 0);
    if(scsp_2x) begin
      scsp_div <= !scsp_div;
      smpc_acc <= smpc_acc + 26'd4000000 - (smpc_acc>=26'd45158400 ? 26'd45158400 : 0);
      cd_acc <= cd_acc + 26'd40000000 - (cd_acc>=26'd45158400 ? 26'd45158400 : 0);
    end
  end
end
assign SYS_CE_R=phase; assign SYS_CE_F=!phase;
assign SCSP_CE=scsp_2x && scsp_div;
assign SMPC_CE=scsp_2x && smpc_acc>=26'd45158400;
assign CD_CE=scsp_2x && cd_acc>=26'd45158400;
reg [6:0] pad1,pad2;
reg [3:0] pad_nibble;
always @* begin
  case ((SMPC_PDR1O | ~SMPC_DDR1) & 7'h60)
    7'h00: pad_nibble=~buttons[3:0];
    7'h20: pad_nibble=~buttons[7:4];
    7'h40: pad_nibble=~buttons[11:8];
    default: pad_nibble=4'h1;
  endcase
end
always @(posedge clk_sys) begin
  pad1 <= {control[6][13:11],pad_nibble};
  pad2 <= control[6][6:0];
end
assign SMPC_PDR1I=pad1; assign SMPC_PDR2I=pad2;
saturn_gb_machine machine (.OPTIONS(control[0][27:0]),.CLK(CLK),
.RST_N(RST_N),
.SYS_CE_F(SYS_CE_F),
.SYS_CE_R(SYS_CE_R),
.SRES_N(SRES_N),
.PAL(PAL),
.MEM_A(MEM_A),
.MEM_DI(MEM_DI),
.MEM_DO(MEM_DO),
.ROM_CS_N(ROM_CS_N),
.SRAM_CS_N(SRAM_CS_N),
.RAML_CS_N(RAML_CS_N),
.RAMH_CS_N(RAMH_CS_N),
.RAMH_BURST(RAMH_BURST),
.RAMH_RFS(RAMH_RFS),
.MEM_DQM_N(MEM_DQM_N),
.MEM_RD_N(MEM_RD_N),
.MEM_WAIT_N(MEM_WAIT_N),
.VDP1_VRAM_A(VDP1_VRAM_A),
.VDP1_VRAM_D(VDP1_VRAM_D),
.VDP1_VRAM_Q(VDP1_VRAM_Q),
.VDP1_VRAM_WE(VDP1_VRAM_WE),
.VDP1_VRAM_RD(VDP1_VRAM_RD),
.VDP1_VRAM_BLEN(VDP1_VRAM_BLEN),
.VDP1_VRAM_RDY(VDP1_VRAM_RDY),
.VDP2_RA0_A(VDP2_RA0_A),
.VDP2_RA1_A(VDP2_RA1_A),
.VDP2_RA_D(VDP2_RA_D),
.VDP2_RA_WE(VDP2_RA_WE),
.VDP2_RA_RD(VDP2_RA_RD),
.VDP2_RA0_Q(VDP2_RA0_Q),
.VDP2_RA1_Q(VDP2_RA1_Q),
.VDP2_RB0_A(VDP2_RB0_A),
.VDP2_RB1_A(VDP2_RB1_A),
.VDP2_RB_D(VDP2_RB_D),
.VDP2_RB_WE(VDP2_RB_WE),
.VDP2_RB_RD(VDP2_RB_RD),
.VDP2_RB0_Q(VDP2_RB0_Q),
.VDP2_RB1_Q(VDP2_RB1_Q),
.SCSP_CE(SCSP_CE),
.SCSP_RAM_A(SCSP_RAM_A),
.SCSP_RAM_D(SCSP_RAM_D),
.SCSP_RAM_WE(SCSP_RAM_WE),
.SCSP_RAM_RD(SCSP_RAM_RD),
.SCSP_RAM_CS(SCSP_RAM_CS),
.SCSP_RAM_Q(SCSP_RAM_Q),
.SCSP_RAM_RFS(SCSP_RAM_RFS),
.SCSP_RAM_RDY(SCSP_RAM_RDY),
.SMPC_CE(SMPC_CE),
.TIME_SET(TIME_SET),
.RTC(RTC),
.SMPC_AREA(SMPC_AREA),
.SMPC_DOTSEL(SMPC_DOTSEL),
.SMPC_PDR1I(SMPC_PDR1I),
.SMPC_PDR1O(SMPC_PDR1O),
.SMPC_DDR1(SMPC_DDR1),
.SMPC_PDR2I(SMPC_PDR2I),
.SMPC_PDR2O(SMPC_PDR2O),
.SMPC_DDR2(SMPC_DDR2),
.CD_CE(CD_CE),
.CD_CDATA(CD_CDATA),
.CD_HDATA(CD_HDATA),
.CD_COMCLK(CD_COMCLK),
.CD_COMREQ_N(CD_COMREQ_N),
.CD_COMSYNC_N(CD_COMSYNC_N),
.CD_DEMP(CD_DEMP),
.CD_D(CD_D),
.CD_CK(CD_CK),
.CD_AUDIO(CD_AUDIO),
.CD_RAM_A(CD_RAM_A),
.CD_RAM_D(CD_RAM_D),
.CD_RAM_WE(CD_RAM_WE),
.CD_RAM_RD(CD_RAM_RD),
.CD_RAM_CS(CD_RAM_CS),
.CD_RAM_Q(CD_RAM_Q),
.CD_RAM_RDY(CD_RAM_RDY),
.CART_MODE(CART_MODE),
.CART_MEM_A(CART_MEM_A),
.CART_MEM_D(CART_MEM_D),
.CART_MEM_WE(CART_MEM_WE),
.CART_MEM_RD(CART_MEM_RD),
.CART_MEM_Q(CART_MEM_Q),
.CART_MEM_RDY(CART_MEM_RDY),
.R(R),
.G(G),
.B(B),
.DCLK(DCLK),
.HS_N(HS_N),
.VS_N(VS_N),
.HBL_N(HBL_N),
.VBL_N(VBL_N),
.FIELD(FIELD),
.INTERLACE(INTERLACE),
.HRES(HRES),
.VRES(VRES),
.DCE_R(DCE_R),
.DCE_F(DCE_F),
.SOUND_L(SOUND_L),
.SOUND_R(SOUND_R),
.FB0_EXT_A(FB0_EXT_A),
.FB0_EXT_D(FB0_EXT_D),
.FB0_EXT_WE(FB0_EXT_WE),
.FB0_EXT_RD(FB0_EXT_RD),
.FB0_EXT_Q(FB0_EXT_Q),
.FB1_EXT_A(FB1_EXT_A),
.FB1_EXT_D(FB1_EXT_D),
.FB1_EXT_WE(FB1_EXT_WE),
.FB1_EXT_RD(FB1_EXT_RD),
.FB1_EXT_Q(FB1_EXT_Q),
.FB_EXT_RDY(FB_EXT_RDY));
reg [621:0] observed;
always @(posedge clk_sys) observed <= {MEM_A,MEM_DO,ROM_CS_N,SRAM_CS_N,RAML_CS_N,RAMH_CS_N,RAMH_BURST,RAMH_RFS,MEM_DQM_N,MEM_RD_N,VDP1_VRAM_A,VDP1_VRAM_D,VDP1_VRAM_WE,VDP1_VRAM_RD,VDP1_VRAM_BLEN,VDP2_RA0_A,VDP2_RA1_A,VDP2_RA_D,VDP2_RA_WE,VDP2_RA_RD,VDP2_RB0_A,VDP2_RB1_A,VDP2_RB_D,VDP2_RB_WE,VDP2_RB_RD,SCSP_RAM_A,SCSP_RAM_D,SCSP_RAM_WE,SCSP_RAM_RD,SCSP_RAM_CS,SCSP_RAM_RFS,SMPC_DOTSEL,SMPC_PDR1O,SMPC_DDR1,SMPC_PDR2O,SMPC_DDR2,CD_HDATA,CD_COMCLK,CD_DEMP,CD_RAM_A,CD_RAM_D,CD_RAM_WE,CD_RAM_RD,CD_RAM_CS,CART_MEM_A,CART_MEM_D,CART_MEM_WE,CART_MEM_RD,R,G,B,DCLK,HS_N,VS_N,HBL_N,VBL_N,FIELD,INTERLACE,HRES,VRES,DCE_R,DCE_F,SOUND_L,SOUND_R,FB0_EXT_A,FB0_EXT_D,FB0_EXT_WE,FB0_EXT_RD,FB1_EXT_A,FB1_EXT_D,FB1_EXT_WE,FB1_EXT_RD};
always @* begin
  host_rdata=0;
  if(host_address<32) host_rdata=control[host_address[4:2]];
  else case(host_address)
    12'h100: host_rdata=observed[31:0];
    12'h104: host_rdata=observed[63:32];
    12'h108: host_rdata=observed[95:64];
    12'h10c: host_rdata=observed[127:96];
    12'h110: host_rdata=observed[159:128];
    12'h114: host_rdata=observed[191:160];
    12'h118: host_rdata=observed[223:192];
    12'h11c: host_rdata=observed[255:224];
    12'h120: host_rdata=observed[287:256];
    12'h124: host_rdata=observed[319:288];
    12'h128: host_rdata=observed[351:320];
    12'h12c: host_rdata=observed[383:352];
    12'h130: host_rdata=observed[415:384];
    12'h134: host_rdata=observed[447:416];
    12'h138: host_rdata=observed[479:448];
    12'h13c: host_rdata=observed[511:480];
    12'h140: host_rdata=observed[543:512];
    12'h144: host_rdata=observed[575:544];
    12'h148: host_rdata=observed[607:576];
    12'h14c: host_rdata={18'b0,observed[621:608]};
    default: host_rdata=0;
  endcase
end
wire [448:0] requests = {MEM_A,MEM_DO,ROM_CS_N,SRAM_CS_N,RAML_CS_N,RAMH_CS_N,RAMH_BURST,RAMH_RFS,MEM_DQM_N,MEM_RD_N,VDP1_VRAM_A,VDP1_VRAM_D,VDP1_VRAM_WE,VDP1_VRAM_RD,VDP1_VRAM_BLEN,VDP2_RA0_A,VDP2_RA1_A,VDP2_RA_D,VDP2_RA_WE,VDP2_RA_RD,VDP2_RB0_A,VDP2_RB1_A,VDP2_RB_D,VDP2_RB_WE,VDP2_RB_RD,SCSP_RAM_A,SCSP_RAM_D,SCSP_RAM_WE,SCSP_RAM_RD,SCSP_RAM_CS,SCSP_RAM_RFS,CD_RAM_A,CD_RAM_D,CD_RAM_WE,CD_RAM_RD,CD_RAM_CS,CART_MEM_A,CART_MEM_D,CART_MEM_WE,CART_MEM_RD};
saturn_sdram_mock #(.REQUEST_BITS(449)) dram (
.clk(clk_ram),.reset(reset),.requests(requests),.dq_in(sdram_di),
.a(sdram_a),.ba(sdram_ba),.dq_out(sdram_do),.dqm(sdram_dqm),
.direction(sdram_dir),.cke(sdram_cke),.cs(sdram_cs),.ras(sdram_ras),.cas(sdram_cas),.we(sdram_we),
.mem_q(MEM_DI),.ra0_q(VDP2_RA0_Q),.ra1_q(VDP2_RA1_Q),.rb0_q(VDP2_RB0_Q),.rb1_q(VDP2_RB1_Q),
.vdp1_q(VDP1_VRAM_Q),.scsp_q(SCSP_RAM_Q),.cd_q(CD_RAM_Q),.cart_q(CART_MEM_Q),
.ready({MEM_WAIT_N,VDP1_VRAM_RDY,SCSP_RAM_RDY,CD_RAM_RDY,CART_MEM_RDY}));
saturn_sram_mock sram (.clk(clk_sys),.reset(reset),
.a0(FB0_EXT_A),.a1(FB1_EXT_A),.d0(FB0_EXT_D),.d1(FB1_EXT_D),
.we0(FB0_EXT_WE),.we1(FB1_EXT_WE),.rd0(FB0_EXT_RD),.rd1(FB1_EXT_RD),
.q0(FB0_EXT_Q),.q1(FB1_EXT_Q),.ready(FB_EXT_RDY),.dq_in(sram_di),
.a(sram_a),.dq_out(sram_do),.mask_n(sram_mask),.direction(sram_dir),.ce_n(sram_ce),.oe_n(sram_oe),.we_n(sram_we));
assign red=R; assign green=G; assign blue=B;
assign pixel_ce=DCE_R; assign hblank=!HBL_N; assign vblank=!VBL_N;
assign audio_l=SOUND_L; assign audio_r=SOUND_R;
endmodule

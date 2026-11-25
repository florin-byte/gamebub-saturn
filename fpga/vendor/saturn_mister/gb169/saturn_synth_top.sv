// GB-169: area-only OOC shell. Normal Saturn, single SDRAM (RAMH_SLOW=1).
// MEM_*: 25-bit address, 32-bit read/write; BIOS, backup SRAM, RAML/RAMH.
// VDP1_VRAM_*: 18-bit word address, 16-bit data, 2 byte enables, 9-bit burst.
// VDP2_RA/RB*: 18/16-bit addresses, 64-bit write and 2 x 32-bit read per bank.
// SCSP_RAM_*, CD_RAM_*: 18-bit word address, 16-bit read/write, 2 byte enables.
// CART_MEM_*: 25-bit word address, 16-bit read/write, 2 byte enables.
// FB*_EXT_*: remaining off-chip framebuffer area; 17-bit address, 16-bit data.
// Both original 352x256x16 on-chip framebuffer instances are retained below.
// Clock enables, resets, PAL and cartridge selection remain external inputs.
// Debug/video/audio options use the normal startup values from emu.
module saturn_synth_top (
    input wire           CLK,
    input wire           RST_N,
    input wire           SYS_CE_F,
    input wire           SYS_CE_R,
    input wire           SRES_N,
    input wire           PAL,
    output wire [24: 0]   MEM_A,
    input wire [31: 0]   MEM_DI,
    output wire [31: 0]   MEM_DO,
    output wire           ROM_CS_N,
    output wire           SRAM_CS_N,
    output wire           RAML_CS_N,
    output wire           RAMH_CS_N,
    output wire           RAMH_BURST,
    output wire           RAMH_RFS,
    output wire [ 3: 0]   MEM_DQM_N,
    output wire           MEM_RD_N,
    input wire           MEM_WAIT_N,
    output wire [18: 1]   VDP1_VRAM_A,
    output wire [15: 0]   VDP1_VRAM_D,
    input wire [15: 0]   VDP1_VRAM_Q,
    output wire [ 1: 0]   VDP1_VRAM_WE,
    output wire           VDP1_VRAM_RD,
    output wire [ 8: 0]   VDP1_VRAM_BLEN,
    input wire           VDP1_VRAM_RDY,
    output wire [18: 1]   VDP2_RA0_A,
    output wire [16: 1]   VDP2_RA1_A,
    output wire [63: 0]   VDP2_RA_D,
    output wire [ 7: 0]   VDP2_RA_WE,
    output wire           VDP2_RA_RD,
    input wire [31: 0]   VDP2_RA0_Q,
    input wire [31: 0]   VDP2_RA1_Q,
    output wire [18: 1]   VDP2_RB0_A,
    output wire [16: 1]   VDP2_RB1_A,
    output wire [63: 0]   VDP2_RB_D,
    output wire [ 7: 0]   VDP2_RB_WE,
    output wire           VDP2_RB_RD,
    input wire [31: 0]   VDP2_RB0_Q,
    input wire [31: 0]   VDP2_RB1_Q,
    input wire           SCSP_CE,
    output wire [18: 1]   SCSP_RAM_A,
    output wire [15: 0]   SCSP_RAM_D,
    output wire [ 1: 0]   SCSP_RAM_WE,
    output wire           SCSP_RAM_RD,
    output wire           SCSP_RAM_CS,
    input wire [15: 0]   SCSP_RAM_Q,
    output wire           SCSP_RAM_RFS,
    input wire           SCSP_RAM_RDY,
    input wire           SMPC_CE,
    input wire           TIME_SET,
    input wire [64: 0]   RTC,
    input wire [ 3: 0]   SMPC_AREA,
    output wire           SMPC_DOTSEL,
    input wire [ 6: 0]   SMPC_PDR1I,
    output wire [ 6: 0]   SMPC_PDR1O,
    output wire [ 6: 0]   SMPC_DDR1,
    input wire [ 6: 0]   SMPC_PDR2I,
    output wire [ 6: 0]   SMPC_PDR2O,
    output wire [ 6: 0]   SMPC_DDR2,
    input wire           CD_CE,
    input wire           CD_CDATA,
    output wire           CD_HDATA,
    output wire           CD_COMCLK,
    input wire           CD_COMREQ_N,
    input wire           CD_COMSYNC_N,
    output wire           CD_DEMP,
    input wire [15: 0]   CD_D,
    input wire           CD_CK,
    input wire           CD_AUDIO,
    output wire [18: 1]   CD_RAM_A,
    output wire [15: 0]   CD_RAM_D,
    output wire [ 1: 0]   CD_RAM_WE,
    output wire           CD_RAM_RD,
    output wire           CD_RAM_CS,
    input wire [15: 0]   CD_RAM_Q,
    input wire           CD_RAM_RDY,
    input wire [ 2: 0]   CART_MODE,
    output wire [25:1]    CART_MEM_A,
    output wire [15:0]    CART_MEM_D,
    output wire [ 1:0]    CART_MEM_WE,
    output wire           CART_MEM_RD,
    input wire [15:0]    CART_MEM_Q,
    input wire           CART_MEM_RDY,
    output wire [ 7: 0]   R,
    output wire [ 7: 0]   G,
    output wire [ 7: 0]   B,
    output wire           DCLK,
    output wire           HS_N,
    output wire           VS_N,
    output wire           HBL_N,
    output wire           VBL_N,
    output wire           FIELD,
    output wire           INTERLACE,
    output wire [ 1: 0]   HRES,
    output wire [ 1: 0]   VRES,
    output wire           DCE_R,
    output wire           DCE_F,
    output wire [15: 0]   SOUND_L,
    output wire [15: 0]   SOUND_R,
    output wire [17:1] FB0_EXT_A,
    output wire [15:0] FB0_EXT_D,
    output wire [1:0] FB0_EXT_WE,
    output wire FB0_EXT_RD,
    input wire [15:0] FB0_EXT_Q,
    output wire [17:1] FB1_EXT_A,
    output wire [15:0] FB1_EXT_D,
    output wire [1:0] FB1_EXT_WE,
    output wire FB1_EXT_RD,
    input wire [15:0] FB1_EXT_Q,
    input wire FB_EXT_RDY
);
    wire [17: 1] VDP1_FB0_A;
    wire [15: 0] VDP1_FB0_D;
    wire [15: 0] VDP1_FB0_Q;
    wire [ 1: 0] VDP1_FB0_WE;
    wire  VDP1_FB0_RD;
    wire [17: 1] VDP1_FB1_A;
    wire [15: 0] VDP1_FB1_D;
    wire [15: 0] VDP1_FB1_Q;
    wire [ 1: 0] VDP1_FB1_WE;
    wire  VDP1_FB1_RD;
    wire  VDP1_FB_RDY;
    wire  VDP1_FB_MODE3;
    Saturn #(.RAMH_SLOW(1)) saturn (
        .CLK(CLK),
        .RST_N(RST_N),
        .EN(1'b1),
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
        .VDP1_FB0_A(VDP1_FB0_A),
        .VDP1_FB0_D(VDP1_FB0_D),
        .VDP1_FB0_Q(VDP1_FB0_Q),
        .VDP1_FB0_WE(VDP1_FB0_WE),
        .VDP1_FB0_RD(VDP1_FB0_RD),
        .VDP1_FB1_A(VDP1_FB1_A),
        .VDP1_FB1_D(VDP1_FB1_D),
        .VDP1_FB1_Q(VDP1_FB1_Q),
        .VDP1_FB1_WE(VDP1_FB1_WE),
        .VDP1_FB1_RD(VDP1_FB1_RD),
        .VDP1_FB_RDY(VDP1_FB_RDY),
        .VDP1_FB_MODE3(VDP1_FB_MODE3),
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
        .FAST(1'b0),
        .BLUR_MESH(1'b0),
        .SCRN_EN(8'hff),
        .SND_EN(3'b111),
        .DBG_PAUSE(1'b0),
        .DBG_BREAK(1'b0),
        .DBG_RUN(1'b0),
        .DBG_EXT(8'h00)
    );
    wire FB0_EXT_SEL = VDP1_FB_MODE3 ?
        VDP1_FB0_A[17:9] >= 9'd352 : VDP1_FB0_A[9:1] >= 9'd352;
    wire [17:1] FB0_A = VDP1_FB_MODE3 ? VDP1_FB0_A :
        {VDP1_FB0_A[9:1], VDP1_FB0_A[17:10]};
    wire [15:0] FB0_Q;
    vdp1_fb_352x256x16 vdp1_fb0 (
        .clock(CLK), .address(FB0_A), .data(VDP1_FB0_D),
        .wren(VDP1_FB0_WE & {2{~FB0_EXT_SEL}}), .q(FB0_Q)
    );
    assign VDP1_FB0_Q = FB0_EXT_SEL ? FB0_EXT_Q : FB0_Q;
    // Reordered word addresses match emu's SDRAM framebuffer transactions.
    assign FB0_EXT_A = FB0_A;
    assign FB0_EXT_D = VDP1_FB0_D;
    assign FB0_EXT_WE = VDP1_FB0_WE & {2{FB0_EXT_SEL}};
    assign FB0_EXT_RD = VDP1_FB0_RD & FB0_EXT_SEL;
    wire FB1_EXT_SEL = VDP1_FB_MODE3 ?
        VDP1_FB1_A[17:9] >= 9'd352 : VDP1_FB1_A[9:1] >= 9'd352;
    wire [17:1] FB1_A = VDP1_FB_MODE3 ? VDP1_FB1_A :
        {VDP1_FB1_A[9:1], VDP1_FB1_A[17:10]};
    wire [15:0] FB1_Q;
    vdp1_fb_352x256x16 vdp1_fb1 (
        .clock(CLK), .address(FB1_A), .data(VDP1_FB1_D),
        .wren(VDP1_FB1_WE & {2{~FB1_EXT_SEL}}), .q(FB1_Q)
    );
    assign VDP1_FB1_Q = FB1_EXT_SEL ? FB1_EXT_Q : FB1_Q;
    // Reordered word addresses match emu's SDRAM framebuffer transactions.
    assign FB1_EXT_A = FB1_A;
    assign FB1_EXT_D = VDP1_FB1_D;
    assign FB1_EXT_WE = VDP1_FB1_WE & {2{FB1_EXT_SEL}};
    assign FB1_EXT_RD = VDP1_FB1_RD & FB1_EXT_SEL;
    assign VDP1_FB_RDY = FB_EXT_RDY;
endmodule

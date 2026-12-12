`timescale 1ns/1ps
import VDP2_PKG::*;

// Standalone Verilator bench for VDP2 late SCYN2/3 writes and generalized NBG0 film handover.
// Drives VDP2 over its SCU B-bus (no SDRAM, VDP1, or SH-2 required).
module tb_vdp2_late;
    logic CLK = 0, RST_N = 0, RES_N = 0;
    logic CE_R = 0, CE_F = 0;
    logic [15:0] DI = 0;
    wire  [15:0] DO;
    logic CS_N = 1, AD_N = 1, DTEN_N = 1, REQ_N = 1;
    wire  RDY_N, VINT_N, HINT_N, DCE_R, DCE_F, HTIM_N, VTIM_N;
    logic [15:0] FBDI = 0;
    wire  [15:0] FBDO;
    logic PAL = 0, EXLAT_N = 1;
    wire  [17:1] RA0_A, RB0_A;
    wire  [16:1] RA1_A, RB1_A;
    wire  [63:0] RA_D, RB_D;
    wire  [7:0]  RA_WE, RB_WE;
    wire         RA_RD, RB_RD;
    logic [31:0] RA0_Q = 32'h8001_8002, RA1_Q = 32'h8003_8004;
    logic [31:0] RB0_Q = 32'h8005_8006, RB1_Q = 32'h8007_8008;
    wire  [7:0]  R, G, B;
    wire         DCLK, HS_N, VS_N, HBL_N, VBL_N, FIELD, INTERLACE;
    wire  [2:0]  HRES;
    wire  [1:0]  VRES;
    wire  [31:0] GB_DIAG;
    wire  [95:0] GB_SPC;
    wire  [31:0] GB_SPR;
    wire  [90:0] GB_VW;
    wire         GB_FILM;
    logic        FILM_SHOW = 0;
    logic        GB_V2LATE_EN = 1;

    VDP2 dut (
        .CLK(CLK), .RST_N(RST_N), .CE_R(CE_R), .CE_F(CE_F), .RES_N(RES_N),
        .DI(DI), .DO(DO), .CS_N(CS_N), .AD_N(AD_N), .DTEN_N(DTEN_N), .REQ_N(REQ_N), .RDY_N(RDY_N),
        .VINT_N(VINT_N), .HINT_N(HINT_N), .DCE_R(DCE_R), .DCE_F(DCE_F), .HTIM_N(HTIM_N), .VTIM_N(VTIM_N),
        .FBDI(FBDI), .FBDO(FBDO), .PAL(PAL), .EXLAT_N(EXLAT_N),
        .RA0_A(RA0_A), .RA1_A(RA1_A), .RA_D(RA_D), .RA_WE(RA_WE), .RA_RD(RA_RD), .RA0_Q(RA0_Q), .RA1_Q(RA1_Q),
        .RB0_A(RB0_A), .RB1_A(RB1_A), .RB_D(RB_D), .RB_WE(RB_WE), .RB_RD(RB_RD), .RB0_Q(RB0_Q), .RB1_Q(RB1_Q),
        .R(R), .G(G), .B(B), .DCLK(DCLK), .HS_N(HS_N), .VS_N(VS_N), .HBL_N(HBL_N), .VBL_N(VBL_N),
        .FIELD(FIELD), .INTERLACE(INTERLACE), .HRES(HRES), .VRES(VRES),
        .SCRN_EN(8'hFF), .DBG_EXT(8'h00),
        .GB_DIAG(GB_DIAG), .GB_SPC(GB_SPC), .GB_SPR(GB_SPR), .GB_VW(GB_VW),
        .GB_FILM(GB_FILM), .FILM_SHOW(FILM_SHOW), .GB_V2LATE_EN(GB_V2LATE_EN)
    );

    int cyc = 0;
    int fails = 0;

    task automatic step_clk();
        CE_R = (cyc % 2 == 0);
        CE_F = (cyc % 2 == 1);
        #1 CLK = 1;
        #1 CLK = 0;
        cyc++;
    endtask

    // SCU B-bus 16-bit write to VDP2 register space (A[20:18]=3'b110 -> REG_SEL).
    task automatic reg_write(input [8:0] off, input [15:0] val);
        while (cyc % 2 != 0) step_clk();
        CS_N = 0; DTEN_N = 1; AD_N = 1; REQ_N = 1;
        DI = 16'h0C00; // bit15=0, WE_N=0, BURST=0, A[20:9]=12'hC00
        step_clk(); // CE_R
        step_clk(); // CE_F
        DI = {1'b1, 1'b0, 2'b00, 4'b0000, off[8:1]};
        step_clk(); // CE_R
        step_clk(); // CE_F
        AD_N = 0; DTEN_N = 0; REQ_N = 0; DI = val;
        step_clk(); // data write cycle
        CS_N = 1; DTEN_N = 1; AD_N = 1; REQ_N = 1; DI = 0;
        step_clk();
    endtask

    task automatic wait_vcnt(input [8:0] target);
        int guard = 0;
        while (dut.V_CNT !== target) begin
            step_clk();
            guard++;
            if (guard > 3000000) begin
                $display("FAIL: timeout waiting for V_CNT=%0d (stuck at %0d)", target, dut.V_CNT);
                $fatal(1, "timeout");
            end
        end
    endtask

    task automatic wait_new_vcnt(input [8:0] target);
        while (dut.V_CNT === target) step_clk();
        wait_vcnt(target);
    endtask

    task automatic reset_dut();
        RST_N = 0; RES_N = 0; FILM_SHOW = 0; GB_V2LATE_EN = 1;
        for (int i = 0; i < 16; i++) step_clk();
        RST_N = 1; RES_N = 0;
        for (int i = 0; i < 8; i++) step_clk();
        RES_N = 1;
        for (int i = 0; i < 8; i++) step_clk();
        // TVMD: DISP=1, HRES=00 (320), VRES=00 (224)
        reg_write(9'h000, 16'h8000);
    endtask

    task automatic check(input bit cond, input string msg);
        if (!cond) begin
            $display("FAIL: %s (GB_FILM=%0b FILM_C=%b HAND_C=%b N0OFF=%0b START=%0d LATE=%0d BGON=%h MP=%h BM=%b SEEN=%0d,%0d,%0d,%0d)",
                msg, GB_FILM, dut.FILM_C, dut.HAND_C, dut.FILM_N0OFF, dut.N0_START_ON, dut.N0_LATE_ON,
                dut.REGS.BGON, dut.NSxREG[0].MP, dut.N0_BM_BANKS,
                dut.N0_SEEN[0], dut.N0_SEEN[1], dut.N0_SEEN[2], dut.N0_SEEN[3]);
            fails++;
        end else begin
            $display("PASS: %s", msg);
        end
    endtask

    initial begin
        // ============================================================
        // TEST 1: Late SCYN3/SCYN2 writes vs. intentional H-blank split
        // ============================================================
        reset_dut();
        reg_write(9'h020, 16'h000C); // NBG2 + NBG3 ON
        wait_new_vcnt(9'd230); // V-blank
        reg_write(9'h096, 16'h0010); // SCYN3 = 16 in V-blank
        wait_new_vcnt(9'd20);
        check(dut.NY[3].INT >= 11'd19 && dut.NY[3].INT <= 11'd22,
              "T1a: normal V-blank SCYN3 NY[3]~20");

        // Frame 2: no V-blank write, late write at V_CNT=20 -> NY[3] must NOT reset to 0, NSY[3] updates
        wait_new_vcnt(9'd230);
        wait_new_vcnt(9'd20);
        reg_write(9'h096, 16'h0015);
        wait_new_vcnt(9'd25);
        check(dut.NY[3].INT >= 11'd24 && dut.NY[3].INT <= 11'd27 && dut.NSY[3].INT == 11'h015,
              "T1b: late SCYN3 write preserves NY[3] and updates NSY[3]");

        // Frame 3: V-blank write + mid-frame H-blank split at V_CNT=100 -> NY[3] MUST reset to 0
        wait_new_vcnt(9'd230);
        reg_write(9'h096, 16'h0000);
        wait_new_vcnt(9'd100);
        reg_write(9'h096, 16'h0040);
        wait_new_vcnt(9'd102);
        check(dut.NY[3].INT <= 11'd3 && dut.NSY[3].INT == 11'h040,
              "T1c: intentional H-blank SCYN3 split resets NY[3]");

        // Frame 4: GB_V2LATE_EN=0 reverts late SCYN3 write to original NY[3] reset behavior
        GB_V2LATE_EN = 0;
        wait_new_vcnt(9'd230);
        wait_new_vcnt(9'd20);
        reg_write(9'h096, 16'h0010);
        wait_new_vcnt(9'd25);
        check(dut.NY[3].INT <= 11'd6,
              "T1d: GB_V2LATE_EN=0 restores original NY[3] reset on late SCYN3 write");
        GB_V2LATE_EN = 1;

        // Frame 5: late SCYN2 (0x092) write at V_CNT=20 -> NY[2] must NOT reset, NSY[2] updates
        wait_new_vcnt(9'd230);
        wait_new_vcnt(9'd20);
        reg_write(9'h092, 16'h0022);
        wait_new_vcnt(9'd25);
        check(dut.NY[2].INT >= 11'd24 && dut.NY[2].INT <= 11'd27 && dut.NSY[2].INT == 11'h022,
              "T1e: late SCYN2 write preserves NY[2] and updates NSY[2]");

        // ============================================================
        // TEST 2: CHCN=3 (32,768-color bitmap) NBG0 bank handover + RBG0 & unused A1 exclusion
        // ============================================================
        reset_dut();
        // RAMCTL: VRAMD=1 (bit8), VRBMD=1 (bit9), RDBSB0=11 (bits5:4), RDBSB1=11 (bits7:6) -> RBG0 owns Bank B
        reg_write(9'h00E, 16'h03F0);
        // CHCTLA: N0BMEN=1 (bit1), N0CHCN=3 (bits6:4), N0BMSZ=00 (bits3:2) -> 512x256 16bpp bitmap = 2 banks (A0, A1)
        reg_write(9'h028, 16'h0032);
        // MPOFN: N0MP=0 (Bank A0+A1)
        reg_write(9'h03C, 16'h0000);
        // PRINA: N0PRIN=5
        reg_write(9'h0F8, 16'h0005);
        // CYCA0 = 4444 EEEE (NBG0 + CPU), CYCA1 = EEEE EEEE (unused A1), CYCB0/B1 = EEEE EEEE (RBG0)
        reg_write(9'h010, 16'h4444);
        reg_write(9'h012, 16'hEEEE);
        reg_write(9'h014, 16'hEEEE);
        reg_write(9'h016, 16'hEEEE);
        reg_write(9'h018, 16'hEEEE);
        reg_write(9'h01A, 16'hEEEE);
        reg_write(9'h01C, 16'hEEEE);
        reg_write(9'h01E, 16'hEEEE);
        // BGON: N0ON=1, N3ON=1, R0ON=1
        reg_write(9'h020, 16'h0019);

        wait_new_vcnt(9'd10);
        wait_new_vcnt(9'd230); // end of frame 1
        check(GB_FILM == 1'b0,
              "T2a: unused A1=EEEE and RBG0 B0/B1=EEEE do NOT trigger GB_FILM");

        // In V-blank, CPU takes over Bank A0 (CYCA0 = EEEE EEEE)
        reg_write(9'h010, 16'hEEEE);
        reg_write(9'h012, 16'hEEEE);
        step_clk(); step_clk();
        check(GB_FILM == 1'b1,
              "T2b: CHCN=3 bitmap Bank A0 handover (4444 EEEE -> EEEE EEEE) asserts GB_FILM=1");

        // Verify FILM_SHOW=1 restores VCPA0 to 4444 EEEE (4 N0CH slots, 4 CPU slots)
        FILM_SHOW = 1;
        wait_new_vcnt(9'd10);
        begin
            int n0ch_cnt = 0, cpu_cnt = 0;
            while (!dut.NCH_FETCH) step_clk();
            for (int d = 0; d < 8; d++) begin
                while (!DCE_R) step_clk();
                if (dut.VCPA0 == VCP_N0CH) n0ch_cnt++;
                if (dut.VCPA0 == VCP_CPU)  cpu_cnt++;
                step_clk();
            end
            check(n0ch_cnt == 4 && cpu_cnt == 4,
                  $sformatf("T2c: FILM_SHOW restores 4444 EEEE (got N0CH=%0d CPU=%0d)", n0ch_cnt, cpu_cnt));
        end
        FILM_SHOW = 0;

        // Restore CYCA0 = 4444 EEEE -> GB_FILM drops to 0
        reg_write(9'h010, 16'h4444);
        reg_write(9'h012, 16'hEEEE);
        step_clk(); step_clk();
        check(GB_FILM == 1'b0,
              "T2d: restoring CYCA0=4444 EEEE clears GB_FILM");

        // ============================================================
        // TEST 3: Ping-pong double-buffered 16bpp bitmap (Bank A <-> Bank B)
        // ============================================================
        reset_dut();
        reg_write(9'h00E, 16'h0000); // VRAMD=0, VRBMD=0, no RBG0
        reg_write(9'h028, 16'h0032); // N0BMEN=1, CHCN=3, BMSZ=00 (256 KB = 2 banks)
        reg_write(9'h0F8, 16'h0005); // N0PRIN=5
        reg_write(9'h020, 16'h0001); // N0ON=1
        // Frame 1: Display Bank A (MP=0), CPU writes Bank B (CYCB=EEEE)
        reg_write(9'h03C, 16'h0000);
        reg_write(9'h010, 16'h4444); reg_write(9'h012, 16'hEEEE);
        reg_write(9'h018, 16'hEEEE); reg_write(9'h01A, 16'hEEEE);
        wait_new_vcnt(9'd10);
        wait_new_vcnt(9'd230);
        check(GB_FILM == 1'b0,
              "T3a: ping-pong frame 1 (disp A, write B) GB_FILM=0");
        // Frame 2: Flip to Bank B (MP=2), CPU writes Bank A (CYCA=EEEE)
        reg_write(9'h03C, 16'h0002);
        reg_write(9'h018, 16'h4444); reg_write(9'h01A, 16'hEEEE);
        reg_write(9'h010, 16'hEEEE); reg_write(9'h012, 16'hEEEE);
        step_clk(); step_clk();
        check(GB_FILM == 1'b0,
              "T3b: ping-pong frame 2 (disp B, write A) GB_FILM=0");
        wait_new_vcnt(9'd10);
        wait_new_vcnt(9'd230);
        // Frame 3: Overrun — flip to Bank A (MP=0) while CYCA is still EEEE -> MUST assert GB_FILM=1
        reg_write(9'h03C, 16'h0000);
        step_clk(); step_clk();
        check(GB_FILM == 1'b1,
              "T3c: ping-pong overrun (MP=0 while CYCA=EEEE) asserts GB_FILM=1");

        // ============================================================
        // TEST 4: Co-resident NBG3 (PREV_CYCA0 = 4444 37EE) preserved during FILM_SHOW
        // ============================================================
        reset_dut();
        reg_write(9'h00E, 16'h0100); // VRAMD=1
        reg_write(9'h028, 16'h0032); // N0BMEN=1, CHCN=3
        reg_write(9'h03C, 16'h0000);
        reg_write(9'h0F8, 16'h0005);
        reg_write(9'h010, 16'h4444); reg_write(9'h012, 16'h37EE);
        reg_write(9'h020, 16'h0009); // N0ON + N3ON
        wait_new_vcnt(9'd10);
        wait_new_vcnt(9'd230);
        // Handover: N0 replaced with EEEE, NBG3 kept (EEEE 37EE)
        reg_write(9'h010, 16'hEEEE); reg_write(9'h012, 16'h37EE);
        step_clk(); step_clk();
        check(GB_FILM == 1'b1,
              "T4a: partial-E handover (4444 37EE -> EEEE 37EE) asserts GB_FILM=1");
        FILM_SHOW = 1;
        wait_new_vcnt(9'd10);
        begin
            int n0 = 0, n3p = 0, n3c = 0, cp = 0;
            while (!dut.NCH_FETCH) step_clk();
            for (int d = 0; d < 8; d++) begin
                while (!DCE_R) step_clk();
                if (dut.VCPA0 == VCP_N0CH) n0++;
                if (dut.VCPA0 == VCP_N3PN) n3p++;
                if (dut.VCPA0 == VCP_N3CH) n3c++;
                if (dut.VCPA0 == VCP_CPU)  cp++;
                step_clk();
            end
            check(n0 == 4 && n3p == 1 && n3c == 1 && cp == 2,
                  $sformatf("T4b: FILM_SHOW preserves NBG3+CPU (n0=%0d n3p=%0d n3c=%0d cp=%0d)", n0, n3p, n3c, cp));
        end
        FILM_SHOW = 0;

        // ============================================================
        // TEST 5: Cell mode (BMEN=0) handover detection
        // ============================================================
        reset_dut();
        reg_write(9'h00E, 16'h0100); // VRAMD=1
        reg_write(9'h028, 16'h0030); // N0BMEN=0, CHCN=3 (16bpp cell mode)
        reg_write(9'h03C, 16'h0000); // MP=0 (PN in A0)
        reg_write(9'h0F8, 16'h0005);
        reg_write(9'h010, 16'h0444); reg_write(9'h012, 16'h4EEE); // PN + 4x CH in A0
        reg_write(9'h020, 16'h0001); // N0ON=1
        wait_new_vcnt(9'd10);
        wait_new_vcnt(9'd230); // Frame 1 arms N0_SEEN[0] and PREV_HAS_N0PN[0]
        // Frame 2 (training overrun): CYCA0=EEEE EEEE across frame start, restored at line 20
        reg_write(9'h010, 16'hEEEE); reg_write(9'h012, 16'hEEEE);
        wait_new_vcnt(9'd20);
        reg_write(9'h010, 16'h0444); reg_write(9'h012, 16'h4EEE);
        wait_new_vcnt(9'd230); // end of frame 2 sets N0_MISS[0]
        // Frame 3 (overrun): CYCA0=EEEE EEEE in V-blank -> GB_FILM must assert
        reg_write(9'h010, 16'hEEEE); reg_write(9'h012, 16'hEEEE);
        step_clk(); step_clk();
        check(GB_FILM == 1'b1,
              "T5: cell-mode (BMEN=0) handover asserts GB_FILM=1");

        // ============================================================
        // TEST 6: FILM_N0OFF (N0ON toggled off during upload) vs. H-blank split
        // ============================================================
        reset_dut();
        reg_write(9'h0F8, 16'h0005); // N0PRIN=5
        // Legitimate H-blank split: ALWAYS N0ON=0 at V_CNT=0, N0ON=1 at V_CNT=40 -> never asserts GB_FILM
        for (int f = 0; f < 3; f++) begin
            wait_new_vcnt(9'd230);
            reg_write(9'h020, 16'h0000);
            wait_new_vcnt(9'd5);
            check(GB_FILM == 1'b0,
                  $sformatf("T6a_f%0d: legitimate H-blank split (always OFF at line 0) GB_FILM=0", f));
            wait_new_vcnt(9'd40);
            reg_write(9'h020, 16'h0001);
        end
        // FMV pattern: Frame A starts ON, Frame B starts OFF & turns ON at line 25 (trains),
        // Frame C starts ON, Frame D starts OFF -> GB_FILM=1
        wait_new_vcnt(9'd230); reg_write(9'h020, 16'h0001); // Frame A: ON at line 0
        wait_new_vcnt(9'd10);
        wait_new_vcnt(9'd230); reg_write(9'h020, 16'h0000); // Frame B: OFF at line 0, ON at line 25
        wait_new_vcnt(9'd25);  reg_write(9'h020, 16'h0001);
        wait_new_vcnt(9'd230); reg_write(9'h020, 16'h0001); // Frame C: ON at line 0
        wait_new_vcnt(9'd10);
        wait_new_vcnt(9'd230); reg_write(9'h020, 16'h0000); // Frame D: OFF in V-blank (overrun)
        step_clk(); step_clk();
        check(GB_FILM == 1'b1,
              "T6b: FMV N0ON=0 upload overrun asserts GB_FILM=1");

        // Verify GB_V2LATE_EN=0 disables generalized film handover
        GB_V2LATE_EN = 0;
        step_clk();
        check(GB_FILM == 1'b0,
              "T6c: GB_V2LATE_EN=0 disables generalized film handover");

        if (fails == 0) begin
            $display("PASS");
        end else begin
            $display("FAIL: %0d checks failed", fails);
            $fatal(1, "%0d checks failed", fails);
        end
        $finish;
    end
endmodule

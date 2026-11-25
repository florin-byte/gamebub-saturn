// GB-202 lean passive diagnostics; v4 retains the GB-201 host window.
// GB-227 (v7): reset line edges, SMPC journal without INTBACK, frame period, platform words.
// Little-endian 32-bit words. All source signals are registered before use.
module saturn_diag #(
    parameter integer CLK_HZ=57291667,
    parameter integer SNAP0_MS=500, SNAP1_MS=2000, SNAP2_MS=10000,
    parameter [31:0] CORE_ID=32'h53415431
)(
    input clk, reset, rst_sys, run, freeze,
    input [127:0] memory_probes,
    input ctrl_write,
    input [31:0] ctrl_wdata,
    input [1023:0] cd_diag,
    input [511:0] drive_diag, platform_diag,
    input [127:0] mode_frames, cd_log_entry,
    input cd_log_event,
    input [255:0] msh, smpc, ssh,
    input [31:0] resets, video_regs, status,
    input [767:0] arb,
    input mem_wait_n, smpc_ce, hbl, vbl, dce, de,
    input [23:0] rgb,
    input [31:0] sound,
    input snd_we,
    input [18:1] snd_addr,
    input [63:0] cdr_probe,
    input [63:0] cd_loss,
    input [9:0] read_index,
    output reg [31:0] read_data
);
    reg started=0, stopped=0;
    reg [31:0] ms=0, tick=0;
    reg [31:0] live[160];
    (* ram_style="distributed" *) reg [63:0] commands[16];
    reg [31:0] cmd_count=0, exception_count=0;
    reg [31:0] first_exception=32'hffffffff;
    reg [31:0] rgb_count=0, audio_count=0, state_sticky=0;
    reg [7:0] reset_ever=0;
    reg cmd_old=0, exc_old=0;
    // GB-227: reset line edges (live 64..87 as in v2), the last falling edge, frame period, DOTSEL changes.
    reg [7:0] res_old=0, fall_mask=0;
    reg [31:0] res_first[8], res_last[8], res_cnt[8];
    reg [31:0] fall_pc=0, fall_ms=0, smpc_total=0;
    reg [31:0] fp_cnt=0, fp_last=0, fp_min=32'hffffffff, fp_max=0, fp_frames=0, fp_jumps=0, dotsel_changes=0;
    reg vbl_old=0, dotsel_old=0;
    reg [31:0] ssh_pc_old=0, ssh_changes=0;   // GB-232: slave SH-2 PC and how often it moved
    wire [31:0] fp_diff=fp_cnt>fp_last ? fp_cnt-fp_last : fp_last-fp_cnt;
    wire active=started && !stopped;
    // GB-205: CD command journal restored from GB-201 (48 x 128 bits, LUTRAM).
    (* ram_style="distributed" *) reg [31:0] cd_log[256];
    reg [127:0] log_pending=0;
    reg [31:0] log_count=0;
    reg [1:0] log_word=0;
    reg [5:0] log_slot=0;
    reg log_busy=0;
    always @(posedge clk) begin
        if(cd_log_event && !log_busy && !stopped) begin
            log_pending<=cd_log_entry;log_busy<=1;log_word<=0;
        end
        if(log_busy) begin
            cd_log[{log_slot,log_word}]<=log_pending[32*log_word+:32];
            log_word<=log_word+1'b1;
            if(log_word==3) begin log_busy<=0;log_count<=log_count+1'b1;log_slot<=log_slot==47 ? 0 : log_slot+1'b1;end
        end
        if(reset) begin log_busy<=0;log_count<=0;log_slot<=0;end
    end
    // GB-205: sound RAM writes into the 68000 driver area (byte 0x01000-0x05FFF).
    reg snd_we_old=0;
    reg [31:0] snd_drv_writes=0, snd_all_writes=0, snd_drv_first_ms=32'hffffffff, snd_drv_last_ms=0;
    reg [31:0] snd_last_addr=0;
    wire snd_in_drv=({snd_addr,1'b0}>=19'h01000) && ({snd_addr,1'b0}<19'h06000);
    always @(posedge clk) begin
        snd_we_old<=snd_we;
        if(active && snd_we && !snd_we_old) begin
            snd_all_writes<=snd_all_writes+1'b1;
            snd_last_addr<={13'd0,snd_addr,1'b0};
            if(snd_in_drv) begin
                snd_drv_writes<=snd_drv_writes+1'b1;
                if(snd_drv_writes==0) snd_drv_first_ms<=ms;
                snd_drv_last_ms<=ms;
            end
        end
        if(reset) begin snd_drv_writes<=0;snd_all_writes<=0;snd_drv_first_ms<=32'hffffffff;snd_drv_last_ms<=0;end
    end
    always @(posedge clk) begin
        if(reset) begin started<=0;stopped<=0;end
        else begin
            if(!rst_sys) started<=1;
            if(started && (freeze || !run)) stopped<=1;
        end
        if(active) begin
            if(tick==CLK_HZ/1000-1) begin tick<=0;ms<=ms+1'b1;end
            else tick<=tick+1'b1;
            state_sticky<=state_sticky | status;
            reset_ever<=reset_ever | resets[7:0];
            if(msh[103] && !exc_old) begin
                exception_count<=exception_count+1'b1;
                if(exception_count==0) first_exception<=msh[31:0];
            end
            exc_old<=msh[103];
            // GB-227: INTBACK (0x10) comes every frame and would fill the journal.
            if(smpc[128] && !cmd_old) begin
                smpc_total<=smpc_total+1'b1;
                if(smpc[103:96]!=8'h10) begin
                    commands[cmd_count[3:0]]<={ms,smpc[127:96]};cmd_count<=cmd_count+1'b1;
                end
            end
            for(integer i=0;i<8;i=i+1) if(resets[i]!=res_old[i]) begin
                res_cnt[i]<=res_cnt[i]+1'b1;res_last[i]<=ms;
                if(res_cnt[i]==0) res_first[i]<=ms;
            end
            if(|(res_old & ~resets[7:0])) begin
                fall_pc<=msh[31:0];fall_mask<=res_old & ~resets[7:0];fall_ms<=ms;
            end
            res_old<=resets[7:0];
            fp_cnt<=fp_cnt+1'b1;
            if(vbl && !vbl_old) begin
                fp_frames<=fp_frames+1'b1;fp_cnt<=1;
                if(fp_frames>=2) begin
                    fp_last<=fp_cnt;
                    if(fp_cnt<fp_min) fp_min<=fp_cnt;
                    if(fp_cnt>fp_max) fp_max<=fp_cnt;
                    if(fp_frames>=3 && fp_diff>32'd16) fp_jumps<=fp_jumps+1'b1;
                end
            end
            vbl_old<=vbl;
            ssh_pc_old<=ssh[31:0];
            if(ssh[31:0]!=ssh_pc_old) ssh_changes<=ssh_changes+1'b1;
            if(status[7]!=dotsel_old) dotsel_changes<=dotsel_changes+1'b1;
            dotsel_old<=status[7];
            cmd_old<=smpc[128];
            if(de && |rgb) rgb_count<=rgb_count+1'b1;
            if(|sound) audio_count<=audio_count+1'b1;
        end
        if(!stopped) begin
            for(integer i=0;i<160;i=i+1) live[i]<=0;
            live[0]<=ms;live[1]<=status;live[2]<=state_sticky;
            live[3]<=resets;live[4]<={24'd0,reset_ever};
            live[9]<=exception_count;live[10]<=first_exception;
            live[15]<=cmd_count;live[19]<=video_regs;
            live[24]<=rgb_count;live[25]<=audio_count;
            for(integer i=0;i<4;i=i+1) live[136+i]<=memory_probes[32*i+:32];
            live[140]<=snd_drv_writes;live[141]<=snd_drv_first_ms;
            live[142]<=snd_drv_last_ms;live[143]<=snd_all_writes;live[144]<=snd_last_addr;
            live[145]<=cdr_probe[31:0];live[146]<=cdr_probe[63:32];
            live[147]<=cd_loss[31:0];live[148]<=cd_loss[63:32];
            for(integer i=0;i<8;i=i+1) begin
                live[64+3*i]<=res_first[i];live[65+3*i]<=res_last[i];live[66+3*i]<=res_cnt[i];
            end
            live[88]<=fall_pc;live[89]<={24'd0,fall_mask};live[90]<=fall_ms;live[91]<=smpc_total;
            live[92]<=fp_last;live[93]<=fp_min;live[94]<=fp_max;live[95]<=fp_frames;live[96]<=fp_jumps;
            live[97]<=dotsel_changes;
            live[98]<=ssh[31:0];live[99]<=ssh_changes;
        end
        if(reset) begin
            for(integer i=0;i<8;i=i+1) begin res_first[i]<=32'hffffffff;res_last[i]<=32'hffffffff;res_cnt[i]<=0;end
            res_old<=0;fall_mask<=0;fall_pc<=0;fall_ms<=0;smpc_total<=0;
            fp_cnt<=0;fp_last<=0;fp_min<=32'hffffffff;fp_max<=0;fp_frames<=0;fp_jumps<=0;dotsel_changes<=0;
            ssh_changes<=0;
        end
        read_data<=0;
        if(read_index==0) read_data<=32'h47414944;
        else if(read_index==1) read_data<=7;
        else if(read_index==9) read_data<=log_count;
        else if(read_index==2) read_data<=CORE_ID;
        else if(read_index==3) read_data<=4096;
        else if(read_index==4) read_data<=CLK_HZ;
        else if(read_index>=32 && read_index<192) read_data<=live[read_index-32];
        else if(read_index>=672 && read_index<704) read_data<=cd_diag[32*(read_index-672)+:32];
        else if(read_index>=704 && read_index<720) read_data<=drive_diag[32*(read_index-704)+:32];
        else if(read_index>=720 && read_index<736) read_data<=platform_diag[32*(read_index-720)+:32];
        else if(read_index>=768 && read_index<960) read_data<=cd_log[8'(read_index-768)];
        else if(read_index>=960 && read_index<992)
            read_data<=commands[4'(cmd_count>=16 ? cmd_count-16+read_index[4:1] : {1'b0,read_index[4:1]})][32*read_index[0]+:32];
    end
endmodule

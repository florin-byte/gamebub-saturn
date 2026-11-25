// GB-201 passive recorder. All CPU/SCU taps are registered at their source.
// Host words and file words are little endian. Unwritten RAM is unspecified.
module saturn_trace (
    input clk, reset, run, halt, sample,
    input [255:0] msh, ssh, smpc,
    input [127:0] scu, cd_entry,
    input cd_valid, cfg_write,
    input [1:0] cfg_index,
    input [31:0] cfg_data,
    input [12:0] read_index,
    output reg [31:0] read_data
);
    // One simple-dual-port 512 x 128 RAM: four 512 x 36 RAMB18 = two RAMB36.
    (* ram_style="block" *) reg [127:0] records[512];
    reg [127:0] rq;
    reg [31:0] ticks=0, bc=0, uc=0, ec=0, rc=0, last_bus=0;
    reg [31:0] dropped_bus=0, dropped_branch=0;
    reg [31:0] watch_pc=0, watch_addr=0, post_count=8, left_count=0;
    reg [1:0] watch_enable=0;
    reg far_mode=1, smpc_enable=1, slave_ili_enable=0;
    reg [7:0] smpc_match=8'h0f;
    reg started=0, frozen=0, triggered=0;
    reg [31:0] trigger_time=0, trigger_pc=0, trigger_reason=0;
    reg [31:0] pc1=0, pc2=0, old_scu=0, event_collisions=0;
    reg [15:0] ir1=0, ir2=0;
    reg pc_valid=0, pc2_valid=0, smpc_old=0;
    wire fetch=sample && msh[64];
    wire bus_valid=sample && msh[65];
    wire [31:0] bus_data=msh[96] ? {msh[127:126],msh[95:66]} : msh[191:160];
    wire delayed=(ir2[15:12]==4'ha || ir2[15:12]==4'hb ||
                  ir2==16'h000b || ir2==16'h002b ||
                  (ir2 & 16'hf0df)==16'h400b ||
                  (ir2 & 16'hf0df)==16'h0003 ||
                  (ir2 & 16'hfd00)==16'h8d00);
    wire branch_valid=fetch && pc_valid && msh[31:0]!=pc1+2;
    wire [31:0] branch_pc=pc2_valid && delayed ? pc2 : pc1;
    wire [15:0] branch_ir=pc2_valid && delayed ? ir2 : ir1;
    // Source flags: ILI master/slave, vector master/slave, watch PC/write.
    wire [5:0] reasons={bus_valid && msh[96] && watch_enable[1] && msh[159:128]==watch_addr,
        fetch && watch_enable[0] && msh[31:0]==watch_pc,
        sample && ssh[104], sample && msh[104], sample && ssh[103], sample && msh[103]};
    wire smpc_event=sample && smpc[128] && !smpc_old;
    wire scu_event=sample && scu[31:0]!=old_scu;
    wire event_valid=far_mode ? smpc_event : cd_valid || smpc_event || scu_event || (|reasons);
    wire branch_selected=branch_valid && (!far_mode ||
        ((branch_pc[28:20]==0) != (msh[28:20]==0)));
    wire bus_selected=bus_valid && !far_mode;
    wire smpc_trigger=smpc_enable && smpc_event && smpc[103:96]==smpc_match;
    wire [6:0] trigger_sources={smpc_trigger,reasons};
    wire trigger_valid=smpc_trigger || |(reasons & {4'b1100,slave_ili_enable,1'b1});
    // One composite event per cycle. In full mode CD payload wins; far mode keeps SMPC only.
    wire [31:0] event_flags={smpc[103:96],scu[19:16],6'd0,reasons,
                             4'd0,(!far_mode && scu_event),smpc_event,(!far_mode && cd_valid),1'b0};
    wire [63:0] event_payload=!far_mode && cd_valid ? cd_entry[63:0] :
                              !far_mode && scu_event ? scu[95:32] : {ssh[31:0],msh[31:0]};
    wire capture=started && run && !frozen;
    // A single write port; events win, then full source/target PC, then bus.
    // Suppressed lower-priority samples are counted explicitly in the header.
    wire available=capture && (!triggered || left_count!=0);
    wire take_e=available && event_valid;
    wire take_b=available && !event_valid && branch_selected;
    wire take_u=available && !event_valid && !branch_selected && bus_selected;
    wire taken=take_e || take_b || take_u;
    wire [31:0] bus_delta=ticks-last_bus;
    wire [29:0] delta30=|bus_delta[31:30] ? 30'h3fffffff : bus_delta[29:0];
    wire rearm=cfg_write && cfg_index==0 && cfg_data[0];
    always @(posedge clk) begin
        if(run && !frozen) ticks<=ticks+1'b1;
        if(run) started<=1;
        if(started && halt) frozen<=1;
        if(sample) begin
            old_scu<=scu[31:0]; smpc_old<=smpc[128];
            if(fetch) begin
                pc2<=pc1; ir2<=ir1; pc2_valid<=pc_valid;
                pc1<=msh[31:0]; ir1<=msh[47:32]; pc_valid<=1;
            end
        end
        if(available && bus_selected && !take_u) dropped_bus<=dropped_bus+1'b1;
        if(available && branch_selected && !take_b) dropped_branch<=dropped_branch+1'b1;
        if(taken) rc<=rc+1'b1;
        if(take_b) begin
            records[rc[8:0]]<={2'd0,14'd0,branch_ir,ticks,msh[31:0],branch_pc}; bc<=bc+1'b1;
        end else if(take_u) begin
            records[rc[8:0]]<={2'd1,delta30,22'd0,msh[110],msh[109:106],msh[105],msh[104],
                              msh[103],msh[96],1'b1,bus_data,msh[159:128]};
            uc<=uc+1'b1;last_bus<=ticks;
        end else if(take_e) begin
            // Event flags 19:18 are reserved zero; pack them out to make room for type.
            records[rc[8:0]]<={2'd2,event_flags[31:20],event_flags[17:0],event_payload,ticks};
            ec<=ec+1'b1;
            if(!far_mode && cd_valid && (scu_event || smpc_event)) event_collisions<=event_collisions+1'b1;
        end
        // GB-205: vector fetches (bits 3:2) are recorded but never trigger;
        // every interrupt fetches a vector. Slave ILI is opt-in; SMPC is configurable.
        if(capture && !triggered && trigger_valid) begin
            triggered<=1;trigger_time<=ticks;trigger_pc<=msh[31:0];
            trigger_reason<={25'd0,trigger_sources};left_count<=post_count;
            if(post_count==0) frozen<=1;
        end else if(capture && triggered && taken!=0) begin
            left_count<=left_count-32'(taken);
            if(left_count<=32'(taken)) frozen<=1;
        end
        // Rearm is written with the desired config bits; it never resets persistent settings.
        if(cfg_write) case(cfg_index)
            0: begin
                watch_enable<=cfg_data[2:1];far_mode<=cfg_data[3];
                smpc_enable<=cfg_data[4];slave_ili_enable<=cfg_data[5];
                smpc_match<=cfg_data[15:8];
            end
            1: watch_pc<=cfg_data;
            2: watch_addr<=cfg_data;
            3: post_count<=cfg_data;
        endcase
        if(reset || rearm) begin
            ticks<=0;bc<=0;uc<=0;ec<=0;rc<=0;dropped_bus<=0;dropped_branch<=0;last_bus<=0;left_count<=0;
            started<=0;frozen<=0;triggered<=0;pc_valid<=0;pc2_valid<=0;
            trigger_time<=0;trigger_pc<=0;trigger_reason<=0;event_collisions<=0;
            old_scu<=scu[31:0];smpc_old<=0;
        end
        if(reset) begin watch_enable<=0;watch_pc<=0;watch_addr<=0;post_count<=8;
            far_mode<=1;smpc_enable<=1;slave_ili_enable<=0;smpc_match<=8'h0f;
        end
    end
    // Synchronous, independent read ports preserve BRAM inference.
    reg [12:0] read_latched;
    always @(posedge clk) begin
        rq<=records[9'((read_index-13'h400)>>2)];
        read_latched<=read_index;
    end
    always @* begin
        read_data=0;
        if(read_latched>=13'h400 && read_latched<13'hc00)
            read_data=rq[32*read_latched[1:0]+:32];
        else case(read_latched)
            0:read_data=32'h31525453; // STR1
            1:read_data=5;
            2:read_data={29'd0,frozen,triggered,started};
            3:read_data=ticks;
            4:read_data=bc;
            5:read_data=uc;
            6:read_data=ec;
            7:read_data=trigger_reason;
            8:read_data=trigger_time;
            9:read_data=trigger_pc;
            10:read_data=left_count;
            11:read_data=post_count;
            12:read_data={30'd0,watch_enable};
            13:read_data=watch_pc;
            14:read_data=watch_addr;
            15:read_data=event_collisions;
            16:read_data=512;
            17:read_data=128;
            18:read_data=rc;
            19:read_data=57291667;
            20:read_data=dropped_bus;
            21:read_data=dropped_branch;
            22:read_data={16'd0,smpc_match,2'd0,slave_ili_enable,smpc_enable,far_mode,watch_enable,1'b0};
            default:;
        endcase
    end
endmodule

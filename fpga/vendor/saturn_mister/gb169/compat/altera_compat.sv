// GB-169: inferable replacements for the configurations used by normal Saturn.
// No reduced arrays, black boxes, or vendor libraries. Same-address cross-port
// read/write collisions are unspecified, as in the source megafunction settings.
`default_nettype none
// GB-254: the port logic of altsyncram, instantiated once per memory style.
`define GB169_ALTSYNCRAM_BODY \
    wire clk_b=(address_reg_b=="CLOCK0") ? clock0 : clock1; \
    wire en_a=(clock_enable_input_a=="BYPASS") || clocken0; \
    wire en_b=(clock_enable_input_b=="BYPASS") || \
              ((address_reg_b=="CLOCK0") ? clocken0 : clocken1); \
    integer i; \
    initial begin \
        if (power_up_uninitialized=="FALSE") \
            for (i=0;i<DEPTH;i=i+1) mem[i]='0; \
        if (init_file=="rtl/Saturn/SMPC/smpc.mif") \
            $readmemh("init/smpc.hex",mem); \
        else if (init_file=="rtl/cdb105m.mif") \
            $readmemh("init/cdb105m.hex",mem); \
        else if (init_file!=" " && init_file!="" && init_file!="UNUSED") \
            $error("GB-169: unmapped memory initialization file: %s",init_file); \
    end \
    always @(posedge clock0) begin \
        if (en_a) begin \
            if (operation_mode!="ROM" && wren_a) \
                for (integer la=0;la<width_byteena_a;la=la+1) \
                    if (byteena_a[la]) mem[address_a][la*LANE+:LANE] <= data_a[la*LANE+:LANE]; \
            if (operation_mode!="DUAL_PORT" && rden_a) qa <= mem[address_a]; \
        end \
    end \
    if (TDP) begin : g_tdp \
        always @(posedge clk_b) begin \
            if (en_b) begin \
                if (wren_b) \
                    for (integer lb=0;lb<width_byteena_b;lb=lb+1) \
                        if (byteena_b[lb]) mem[address_b][lb*LANE+:LANE] <= data_b[lb*LANE+:LANE]; \
                if (rden_b) qb <= mem[address_b]; \
            end \
        end \
    end else if (TWO_PORT) begin : g_sdp \
        always @(posedge clk_b) if (en_b && rden_b) qb <= mem[address_b]; \
    end
module altsyncram #(
    parameter integer width_a=1, widthad_a=1, numwords_a=0,
    parameter integer width_b=1, widthad_b=1, numwords_b=0,
    parameter integer width_byteena_a=1, width_byteena_b=1, byte_size=8,
    parameter operation_mode="SINGLE_PORT",
    parameter address_reg_b="CLOCK1", indata_reg_b="CLOCK1",
    parameter wrcontrol_wraddress_reg_b="CLOCK1", byteena_reg_b="CLOCK1",
    parameter address_aclr_a="NONE", address_aclr_b="NONE",
    parameter clock_enable_input_a="BYPASS", clock_enable_input_b="BYPASS",
    parameter clock_enable_output_a="BYPASS", clock_enable_output_b="BYPASS",
    parameter outdata_aclr_a="NONE", outdata_aclr_b="NONE",
    parameter outdata_reg_a="UNREGISTERED", outdata_reg_b="UNREGISTERED",
    parameter power_up_uninitialized="FALSE", ram_block_type="AUTO",
    parameter read_during_write_mode_port_a="NEW_DATA_NO_NBE_READ",
    parameter read_during_write_mode_port_b="NEW_DATA_NO_NBE_READ",
    parameter read_during_write_mode_mixed_ports="DONT_CARE",
    parameter init_file=" ", intended_device_family="unused",
    parameter lpm_type="altsyncram", lpm_hint="UNUSED"
) (
    input var logic clock0, input var logic clock1=1'b1,
    input var logic clocken0=1'b1, clocken1=1'b1, clocken2=1'b1, clocken3=1'b1,
    input var logic aclr0=1'b0, aclr1=1'b0,
    input var logic [widthad_a-1:0] address_a,
    input var logic [widthad_b-1:0] address_b='0,
    input var logic addressstall_a=1'b0, addressstall_b=1'b0,
    input var logic [width_a-1:0] data_a='0,
    input var logic [width_b-1:0] data_b='0,
    input var logic [width_byteena_a-1:0] byteena_a='1,
    input var logic [width_byteena_b-1:0] byteena_b='1,
    input var logic wren_a=1'b0, wren_b=1'b0,
    input var logic rden_a=1'b1, rden_b=1'b1,
    output wire [width_a-1:0] q_a,
    output wire [width_b-1:0] q_b,
    output wire [2:0] eccstatus
);
    localparam integer DEPTH=(numwords_a==0) ? (1<<widthad_a) : numwords_a;
    localparam bit TWO_PORT=(operation_mode=="DUAL_PORT" || operation_mode=="BIDIR_DUAL_PORT");
    localparam bit TDP=(operation_mode=="BIDIR_DUAL_PORT");
    // All active Saturn instances have equal port widths; ST-V mixed-width
    // memories are deliberately outside this build, rather than approximated.
    if (TWO_PORT && (width_a!=width_b || widthad_a!=widthad_b ||
        (numwords_b!=0 && DEPTH!=numwords_b))) begin : unsupported_geometry
        initial $error("GB-169: unsupported mixed-width altsyncram");
    end
    if (TDP && width_byteena_a!=width_byteena_b) begin : unsupported_lanes
        initial $error("GB-169: asymmetric TDP byte enables");
    end
    if (outdata_reg_a!="UNREGISTERED" || outdata_reg_b!="UNREGISTERED") begin : unsupported_output
        initial $error("GB-169: unexpected additional output register");
    end
    localparam integer LANE=width_a/width_byteena_a;
    reg [width_a-1:0] qa;
    reg [width_b-1:0] qb;
    // GB-254: a memory of at most 2048 bits (the per-slot and coefficient memories of the SCSP: 16..64 words)
    // is built in distributed RAM, as the MLABs Quartus uses for them, instead of one RAMB18 each. Same
    // description, only the memory style differs: registered read, read-first.
    localparam bit SMALL=(DEPTH*width_a<=2048) && !TDP && operation_mode!="ROM" &&
                         (init_file==" " || init_file=="" || init_file=="UNUSED");
    if (SMALL) begin : g_lut
        (* ram_style="distributed" *) reg [width_a-1:0] mem [0:DEPTH-1];
        `GB169_ALTSYNCRAM_BODY
    end else begin : g_blk
        (* ram_style="block" *) reg [width_a-1:0] mem [0:DEPTH-1];
        `GB169_ALTSYNCRAM_BODY
    end
    assign q_a=(operation_mode=="DUAL_PORT") ? {width_a{1'b0}} : qa;
    assign q_b=TWO_PORT ? qb : {width_b{1'b0}};
    assign eccstatus=3'b000;
endmodule

// Altera MLAB configurations: synchronous byte-enabled write, async read.
// Parameters not affecting this configuration are retained for defparam binding.
module altdpram #(
    parameter integer width=1, widthad=1, numwords=0, width_byteena=1, byte_size=8,
    parameter indata_aclr="OFF", indata_reg="INCLOCK",
    parameter outdata_aclr="OFF", outdata_reg="UNREGISTERED",
    parameter rdaddress_aclr="OFF", rdaddress_reg="UNREGISTERED",
    parameter rdcontrol_aclr="OFF", rdcontrol_reg="UNREGISTERED",
    parameter wraddress_aclr="OFF", wraddress_reg="INCLOCK",
    parameter wrcontrol_aclr="OFF", wrcontrol_reg="INCLOCK",
    parameter read_during_write_mode_mixed_ports="CONSTRAINED_DONT_CARE",
    parameter power_up_uninitialized="FALSE", ram_block_type="MLAB",
    parameter intended_device_family="unused", lpm_type="altdpram",
    parameter lpm_hint="UNUSED", use_eab="ON"
) (
    input var logic [width-1:0] data,
    input var logic inclock, input var logic outclock=1'b1,
    input var logic [widthad-1:0] rdaddress, wraddress,
    input var logic wren,
    input var logic [width_byteena-1:0] byteena='1,
    input var logic aclr=1'b0, sclr=1'b0,
    input var logic inclocken=1'b1, outclocken=1'b1,
    input var logic rdaddressstall=1'b0, wraddressstall=1'b0, rden=1'b1,
    output wire [width-1:0] q
);
    localparam integer DEPTH=(numwords==0) ? (1<<widthad) : numwords;
    localparam integer LANE=width/width_byteena;
    (* ram_style="distributed" *) reg [width-1:0] mem [0:DEPTH-1];
    integer i;
    initial begin
        if (power_up_uninitialized=="FALSE")
            for (i=0;i<DEPTH;i=i+1) mem[i]='0;
    end
    always @(posedge inclock)
        if (inclocken && wren)
            for (integer l=0;l<width_byteena;l=l+1)
                if (byteena[l]) mem[wraddress][l*LANE+:LANE] <= data[l*LANE+:LANE];
    assign q=mem[rdaddress];
endmodule
`default_nettype wire

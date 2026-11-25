# GB-169, run with Vivado -mode batch -source <this script>.
set synth_dir [file dirname [file normalize [info script]]]
set source_dir [file normalize [file join $synth_dir ../Saturn_MiSTer]]
set out_dir [file join $synth_dir out]
file mkdir $out_dir
set_param general.maxThreads 4
# Resolve the original FX68K relative $readmemb names in the output directory.
foreach name {microrom.mem nanorom.mem} {
    file copy -force [file join $source_dir rtl FX68K $name] [file join $out_dir $name]
}
file delete -force [file join $out_dir init]
file copy -force [file join $synth_dir init] $out_dir
cd $out_dir
set fp [open [file join $synth_dir files.f] r]
set manifest [read $fp]
close $fp
foreach line [split $manifest "\n"] {
    set line [string trim $line]
    if {$line eq "" || [string match "#*" $line]} {continue}
    set path [file normalize [file join $synth_dir $line]]
    if {![file exists $path]} {error "Missing source: $path"}
    switch -- [file extension $path] {
        .vhd {read_vhdl -vhdl2008 $path}
        .sv - .v {read_verilog -sv $path}
        default {error "Unexpected HDL extension: $path"}
    }
}
synth_design -top saturn_synth_top -part xc7a100tcsg324-1 -mode out_of_context -flatten_hierarchy rebuilt -verilog_define {LIGHT_SATURN=1 SYNTHESIS=1}
# A report with unresolved cells must never be interpreted as feasibility data.
set blackboxes [get_cells -hierarchical -quiet -filter {IS_BLACKBOX == 1}]
if {[llength $blackboxes]} {error "Unresolved black boxes: $blackboxes"}
report_utilization -file util.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file util_hier.rpt
report_ram_utilization -file ram.rpt
write_checkpoint -force synth.dcp

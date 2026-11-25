# GB-183: out-of-context implementation of the synthesized Saturn core, for timing only.
# clk_sys on MiSTer = 57.272799 MHz (pll_0002.v) -> 17.461 ns.
set synth_dir [file dirname [file normalize [info script]]]
set out_dir [file join $synth_dir out]
set_param general.maxThreads 4
open_checkpoint [file join $out_dir synth.dcp]
create_clock -name clk_sys -period 17.461 [get_ports CLK]
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -max_paths 20 -file [file join $out_dir impl_timing.rpt]
report_timing -max_paths 30 -nworst 1 -sort_by group -file [file join $out_dir impl_worst30.rpt]
report_utilization -file [file join $out_dir impl_util.rpt]
write_checkpoint -force [file join $out_dir impl.dcp]

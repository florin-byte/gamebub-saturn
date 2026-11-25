# Direct synthesis and implementation, using the exact bundled project sources.
# Avoid launch_runs/ISEWrap so the standard build account does not need WMI privileges.
set synth_fresh true
source [file join [file dirname [info script]] vivado_direct_impl.tcl]

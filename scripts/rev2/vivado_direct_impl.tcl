# Implement an existing synthesis checkpoint without launch_runs/ISEWrap/WMI.
# Arguments: source project directory, output directory, core name.
if {[llength $argv] != 3} {error "Expected source project directory, output directory and core name"}
set source_dir [file normalize [lindex $argv 0]]
set output_dir [file normalize [lindex $argv 1]]
set core [lindex $argv 2]
if {![regexp {^[a-z0-9_]+(-[a-z0-9_]+)?$} $core]} {error "Invalid core name"}
# The bundle folder is named after the project: <core>-<target> (e.g. gg-gamebub_rev4).
set project [file tail $source_dir]
if {![regexp "^${core}-gamebub_rev(\[1-4\])\$" $project -> board_rev]} {error "Unexpected bundle folder $project"}
file mkdir $output_dir
cd $output_dir
set started_epoch [clock seconds]
set finished_epoch 0
set wns null
set whs null
set bram null
set current_stage validation

proc json_quote {text} {
    return "\"[string map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t] $text]\""
}

proc status {state stage {message ""}} {
    global core started_epoch finished_epoch wns whs bram output_dir current_stage
    set current_stage $stage
    set f [open [file join $output_dir status.json.tmp] w]
    puts $f "{\"core\":[json_quote $core],\"state\":[json_quote $state],\"stage\":[json_quote $stage],\"started_epoch\":$started_epoch,\"finished_epoch\":$finished_epoch,\"wns\":$wns,\"whs\":$whs,\"bram\":$bram,\"error\":[json_quote $message]}"
    close $f
    file rename -force [file join $output_dir status.json.tmp] [file join $output_dir status.json]
    puts "DASH_STAGE=$stage STATE=$state"
    flush stdout
}

proc apply_xpm_constraints {} {
    # The project run launcher normally applies these implementation-only constraints.
    # Direct synthesis/checkpoint flows must restore the exact AMD scoped files.
    set root ""
    if {[info exists ::env(XILINX_VIVADO)]} {
        set root [file join $::env(XILINX_VIVADO) data ip xpm]
    }
    if {![file isdirectory $root]} {
        set candidate [file dirname [info nameofexecutable]]
        for {set i 0} {$i < 6} {incr i} {
            if {[file isdirectory [file join $candidate data ip xpm]]} {
                set root [file join $candidate data ip xpm]
                break
            }
            set candidate [file dirname $candidate]
        }
    }
    if {![file isdirectory $root]} {error "Cannot locate installed AMD XPM constraints"}
    set count 0
    foreach folder {xpm_cdc xpm_fifo} {
        foreach constraint [glob -nocomplain [file join $root $folder tcl *.tcl]] {
            set ref [file rootname [file tail $constraint]]
            set cells [get_cells -hierarchical -quiet -filter "REF_NAME =~ ${ref}* || ORIG_REF_NAME == $ref"]
            if {[llength $cells]} {
                read_xdc -unmanaged -ref $ref $constraint
                incr count
            }
        }
    }
    if {$count == 0} {error "No AMD XPM constraints applied; refusing unqualified implementation"}
    set audio_src [get_cells -hierarchical -quiet -filter {NAME =~ *syncAudioData_cdc*src_hsdata_ff_reg*}]
    set audio_dst [get_cells -hierarchical -quiet -filter {NAME =~ *syncAudioData_cdc*dest_hsdata_ff_reg*}]
    if {[llength $audio_src] && [llength $audio_dst]} {
        set audio_path [get_timing_paths -quiet -from $audio_src -to $audio_dst -max_paths 1]
        if {![llength $audio_path] || [get_property REQUIREMENT [lindex $audio_path 0]] < 20.0} {
            error "Native XPM audio handshake constraint missing after scoped Tcl evaluation"
        }
    }
    puts "AMD_XPM_CONSTRAINT_FILES=$count"
}

proc main {} {
    global source_dir output_dir core project board_rev started_epoch finished_epoch wns whs bram synth_fresh
    if {[info exists synth_fresh] && $synth_fresh} {
        status running synthesis
        cd $source_dir
        source [file join $source_dir ${project}.tcl]
        synth_design -top top_handheld -part [get_property PART [current_project]]
        report_utilization -file [file join $output_dir utilization_synth.rpt]
        set checkpoint_dir [file join $source_dir ${project}.runs synth_1]
        file mkdir $checkpoint_dir
        write_checkpoint -force [file join $checkpoint_dir top_handheld.dcp]
        close_project
        cd $output_dir
    }
    status running validation
    set checkpoints [glob -nocomplain [file join $source_dir *.runs synth_1 top_handheld.dcp]]
    if {[llength $checkpoints] != 1} {error "Expected exactly one existing synthesis checkpoint"}
    open_checkpoint [lindex $checkpoints 0]
    set boxes [get_cells -hierarchical -quiet -filter {IS_BLACKBOX == 1}]
    if {[llength $boxes]} {error "Unresolved black boxes: $boxes"}

    # Pin assignments are re-applied from the exact source bundle. The synthesis
    # checkpoint carries timing constraints; preserve them and only restore missing ones.
    set board_xdc [file join $source_dir src verilog handheld rev_${board_rev}.xdc]
    set common_xdc [file join $source_dir src verilog handheld common.xdc]
    if {![file exists $board_xdc] || ![file exists $common_xdc]} {error "Source constraints missing"}
    read_xdc $board_xdc
    if {![llength [get_clocks -quiet sys_clk_pin]]} {
        read_xdc $common_xdc
    } else {
        write_xdc -force [file join $output_dir checkpoint_constraints.xdc]
        set f [open [file join $output_dir checkpoint_constraints.xdc] r]
        set active_constraints [read $f]
        close $f
        if {![string match *exclusive_dpi_hdmi* $active_constraints]} {
            set f [open $common_xdc r]
            set original [read $f]
            close $f
            set filtered ""
            foreach line [split $original \n] {
                if {![regexp {^\s*create_clock\s} $line]} {append filtered "$line\n"}
            }
            set f [open [file join $output_dir restored_common.xdc] w]
            puts -nonewline $f $filtered
            close $f
            read_xdc [file join $output_dir restored_common.xdc]
        }
    }
    # The core's own constraints (core_<name>.xdc, e.g. its SDRAM pin timing), if the checkpoint lost them.
    set core_xdc [file join $source_dir src verilog handheld core_${core}.xdc]
    if {[file exists $core_xdc]} {
        if {![llength [get_clocks -quiet sdram_clk_pin]]} {
            read_xdc $core_xdc
        }
        # GB-186: only cores whose XDC defines sdram_clk_pin must have it (MemTest sweeps the SDRAM phase instead).
        set xf [open $core_xdc r]; set xdc_text [read $xf]; close $xf
        if {[string match *sdram_clk_pin* $xdc_text] && ![llength [get_clocks -quiet sdram_clk_pin]]} {error "Core constraints not applied: no sdram_clk_pin clock"}
    }
    # Checks a constraint file cannot hold (Vivado skips `if` there): a core may bring them as a Tcl file.
    set core_checks [file join $source_dir src vendor saturn_mister gb saturn_checks.tcl]
    if {[file exists $core_checks]} { source $core_checks }
    set input_clock [get_clocks -quiet sys_clk_pin]
    if {[llength $input_clock] != 1 || abs([get_property PERIOD $input_clock] - 20.0) > 0.000001} {
        error "Expected one 50 MHz input clock with 20 ns period"
    }
    foreach port [get_ports] {
        if {[get_property PACKAGE_PIN $port] eq ""} {error "Missing PACKAGE_PIN on $port"}
        if {[get_property IOSTANDARD $port] eq "DEFAULT"} {error "Missing IOSTANDARD on $port"}
    }
    set_property BITSTREAM.GENERAL.COMPRESS True [current_design]
    set_property CFGBVS VCCO [current_design]
    set_property CONFIG_VOLTAGE 3.3 [current_design]
    apply_xpm_constraints
    write_xdc -force [file join $output_dir implementation_constraints.xdc]
    report_clocks -file [file join $output_dir clocks.rpt]
    report_exceptions -file [file join $output_dir exceptions.rpt]

    # Implementation effort: the bundle's impl_directive.txt (make_vivado_bundle.py, per core), else default.
    set directive {}
    set directive_file [file join $source_dir impl_directive.txt]
    if {[file exists $directive_file]} {
        set f [open $directive_file r]
        set name [string trim [read $f]]
        close $f
        if {![regexp {^[A-Za-z]+$} $name]} {error "Invalid implementation directive: $name"}
        set directive [list -directive $name]
        puts "IMPL_DIRECTIVE=$name"
    }

    status running optimization
    opt_design {*}$directive
    status running placement
    place_design {*}$directive
    status running physical_optimization
    phys_opt_design {*}$directive
    status running routing
    route_design {*}$directive
    # GB-192 (Saturn): post-route physical optimization when the bundle asks for it (post_route_physopt.txt).
    # On the integrated Saturn build this cleared all SH-2/SH1 clk_sys violations (-0.488 ns -> 0).
    if {[file exists [file join $source_dir post_route_physopt.txt]]} {
        status running post_route_physopt
        if {[get_property SLACK [get_timing_paths -quiet -delay_type max -max_paths 1]] < 0} {
            phys_opt_design -directive AggressiveExplore
            route_design -directive Explore -tns_cleanup
            phys_opt_design -directive AggressiveExplore
        }
    }
    status running verification
    write_checkpoint -force [file join $output_dir routed.dcp]
    report_timing_summary -file [file join $output_dir timing_summary.rpt]
    report_utilization -file [file join $output_dir utilization.rpt]
    report_drc -file [file join $output_dir drc.rpt]
    report_methodology -file [file join $output_dir methodology.rpt]
    set violations [get_drc_violations -quiet -filter {SEVERITY == Error}]
    if {[llength $violations]} {error "DRC errors prevent bitstream generation: $violations"}
    set setup [get_timing_paths -quiet -delay_type max -max_paths 1]
    set hold [get_timing_paths -quiet -delay_type min -max_paths 1]
    if {![llength $setup] || ![llength $hold]} {error "Timing paths missing; cannot validate timing"}
    set wns [get_property SLACK [lindex $setup 0]]
    set whs [get_property SLACK [lindex $hold 0]]
    set f [open [file join $output_dir utilization.rpt] r]
    set utilization [read $f]
    close $f
    regexp -line {^\| Block RAM Tile\s*\|\s*([0-9.]+)} $utilization match bram
    set f [open [file join $output_dir SUMMARY.txt] w]
    puts $f "Core: $core\nFlow: direct implementation from existing checkpoint\nVivado: [version -short]\nWNS: $wns ns\nWHS: $whs ns\nBRAM tiles: $bram / 135"
    close $f
    status running bitstream
    write_bitstream -force -bin_file [file join $output_dir ${project}.bit]
    set finished_epoch [clock seconds]
    if {$wns < 0 || $whs < 0} {
        status timing_failed complete "Bitstream generated, but setup or hold timing is not met. Review timing report before hardware use."
    } else {
        status success complete
    }
}

if {[catch {main} message options]} {
    set finished_epoch [clock seconds]
    status failed $current_stage $message
    set f [open [file join $output_dir FAILURE.txt] w]
    puts $f $message
    if {[dict exists $options -errorinfo]} {puts $f [dict get $options -errorinfo]}
    close $f
    puts stderr $message
    exit 1
}
exit 0

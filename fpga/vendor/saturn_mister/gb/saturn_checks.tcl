# Checks on the objects saturn.xdc constrains. Vivado skips `if` in a constraint file, so they are sourced by
# scripts/rev2/vivado_direct_impl.tcl once the design and its constraints are loaded. An empty or short list
# would leave the SDRAM pins untimed without any message.
set dram_outputs [get_ports {sdram_cs_n[*] sdram_cke[*] sdram_ras_n sdram_cas_n sdram_we_n sdram_ldqm sdram_udqm sdram_bs[*] sdram_a[*] sdram_dq[*]}]
if {[llength $dram_outputs] != 38} { error "saturn.xdc: expected all 38 rev2 SDRAM command/address/data ports, found [llength $dram_outputs]" }
set sdram_dq_cap [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ */sdram/dq_i_reg*}]
if {[llength $sdram_dq_cap] != 16} { error "saturn.xdc: expected 16 SDRAM DQ input registers, found [llength $sdram_dq_cap]" }
if {![llength [get_clocks -quiet sdram_ck]]} { error "saturn.xdc: the forwarded clock sdram_ck is not defined" }
puts "saturn_checks: 38 SDRAM ports, 16 DQ input registers, sdram_ck defined"

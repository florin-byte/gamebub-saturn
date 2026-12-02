# Checks on the objects saturn.xdc constrains. Vivado skips `if` in a constraint file, so they are sourced by
# scripts/rev2/vivado_direct_impl.tcl once the design and its constraints are loaded. An empty or short list
# would leave the SDRAM pins untimed without any message.
set dram_outputs [get_ports {sdram_cs_n[*] sdram_cke[*] sdram_ras_n sdram_cas_n sdram_we_n sdram_ldqm sdram_udqm sdram_bs[*] sdram_a[*] sdram_dq[*]}]
# rev2: 38 ports (one chip). rev4: 40 (two chip selects and two clock enables; the second chip is held off).
if {[llength $dram_outputs] != 38 && [llength $dram_outputs] != 40} { error "saturn.xdc: expected all 38 (rev2) or 40 (rev4) SDRAM command/address/data ports, found [llength $dram_outputs]" }
if {![llength [get_pblocks -quiet pb_saturn_sdram]] || ![llength [get_cells -quiet -of_objects [get_pblocks pb_saturn_sdram]]]} { error "saturn_pblock_rev*.xdc: the SDRAM region pb_saturn_sdram is missing or empty" }
set sdram_dq_cap [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ */sdram/dq_i_reg*}]
if {[llength $sdram_dq_cap] != 16} { error "saturn.xdc: expected 16 SDRAM DQ input registers, found [llength $sdram_dq_cap]" }
if {![llength [get_clocks -quiet sdram_ck]]} { error "saturn.xdc: the forwarded clock sdram_ck is not defined" }
puts "saturn_checks: [llength $dram_outputs] SDRAM ports, 16 DQ input registers, sdram_ck defined, SDRAM region set"
# rev4 (40 ports): the SPI block's region (saturn_pblock_rev4.xdc) must exist and hold cells.
if {[llength $dram_outputs] == 40 && (![llength [get_pblocks -quiet pb_gb_spi]] || ![llength [get_cells -quiet -of_objects [get_pblocks pb_gb_spi]]])} { error "saturn_pblock_rev4.xdc: the SPI region pb_gb_spi is missing or empty" }

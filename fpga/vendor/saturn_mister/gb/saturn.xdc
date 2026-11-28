# Saturn rev2: sys/ram/forwarding clocks share one MMCM and remain timed.
create_generated_clock -name sdram_ck -divide_by 1 \
    -source [get_pins -hier -filter {NAME =~ */sdram/clk_oddr/C}] [get_ports sdram_clk]
# The memory, display and SPI clocks are timed against each other. A set_clock_groups that used
# `concat` stood here; Vivado skips that command in a constraint file (Designutils 20-1307), so it never
# took effect and v0.1.0 was built, met timing and was tested with these clocks related. Kept that way.
set ram_clock [get_clocks -of_objects [get_pins -hier -filter {NAME =~ */pll/mmcm/CLKOUT1}]]
# W9825G6KH-6 datasheet section 9.5: CL3 tAC(max)=5.0 ns, tOH(min)=3.0 ns.
# Retain the 3DO trace budgets: max +0.8 ns, min +0.2 ns.
# Output setup 1.5 + skew 0.2; hold 0.8 + skew 0.2.
# MemTest leaves I/O untimed during its phase sweep.
set dram_outputs [get_ports {sdram_cs_n[*] sdram_cke[*] sdram_ras_n sdram_cas_n sdram_we_n sdram_ldqm sdram_udqm sdram_bs[*] sdram_a[*] sdram_dq[*]}]
# The count of these ports is checked in saturn_checks.tcl (`if` is not a constraint-file command).
set_output_delay -clock sdram_ck -max 1.7 $dram_outputs
set_output_delay -clock sdram_ck -min -1.0 $dram_outputs
set_input_delay -clock sdram_ck -max 5.8 [get_ports {sdram_dq[*]}]
set_input_delay -clock sdram_ck -min 3.2 [get_ports {sdram_dq[*]}]
# CL+1 capture: setup uses the second following clk_ram edge. Burst-2 DQ
# changes every cycle, so retain the default hold edge (no hold multicycle).
set sdram_dq_cap [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ */sdram/dq_i_reg*}]
# The count of these registers is checked in saturn_checks.tcl.
set_multicycle_path 2 -setup -from [get_ports {sdram_dq[*]}] -to $sdram_dq_cap
# Asynchronous 10 ns SRAM, A2 controller: two memory cycles per access.
set_input_delay -clock $ram_clock -max 16.0 [get_ports {sram_io[*]}]
set_input_delay -clock $ram_clock -min 4.0 [get_ports {sram_io[*]}]
set_multicycle_path 2 -setup -from [get_ports {sram_io[*]}]
set_multicycle_path 1 -hold -from [get_ports {sram_io[*]}]
# IOB attributes live on the actual pin registers in RTL. Check packing
# after placement, including ODDR WE; direction remains a fabric register.
set_property IOB TRUE [get_cells -hier -filter {IS_SEQUENTIAL && (NAME =~ */sdram/cs_n_reg* || NAME =~ */sdram/ras_n_reg* || NAME =~ */sdram/cas_n_reg* || NAME =~ */sdram/we_n_reg* || NAME =~ */sdram/ba_reg* || NAME =~ */sdram/a_reg* || NAME =~ */sdram/dqm_reg* || NAME =~ */sdram/dq_o_reg* || NAME =~ */sdram/dq_i_reg* || NAME =~ */sram_fb/o_addr_reg* || NAME =~ */sram_fb/o_data_reg* || NAME =~ */sram_fb/o_mask_reg* || NAME =~ */sram_fb/o_oe_n_reg* || NAME =~ */sram_fb/i_data_reg*)}]
# GB-255: keep the SDRAM controller next to its pins (right edge, I/O rows Y50..Y98). Without this the placer
# spread its logic over the whole device and put the slave SH-2 at the pins: the command / address registers in
# the I/O cells were reached through 6.5 ns of routing (-0.058 and -0.367 ns in the first two GB-255 builds).
create_pblock pb_saturn_sdram
add_cells_to_pblock [get_pblocks pb_saturn_sdram] [get_cells -hier -filter {NAME =~ */shell/sdram}]
resize_pblock [get_pblocks pb_saturn_sdram] -add {SLICE_X76Y46:SLICE_X89Y101}

# GB-185. clk_sys and clk_ram are related MMCM outputs: no CDC exceptions.
# Forward CLKOUT2 (180 degrees) through the ODDR without another inversion.
create_generated_clock -name saturn_sdram_out -divide_by 1 \
    -source [get_pins -hier -filter {NAME =~ */dramClock/C}] [get_ports sdram_clk]

# Pin timing budgets from the 3DO p3do.xdc; these are modelling assumptions,
# not a claim that a particular board SDRAM operates at 114.58 MHz.
set dram_outputs [get_ports {sdram_cs_n[*] sdram_cke[*] sdram_ras_n sdram_cas_n sdram_we_n sdram_ldqm sdram_udqm sdram_bs[*] sdram_a[*] sdram_dq[*]}]
set_output_delay -clock saturn_sdram_out -max 1.7 $dram_outputs
set_output_delay -clock saturn_sdram_out -min -1.0 $dram_outputs
set_input_delay -clock saturn_sdram_out -max 6.8 [get_ports {sdram_dq[*]}]
set_input_delay -clock saturn_sdram_out -min 2.7 [get_ports {sdram_dq[*]}]

# Model the asynchronous SRAM against the actual clk_sys receiver clock.
# No multicycle exception: the mock captures each following system edge.
set saturn_sys [get_clocks -of_objects [get_pins -hier -filter {NAME =~ */pll/mmcm/CLKOUT0}]]
set_input_delay -clock $saturn_sys -max 16.0 [get_ports {sram_io[*]}]
set_input_delay -clock $saturn_sys -min 4.0 [get_ports {sram_io[*]}]

set_property IOB TRUE [get_cells -hier -filter {IS_SEQUENTIAL && (NAME =~ */dram/a_reg* || NAME =~ */dram/ba_reg* || NAME =~ */dram/dq_out_reg* || NAME =~ */dram/dqm_reg* || NAME =~ */dram/cs_reg* || NAME =~ */dram/ras_reg* || NAME =~ */dram/cas_reg* || NAME =~ */dram/we_reg* || NAME =~ */dram/cke_reg* || NAME =~ */dram/dq_sample_reg* || NAME =~ */sram/a_reg* || NAME =~ */sram/dq_out_reg* || NAME =~ */sram/mask_n_reg* || NAME =~ */sram/oe_n_reg* || NAME =~ */sram/we_n_reg* || NAME =~ */sram/ce_n_reg* || NAME =~ */sram/dq_sample_reg*)}]

# Saturn, rev4: keep the SDRAM controller next to its pins. On rev4 the SDRAM is on the right edge too, but in
# banks 34 and 35: I/O rows Y63..Y140 (data in bank 34, clock, commands and address in bank 35). Same margins
# as the rev2 region (4 rows below, 3 above). Not built or run on a board yet (GB-283).
create_pblock pb_saturn_sdram
add_cells_to_pblock [get_pblocks pb_saturn_sdram] [get_cells -hier -filter {NAME =~ */shell/sdram}]
resize_pblock [get_pblocks pb_saturn_sdram] -add {SLICE_X76Y59:SLICE_X89Y143}

# GB-283: keep the platform's SPI block (the link to the firmware, 206 MHz) next to its pins. On rev4 they are on
# the left edge, I/O rows Y63..Y78, and this design fills the device (all 135 block RAM tiles): without a region
# the placer spread the block over the whole chip and put one of its FIFO memories in the bottom corner
# (RAMB18_X0Y1), 12 paths failed by up to 0.278 ns. The region has the block RAM column next to the pins.
create_pblock pb_gb_spi
add_cells_to_pblock [get_pblocks pb_gb_spi] [get_cells -hier -filter {NAME =~ */handheld_top/spi || NAME == handheld_top/spi}]
resize_pblock [get_pblocks pb_gb_spi] -add {SLICE_X0Y50:SLICE_X23Y99 RAMB18_X0Y20:RAMB18_X0Y39 RAMB36_X0Y10:RAMB36_X0Y19}

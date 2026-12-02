# Saturn, rev2: keep the SDRAM controller next to its pins (right edge, I/O rows Y50..Y98).
# GB-255: without this the placer spread its logic over the whole device and put the slave SH-2 at the pins: the
# command / address registers in the I/O cells were reached through 6.5 ns of routing (-0.058 and -0.367 ns in the
# first two GB-255 builds).
create_pblock pb_saturn_sdram
add_cells_to_pblock [get_pblocks pb_saturn_sdram] [get_cells -hier -filter {NAME =~ */shell/sdram}]
resize_pblock [get_pblocks pb_saturn_sdram] -add {SLICE_X76Y46:SLICE_X89Y101}

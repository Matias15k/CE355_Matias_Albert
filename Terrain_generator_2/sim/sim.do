#=========================================================================
# Terrain generator 2 (128 x 128, smoothed) simulation.  From ModelSim/Questa, in this sim/
# directory:
#
#     do sim.do
#
# Writes image_0.bmp .. image_3.bmp here and prints
# "TERRAIN TB PASSED" or "TERRAIN TB FAILED" at the end.
#
# To also check against the Python model, first run (from this folder):
#     python ../model/terrain_model_128.py --sw 0x2A5 --dump-dir golden
#
# terrain_gen_system, TERRAIN_PLL and hdmi are NOT compiled: the PLL is
# a Quartus IP with no plain-VHDL model, and the testbench plays the role
# of hdmi itself (as in Lab 4).
#=========================================================================

# End any simulation left over from a previous run, so work can be rebuilt.
catch {quit -sim}

vlib work

vcom -2008 ../vhdl/terrain_pkg.vhd
vcom -2008 ../vhdl/digit_display.vhd
vcom -2008 ../vhdl/input_controller.vhd
vcom -2008 ../vhdl/prng_xorshift32.vhd
vcom -2008 ../vhdl/grid_init_fsm.vhd
vcom -2008 ../vhdl/grid_ram.vhd
vcom -2008 ../vhdl/interp_sequencer.vhd
vcom -2008 ../vhdl/bilinear_interp.vhd
vcom -2008 ../vhdl/octave_combiner.vhd
vcom -2008 ../vhdl/terrain_engine.vhd
vcom -2008 ../vhdl/heightmap_bram.vhd
vcom -2008 ../vhdl/coordinate_mapper.vhd
vcom -2008 ../vhdl/display_interp.vhd
vcom -2008 ../vhdl/pixel_fifo.vhd
vcom -2008 ../vhdl/color_mapper.vhd
vcom -2008 ../vhdl/terrain_gen.vhd
vcom -2008 ../vhdl/terrain_gen_tb.vhd

vsim -voptargs=+acc terrain_gen_tb

# NUMERIC_STD warnings at time 0, before reset has filled the pipelines.
set NumericStdNoWarnings 1

add wave -group "TESTBENCH"        sim:/terrain_gen_tb/*
add wave -group "INPUT CONTROLLER" sim:/terrain_gen_tb/dut/u_input/*
add wave -group "PRNG"             sim:/terrain_gen_tb/dut/u_engine/u_prng/*
add wave -group "GRID INIT FSM"    sim:/terrain_gen_tb/dut/u_engine/u_grid_init/*
add wave -group "SEQUENCER"        sim:/terrain_gen_tb/dut/u_engine/u_sequencer/*
add wave -group "BILINEAR 4 (65x65)" sim:/terrain_gen_tb/dut/u_engine/u_interp4/*
add wave -group "BILINEAR 1 (9x9)" sim:/terrain_gen_tb/dut/u_engine/u_interp1/*
add wave -group "OCTAVE COMBINER"  sim:/terrain_gen_tb/dut/u_engine/u_combiner/*
add wave -group "COORD MAPPER"     sim:/terrain_gen_tb/dut/u_coord/*
add wave -group "DISPLAY INTERP"   sim:/terrain_gen_tb/dut/u_interp/*
add wave -group "COLOR MAPPER"     sim:/terrain_gen_tb/dut/u_color/*
add wave -group "PIXEL FIFO"       sim:/terrain_gen_tb/dut/u_fifo/*

run -all

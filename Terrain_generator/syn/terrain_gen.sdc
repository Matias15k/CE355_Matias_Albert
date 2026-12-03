#**************************************************************
# Terrain generator timing constraints.
#
# TERRAIN_PLL makes the two system clocks from the 50 MHz board clock:
#   outclk_0  50 MHz  terrain engine
#   outclk_1 100 MHz  video (hdmi divides by PIX_DIV = 4 -> 25 MHz pixels)
# The IOPLL IP constrains its own output clocks; only the input is here.
#**************************************************************

#**************************************************************
# Create Clock
#**************************************************************
create_clock -period "50MHz" [get_ports clk_50]

derive_clock_uncertainty

#**************************************************************
# Asynchronous / human-speed I/O
#
# Switches and the key are synchronized in RTL (two flops) and only
# looked at once per frame, so no timing relationship to clk_50 exists.
#**************************************************************
set_false_path -from [get_ports {reset_n}]
set_false_path -from [get_ports {sw[*]}]
set_false_path -from [get_ports {key0_n}]
set_false_path -to   [get_ports {hex0[*] hex1[*] hex2[*] hex3[*] hex4[*] hex5[*]}]

#**************************************************************
# HDMI
#
# hdmi_tx_clk is produced by the same divider as the data, so the
# alignment is by construction (see hdmi.vhd), not by constraint.
#**************************************************************
set_false_path -to   [get_ports {hdmi_tx_clk hdmi_tx_d[*] hdmi_tx_hs hdmi_tx_vs hdmi_tx_de}]
set_false_path -from [get_ports {hdmi_tx_int hdmi_i2c_sda}]
set_false_path -to   [get_ports {hdmi_i2c_scl hdmi_i2c_sda}]

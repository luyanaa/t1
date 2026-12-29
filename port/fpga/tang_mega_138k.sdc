# Tang Mega 138K board wrapper timing constraints (round 38).
# Input clk P16 is the 50 MHz board oscillator.  t1_soc_fpga_top divides it
# by two to generate core_clk (25 MHz) for the T1 SoC, AXI line-RAM stub and
# LED heartbeat; only the two divider/resample flops remain on the 50 MHz
# input clock (nextpnr --freq 50).
create_clock -period 40 [get_nets core_clk]

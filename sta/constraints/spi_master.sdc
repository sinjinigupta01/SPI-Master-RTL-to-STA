# spi_master.sdc  (day 6: first pass)
# Timing constraints for spi_master, default parameters (CLK_DIV = 4).
# All times in ns, loads in pF (the units of the sky130 Liberty file).

# ---------------- system clock ----------------
# 100 MHz. Before layout there is no clock tree, so the clock is "ideal":
# uncertainty stands in for jitter plus the skew a real tree would add.
create_clock -name clk -period 10.0 [get_ports clk]
set_clock_uncertainty -setup 0.25 [get_clocks clk]
set_clock_uncertainty -hold  0.10 [get_clocks clk]
set_clock_transition 0.15 [get_clocks clk]

# ---------------- user-side ports ----------------
# These connect to other logic in the same chip, clocked by clk. Assume that
# logic uses 40% of the cycle on its side, leaving 60% for ours.
set user_in  [get_ports {start cpol cpha tx_data[*]}]
set user_out [get_ports {rx_data[*] busy done}]
set_input_delay  -clock clk -max 4.0 $user_in
set_input_delay  -clock clk -min 0.5 $user_in
set_output_delay -clock clk -max 4.0 $user_out
set_output_delay -clock clk -min 0.0 $user_out

# ---------------- reset ----------------
# Asynchronous reset. Constrained like an input so STA checks recovery and
# removal at the flops (the reset version of setup and hold).
set_input_delay -clock clk -max 4.0 [get_ports rst_n]
set_input_delay -clock clk -min 0.5 [get_ports rst_n]

# ---------------- SPI pins (first pass) ----------------
# Day 6 treats the SPI pins like any other port timed to clk. Day 7 replaces
# this with constraints relative to SCLK, which is what the slave sees.
set_input_delay  -clock clk -max 4.0 [get_ports miso]
set_input_delay  -clock clk -min 0.5 [get_ports miso]
set_output_delay -clock clk -max 4.0 [get_ports {sclk mosi cs_n}]
set_output_delay -clock clk -min 0.0 [get_ports {sclk mosi cs_n}]

# ---------------- electrical environment ----------------
set_driving_cell -lib_cell sky130_fd_sc_hd__buf_2 -pin X [all_inputs]
set_load 0.02 [all_outputs]

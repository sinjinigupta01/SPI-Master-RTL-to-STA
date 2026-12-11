# spi_slave.sdc  (day 6: first pass)
# Timing constraints for spi_slave, default parameters. Times in ns, loads in pF.

# Slave's own system clock: 125 MHz, as in the loopback tests.
# CLK_PERIOD can be set before reading this file (the fmax sweep does).
if {![info exists CLK_PERIOD]} { set CLK_PERIOD 8.0 }
create_clock -name clk -period $CLK_PERIOD [get_ports clk]
set_clock_uncertainty -setup 0.25 [get_clocks clk]
set_clock_uncertainty -hold  0.10 [get_clocks clk]
set_clock_transition 0.15 [get_clocks clk]

# User side, same 40% budget assumption as the master.
set user_in  [get_ports {cpol cpha tx_data[*]}]
set user_out [get_ports {rx_data[*] rx_valid miso_oe}]
set_input_delay  -clock clk -max [expr {0.4 * $CLK_PERIOD}] $user_in
set_input_delay  -clock clk -min 0.4 $user_in
set_output_delay -clock clk -max [expr {0.4 * $CLK_PERIOD}] $user_out
set_output_delay -clock clk -min 0.0 $user_out

# ---------------- reset ----------------
# Day 9: rst_n now goes only into the reset synchronizer (rtl/reset_sync.sv),
# which clears its two flops at once (asynchronous assert) and lets the
# release ripple through them on clk edges (synchronous deassert). So the
# raw pin has no timing relation to clk worth checking: give it a zero delay
# so check_setup sees it as constrained, then cut its paths. The synchronized
# reset that fans out to the rest of the block IS still timed: STA checks
# recovery/removal from the synchronizer's output flop to every other flop.
set_input_delay -clock clk 0 [get_ports rst_n]
set_false_path -from [get_ports rst_n]

# SCLK, CS_N and MOSI come from another chip with no fixed timing relation to
# clk. They go straight into two-flop synchronizers, which is the design's
# answer to that, so there is no meaningful setup/hold to check on them.
# The input delay only gives the ports a reference so check_setup knows
# they were considered on purpose; the false path then removes the checks.
set_input_delay -clock clk 0.0 [get_ports {sclk cs_n mosi}]
set_false_path -from [get_ports {sclk cs_n mosi}]

# MISO is launched by clk but read by the master, whose clock is unrelated, so
# no single SDC relation describes it. Its timing against the master is set by
# the design rule "half SCLK period > 3 slave clocks" (README), checked in
# simulation. STA here only keeps clk-to-MISO short, since that delay adds to
# the 3 slave clocks.
set_output_delay -clock clk -max [expr {0.4 * $CLK_PERIOD}] [get_ports miso]
set_output_delay -clock clk -min 0.0 [get_ports miso]

set_driving_cell -lib_cell sky130_fd_sc_hd__buf_2 -pin X [all_inputs]
set_load 0.02 [all_outputs]

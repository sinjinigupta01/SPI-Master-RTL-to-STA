# spi_master.sdc  (day 7: SPI pins timed against SCLK)
# Timing constraints for spi_master, default parameters (CLK_DIV = 4).
# All times in ns, loads in pF (the units of the sky130 Liberty file).

# ---------------- system clock ----------------
# 100 MHz. Before layout there is no clock tree, so the clock is "ideal":
# uncertainty stands in for jitter plus the skew a real tree would add.
# CLK_PERIOD can be set before reading this file (the fmax sweep does).
if {![info exists CLK_PERIOD]} { set CLK_PERIOD 10.0 }
create_clock -name clk -period $CLK_PERIOD [get_ports clk]
set_clock_uncertainty -setup 0.25 [get_clocks clk]
set_clock_uncertainty -hold  0.10 [get_clocks clk]
set_clock_transition 0.15 [get_clocks clk]

# ---------------- user-side ports ----------------
# These connect to other logic in the same chip, clocked by clk. Assume that
# logic uses 40% of the cycle on its side, leaving 60% for ours.
set user_in  [get_ports {start cpol cpha tx_data[*]}]
set user_out [get_ports {rx_data[*] busy done}]
set_input_delay  -clock clk -max [expr {0.4 * $CLK_PERIOD}] $user_in
set_input_delay  -clock clk -min 0.5 $user_in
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

# ---------------- SPI pins ----------------
# The slave chip does not see clk. It sees SCLK, and its datasheet gives
# setup/hold for MOSI and CS relative to SCLK, and a clock-to-output time for
# MISO relative to SCLK. So SCLK is described as a clock the block generates.
#
# SCLK comes from a flip-flop clocked by clk that toggles every CLK_DIV clocks,
# so it is clk divided by 2 * CLK_DIV.  Keep CLK_DIV in step with the RTL
# (the default here; run_sta.tcl and fmax.tcl set it from the netlist's
# parameter record, build/syn/<top>.params.tcl, before reading this file).
if {![info exists CLK_DIV]} { set CLK_DIV 4 }
create_generated_clock -name sclk -source [get_ports clk] \
    -divide_by [expr {2 * $CLK_DIV}] [get_ports sclk]
# Include the real delay from clk through the SCLK flop to the pin.
set_propagated_clock [get_clocks sclk]

# Example slave datasheet values (a typical SPI flash at this speed), ns.
set t_su_slave   5.0   ;# MOSI/CS setup before the slave's sampling SCLK edge
set t_h_slave    5.0   ;# MOSI/CS hold after that edge
set t_v_slave   15.0   ;# slave's SCLK edge to MISO valid (max)
set t_ho_slave   0.0   ;# MISO hold after the SCLK edge (min)
set t_board      1.0   ;# PCB trace delay for any one SPI wire (max; min is 0)

# MOSI and CS_N: the slave samples them on an SCLK edge. In different modes
# that is the rising or the falling edge, so constrain against both.
# SCLK and the data travel together on the board, so their trace delays mostly
# cancel; keep one t_board as margin on max and none on min.
set spi_out [get_ports {mosi cs_n}]
set_output_delay -clock sclk -max [expr {$t_su_slave + $t_board}] $spi_out
set_output_delay -clock sclk -min [expr {-$t_h_slave}] $spi_out
set_output_delay -clock sclk -clock_fall -add_delay -max [expr {$t_su_slave + $t_board}] $spi_out
set_output_delay -clock sclk -clock_fall -add_delay -min [expr {-$t_h_slave}] $spi_out

# MISO: the slave changes it on one SCLK edge; the delay until it reaches our
# pin is SCLK out over the board, the slave's clock-to-output, and MISO back.
set_input_delay -clock sclk -max [expr {$t_v_slave + 2 * $t_board}] [get_ports miso]
set_input_delay -clock sclk -min [expr {$t_ho_slave}] [get_ports miso]
set_input_delay -clock sclk -clock_fall -add_delay -max [expr {$t_v_slave + 2 * $t_board}] [get_ports miso]
set_input_delay -clock sclk -clock_fall -add_delay -min [expr {$t_ho_slave}] [get_ports miso]

# The design guarantees half an SCLK period (CLK_DIV clk cycles) between an
# edge that changes the data and the next edge that samples it, and another
# half period until the data changes again. STA does not know that: by
# default it assumes data can change on any clk edge and pairs each launch
# with the very next capture edge, one clk period later. Multicycle paths
# give it the real distances (in clk periods):
#   setup: sampled CLK_DIV cycles after it was launched.
#   hold : the next change comes CLK_DIV cycles after a sample, so the hold
#          check must look back to the sample CLK_DIV cycles before the
#          launch. Counted from OpenSTA's default hold edge (one cycle before
#          the setup edge) that is 2*CLK_DIV - 1 cycles. Without this, the
#          MOSI hold check paired a launch with an SCLK edge at the same
#          instant and failed by 4.5 ns, a path that can never happen.
set mcp_setup $CLK_DIV
set mcp_hold  [expr {2 * $CLK_DIV - 1}]
#   MOSI/CS_N: launched by clk, captured by SCLK: count in launch cycles (-start).
set_multicycle_path -setup -start $mcp_setup -to $spi_out
set_multicycle_path -hold  -start $mcp_hold  -to $spi_out
#   MISO: launched by SCLK, captured by clk: count in capture cycles (-end).
set_multicycle_path -setup -end $mcp_setup -from [get_ports miso]
set_multicycle_path -hold  -end $mcp_hold  -from [get_ports miso]

# SCLK itself is the generated clock's source pin, not data, so it has no
# output delay. Its timing is what the other constraints are measured against.

# ---------------- electrical environment ----------------
set_driving_cell -lib_cell sky130_fd_sc_hd__buf_2 -pin X [all_inputs]
set_load 0.02 [all_outputs]

# spi_master.spec: what the SDC is supposed to say, written from the spec
# (README) and checked by run_sta.tcl. Two independent sources must agree,
# so a typo in one of them shows up. Added after the bug-injection exercise:
# a clock-period typo and a false path on MISO both passed STA silently,
# and in round 2 a wrong hold multicycle and a wrong generated-clock divider.
# NETLIST_PARAM comes from the netlist's parameter record (synth.sh).
set T_CLK 10.0                                      ;# 100 MHz system clock
set CLK_DIV_N $NETLIST_PARAM(CLK_DIV)
# SCLK = clk / (2 * CLK_DIV), as the README's design section says
set SPEC_CLOCKS [list clk $T_CLK sclk [expr {2 * $CLK_DIV_N * $T_CLK}]]
# data changes on one SCLK edge and is used on the next: half an SCLK apart
set half_sclk [expr {$CLK_DIV_N * $T_CLK}]
set SPEC_SPI_SEPARATION [list mosi $half_sclk cs_n $half_sclk miso $half_sclk]
set SPEC_TIMED_PORTS {mosi cs_n miso}    ;# must have at least one timed path

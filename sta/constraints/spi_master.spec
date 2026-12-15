# spi_master.spec: what the SDC is supposed to say, written from the spec
# (README) and checked by run_sta.tcl. Two independent sources must agree,
# so a typo in one of them shows up. Added after the bug-injection exercise:
# a clock-period typo and a false path on MISO both passed STA silently.
set SPEC_CLOCKS      {clk 10.0}          ;# 100 MHz system clock
set SPEC_TIMED_PORTS {mosi cs_n miso}    ;# must have at least one timed path

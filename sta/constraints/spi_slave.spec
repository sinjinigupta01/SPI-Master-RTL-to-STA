# spi_slave.spec: see spi_master.spec. SCLK, CS_N and MOSI are asynchronous
# on purpose (false paths into synchronizers), so they are not listed.
set SPEC_CLOCKS      {clk 8.0}           ;# 125 MHz system clock
set SPEC_TIMED_PORTS {rx_data[0] rx_valid}

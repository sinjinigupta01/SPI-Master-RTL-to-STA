# SPI Master: RTL to Static Timing Analysis

A parameterized SPI master written in SystemVerilog, verified with a self-checking
testbench, then taken through synthesis (Yosys) and static timing analysis
(OpenSTA) with hand-written SDC constraints.

The goal of this project is the part of the flow that comes *after* the RTL
simulates: writing timing constraints for a real serial interface, reading timing
reports, and closing setup and hold.

## Status

| Day | Topic | Status |
| --- | --- | --- |
| 1 | Spec, SPI master (mode 0), self-checking testbench, lint, CI | Done |
| 2 | All four SPI modes (CPOL/CPHA), CS setup/hold gaps | Planned |
| 3 | SPI slave and master-to-slave loopback test | Planned |
| 4 | Assertions, edge-case tests, coverage summary | Planned |
| 5 | Yosys synthesis to the SkyWater sky130 library, gate-level simulation | Planned |
| 6 | First STA: `create_clock`, I/O delays, reading a timing report | Planned |
| 7 | SPI interface timing: generated SCLK clock, MISO input delay, false paths | Planned |
| 8 | Timing closure: find the maximum frequency, fix a violating path, hold checks | Planned |
| 9 | Clock domain crossing: slave in the SCLK domain, synchronizers | Planned |
| 10 | Final results, README write-up | Planned |

## Day 1 design

`rtl/spi_master.sv` implements SPI mode 0 (CPOL = 0, CPHA = 0):

- SCLK idles low and runs at `clk / (2 * CLK_DIV)`.
- MOSI changes on the falling edge of SCLK; MISO is sampled on the rising edge.
- Data is sent most significant bit first.
- `DATA_W` (word width) and `CLK_DIV` (half-period in system clocks, at least 2) are parameters.

| Port | Dir | Meaning |
| --- | --- | --- |
| `clk`, `rst_n` | in | System clock, active-low asynchronous reset |
| `start` | in | One-cycle pulse to begin a transfer (ignored while `busy`) |
| `tx_data` | in | Word to send |
| `rx_data` | out | Word received, valid when `done` pulses |
| `busy` | out | High during a transfer |
| `done` | out | One-cycle pulse at the end of a transfer |
| `sclk`, `mosi`, `cs_n` | out | SPI bus outputs |
| `miso` | in | SPI bus input |

## Verification

`tb/tb_spi_master.sv` connects the master to a behavioral mode 0 slave and checks,
for each transfer:

- the master received the word the slave sent,
- the slave received the word the master sent,
- exactly `DATA_W` SCLK rising edges occurred while CS was low,
- SCLK is low and CS is high after `done`.

Each run does 4 directed transfers (`A5/3C`, `FF/00`, `00/FF`, `81/7E`) and 50 random ones.
The script repeats this at six `CLK_DIV`/`DATA_W` settings.

```sh
scripts/run_sim.sh
```

Requires Icarus Verilog (tested with 12.0) and Verilator (tested with 5.020, used for lint only).

| CLK_DIV | DATA_W | Transfers | Errors |
| ---: | ---: | ---: | ---: |
| 4 | 8 | 54 | 0 |
| 2 | 8 | 54 | 0 |
| 3 | 8 | 54 | 0 |
| 5 | 8 | 54 | 0 |
| 8 | 16 | 54 | 0 |
| 7 | 12 | 54 | 0 |

The testbench was checked by mutation: swapping the SCLK edges in the RTL and
forcing the first MOSI bit low both make it fail.

### Known limitations (to fix on later days)

- Mode 0 only.
- CS rises in the same system clock as the last SCLK falling edge. Real slave
  devices often need a minimum delay there (CS hold time). Day 2 adds it.
- The slave model has zero delay, so it cannot catch timing problems on MISO.
  That is what the STA work on days 6 to 8 is for.

## Layout

- `rtl/` design sources
- `tb/` testbenches
- `scripts/` run scripts
- `syn/`, `sta/` synthesis and timing (from day 5)
- `.github/workflows/sim.yml` CI: lint and simulation on every push

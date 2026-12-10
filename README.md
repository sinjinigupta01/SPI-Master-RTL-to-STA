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
| 2 | All four SPI modes (CPOL/CPHA), CS setup/hold/idle timing | Done |
| 3 | SPI slave and master-to-slave loopback test | Planned |
| 4 | Assertions, edge-case tests, coverage summary | Planned |
| 5 | Yosys synthesis to the SkyWater sky130 library, gate-level simulation | Planned |
| 6 | First STA: `create_clock`, I/O delays, reading a timing report | Planned |
| 7 | SPI interface timing: generated SCLK clock, MISO input delay, false paths | Planned |
| 8 | Timing closure: find the maximum frequency, fix a violating path, hold checks | Planned |
| 9 | Clock domain crossing: slave in the SCLK domain, synchronizers | Planned |
| 10 | Final results, README write-up | Planned |

## Design

`rtl/spi_master.sv` supports all four SPI modes, chosen per transfer with the
`cpol` and `cpha` inputs:

| Mode | CPOL | CPHA | SCLK idle | MISO/MOSI sampled on | Data changes on |
| ---: | ---: | ---: | --- | --- | --- |
| 0 | 0 | 0 | low | rising (leading) edge | falling (trailing) edge |
| 1 | 0 | 1 | low | falling (trailing) edge | rising (leading) edge |
| 2 | 1 | 0 | high | falling (leading) edge | rising (trailing) edge |
| 3 | 1 | 1 | high | rising (trailing) edge | falling (leading) edge |

- SCLK runs at `clk / (2 * CLK_DIV)`. Data is sent most significant bit first.
- With CPHA = 0 the first bit is on MOSI as soon as CS falls.
- When a transfer starts, SCLK moves to the new idle level one clock *before*
  CS falls, so SCLK never changes in the same instant as CS.

| Parameter | Default | Meaning (system clock cycles) |
| --- | ---: | --- |
| `DATA_W` | 8 | Bits per transfer |
| `CLK_DIV` | 4 | Half SCLK period, at least 2 |
| `CS_SETUP` | 4 | CS falling edge to first SCLK edge, exact |
| `CS_HOLD` | 4 | Last SCLK edge to CS rising edge, exact |
| `CS_IDLE` | 4 | Minimum CS high time between transfers (actual gap is `CS_IDLE + 2` when `start` is held high) |

| Port | Dir | Meaning |
| --- | --- | --- |
| `clk`, `rst_n` | in | System clock, active-low asynchronous reset |
| `start` | in | Request a transfer; ignored while `busy` (can be held high) |
| `cpol`, `cpha` | in | SPI mode for this transfer, captured with `start` |
| `tx_data` | in | Word to send |
| `rx_data` | out | Word received, valid when `done` pulses |
| `busy` | out | High from start until the CS idle gap is over |
| `done` | out | One-cycle pulse when CS rises and `rx_data` is valid |
| `sclk`, `mosi`, `cs_n` | out | SPI bus outputs |
| `miso` | in | SPI bus input |

## Verification

`tb/tb_spi_master.sv` connects the master to a behavioral slave that can run in
any mode. For every transfer it checks:

- the master received the word the slave sent, and the slave received the word the master sent,
- exactly `2 * DATA_W` SCLK edges while CS was low,
- SCLK sits at the CPOL idle level when CS falls and after `done`,
- SCLK never changes at the same instant CS falls or rises,
- CS setup and hold times are exactly `CS_SETUP` and `CS_HOLD` clocks,
- CS stays high for at least `CS_IDLE` clocks between transfers.

Each run does 4 directed transfers per mode (16 total) and 100 random ones in
random modes, requested back to back. The script repeats this at six parameter
settings, including the minimum `CLK_DIV = 2` and all CS times at 1.

```sh
scripts/run_sim.sh
```

Requires Icarus Verilog (tested with 12.0) and Verilator (tested with 5.020, used for lint only).

| CLK_DIV | DATA_W | CS_SETUP | CS_HOLD | CS_IDLE | Transfers | Errors |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 4 | 8 | 4 | 4 | 4 | 116 | 0 |
| 2 | 8 | 1 | 1 | 1 | 116 | 0 |
| 3 | 8 | 2 | 5 | 1 | 116 | 0 |
| 5 | 8 | 7 | 3 | 9 | 116 | 0 |
| 8 | 16 | 1 | 8 | 2 | 116 | 0 |
| 7 | 12 | 3 | 1 | 6 | 116 | 0 |

The testbench was checked by mutation. Each of these deliberate RTL bugs makes it fail:
ignoring CPHA, CS hold one clock too long, no CS idle gap, swapped SCLK edges,
and a missing first MOSI bit.

### Known limitations (to fix on later days)

- The slave model has zero delay, so it cannot catch timing problems on MISO.
  That is what the STA work on days 6 to 8 is for.
- `CLK_DIV = 1` and CS times of 0 are not rejected at compile time yet (day 4).

## Layout

- `rtl/` design sources
- `tb/` testbenches
- `scripts/` run scripts
- `syn/`, `sta/` synthesis and timing (from day 5)
- `.github/workflows/sim.yml` CI: lint and simulation on every push

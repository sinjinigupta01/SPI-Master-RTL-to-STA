# SPI Master: RTL to Static Timing Analysis

A parameterized SPI master (and matching slave) written in SystemVerilog, verified with a self-checking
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
| 3 | SPI slave and master-to-slave loopback test | Done |
| 4 | Assertions, corner cases, coverage, parameter checks, random slave clocks | Done |
| 5 | Yosys synthesis to the SkyWater sky130 library, gate-level simulation | Done |
| 6 | First STA: `create_clock`, I/O delays, reading a timing report | Done |
| 7 | SPI interface timing: generated SCLK clock, MISO input delay, false paths | Done |
| 8 | Timing closure: find the maximum frequency, fix a violating path, hold checks | Done |
| 9 | Clock domain crossing: synchronizers, reset synchronizer, structural CDC check | Done |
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
| `clk`, `rst_n` | in | System clock, active-low reset (asserts at once, releases on a clock edge through `rtl/reset_sync.sv`) |
| `start` | in | Request a transfer; ignored while `busy` (can be held high) |
| `cpol`, `cpha` | in | SPI mode for this transfer, captured with `start` |
| `tx_data` | in | Word to send |
| `rx_data` | out | Word received, valid when `done` pulses |
| `busy` | out | High from start until the CS idle gap is over |
| `done` | out | One-cycle pulse when CS rises and `rx_data` is valid |
| `sclk`, `mosi`, `cs_n` | out | SPI bus outputs |
| `miso` | in | SPI bus input |

## SPI slave

`rtl/spi_slave.sv` is a slave that runs on its own system clock, the way an SPI
peripheral inside a microcontroller or FPGA usually does. SCLK, CS and MOSI come
from another chip, so each passes through a two-flop synchronizer, and SCLK
edges are found by comparing the synchronized value with its previous value.
The mode (`cpol`, `cpha`) is a static input that must not change while CS is low.

The synchronizers make the slave react 2 to 3 of its own clock cycles after a
bus edge. With a slave clock period `T_S`, the master must give it:

| Requirement | Why |
| --- | --- |
| half SCLK period (`CLK_DIV` x master clock) > 3 x `T_S` | MISO changes up to 3 slave clocks after the shift edge, and the master samples half an SCLK period later |
| CS setup time (`CS_SETUP` x master clock) > 3 x `T_S` | With CPHA = 0 the slave puts its first bit out when it sees CS fall |
| CS hold time of at least 1 master clock | The slave counts a sample edge using CS from one clock earlier, so the last bit survives a short hold |

The loopback runs below include two settings that break the first two rules on
purpose. They fail, which shows the limits are real.


## Verification

```sh
scripts/run_sim.sh
```

Requires Icarus Verilog (tested with 12.0) and Verilator (tested with 5.020, used for lint only).
The script lints both RTL files, runs every test below, and exits non-zero if
anything fails. CI runs it on every push.

### Protocol checker

`tb/spi_protocol_checker.sv` watches only the four SPI wires, so both
testbenches share it. Its assertions check that:

1. SCLK and CS are never X or Z after reset,
2. SCLK never changes in the same instant as CS,
3. MOSI never changes in the same instant as a sample edge,
4. MISO is driven (0 or 1) at every sample edge,
5. each CS-low frame has exactly `2 * DATA_W` SCLK edges,
6. SCLK is at the CPOL idle level when CS falls and rises.

### Master against a model slave

`tb/tb_spi_master.sv` connects the master to a behavioral slave that can run in
any mode. For every transfer it checks data in both directions, and that the CS
setup and hold times are exactly `CS_SETUP` and `CS_HOLD` clocks and the CS
idle time is at least `CS_IDLE`.

Each run does 6 directed transfers per mode (all zeros, all ones, both
alternating patterns, and two mixed words), 100 random ones in random modes
requested back to back, and these corner cases:

- `start` pulsed with new data in the middle of a transfer: ignored, one frame, original data,
- reset asserted halfway through a transfer in each mode: bus goes idle at once, and the next transfer works.

The run fails if any coverage bin is empty. Coverage from the default settings:

| Mode | All zeros | All ones | Alternating | Other |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 1 | 1 | 3 | 24 |
| 1 | 1 | 1 | 3 | 25 |
| 2 | 1 | 1 | 2 | 32 |
| 3 | 1 | 1 | 2 | 29 |

Corner cases: start ignored while busy 1 of 1, reset mid-transfer recovered 4 of 4.

The script repeats this at six parameter settings:

| CLK_DIV | DATA_W | CS_SETUP | CS_HOLD | CS_IDLE | Transfers | Errors |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 4 | 8 | 4 | 4 | 4 | 128 | 0 |
| 2 | 8 | 1 | 1 | 1 | 128 | 0 |
| 3 | 8 | 2 | 5 | 1 | 128 | 0 |
| 5 | 8 | 7 | 3 | 9 | 128 | 0 |
| 8 | 16 | 1 | 8 | 2 | 128 | 0 |
| 7 | 12 | 3 | 1 | 6 | 128 | 0 |

The testbench was checked by mutation. Each of these deliberate RTL bugs makes it fail:
ignoring CPHA, CS hold one clock too long, no CS idle gap, swapped SCLK edges,
a missing first MOSI bit, and dropping CS in the same clock as the SCLK idle change.

### Master and slave together

`tb/tb_spi_loopback.sv` connects the real master to the real slave. The master
runs at 100 MHz, and the slave runs on its own clock, like two chips on a board.
Each run does 4 directed transfers per mode and 200 random ones, and checks both
data directions and that the slave's `rx_valid` pulses exactly once per transfer.

With `+seed=N`, the slave clock period is picked at random between 0.6 and 1.0
times the listed period, and its phase at random. Each passing setting below
also runs seeds 1 to 5.

| CLK_DIV | Slave clock | CS_SETUP | CS_HOLD | DATA_W | Expected | Result (fixed clock + 5 seeds) |
| ---: | ---: | ---: | ---: | ---: | --- | --- |
| 4 | 125 MHz | 4 | 4 | 8 | pass | 6 x 216 transfers, 0 errors |
| 3 | 125 MHz | 3 | 1 | 8 | pass | 6 x 216 transfers, 0 errors |
| 7 | 50 MHz | 7 | 1 | 8 | pass | 6 x 216 transfers, 0 errors |
| 2 | 250 MHz | 3 | 1 | 16 | pass | 6 x 216 transfers, 0 errors |
| 2 | 125 MHz | 4 | 4 | 8 | fail (SCLK too fast) | 105 errors |
| 4 | 125 MHz | 2 | 4 | 8 | fail (CS setup too short) | 58 errors |

### Parameter checks

The master stops at compile time if `CLK_DIV < 2`, `DATA_W < 2`, or any CS time
is outside 1 to 255 (the counters are 8 bits wide; before this check,
`CS_SETUP = 300` silently became 44). The script builds five bad settings and
requires each to be rejected.

### Known limitations

- The slave's mode inputs are assumed stable; nothing checks that they don't change mid-transfer.
- The slave model in `tb_spi_master.sv` has zero delay, so it cannot catch timing problems on MISO.
  That is what the STA work on days 6 to 8 is for.

## Synthesis (sky130)

`scripts/synth.sh` synthesizes both blocks with Yosys and ABC to the SkyWater
sky130 `hd` standard cells, typical corner (25 C, 1.80 V), default parameters.
`scripts/get_pdk.sh` downloads the Liberty file and cell models first, pinned to
fixed commits. Before synthesis it marks the library's `lpflow` (multi-power-domain)
and `probe` cells as `dont_use`, matching OpenROAD-flow-scripts. Without that,
ABC picked an `lpflow_isobufsrc` isolation cell as an ordinary gate.

| Block | Cells | Flip-flops | Area (um^2) |
| --- | ---: | ---: | ---: |
| `spi_master` | 204 | 52 | 2249.7 |
| `spi_slave` | 124 | 39 | 1556.5 |

Both include the 2-flop reset synchronizer added on day 9; its output flop is
upsized to `dfrtp_4` because it drives every other flop (see `docs/CDC.md`).

Full cell lists: `syn/reports/`.

### Gate-level simulation

`scripts/run_gls.sh` reruns both testbenches on the synthesized netlists, using
the SkyWater functional cell models with a 1 ns unit delay on flip-flops. It
runs the master testbench (all checks, coverage and corner cases) and the
loopback testbench at three slave clocks.

| Test (gate level) | Result |
| --- | --- |
| Master vs model slave | 128 transfers, 0 errors |
| Master + slave loopback, fixed clock and seeds 1, 2 | 3 x 216 transfers, 0 errors |

## Static timing analysis

`scripts/run_sta.sh` runs [OpenSTA](https://github.com/parallaxsw/OpenSTA) on the
synthesized netlists with the constraints in `sta/constraints/`. It fails if
any setup, hold, recovery or removal check fails, if a slew, capacitance or
fanout limit is broken, or if `check_setup` finds an unconstrained port or
endpoint that is not explicitly waived. `scripts/build_opensta.sh` builds
OpenSTA from a pinned commit; CI caches the build.

Pre-layout assumptions: ideal clocks with 0.25 ns setup and 0.10 ns hold
uncertainty, the library's "Small" wire-load model, inputs driven by a
`buf_2`, 0.02 pF on outputs, and 40% of the cycle used outside the block on
the user-side ports.

| Block | Clock | Setup WNS | Hold WNS | Worst setup path |
| --- | --- | ---: | ---: | --- |
| `spi_master` | 100 MHz | 4.490 ns | 0.227 ns | `cpha` input to the `mosi` flop |
| `spi_slave` | 125 MHz | 2.061 ns | 0.168 ns | `cpol` input through edge detection to `rx_data` |

The worst hold slack in both blocks is now a *removal* check: the
synchronized reset releasing relative to the clock edge (day 9).

### Maximum frequency and timing closure

`scripts/fmax.sh` binary-searches the shortest clock period that passes setup,
separately for flop-to-flop paths, paths from/to the user-side ports (40% of
the cycle outside the block), and the master's SPI pins. Typical corner,
pre-layout:

| Block | Paths | Min period | fmax |
| --- | --- | ---: | ---: |
| `spi_master` | flop to flop | 2.31 ns | 433 MHz |
| `spi_master` | user I/O | 2.52 ns | 397 MHz |
| `spi_master` | SPI pins | 4.41 ns | 227 MHz (SCLK 28 MHz) |
| `spi_slave` | flop to flop | 3.17 ns | 316 MHz |
| `spi_slave` | user I/O | 4.57 ns | 219 MHz |

The slave's numbers dropped on day 9 (from 371 and 264 MHz) although its
logic did not change: adding the reset synchronizer changed the netlist ABC
started from, and it mapped the slave's `sample` signal to an `a21oi_1` that
drives 15 loads with a 0.9 ns slew. Synthesis results move like this between
runs of a design that is "the same"; a placement tool would resize or buffer
that gate. The slave still has 2.5 times margin at its 125 MHz target.

The master's flop-to-flop fmax started at 349 MHz (2.86 ns). The critical path
compared the 8-bit `wait_cnt` with `CS_SETUP` and then steered every shift
register from the result. ABC's delay-driven mapping (`abc -D`, tried at 2000
down to 200 ps) produced the same netlist, so the fix went into the RTL: the
compare is now done one clock early against `CS_SETUP - 1` and registered, so
`first_edge` comes straight from a flip-flop. That gained 84 MHz, cost one flip-flop and still
*reduced* area by 49 um^2. All simulations, including exact CS setup timing
and gate-level runs, still pass. The new critical path is the same pattern for
`CS_HOLD` and could be fixed the same way.

The SPI pins limit the master more than its logic does: half an SCLK period
must cover the slave's 17 ns MISO delay, so `clk` cannot go above 227 MHz with
`CLK_DIV = 4`, which puts SCLK at 28 MHz.

### Hold and on-chip variation

Hold slack does not depend on the clock period. The tightest flop-to-flop hold
paths are the ones with no logic between flops: the synchronizer flop pairs
(0.271 ns in the master's reset synchronizer, 0.231 ns in the slave's CS
synchronizer). With 0.10 ns of hold uncertainty already included, the design
tolerates about 0.23 ns of extra clock skew on those pairs before a hold check
fails. This is the number clock-tree synthesis
would have to respect.

Only the typical-corner Liberty file is available pre-built, so slow and fast
silicon is approximated with on-chip variation derating: late paths 10% slower,
early paths 10% faster. Both blocks still pass:

| Block | Setup WNS (OCV) | Hold WNS (OCV) |
| --- | ---: | ---: |
| `spi_master` | 4.379 ns | 0.146 ns |
| `spi_slave` | 1.821 ns | 0.097 ns |

### SPI interface timing (master)

A slave chip never sees `clk`, only SCLK, so the SPI pins are timed against
SCLK, declared as a generated clock (`clk / 8` for `CLK_DIV = 4`, 12.5 MHz).
The slave's requirements come from example datasheet numbers for an SPI flash:
5 ns setup and 5 ns hold for MOSI and CS, 15 ns SCLK-to-MISO, 1 ns per board trace.
Each port is constrained against both SCLK edges, because the sampling edge
depends on the SPI mode.

The design always leaves half an SCLK period (`CLK_DIV` clk cycles) between
the edge that changes data and the edge that samples it. STA has to be told
that with multicycle paths: setup `CLK_DIV`, and hold `2 * CLK_DIV - 1`
(counted from OpenSTA's default hold edge, which puts the hold check one half
SCLK period before the launch). `sta/reports/spi_master_spi_io.rpt` shows
every clock edge, so you can check the pairing directly:

| Pin | Check | Launch | Capture | Slack |
| --- | --- | ---: | ---: | ---: |
| `mosi` | setup | clk @ 70 ns | SCLK @ 110 ns | 33.54 ns |
| `mosi` | hold | clk @ 0 ns | SCLK @ -40 ns | 35.46 ns |
| `cs_n` | setup | clk @ 70 ns | SCLK @ 110 ns | 33.40 ns |
| `cs_n` | hold | clk @ 0 ns | SCLK @ -40 ns | 35.42 ns |
| `miso` | setup | SCLK @ 0 ns (+17 ns external) | clk @ 40 ns | 22.36 ns |
| `miso` | hold | SCLK @ 0 ns | clk @ -40 ns | 40.04 ns |

Without the hold multicycle, the MOSI hold check paired a launch with an SCLK
edge at the same instant and reported a 4.5 ns violation on a path that can
never happen. Without the setup multicycle, MISO got only one clk period
(10 ns) for its 17 ns external delay and failed.

The slave's SCLK, CS and MOSI inputs are asynchronous and go into two-flop
synchronizers, so they are false paths. `sta/constraints/spi_slave.waivers`
records that the three first-stage synchronizer flops are expected to be
unconstrained. Full reports: `sta/reports/`.

## Clock domain crossings

`docs/CDC.md` lists every crossing and why it is safe. In short: the slave's
SCLK, CS and MOSI each go through a two-flop synchronizer; both blocks release
reset through `rtl/reset_sync.sv` (asynchronous assert, synchronous
deassert); and the master's MISO is not a crossing at all, because it comes
back relative to the SCLK the master generates and is timed by STA.

Because STA cuts the asynchronous paths with false paths, it cannot prove the
synchronizers are wired correctly. `scripts/run_cdc.sh` checks that on the gate
netlist: each asynchronous input drives exactly one flop, that flop drives only
the second stage, and the raw `rst_n` reaches only the reset synchronizer.
Results: `sta/reports/*_cdc.rpt`.

Adding the reset synchronizer made STA find two real problems, both fixed:
the synchronized reset net broke max slew and max capacitance (one `dfrtp_1`
driving 52 flops; now `dfrtp_4`), and the slave's old `rst_n` removal check
against an invented input delay failed by 15 ps (now a false path, since the
synchronizer handles release).

## Layout

- `rtl/` design sources: `spi_master.sv`, `spi_slave.sv`, `reset_sync.sv`
- `docs/CDC.md` clock domain crossing notes
- `tb/` testbenches: `tb_spi_master.sv` (master vs model slave), `tb_spi_loopback.sv` (master + slave), `spi_protocol_checker.sv` (shared bus assertions)
- `syn/reports/` synthesis cell and area reports
- `sta/constraints/` SDC files and waivers, `sta/run_sta.tcl`, `sta/reports/` timing reports
- `scripts/` `run_sim.sh` (RTL), `get_pdk.sh`, `synth.sh`, `run_gls.sh`, `build_opensta.sh`, `run_sta.sh`, `fmax.sh`, `run_cdc.sh`
- `.github/workflows/sim.yml` CI: lint, RTL simulation, synthesis, gate-level simulation STA and the CDC check on every push

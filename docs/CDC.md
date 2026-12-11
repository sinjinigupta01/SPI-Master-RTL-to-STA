# Clock domain crossings

This file lists every place where a signal enters a block without a known
timing relation to that block's clock, what protects it, and how that is
checked. Both blocks have a single internal clock, `clk`.

## Summary

| Block | Signal | Source | Treatment | Checked by |
| --- | --- | --- | --- | --- |
| `spi_slave` | `sclk` | master chip | 2-flop synchronizer (`sclk_s[1:0]`), then edge detect with `sclk_s[2]` | `scripts/run_cdc.sh` R1, R2; loopback sims on unrelated clocks |
| `spi_slave` | `cs_n` | master chip | 2-flop synchronizer (`cs_s[1:0]`), reset to 1 (deselected) | R1, R2 |
| `spi_slave` | `mosi` | master chip | 2-flop synchronizer (`mosi_s[1:0]`) | R1, R2 |
| `spi_slave` | `rst_n` | board/reset controller | reset synchronizer (`rtl/reset_sync.sv`) | R3, R4; STA recovery/removal on its output |
| `spi_master` | `rst_n` | board/reset controller | reset synchronizer | R3, R4; STA recovery/removal |
| `spi_master` | `miso` | slave chip | **not a CDC**: source-synchronous to the SCLK the master itself makes | STA: input delay vs generated clock `sclk` + multicycle |

User-side ports (`start`, `cpol`, `cpha`, `tx_data`, `rx_data`, ...) are
assumed to come from logic on the same `clk` and are timed by STA as normal
synchronous I/O.

## Data synchronizers in the slave

The slave runs on its own clock, so SCLK, CS and MOSI can change at any time
relative to it. A flop that samples a signal exactly while it changes can go
metastable: its output sits between 0 and 1 for a while before settling. The
first flop is allowed to do that; the second flop samples one full clock later,
by which time the first one has almost certainly settled. Nothing else in the
design may look at the first flop's output.

**Why three separate synchronizers are safe here.** Synchronizing several bits
independently is normally a bug, because each bit can land one clock apart.
It works here because the protocol keeps them apart in time: MOSI is stable
for half an SCLK period around the sampling edge, and CS is stable for
`CS_SETUP`/`CS_HOLD` clocks around the first and last edges. The slave samples
MOSI when it sees the SCLK edge, which is 2 to 3 of its clocks after the real
edge, and MOSI is still stable then as long as half an SCLK period is more than
3 slave clocks. That is the rule in the README, and the loopback test has a
setting that breaks it on purpose and fails.

**Synchronizer MTBF (rough).** Mean time between failures is
`MTBF = exp(t_r / tau) / (T0 * f_clk * f_data)`, where `t_r` is the time the
first flop has to settle (one clock period minus the second flop's setup time
and the first flop's clock-to-Q). With the slave at 125 MHz, `t_r` is about
8 - 0.1 - 0.4 = 7.5 ns. For sky130 `tau` and `T0` are not published; using
values typical of 130 nm (tau about 50 ps) gives a factor of `exp(150)`, so large
that two flops are far more than enough at these clock and data rates.
The point for an interview: MTBF grows exponentially with settling time, so
a second flop helps enormously, while the third flop here (`sclk_s[2]`) is
only there for edge detection, not for MTBF.

## Reset synchronizer

Before day 9, `rst_n` went straight to the asynchronous clear pins of all
flops. Assertion is fine that way (everything clears at once, no clock
needed). Release is not: if `rst_n` rises close to a clock edge, some flops
leave reset on this edge and some on the next, and the state machine can
start in an illegal state. STA flagged this only as a recovery/removal check
against an invented input delay on `rst_n`, which nobody outside could
guarantee.

`rtl/reset_sync.sv` is the standard fix: asynchronous assert, synchronous
deassert. `rst_n` clears both of its flops immediately; when `rst_n` rises,
a 1 shifts through the two flops, so the block's internal reset is released
two clocks later, on a clock edge, by a flop clocked by `clk`. The raw pin is
now a false path in the SDC, and STA checks recovery and removal from the
synchronizer's output flop to every other flop instead, which is a normal
flop-to-flop timing check.

| | Recovery (setup-like) slack | Removal (hold-like) slack |
| --- | ---: | ---: |
| `spi_master` @ 100 MHz | 9.07 ns | 0.227 ns |
| `spi_slave` @ 125 MHz | 7.17 ns | 0.168 ns |

The synchronized reset drives every flop in the block (52 in the master, 39
in the slave). STA's max slew and max capacitance checks failed on that net
with the default `dfrtp_1` flop driving it (slew 1.60 ns against a 1.50 ns
limit). `scripts/synth.sh` now upsizes that one flop to `dfrtp_4`. In a full
place-and-route flow the tool would build a buffer tree on this net instead,
and the extra delay of that tree would eat into recovery slack (plenty) while
helping removal.

## Structural check

`scripts/run_cdc.sh` runs `sta/cdc_check.tcl` on each synthesized netlist and
fails if:

- **R1** an asynchronous data input drives anything other than exactly one
  flop D pin,
- **R2** that first-stage flop drives anything other than exactly one flop D
  pin,
- **R3** `rst_n` reaches any pin other than the async clear/set pins of the
  reset synchronizer,
- **R4** the reset synchronizer's first flop drives anything other than its
  second flop.

It runs on the gate netlist rather than the RTL, so it would also catch
synthesis merging or rewiring synchronizer flops. It was checked both ways:
declaring the synchronous `cpol` input as asynchronous fails R1 (it drives 4
gates), and a hand-edited netlist with one flop's reset tied straight to
`rst_n` fails R3.

Real CDC tools (Spyglass CDC, Questa CDC, Meridian) do much more: they find
the clock domains themselves, recognise many synchronizer styles, and check
reconvergence of separately synchronized bits. This script only proves the
specific structure this design relies on.

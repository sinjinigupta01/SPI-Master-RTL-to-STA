# SPI debugging lab | What can a passing loopback miss?

Two injected defects escaped the applicable default simulations. A master using live CPHA transfers correct data while software leaves CPHA alone. A slave that drives MISO continuously can still talk to a single master on an otherwise empty bus. Both defects become visible when the test changes the conditions around a transfer.

## Reproduce

Use Python 3 and Icarus Verilog 12.0 with iverilog and vvp on PATH. Run from the repository root.

```sh
python3 scripts/check_spi_boundaries.py
python3 scripts/check_spi_boundaries.py --compare
```

The [runner](../scripts/check_spi_boundaries.py) changes one source fragment at a time in a temporary directory. A mutation counts as detected only if simulation fails with the designated diagnostic. A compile failure, external timeout or unrelated assertion stops the experiment. Clean runs bookend the test and the runner compares the source contents before and after. The optional comparison also scans simulation output because the default benches can print FAIL while exiting with status zero.

## Results

Icarus Verilog 12.0, starting revision e451155. The unmodified master passed 128 transfers and loopback passed 280. The [new bench](../tb/tb_spi_boundaries.sv) passed before and after the injections. It detected all ten selected faults. The table describes default parameter runs only. The master-only bench has no RTL slave.

| ID | Deliberate change | Default master | Default loopback | New first diagnostic |
|---|---|---|---|---|
| M1 | Force SCLK idle low | Flagged | Flagged | IDLE_POLARITY |
| M2 | Preload the least significant MOSI bit | Flagged | Flagged | FIRST_BIT |
| M3 | Read live CPHA instead of the saved phase | Missed | Missed | MOSI_ORDER |
| M4 | Compare divider against CLK_DIV instead of CLK_DIV minus one | Missed | Flagged | EDGE_DUE |
| M5 | Shorten CS setup by one clock | Flagged | Missed | EDGE_EARLY |
| M6 | Leave done asserted | Watchdog | Watchdog | DONE_WIDTH |
| S1 | Keep MISO output enabled | N/A | Missed | MISO_RELEASE |
| S2 | Retain bit count across selections | N/A | Flagged | RESTART_WORD |
| S3 | Publish the old shift register on the last sample | N/A | Flagged | RESTART_WORD |
| S4 | Leave rx_valid asserted | N/A | Flagged | VALID_WIDTH |

These are seeded faults. The original RTL already implements the correct behavior. This experiment supplements the existing injection suite. It does not measure full regression coverage, metastability or physical timing.

## Interview practice

### Why did checking all four SPI modes miss a phase bug?

Trying each mode with stable inputs exercises four settings but never checks when the setting is captured. This master accepts mode on start. The new peer changes the external mode after CS falls and continues to evaluate the accepted mode. With live CPHA, the master shifts on the wrong edge. The first visible error is MOSI bit order. Trace start, cpha, cpha_q, sample_edge and MOSI. Use cpha_q throughout the frame. The slave has a separate contract requiring stable mode while selected.

### How can the data be correct while the bus is electrically wrong?

A lone slave driving MISO during idle does not corrupt its own selected transfers. A second slave could drive the opposite level. Check output enable directly. Allow for synchronized CS release, then require miso_oe low. This bench waits six slave clocks. It checks eventual release. To bound bus turnaround, add a second slave, sweep the gap and assert that the enables never overlap.

### How do you tell a divider error from a phase error?

Count clocks between successive transitions before debugging payloads. At 100 MHz with CLK_DIV 5, five 10 ns clocks make a 50 ns half-period and a 10 MHz SCLK. The first edge is separately controlled by CS_SETUP, here 30 ns after selection. An eight-bit word needs 16 transitions. CPHA selects which eight sample data. A phase error can leave every interval correct.

### Why use 0x96 and an interrupted transfer?

0x96 has different first and last bits. That exposes incorrect preload immediately in mode 0. The independent slave peer sends three bits, releases CS, then sends 0x4B. The partial frame must produce no valid pulse. The new frame must produce exactly one pulse and return 0x4B. If it fails, inspect bit_cnt at the new CS fall, then compare the final sampled MOSI bit with rx_data.

### Why can the last bit disappear with nonblocking assignments?

At a clock edge both right-hand sides see the old rx_shift. Assigning rx_data from rx_shift directly omits the sample arriving now. Form the completed word using the lower seven old bits and synchronized MOSI. This is separate from clearing the counter on a fresh selection.

### How would you defend the timing assumptions?

At the default 100 MHz master clock and divider 4, the half-period is 40 ns. Three 8 ns slave clocks consume 24 ns of that budget. The remaining 16 ns is a nominal allowance before board delay, I/O delay, setup and uncertainty. It is not STA slack. Check generated clock division, interface delays and timing reports separately. A synchronizer reduces metastability risk but cannot guarantee every fast edge is seen.

### How would you describe the result?

Ten deliberately seeded faults were detected by the directed bench. Two escaped all applicable default simulations. The clearest evidence is a passing default loopback with MISO permanently enabled followed by a failing output-enable check. The next step would be to measure the safe handoff interval between two slaves.

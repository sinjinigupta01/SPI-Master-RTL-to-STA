# Error log

Every real error found in this project: what the code is for, what went wrong, what it broke, why it happened and how it was fixed. Bugs planted on purpose are not listed here; those are in [injected_bugs.md](injected_bugs.md).

## Summary

| # | Where | Error | Design wrong? |
|---|---|---|---|
| 1 | Master bench | `busy`, reset values and long idle gaps were not checked | No |
| 2 | Slave bench | The slave had no bench of its own | No |
| 3 | Master bench | `RX_INDEXED = 1` was never simulated here | No |
| 4 | Master bench | Reset released exactly on a clock edge | No |
| 5 | Master bench | Two reset bugs were caught only by a lucky random seed | No |
| 6 | Master bench | The idle-gap check fired across a reset | No |
| 7 | Slave bench | Gate-level checks sampled before the reset had settled | No |
| 8 | CI | The boundary bench existed but never ran in CI | No |
| 9 | Slave rule | A slow slave can miss a short CS-high gap | A limit, now documented |
| 10 | Master RTL | `CS_SETUP = 300` silently became 44 | Yes, fixed |
| 11 | Master bench | A coverage bin that cannot be hit with 2-bit words | No |
| 12 | Timing setup | Constraints for one clock divider used on another netlist | Would have hidden a real failure |
| 13 | Timing setup | Missing hold multicycle on MOSI | No, a false violation |
| 14 | Netlist | Reset net too weak, and an invented reset delay | Yes, fixed |
| 15 | Script | A correct rejection was reported as missing | No |
| 16 | CI | One failed download turned the whole run red | No |

Entries 1 to 8 come from the bug audit of December 2026. It plants every simple RTL bug, one at a time, and lists the ones that no bench notices (see [dv-regression-framework](https://github.com/sinjinigupta01/dv-regression-framework)). It found no bug in the SPI RTL. Entries 9 to 15 were found earlier, while the project was built. Entry 16 came up when the audit results were pushed.

## Found by the bug audit

### 1. The master bench did not check everything the master drives

- **Purpose of the code:** `tb/tb_spi_master.sv` sends words through the master and checks data and CS timing.
- **Error:** nothing checked when `busy` rises, whether `rx_data`, `mosi` and `done` are cleared by reset, or whether the idle gap is too long. Only a gap that was too short was reported.
- **What broke:** nothing in the design. 40 of 215 planted bugs passed unnoticed.
- **What did not break:** all data checks. They kept passing, which is why the gap was not visible.
- **Why it happened:** the bench was written around "is the data right?". Status and reset outputs were assumed to follow from that, and the coverage bins only counted data patterns.
- **Fix:** `tb/spi_master_model.sv` predicts every output on every clock from a formula, without a state machine, so it cannot share a mistake with the design. A new phase drives random values on all inputs on every clock. Now 196 of 215 are caught, and a solver found no visible effect from the other 19.

### 2. The slave was only tested through the master

- **Purpose of the code:** `rtl/spi_slave.sv` receives frames on its own clock and answers on MISO.
- **Error:** the only test was the loopback with the project's own master.
- **What broke:** nothing in the design. 23 of 123 planted slave bugs passed.
- **What did not break:** the loopback, since the master never aborts a frame, never sends extra clocks and never shares the bus.
- **Why it happened:** the loopback looked like a full system test. A well-behaved partner hides whatever it never does.
- **Fix:** `tb/tb_spi_slave.sv` drives the pins directly: aborted frames, extra clocks, traffic for another slave, resets inside a frame and on the `rx_valid` pulse. It compares all outputs with a per-clock model. Now 110 of 123 are caught, and a solver found no visible effect from the other 13.

### 3. One receiver version was never simulated in this repository

- **Purpose of the code:** `RX_INDEXED` selects a receive register that writes one bit at a time instead of shifting, to save switching power.
- **Error:** every bench here used the default, 0.
- **What broke:** nothing. The other version was correct, but only the AXI project had ever run it.
- **Why it happened:** the parameter was added after the list of test settings and the list was not extended.
- **Fix:** two settings with `RX_INDEXED = 1` in `scripts/run_sim.sh`.

### 4. Reset released exactly on a clock edge

- **Purpose of the code:** the bench holds reset for three clocks, then releases it.
- **Error:** `rst_n = 1` was assigned at the same instant as a rising clock edge. That is a race: a block may see the old or the new value.
- **What broke:** with the new per-clock model, the gate-level run failed with 2,625 mismatches, all one clock off.
- **What did not break:** RTL simulation, where the simulator happened to pick the same order everywhere, and the old checks, which did not notice a start one clock late.
- **Why it happened:** `@(posedge clk); rst_n = 1;` reads naturally, and RTL simulation gave no warning.
- **Fix:** reset is released 2 ns after the edge. The gates now match the model on every clock.

### 5. Two bugs were caught by luck

- **Purpose of the code:** the random phase resets the master at random times.
- **Error:** a missing reset on `done` or `first_edge_q` shows only if reset hits one particular clock.
- **What broke:** after the random seed changed, both planted bugs passed.
- **Why it happened:** a single random run that catches a bug was taken as proof that the bench catches it.
- **Fix:** `reset_everywhere` starts one frame for each clock position and resets it there. No luck is involved.

### 6. The idle-gap check fired across a reset

- **Purpose of the code:** the bench reports CS high for fewer than `CS_IDLE` clocks between two frames.
- **Error:** it also measured the gap when a reset came in between. A reset ends the old frame, so the rule does not apply.
- **What broke:** a correct design failed at one setting (`CS_IDLE = 9`) once fix 5 was added.
- **Why it happened:** no earlier test reset the master during the idle gap.
- **Fix:** a reset clears the stored time of the last CS rise.

### 7. Gate-level checks did not wait for the reset to settle

- **Purpose of the code:** the new slave bench compares outputs in the middle of each clock.
- **Error:** in the netlist a reset passes two flops with 1 ns delay each. A reset less than 2 ns before the check had not arrived yet.
- **What broke:** the gate-level slave run reported 185 errors in a correct netlist, and 10 after a first, incomplete fix.
- **What did not break:** RTL simulation, which has no gate delay.
- **Why it happened:** the bench was written and tested on RTL only.
- **Fix:** resets on `rx_valid` come earlier in the clock, and gate-level runs skip the comparison for 2.5 ns after a reset starts.

### 8. A bench that never ran in CI

- **Purpose of the code:** `tb/tb_spi_boundaries.sv` and `scripts/check_spi_boundaries.py` check directed corner cases and 10 planted bugs.
- **Error:** no CI job called the script.
- **What broke:** nothing yet, but a later change could have broken it unseen.
- **Why it happened:** it was written as a lab exercise to run by hand.
- **Fix:** it is part of `scripts/run_sim.sh`, which CI runs on every push.

## Found while the project was built

### 9. A slow slave can merge two frames

- **Purpose of the code:** the slave samples CS with its own clock to see where a frame ends.
- **Error:** if CS is high for less than one slave clock, the slave may never sample it high.
- **What broke:** two frames were merged, 68 errors in a new back-to-back test.
- **What did not break:** the old loopback test, which waited after every transfer.
- **Why it happened:** the timing rules for the slave covered SCLK and CS setup, but not the gap.
- **Fix:** a fourth timing rule in the README, with one passing and one failing setting in the regression.

### 10. A large CS time was cut off silently

- **Purpose of the code:** `CS_SETUP`, `CS_HOLD` and `CS_IDLE` set CS times in clocks. The counters are 8 bits wide.
- **Error:** `CS_SETUP = 300` became 44.
- **What broke:** the CS time was wrong at such settings, without any message.
- **Why it happened:** a parameter has no width, so the cut happens quietly in the comparison.
- **Fix:** the design stops at compile time if a value is out of range, and five bad settings are tested.

### 11. A coverage bin that cannot be hit

- **Purpose of the code:** the bench fails if one of four data patterns was never sent.
- **Error:** with 2-bit words every value is all zeros, all ones or alternating, so the bin "other" is always empty.
- **What broke:** `DATA_W = 2` reported 4 errors although the design was correct.
- **Why it happened:** the bins were planned with 8-bit words in mind.
- **Fix:** the bin is skipped for 2-bit words.

### 12. Timing checked with the wrong clock divider

- **Purpose of the code:** the SDC file tells timing analysis how SCLK relates to the system clock.
- **Error:** a netlist built with `CLK_DIV = 2` was checked with constraints for 4.
- **What broke:** a path that fails by 7.6 ns at 200 MHz was reported as passing by 2.4 ns.
- **Why it happened:** the same number was kept by hand in two places.
- **Fix:** synthesis writes the parameters next to the netlist and timing analysis reads them from there. A different value stops the run.

### 13. Hold check against the wrong edge

- **Purpose of the code:** MOSI changes half an SCLK period before it is sampled. Multicycle constraints describe that.
- **Error:** without the hold multicycle, the tool compared a launch with an SCLK edge at the same instant.
- **What broke:** a false hold violation of 4.5 ns.
- **Why it happened:** a setup multicycle also moves the default hold edge, which is easy to forget.
- **Fix:** a hold multicycle of `2 * CLK_DIV - 1`, and a check that every pair of edges is half an SCLK period apart.

### 14. Reset network

- **Purpose of the code:** `rtl/reset_sync.sv` releases reset in step with the clock for all flops.
- **Error:** one small flop drove 52 loads, and the slave had a made-up input delay on `rst_n`.
- **What broke:** slew and capacitance limits in the master, and a reset removal check that failed by 15 ps in the slave.
- **What did not break:** simulation, which knows nothing about drive strength.
- **Why it happened:** adding the synchronizer turned a strong input pin into a single weak driver.
- **Fix:** a stronger output flop, and a false path to the synchronizer input, since the synchronizer handles the release.

### 15. A shell option hid a correct result

- **Purpose of the code:** the script builds bad settings and expects a `FATAL` message.
- **Error:** the simulator exits with 1 after `$fatal`, and with `pipefail` the whole pipe `vvp | grep -q FATAL` then counts as failed.
- **What broke:** a correct rejection would be reported as missing.
- **Why it happened:** `pipefail` is good practice, but here a non-zero exit is the expected result.
- **Fix:** the output is saved first and searched afterwards.

## Found while the audit was published

### 16. One failed download failed the whole run

- **Purpose of the code:** `scripts/get_pdk.sh` downloads the SKY130 cell library for synthesis.
- **Error:** it tried once. The server answered 503 (temporarily unavailable) and the script stopped.
- **What broke:** a CI run was red although all simulations in it had passed. Synthesis and timing did not run.
- **Why it happened:** the download had always worked, so a failure was never planned for.
- **Fix:** up to five tries with a pause in between. A wrong address still fails.

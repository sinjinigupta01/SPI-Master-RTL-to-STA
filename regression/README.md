# Automated simulation regression and debug

A simulator-independent regression runner for verification teams. Python handles the
test matrix, independent working directories, parallel builds/runs, timeouts, replay
and comparison; Perl 5 parses simulator transcripts with core JSON::PP. No Python
packages or proprietary licenses are needed for the SPI backend.

```mermaid
flowchart LR
    A[Test manifest and seeds] --> B[Python runner]
    B --> C[Isolated compile and simulation]
    C --> D[Perl log parser]
    D --> E[Pass/fail and failure signatures]
    D --> F[Functional coverage bins]
    E --> G[JSON CSV JUnit Markdown]
    F --> G
    G --> H[Replay and baseline comparison]
```

## Run the SPI DUT

Requirements: Python 3.10+, Perl 5, Icarus Verilog and vvp. On Ubuntu:
`sudo apt-get install python3 perl iverilog`.

Run from repository root:

```sh
python3 -m unittest discover -s regression/tests -v
python3 regression/run.py run --spi --jobs 4 --seeds 1 2 3 4 5 --out build/regression/baseline
python3 regression/run.py run --spi --seeds 42 --match master_d4 --jobs 2 --out build/regression/smoke
```

The SPI matrix covers seven master parameter configurations and five valid
master/slave clock-domain configurations, each with a fixed-default run and five
seeded runs (72 positive simulations). Three intentionally invalid loopback
timings and five illegal parameter configurations must fail with the specified
diagnostic (eight negative simulations). The existing SPI master bench now accepts
`+seed=N`; its original unseeded behavior is preserved. Loopback's existing
`+seed=N` controls both the slave clock period/phase and randomized data. Every run
has its own `build/` so VCD outputs do not collide across parallel simulations.

This matrix covers four CPOL/CPHA modes, parameter variation, random transfers,
back-to-back frames, reset recovery, start-while-busy, and invalid timing/parameter
cases. It does not change the RTL, replace the existing regression script, or
claim that the SPI bench itself uses UVM.

## Run a UVM suite

Use the same runner for any simulator that emits standard UVM severity summaries
and error/fatal diagnostics. The manifest is a JSON object with a `cases` array:

```json
{
  "cases": [
    {
      "name": "register_rw",
      "format": "uvm",
      "seeds": [1, 42, 100],
      "argv": ["bash", "{root}/your_simulator_wrapper.sh", "register_rw", "{seed}"],
      "coverage_bins": ["read.ok", "write.ok"]
    }
  ]
}
```

Commands are argument arrays, not interpolated shell strings. `{root}` resolves
to the checkout root and `{seed}` to the selected seed. Each optional `compile`
argument array runs before its simulation; its failure is never an expected
negative. Use a wrapper for multi-step simulator setups. Cases can explicitly
specify `seed: null` for default traffic or `seeds: [1,2,3]` to expand a matrix.
Use `expect: "FAIL"` plus a narrow `required_failure` regex for a deliberate
negative test. Never use permissive patterns such as "ERROR" for expected failures.

The real UVM SPI smoke harness at `examples/uvm_demo.sv` instantiates the existing
master and slave and checks data transfer in both directions for all four modes.
The test uses a virtual interface, seeded randomized data, a receive-valid
count check, and one controlled checker mismatch in the negative test. It is
a small UVM test harness, not a complete UVM agent/monitor/scoreboard architecture.

License-free option (Docker, Git and Python/Perl required):

```sh
bash regression/examples/build_verilator.sh
python3 regression/run.py run --manifest regression/examples/uvm_verilator_manifest.json --out build/regression/uvm
```

The build pins Verilator 5.052 and Accellera UVM 2020.3.1. The separate UVM
CI job builds once and runs three positive seeds plus an expected-negative case.
For a licensed UVM-capable Questa installation, use
`regression/examples/uvm_manifest.json` instead; configure the local UVM library
and macro include setup as required. The Questa wrapper remains optional.

## Failure triage

A positive case is green only if the process exits zero, a complete positive
SPI footer or UVM error/fatal summary exists, no errors are reported, and all
case-specific planned functional bins have hits. A negative case is XFAIL only
when a simulation actually fails and its required diagnostic matches. XPASS,
unexpected failure, truncated output, build/launch error, timeout and crash
are nonzero regression results. Log severity counts are parsed separately from
the UVM summary so zero summary counts cannot be mistaken for errors.
Failure signatures normalize volatile numeric values but retain diagnostic ID,
severity and text. Classification is heuristic (not an AI root-cause assertion):
protocol, data mismatch, configuration, coverage, timeout, infrastructure or
other. The original raw log is retained for manual debugging.

Replay with the recorded case ID from `runs.csv`, for example:

```sh
python3 regression/run.py replay build/regression/baseline/summary.json \
  --id master_d4_w8_s4_h4_i4__seed_1 --out build/regression/replay
```

Replay reuses the saved command templates, parameters, seed and timeout. The
report includes the Git commit when available; use that checkout and identical
simulator versions for reproducibility. Different simulators need not generate
identical constrained-random streams for the same seed.

## Reports and coverage

| File | Usage |
| --- | --- |
| `summary.json` | Machine-readable results, command arguments, seed and revision, diagnostics grouped by signature |
| `runs.csv` | Per-test outcome, elapsed time, exit status and log path |
| `coverage.csv` | Per-run planned and observed functional bins |
| `junit.xml` | CI-compatible pass/failure results |
| `report.md` | Human-readable outcome and coverage summary, unexpected failure groups |
| `runs/<case-id>/` | Raw simulation log, optional compile log, waveforms and intermediate files |

SPI coverage comes from the master bench's mode × MOSI-pattern matrix and
busy/reset counters. Two-bit data excludes unreachable "other" pattern bins.
The runner checks each applicable positive run's planned bins, and the aggregate
report measures the union of planned bin names hit by passing positive runs.
An aggregate percentage is **not code coverage or UCIS/coverage-database
merging**, and no percentage is inferred from an absent plan. Negative and failing
runs do not inflate coverage. A UVM test can export final absolute bin hit counts
using `COVERAGE: bin=read.ok hits=17` (one final count per named bin); feed your
simulator's covergroup/bin data through this explicit interface. If several
independent coverage groups have identical short names, namespace them.

Compare two comparable test matrices:

```sh
python3 regression/run.py compare build/regression/baseline/summary.json \
  build/regression/current/summary.json --out build/regression/delta.json
```

The comparison uses case ID (test + seed), detects new/fixed failures, newly
added/removed cases, changed outcomes, new signatures and coverage changes.
It exits nonzero for new failures or lost planned coverage. Keep the same suite,
seed set and simulator when treating the result as a regression gate.

## Validation and limitations

The ten local Python/Perl tests exercise transcript pass/fail parsing,
deduplication, severity-summary handling, deterministic replay, coverage holes, unrelated errors in negative tests,
negative tests, timeout and process errors, and matrix and report comparison.
Synthetic test transcripts are fixtures, not sign-off results. The separate
GitHub Actions regression workflow installs Icarus, executes the full SPI
matrix, and uploads real simulator transcripts and reports. The separate UVM job uses an open-source simulator; the optional Questa wrapper
requires a licensed installation and its own validation.

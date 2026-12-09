#!/usr/bin/env bash
# Lint the RTL, then simulate the SPI master at several parameter settings.
# Usage: scripts/run_sim.sh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build

echo "== Verilator lint =="
verilator --lint-only -Wall rtl/spi_master.sv

# CLK_DIV DATA_W pairs to try
configs=("4 8" "2 8" "3 8" "5 8" "8 16" "7 12")
fail=0
for cfg in "${configs[@]}"; do
    set -- $cfg
    out="build/sim_div$1_w$2"
    iverilog -g2012 -Wall -P tb_spi_master.CLK_DIV="$1" -P tb_spi_master.DATA_W="$2" \
        -o "$out" rtl/spi_master.sv tb/tb_spi_master.sv
    result=$(vvp -n "$out" | tee "$out.log" | grep -E '^(PASS|FAIL)' | tail -1)
    echo "CLK_DIV=$1 DATA_W=$2: $result"
    [[ "$result" == PASS* ]] || fail=1
done
exit $fail

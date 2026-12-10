#!/usr/bin/env bash
# Lint the RTL, then simulate the SPI master at several parameter settings.
# Usage: scripts/run_sim.sh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build

echo "== Verilator lint =="
verilator --lint-only -Wall rtl/spi_master.sv

# CLK_DIV DATA_W CS_SETUP CS_HOLD CS_IDLE
configs=("4 8 4 4 4" "2 8 1 1 1" "3 8 2 5 1" "5 8 7 3 9" "8 16 1 8 2" "7 12 3 1 6")
fail=0
for cfg in "${configs[@]}"; do
    set -- $cfg
    out="build/sim_div$1_w$2_s$3_h$4_i$5"
    iverilog -g2012 -Wall -P tb_spi_master.CLK_DIV="$1" -P tb_spi_master.DATA_W="$2" \
        -P tb_spi_master.CS_SETUP="$3" -P tb_spi_master.CS_HOLD="$4" -P tb_spi_master.CS_IDLE="$5" \
        -o "$out" rtl/spi_master.sv tb/tb_spi_master.sv
    result=$(vvp -n "$out" | tee "$out.log" | grep -E '^(PASS|FAIL)' | tail -1)
    echo "CLK_DIV=$1 DATA_W=$2 CS_SETUP=$3 CS_HOLD=$4 CS_IDLE=$5: $result"
    [[ "$result" == PASS* ]] || fail=1
done
exit $fail

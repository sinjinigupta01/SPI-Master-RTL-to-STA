#!/usr/bin/env bash
# Requires configured Questa installation.
set -euo pipefail
# Validate simulator arguments.
[[ $# == 2 ]] || { echo "Usage: $0 TEST SEED" >&2; exit 2; }
test_name=$1
seed=$2
[[ "$test_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ && "$seed" =~ ^[1-9][0-9]{0,9}$ && "$seed" -le 2147483647 ]] ||
    { echo "Invalid test name or seed" >&2; exit 2; }
example_dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$example_dir/../.." && pwd)
vlib work
# Find UVM include files.
opts=()
if [[ -n "${UVM_HOME:-}" ]]; then
    opts+=("+incdir+$UVM_HOME/src")
fi
# Compile testbench and RTL.
vlog -sv "${opts[@]}" "$root/rtl/reset_sync.sv" "$root/rtl/spi_master.sv" "$root/rtl/spi_slave.sv" "$example_dir/uvm_demo.sv"
# Run selected test.
vsim -c -sv_seed "$seed" work.uvm_demo "+UVM_TESTNAME=$test_name" "+reg_seed=$seed" -do "run -all; quit -f"

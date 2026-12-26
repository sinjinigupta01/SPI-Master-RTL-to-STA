#!/usr/bin/env bash
# Optional example only: requires a configured, licensed UVM-capable Questa installation.
set -euo pipefail
test_name=$1
seed=$2
example_dir=$(cd "$(dirname "$0")" && pwd)
vlib work
# The simulator installation must supply a usable uvm_pkg and uvm_macros.svh.
# Configure UVM_HOME or the installation's library mapping if necessary.
opts=()
if [[ -n "${UVM_HOME:-}" ]]; then
    opts+=("+incdir+$UVM_HOME/src")
fi
vlog -sv "${opts[@]}" "$example_dir/uvm_demo.sv"
vsim -c -sv_seed "$seed" work.uvm_demo "+UVM_TESTNAME=$test_name" -do "run -all; quit -f"

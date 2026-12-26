#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# Validate simulator arguments.
[[ $# == 2 ]] || { echo "Usage: $0 TEST SEED" >&2; exit 2; }
test_name=$1
seed=$2
[[ "$test_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ && "$seed" =~ ^[1-9][0-9]{0,9}$ && "$seed" -le 2147483647 ]] ||
    { echo "Invalid test name or seed" >&2; exit 2; }
# Use matching runtime image.
docker run --rm --user "$(id -u):$(id -g)" -v "$root:/work" \
    --entrypoint /work/build/uvm_obj/Vuvm_demo \
    verilator/verilator:v5.052 "+UVM_TESTNAME=$test_name" "+verilator+seed+$seed" "+reg_seed=$seed"

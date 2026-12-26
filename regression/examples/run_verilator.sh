#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
test_name=$1
seed=$2
# Run the generated binary inside its build image for compatible runtime libraries.
docker run --rm --user "$(id -u):$(id -g)" -v "$root:/work" \
    --entrypoint /work/build/uvm_obj/Vuvm_demo \
    verilator/verilator:v5.052 "+UVM_TESTNAME=$test_name" "+verilator+seed+$seed" "+reg_seed=$seed"

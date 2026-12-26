#!/usr/bin/env bash
# Build the pinned, license-free UVM smoke bench once. Requires Docker and git.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
mkdir -p build/uvm-core
if [[ ! -d build/uvm-core/.git ]]; then
    git clone --depth 1 --branch 2020.3.1 https://github.com/accellera-official/uvm-core.git build/uvm-core
fi
# An existing checkout must match the intended release.
[[ "$(git -C build/uvm-core describe --tags --exact-match HEAD)" == "2020.3.1" ]]
docker run --rm -e CCACHE_DISABLE=1 -e HOME=/tmp --user "$(id -u):$(id -g)" -v "$root:/work" -w /work \
    verilator/verilator:v5.052 --binary --timing -Wno-fatal -j 2 \
    --top-module uvm_demo --Mdir build/uvm_obj \
    +define+UVM_NO_DPI +incdir+build/uvm-core/src \
    build/uvm-core/src/uvm_pkg.sv rtl/reset_sync.sv rtl/spi_master.sv rtl/spi_slave.sv \
    regression/examples/uvm_demo.sv

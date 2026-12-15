#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/power
verilator --binary -j 4 -CFLAGS "-std=c++20" --timing --top-module tb_rx_activity --Mdir build/power/obj \
    rtl/reset_sync.sv rtl/spi_master.sv tb/tb_rx_activity.sv
build/power/obj/Vtb_rx_activity
python3 scripts/rx_activity.py

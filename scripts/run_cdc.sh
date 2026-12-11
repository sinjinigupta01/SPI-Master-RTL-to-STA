#!/usr/bin/env bash
# Structural CDC check of both synthesized netlists (see sta/cdc_check.tcl).
# Usage: scripts/run_cdc.sh   (after scripts/synth.sh; needs tools/bin/sta)
set -euo pipefail
cd "$(dirname "$0")/.."
export LIB=pdk/sky130hd_tt_dontuse.lib
STA=${STA:-tools/bin/sta}
mkdir -p sta/reports
rc=0
check() {   # top, asynchronous data inputs
    local top=$1 rpt=sta/reports/$1_cdc.rpt
    NETLIST=build/syn/$top.v TOP=$top ASYNC_INPUTS="$2" \
        "$STA" -no_splash -exit sta/cdc_check.tcl 2>&1 | grep -v "^Warning" > "$rpt"
    cat "$rpt"
    local n; n=$(awk '/^CDC_RESULT/ {print $2}' "$rpt")
    [[ "$n" == 0 ]] || { echo "$top: $n CDC violation(s)"; rc=1; }
}
# master: miso is not a CDC crossing, it is timed by STA against SCLK
# (input delay + multicycle). Only the reset comes from outside.
check spi_master ""
check spi_slave  "sclk cs_n mosi"
exit $rc

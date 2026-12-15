#!/usr/bin/env bash
# Static timing analysis of the synthesized netlists with OpenSTA.
# Reports go to sta/reports/ (committed). Fails if any setup or hold check fails.
# Usage: scripts/run_sta.sh   (after get_pdk.sh, synth.sh, build_opensta.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
STA=${STA:-tools/bin/sta}
LIB=pdk/sky130_fd_sc_hd__tt_025C_1v80.lib
mkdir -p sta/reports
fail=0
for top in spi_master spi_slave; do
    LIB=$LIB NETLIST=build/syn/$top.v TOP=$top SDC=sta/constraints/$top.sdc OUT=sta/reports \
        "$STA" -no_init -no_splash -exit sta/run_sta.tcl > "sta/reports/${top}_sta.log" 2>&1 \
        || { cat "sta/reports/${top}_sta.log"; exit 1; }
    # Any warning from OpenSTA (unknown port, unconstrained clock...) fails the run
    if grep -qi "warning\|error" "sta/reports/${top}_sta.log"; then
        cat "sta/reports/${top}_sta.log"; fail=1
    fi
    # check_setup findings, minus the ones waived in sta/constraints/<top>.waivers
    if ! python3 scripts/check_waivers.py "sta/reports/${top}_check_setup.rpt" \
            "sta/constraints/${top}.waivers"; then
        echo "$top: constraint problems (see sta/reports/${top}_check_setup.rpt)"; fail=1
    fi
    setup=$(awk '/worst slack max/ {print $4}' "sta/reports/${top}_summary.txt")
    hold=$(awk '/worst slack min/ {print $4}' "sta/reports/${top}_summary.txt")
    osetup=$(awk '/worst slack max/ {print $4}' "sta/reports/${top}_ocv_summary.txt")
    ohold=$(awk '/worst slack min/ {print $4}' "sta/reports/${top}_ocv_summary.txt")
    echo "$top: setup WNS $setup ns, hold WNS $hold ns (with +/-10% OCV derate: setup $osetup, hold $ohold)"
    awk -v s="$setup" -v h="$hold" -v os="$osetup" -v oh="$ohold" \
        'BEGIN { exit !(s >= 0 && h >= 0 && os >= 0 && oh >= 0) }' || fail=1
    [[ -s "sta/reports/${top}_spec.rpt" ]] && { echo "$top: constraints do not match the spec:"; cat "sta/reports/${top}_spec.rpt"; fail=1; }
    [[ -s "sta/reports/${top}_drv.rpt" ]] && { echo "$top: design rule violations:"; cat "sta/reports/${top}_drv.rpt"; fail=1; }
done
exit $fail

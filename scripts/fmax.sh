#!/usr/bin/env bash
# Find the shortest clock period each block passes setup at, by binary search
# with OpenSTA, separately for flop-to-flop paths, user I/O paths and (master)
# the SPI pins. Hold slack is printed too: it does not depend on the period.
# Usage: scripts/fmax.sh [netlist_dir]   (default build/syn) -> sta/reports/fmax.txt
set -euo pipefail
cd "$(dirname "$0")/.."
STA=${STA:-tools/bin/sta}
LIB=pdk/sky130_fd_sc_hd__tt_025C_1v80.lib
NDIR=${1:-build/syn}
OUT=${FMAX_OUT:-sta/reports/fmax.txt}

slack() {  # top period field -> slack (or "-")
    LIB=$LIB NETLIST=$NDIR/$1.v TOP=$1 SDC=sta/constraints/$1.sdc CLK_PERIOD=$2 \
        "$STA" -no_init -no_splash -exit sta/fmax.tcl 2>&1 \
        | awk -v f="$3" '/^RESULT/ { for (i = 3; i < NF; i += 2) if ($i == f) print $(i+1) }'
}

search() {  # top field -> minimum passing period in ns (0.01 ns resolution)
    local lo=0.5 hi=40 mid s
    s=$(slack "$1" "$hi" "$2"); [[ "$s" == "-" ]] && { echo "-"; return; }
    for _ in $(seq 1 14); do
        mid=$(awk -v a="$lo" -v b="$hi" 'BEGIN { printf "%.3f", (a + b) / 2 }')
        s=$(slack "$1" "$mid" "$2")
        if awk -v x="$s" 'BEGIN { exit !(x >= 0) }'; then hi=$mid; else lo=$mid; fi
    done
    echo "$hi"
}

{
    printf "%-11s %-8s %12s %10s\n" block paths min_period fmax
    for top in spi_master spi_slave; do
        fields="reg2reg io"; [[ $top == spi_master ]] && fields="reg2reg io spi"
        for f in $fields; do
            p=$(search "$top" "$f")
            [[ "$p" == "-" ]] && continue
            printf "%-11s %-8s %9.2f ns %6.0f MHz\n" "$top" "$f" "$p" "$(awk -v p="$p" 'BEGIN { print 1000 / p }')"
        done
        printf "%-11s %-8s %9s    %s\n" "$top" "hold" "-" "worst hold slack $(slack "$top" 10 hold) ns (any period)"
    done
} | tee "$OUT"

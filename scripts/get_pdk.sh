#!/usr/bin/env bash
# Download the open SkyWater sky130 "hd" standard-cell files this project needs:
#   - the typical-corner Liberty timing library (from OpenROAD-flow-scripts)
#   - Verilog functional models of the cells (from the SkyWater library repo)
# Both are pinned to fixed commits so results are reproducible.
# Files go in pdk/ (not committed). Safe to rerun: skips what is already there.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p pdk

ORFS_COMMIT=122fe36e0a435d654791eea9ac736360b24ab3b3
SCHD_COMMIT=ac7fb61f06e6470b94e8afdf7c25268f62fbd7b1
LIB=pdk/sky130_fd_sc_hd__tt_025C_1v80.lib

if [[ ! -s "$LIB" ]]; then
    echo "Downloading sky130 hd tt_025C_1v80 Liberty"
    curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors -o "$LIB" \
        "https://raw.githubusercontent.com/The-OpenROAD-Project/OpenROAD-flow-scripts/$ORFS_COMMIT/flow/platforms/sky130hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"
fi

if [[ ! -d pdk/sc_hd/cells ]]; then
    echo "Downloading sky130 hd cell models"
    rm -rf pdk/sc_hd
    git init -q pdk/sc_hd
    git -C pdk/sc_hd remote add origin https://github.com/google/skywater-pdk-libs-sky130_fd_sc_hd
    git -C pdk/sc_hd sparse-checkout set --no-cone '/cells/*/*.functional.v' '/models/*'
    for try in 1 2 3 4 5; do      # a busy server must not fail the whole flow
        git -C pdk/sc_hd fetch -q --depth 1 --filter=blob:none origin "$SCHD_COMMIT" && break
        [[ $try == 5 ]] && exit 1
        sleep 5
    done
    git -C pdk/sc_hd checkout -q FETCH_HEAD
fi

# Mark cells we must not use (multi-power-domain and probe cells), as
# OpenROAD-flow-scripts does for sky130hd, so synthesis never picks them.
python3 scripts/mark_dont_use.py "$LIB" pdk/sky130hd_tt_dontuse.lib
echo "PDK files ready in pdk/"

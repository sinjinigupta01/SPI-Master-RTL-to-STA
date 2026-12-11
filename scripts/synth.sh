#!/usr/bin/env bash
# Synthesize the SPI master and slave to the SkyWater sky130 hd cell library
# with Yosys + ABC, using default parameters.
#   netlists: build/syn/<top>.v
#   reports : syn/reports/<top>_cells.txt (committed, so results show on GitHub)
# Usage: scripts/synth.sh   (run scripts/get_pdk.sh first)
set -euo pipefail
cd "$(dirname "$0")/.."
LIB=pdk/sky130hd_tt_dontuse.lib
[[ -s "$LIB" ]] || { echo "missing $LIB: run scripts/get_pdk.sh"; exit 1; }
mkdir -p build/syn syn/reports

for top in spi_master spi_slave; do
    cat > "build/syn/$top.ys" <<YS
read_liberty -lib $LIB
read_verilog -sv rtl/$top.sv
hierarchy -check -top $top
synth -top $top -flatten
# flip-flops first, then combinational logic, both from the Liberty file
dfflibmap -liberty $LIB
abc -liberty $LIB
opt_clean -purge
# constant 0/1 come from a tie cell, not from a bare wire
hilomap -singleton -hicell sky130_fd_sc_hd__conb_1 HI -locell sky130_fd_sc_hd__conb_1 LO
setundef -zero
splitnets
opt_clean -purge
# give flops and gates names based on the signals they drive, so timing
# reports say "sclk_reg" style names instead of _329_
autoname
check -assert
tee -o syn/reports/${top}_cells.txt stat -liberty $LIB
write_verilog -noattr -noexpr -nohex -nodec build/syn/$top.v
YS
    # Yosys prints ~26 harmless warnings about scan-flop pin functions it
    # cannot parse (it just skips those cells), so send output to the log.
    if ! yosys -q -l "build/syn/$top.log" -s "build/syn/$top.ys" > /dev/null 2>&1; then
        tail -20 "build/syn/$top.log"; exit 1
    fi
    area=$(grep -m1 "Chip area" "syn/reports/${top}_cells.txt" | awk '{print $NF}')
    cells=$(grep -m1 "Number of cells" "syn/reports/${top}_cells.txt" | awk '{print $NF}')
    flops=$(grep -E "sky130_fd_sc_hd__(df|sdf|edf)" "syn/reports/${top}_cells.txt" | awk '{s+=$2} END {print s+0}')
    bad=$(grep -c "lpflow\|probe" "build/syn/$top.v" || true)
    echo "$top: $cells cells, $flops flip-flops, area $area um^2, dont-use cells: $bad"
    [[ "$bad" == 0 ]] || exit 1
done

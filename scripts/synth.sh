#!/usr/bin/env bash
# Synthesize the SPI master and slave to the SkyWater sky130 hd cell library
# with Yosys + ABC, using default parameters.
#   netlists: build/syn/<top>.v
#   reports : syn/reports/<top>_cells.txt (committed, so results show on GitHub)
# Usage: scripts/synth.sh   (run scripts/get_pdk.sh first)
# Optional environment (used by scripts/sweep.sh):
#   TOPS="spi_master"            blocks to build (default: both)
#   CHPARAM="CLK_DIV 2 DATA_W 16" parameter overrides, name/value pairs
#   SYN_OUT=dir                   netlist and cell report go here instead
#   ABC_BUFFER=1                  let ABC buffer high-fanout nets and resize
#                                 gates (see "Spec sweep" in the README)
set -euo pipefail
cd "$(dirname "$0")/.."
LIB=pdk/sky130hd_tt_dontuse.lib
[[ -s "$LIB" ]] || { echo "missing $LIB: run scripts/get_pdk.sh"; exit 1; }
TOPS=${TOPS:-spi_master spi_slave}
SYN_OUT=${SYN_OUT:-}
chparam=""
if [[ -n "${CHPARAM:-}" ]]; then
    set -- $CHPARAM
    while (( $# >= 2 )); do chparam+=" -chparam $1 $2"; shift 2; done
fi
if [[ -n "$SYN_OUT" ]]; then BUILD=$SYN_OUT; REP=$SYN_OUT; else BUILD=build/syn; REP=syn/reports; fi
mkdir -p "$BUILD" "$REP"
abc_cmd="abc -liberty $LIB"
if [[ "${ABC_BUFFER:-0}" == 1 ]]; then
    # Yosys' default ABC script maps for delay but never buffers. This one
    # maps, then splits any net with more than 8 loads with buffers and
    # resizes gates. Found necessary by the spec sweep: at DATA_W >= 16 one
    # gate drove every shift-register bit and broke max slew.
    echo "strash; dch; map -D 5000; buffer -N 8; upsize -D 5000; dnsize -D 5000" > "$BUILD/buffer.abc"
    abc_cmd="abc -liberty $LIB -script $BUILD/buffer.abc"
fi

for top in $TOPS; do
    cat > "$BUILD/$top.ys" <<YS
read_liberty -lib $LIB
read_verilog -sv rtl/reset_sync.sv rtl/$top.sv
hierarchy -check -top $top$chparam
synth -top $top -flatten
# flip-flops first, then combinational logic, both from the Liberty file
dfflibmap -liberty $LIB
$abc_cmd
opt_clean -purge
# constant 0/1 come from a tie cell, not from a bare wire
hilomap -singleton -hicell sky130_fd_sc_hd__conb_1 HI -locell sky130_fd_sc_hd__conb_1 LO
setundef -zero
splitnets
opt_clean -purge
# Day 9 ECO: the synchronized reset (rst_n_s) fans out to every flop in the
# block. ABC does not buffer high-fanout nets, so the dfrtp_1 that drives it
# failed max slew/max capacitance in STA. Upsize that one flop to the x4
# drive-strength version (same function and pins). In a full flow a
# placement tool would build a buffer tree here instead.
chtype -set sky130_fd_sc_hd__dfrtp_4 w:u_reset_sync.rst_n_out %ci1:+[Q] t:sky130_fd_sc_hd__dfrtp_1 %i
select -assert-count 1 t:sky130_fd_sc_hd__dfrtp_4
# give flops and gates names based on the signals they drive, so timing
# reports say "sclk_reg" style names instead of _329_
autoname
check -assert
tee -o $REP/${top}_cells.txt stat -liberty $LIB
write_verilog -noattr -noexpr -nohex -nodec $BUILD/$top.v
YS
    # Yosys prints ~26 harmless warnings about scan-flop pin functions it
    # cannot parse (it just skips those cells), so send output to the log.
    if ! yosys -q -l "$BUILD/$top.log" -s "$BUILD/$top.ys" > /dev/null 2>&1; then
        tail -20 "$BUILD/$top.log"; exit 1
    fi
    area=$(grep -m1 "Chip area" "$REP/${top}_cells.txt" | awk '{print $NF}')
    cells=$(grep -m1 "Number of cells" "$REP/${top}_cells.txt" | awk '{print $NF}')
    flops=$(grep -E "sky130_fd_sc_hd__(df|sdf|edf)" "$REP/${top}_cells.txt" | awk '{s+=$2} END {print s+0}')
    bad=$(grep -c "lpflow\|probe" "$BUILD/$top.v" || true)
    echo "$top: $cells cells, $flops flip-flops, area $area um^2, dont-use cells: $bad"
    [[ "$bad" == 0 ]] || exit 1
done

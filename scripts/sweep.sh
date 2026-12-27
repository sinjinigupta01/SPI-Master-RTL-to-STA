#!/usr/bin/env bash
# Spec sweep: build the SPI master at several parameter settings and target
# clocks, and for each one run RTL simulation, synthesis, gate-level
# simulation, STA at the target clock and an fmax search.
# Usage: scripts/sweep.sh   (after get_pdk.sh and build_opensta.sh)
# Writes sta/reports/sweep.md (committed) and build/sweep/<name>/ (logs).
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/gls_models.sh
STA=${STA:-tools/bin/sta}
LIB=pdk/sky130_fd_sc_hd__tt_025C_1v80.lib
OUT=sta/reports/sweep.md

# name  CLK_DIV DATA_W CS_SETUP CS_HOLD CS_IDLE  clk period (ns)  [buf: ABC buffering]
configs=(
    "base   4  8 4 4 4  10"
    "div2   2  8 4 4 4  10"
    "div8   8  8 4 4 4  10"
    "w16    4 16 4 4 4  10"
    "w32    4 32 4 4 4  10"
    "w16b   4 16 4 4 4  10 buf"
    "w32b   4 32 4 4 4  10 buf"
    "cs1    4  8 1 1 1  10"
    "cs32   4  8 32 32 32 10"
    "base5  4  8 4 4 4   5"
    "div2_5 2  8 4 4 4   5"
)

fmax_slack() {  # netlist clk_div period field -> slack
    LIB=$LIB NETLIST=$1 TOP=spi_master SDC=sta/constraints/spi_master.sdc CLK_PERIOD=$3 \
        "$STA" -no_init -no_splash -exit sta/fmax.tcl 2>&1 \
        | awk -v f="$4" '/^RESULT/ { for (i = 3; i < NF; i += 2) if ($i == f) print $(i+1) }'
}
min_period() {  # netlist clk_div field -> shortest passing period (ns)
    local lo=0.5 hi=40 mid s
    for _ in $(seq 1 14); do
        mid=$(awk -v a="$lo" -v b="$hi" 'BEGIN { printf "%.3f", (a + b) / 2 }')
        s=$(fmax_slack "$1" "$2" "$mid" "$3")
        if awk -v x="$s" 'BEGIN { exit !(x >= 0) }'; then hi=$mid; else lo=$mid; fi
    done
    echo "$hi"
}

rows=()
fail_any=0
for cfg in "${configs[@]}"; do
    set -- $cfg
    name=$1 div=$2 w=$3 su=$4 ho=$5 id=$6 per=$7 buf=0
    [[ "${8:-}" == buf ]] && buf=1
    d=build/sweep/$name; mkdir -p "$d"
    params=(-P tb_spi_master.CLK_DIV=$div -P tb_spi_master.DATA_W=$w
            -P tb_spi_master.CS_SETUP=$su -P tb_spi_master.CS_HOLD=$ho -P tb_spi_master.CS_IDLE=$id)

    # 1. RTL simulation (all four SPI modes, random data, corner cases)
    iverilog -g2012 "${params[@]}" -o "$d/rtl" rtl/reset_sync.sv rtl/spi_master.sv \
        tb/spi_protocol_checker.sv tb/spi_master_model.sv tb/tb_spi_master.sv
    rtl=$(vvp -n "$d/rtl" | tee "$d/rtl.log" | grep -E '^(PASS|FAIL)' | tail -1)

    # 2. synthesis with these parameters
    # Only parameters that differ from the RTL defaults are passed: Yosys
    # elaborates a parameterized copy of the module otherwise, and ABC then
    # maps the same logic differently (208 cells instead of 204 for "base").
    chp=""
    [[ $div != 4 ]] && chp+=" CLK_DIV $div"
    [[ $w   != 8 ]] && chp+=" DATA_W $w"
    [[ $su  != 4 ]] && chp+=" CS_SETUP $su"
    [[ $ho  != 4 ]] && chp+=" CS_HOLD $ho"
    [[ $id  != 4 ]] && chp+=" CS_IDLE $id"
    ABC_BUFFER=$buf TOPS=spi_master SYN_OUT=$d CHPARAM="$chp" \
        scripts/synth.sh > "$d/synth.out" 2>&1 || { cat "$d/synth.out"; exit 1; }
    cells=$(grep -m1 "Number of cells" "$d/spi_master_cells.txt" | awk '{print $NF}')
    area=$(grep -m1 "Chip area" "$d/spi_master_cells.txt" | awk '{printf "%.0f", $NF}')
    flops=$(grep -E "sky130_fd_sc_hd__(df|sdf|edf)" "$d/spi_master_cells.txt" | awk '{s+=$2} END {print s+0}')

    # 3. gate-level simulation of that netlist
    gls_models "$d/gls" "$d/spi_master.v"
    iverilog -g2012 -grelative-include -DGLS -DUNIT_DELAY=#1 -DFUNCTIONAL "${params[@]}" \
        "${GLS_MODELS[@]}" tb/spi_protocol_checker.sv tb/spi_master_model.sv "$d/spi_master.v" tb/tb_spi_master.sv -o "$d/gls/sim"
    gls=$(vvp -n "$d/gls/sim" | tee "$d/gls.log" | grep -E '^(PASS|FAIL)' | tail -1)

    # 4. STA at the target clock (full run: setup, hold, OCV, design rules)
    LIB=$LIB NETLIST=$d/spi_master.v TOP=spi_master SDC=sta/constraints/spi_master.sdc OUT=$d \
        CLK_PERIOD=$per "$STA" -no_init -no_splash -exit sta/run_sta.tcl > "$d/sta.log" 2>&1
    setup=$(awk '/worst slack max/ {print $4}' "$d/spi_master_summary.txt")
    hold=$(awk '/worst slack min/ {print $4}' "$d/spi_master_summary.txt")
    drv=$( [[ -s "$d/spi_master_drv.rpt" ]] && echo yes || echo no )
    spi=$(fmax_slack "$d/spi_master.v" "$div" "$per" spi)
    r2r=$(fmax_slack "$d/spi_master.v" "$div" "$per" reg2reg)

    # 5. fmax: flop to flop, and the limit from the SPI pins
    p_r2r=$(min_period "$d/spi_master.v" "$div" reg2reg)
    p_spi=$(min_period "$d/spi_master.v" "$div" spi)

    sclk=$(awk -v p="$per" -v k="$div" 'BEGIN { printf "%.2f", 1000 / (p * 2 * k) }')
    fr2r=$(awk -v p="$p_r2r" 'BEGIN { printf "%.0f", 1000 / p }')
    fspi=$(awk -v p="$p_spi" 'BEGIN { printf "%.0f", 1000 / p }')
    sclkmax=$(awk -v p="$p_spi" -v k="$div" 'BEGIN { printf "%.1f", 1000 / (p * 2 * k) }')
    timing=PASS
    awk -v s="$setup" -v h="$hold" 'BEGIN { exit !(s >= 0 && h >= 0) }' || timing=FAIL
    [[ $drv == yes ]] && timing=FAIL
    clk_mhz=$(awk -v p="$per" 'BEGIN { printf "%.0f", 1000 / p }')
    rows+=("| $name | $div | $w | $su/$ho/$id | $([[ $buf == 1 ]] && echo yes || echo no) | $clk_mhz | $sclk | ${rtl%%:*} | ${gls%%:*} | $cells | $flops | $area | $r2r | $spi | $hold | $timing | $fr2r | $fspi ($sclkmax) |")
    echo "$name: rtl=${rtl%%:*} gls=${gls%%:*} cells=$cells area=$area setup=$setup (r2r $r2r spi $spi) hold=$hold drv=$drv -> $timing; fmax r2r $fr2r spi $fspi"
    [[ $rtl == PASS* && $gls == PASS* ]] || fail_any=1
done

{
    echo "# SPI master spec sweep"
    echo
    echo "Generated by \`scripts/sweep.sh\`. sky130 hd, typical corner, pre-layout,"
    echo "same SDC as the main flow with \`CLK_DIV\` and the clock period changed to match."
    echo "CS = CS_SETUP/CS_HOLD/CS_IDLE in clk cycles. Slack in ns. fmax in MHz."
    echo "SPI fmax is the fastest \`clk\` the SPI pin timing allows at that \`CLK_DIV\`; the"
    echo "SCLK it gives is in brackets."
    echo
    echo "| Name | CLK_DIV | DATA_W | CS | ABC buffering | clk MHz | SCLK MHz | RTL sim | Gate sim | Cells | Flops | Area um^2 | Flop-flop setup slack | SPI pin setup slack | Hold slack | STA | fmax flop-flop | fmax SPI pins (SCLK) |"
    echo "| --- | ---: | ---: | --- | --- | ---: | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | ---: | ---: |"
    printf '%s\n' "${rows[@]}"
} > "$OUT"
cat "$OUT"
exit $fail_any

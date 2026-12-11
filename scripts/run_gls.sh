#!/usr/bin/env bash
# Gate-level simulation: rerun both testbenches on the synthesized sky130
# netlists instead of the RTL. Uses the SkyWater cell functional models with a
# 1 ns unit delay on flip-flops. Default parameters only (that is what was
# synthesized). Usage: scripts/run_gls.sh  (after get_pdk.sh and synth.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/gls

# Collect the model file of every cell the netlists use.
cells=$(grep -ho 'sky130_fd_sc_hd__[a-z0-9]*_[0-9]*' build/syn/spi_master.v build/syn/spi_slave.v \
        | sed -E 's/^sky130_fd_sc_hd__//; s/_[0-9]+$//' | sort -u)
models=()
for c in $cells; do
    f="pdk/sc_hd/cells/$c/sky130_fd_sc_hd__$c.functional.v"
    [[ -f "$f" ]] || { echo "no model for $c"; exit 1; }
    models+=("$f")
done
# The functional models describe cells without size suffix (e.g. nand2), but
# the netlist uses sized cells (nand2_1). Generate thin wrappers for those.
wrap=build/gls/sized_cells.v
: > "$wrap"
for inst in $(grep -ho 'sky130_fd_sc_hd__[a-z0-9]*_[0-9]*' build/syn/spi_master.v build/syn/spi_slave.v | sort -u); do
    base=${inst%_*}
    f="pdk/sc_hd/cells/${base#sky130_fd_sc_hd__}/$base.functional.v"
    ports=$(awk "/^module $base /,/\\);/" "$f" | tr -d ' ;()' | tr ',' '\n' | sed '1s/.*(//' \
            | grep -v "^module" | grep -v '^$')
    {
        echo "module $inst ($(echo $ports | tr ' ' ','));"
        for p in $ports; do
            dir=$(grep -E "^\s*(input|output)\s+$p\s*;" "$f" | awk '{print $1}')
            echo "    $dir $p;"
        done
        echo "    $base base ($(for p in $ports; do printf '.%s(%s),' "$p" "$p"; done | sed 's/,$//'));"
        echo "endmodule"
    } >> "$wrap"
done

common=(-g2012 -grelative-include -DGLS -DUNIT_DELAY=#1 -DFUNCTIONAL
        "${models[@]}" "$wrap" tb/spi_protocol_checker.sv)
fail=0

iverilog "${common[@]}" -o build/gls/master build/syn/spi_master.v tb/tb_spi_master.sv
r=$(vvp -n build/gls/master | tee build/gls/master.log | grep -E '^(PASS|FAILED)' | tail -1)
echo "GLS master vs model slave: $r"; [[ "$r" == PASS* ]] || fail=1

iverilog "${common[@]}" -o build/gls/loopback build/syn/spi_master.v build/syn/spi_slave.v tb/tb_spi_loopback.sv
for seed in 0 1 2; do
    if [[ $seed == 0 ]]; then args=(); else args=(+seed=$seed); fi
    r=$(vvp -n build/gls/loopback "${args[@]}" | tee build/gls/loopback_$seed.log | grep -E '^(PASS|FAILED)' | tail -1)
    echo "GLS loopback (seed $seed): $r"; [[ "$r" == PASS* ]] || fail=1
done
exit $fail

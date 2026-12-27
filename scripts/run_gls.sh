#!/usr/bin/env bash
# Gate-level simulation: rerun the testbenches on the synthesized sky130
# netlists instead of the RTL. Uses the SkyWater cell functional models with a
# 1 ns unit delay on flip-flops. Default parameters only (that is what was
# synthesized). Usage: scripts/run_gls.sh  (after get_pdk.sh and synth.sh)
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/gls

source scripts/gls_models.sh
gls_models build/gls build/syn/spi_master.v build/syn/spi_slave.v

common=(-g2012 -grelative-include -DGLS -DUNIT_DELAY=#1 -DFUNCTIONAL
        "${GLS_MODELS[@]}" tb/spi_protocol_checker.sv)
fail=0

iverilog "${common[@]}" -o build/gls/master build/syn/spi_master.v tb/spi_master_model.sv tb/tb_spi_master.sv
r=$(vvp -n build/gls/master | tee build/gls/master.log | grep -E '^(PASS|FAILED)' | tail -1)
echo "GLS master vs model slave: $r"; [[ "$r" == PASS* ]] || fail=1

iverilog "${common[@]}" -s tb_spi_slave -o build/gls/slave build/syn/spi_slave.v tb/tb_spi_slave.sv
r=$(vvp -n build/gls/slave | tee build/gls/slave.log | grep -E '^(PASS|FAILED)' | tail -1)
echo "GLS slave vs per-clock model: $r"; [[ "$r" == PASS* ]] || fail=1

iverilog "${common[@]}" -o build/gls/loopback build/syn/spi_master.v build/syn/spi_slave.v tb/tb_spi_loopback.sv
for seed in 0 1 2; do
    if [[ $seed == 0 ]]; then args=(); else args=(+seed=$seed); fi
    r=$(vvp -n build/gls/loopback "${args[@]}" | tee build/gls/loopback_$seed.log | grep -E '^(PASS|FAILED)' | tail -1)
    echo "GLS loopback (seed $seed): $r"; [[ "$r" == PASS* ]] || fail=1
done
exit $fail

#!/usr/bin/env bash
# Lint the RTL, simulate the master against a model slave, then run the
# real master and real slave together on unrelated clocks.
# Usage: scripts/run_sim.sh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build

echo "== Verilator lint =="
verilator --lint-only -Wall rtl/reset_sync.sv rtl/spi_master.sv
verilator --lint-only -Wall rtl/reset_sync.sv rtl/spi_slave.sv

echo "== Master vs model slave =="

# CLK_DIV DATA_W CS_SETUP CS_HOLD CS_IDLE [RX_INDEXED, default 0]
configs=("4 8 4 4 4" "4 8 4 4 4 1" "3 12 2 5 1 1" "2 8 1 1 1" "3 8 2 5 1" "5 8 7 3 9" "8 16 1 8 2" "7 12 3 1 6" "2 2 4 4 4")
fail=0
for cfg in "${configs[@]}"; do
    set -- $cfg
    out="build/sim_div$1_w$2_s$3_h$4_i$5${6:+_x$6}"
    iverilog -g2012 -Wall -P tb_spi_master.CLK_DIV="$1" -P tb_spi_master.DATA_W="$2" \
        -P tb_spi_master.CS_SETUP="$3" -P tb_spi_master.CS_HOLD="$4" -P tb_spi_master.CS_IDLE="$5" \
        -P tb_spi_master.RX_INDEXED="${6:-0}" \
        -o "$out" rtl/reset_sync.sv rtl/spi_master.sv tb/spi_protocol_checker.sv \
        tb/spi_master_model.sv tb/tb_spi_master.sv
    result=$(vvp -n "$out" | tee "$out.log" | grep -E '^(PASS|FAIL)' | tail -1)
    echo "CLK_DIV=$1 DATA_W=$2 CS_SETUP=$3 CS_HOLD=$4 CS_IDLE=$5 RX_INDEXED=${6:-0}: $result"
    [[ "$result" == PASS* ]] || fail=1
done
echo "== Slave on its own, against a per-clock model =="
for w in 8 2 13; do
    out="build/slave_w$w"
    iverilog -g2012 -Wall -P tb_spi_slave.DATA_W="$w" -o "$out" \
        rtl/reset_sync.sv rtl/spi_slave.sv tb/tb_spi_slave.sv
    for seed in 1 2 3 4 5; do
        result=$(vvp -n "$out" +seed=$seed | tee "$out.seed$seed.log" | grep -E '^(PASS|FAIL)' | tail -1)
        echo "DATA_W=$w seed $seed: $result"
        [[ "$result" == PASS* ]] || fail=1
    done
done

echo "== Directed boundary bench, clean and with 10 planted bugs =="
python3 scripts/check_spi_boundaries.py || fail=1

echo "== Master + slave loopback (master clock 10 ns) =="
# CLK_DIV  slave clock period (ns)  CS_SETUP  CS_HOLD  DATA_W  expected  [CS_IDLE, default 4]
# The slave needs half an SCLK period and the CS setup time to be longer
# than 3 slave clocks, and the CS-high gap between back-to-back frames
# (CS_IDLE + 2 master clocks) longer than 1 slave clock. The FAIL settings
# break one rule each on purpose, to show the rules are real.
lb_configs=(
    "4 8  4 4 8  PASS"
    "3 8  3 1 8  PASS"
    "7 20 7 1 8  PASS"
    "2 4  3 1 16 PASS"
    "2 8  4 4 8  FAIL"
    "4 8  2 4 8  FAIL"
    "17 50 17 4 8 PASS 4"
    "17 50 17 4 8 FAIL 1"
)
for cfg in "${lb_configs[@]}"; do
    set -- $cfg
    idle=${7:-4}
    out="build/loopback_div$1_ts$2_s$3_h$4_w$5_i$idle"
    iverilog -g2012 -Wall -P tb_spi_loopback.CLK_DIV="$1" -P tb_spi_loopback.T_SCLK="$2" \
        -P tb_spi_loopback.CS_SETUP="$3" -P tb_spi_loopback.CS_HOLD="$4" -P tb_spi_loopback.DATA_W="$5" \
        -P tb_spi_loopback.CS_IDLE="$idle" \
        -o "$out" rtl/reset_sync.sv rtl/spi_master.sv rtl/spi_slave.sv tb/spi_protocol_checker.sv tb/tb_spi_loopback.sv
    result=$(vvp -n "$out" | tee "$out.log" | grep -E '^(PASS|FAILED)' | tail -1)
    echo "CLK_DIV=$1 T_SLAVE=$2ns CS_SETUP=$3 CS_HOLD=$4 DATA_W=$5 CS_IDLE=$idle (expect $6): $result"
    [[ "$result" == $6* ]] || fail=1
    # passing settings: also try 5 random slave clock periods and phases
    if [[ "$6" == PASS ]]; then
        for seed in 1 2 3 4 5; do
            r=$(vvp -n "$out" +seed=$seed | tee "$out.seed$seed.log" | grep -E '^(PASS|FAILED)' | tail -1)
            clk=$(grep -m1 'Slave clock' "$out.seed$seed.log" | sed 's/Slave clock: //')
            echo "    seed $seed ($clk): $r"
            [[ "$r" == PASS* ]] || fail=1
        done
    fi
done

echo "== Bad parameters must stop the build =="
# Each of these must end in a FATAL from the parameter checks.
for bad in "CLK_DIV=1" "CS_SETUP=0" "CS_SETUP=300" "CS_HOLD=0" "CS_IDLE=256"; do
    out="build/badparam_${bad/=/_}"
    iverilog -g2012 -P tb_spi_master.$bad -o "$out" \
        rtl/reset_sync.sv rtl/spi_master.sv tb/spi_protocol_checker.sv \
        tb/spi_master_model.sv tb/tb_spi_master.sv 2>/dev/null
    # Save the output first: vvp exits with status 1 after $fatal, and with
    # pipefail that made "vvp | grep -q FATAL" count as no match.
    msg=$(vvp -n "$out" 2>&1 || true)
    if [[ "$msg" == *FATAL* ]]; then
        echo "$bad: rejected"
    else
        echo "$bad: NOT rejected"
        fail=1
    fi
done

exit $fail

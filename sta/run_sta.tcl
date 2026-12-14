# run_sta.tcl: static timing analysis with OpenSTA
# Environment variables: LIB (Liberty file), NETLIST, TOP, SDC, OUT (report dir)
read_liberty $::env(LIB)
read_verilog $::env(NETLIST)
link_design $::env(TOP)
# Optional clock period override (used by the fmax sweep)
if {[info exists ::env(CLK_PERIOD)]} { set CLK_PERIOD $::env(CLK_PERIOD) }
if {[info exists ::env(CLK_DIV)]} { set CLK_DIV $::env(CLK_DIV) }   ;# SPI divider, for the SDC
read_sdc $::env(SDC)

set out $::env(OUT)
set top $::env(TOP)

# Pre-layout: no extracted wire parasitics, so use the library's wire-load
# model to estimate wire capacitance.
set_wire_load_model -name "Small"

# Sanity checks on the constraints themselves: unclocked flops, ports with no
# input/output delay, combinational loops... An empty file means all clear.
check_setup -verbose > $out/${top}_check_setup.rpt
file delete -force $out/${top}_spi_io.rpt

# Worst path in each path group (clk, asynchronous), full detail
report_checks -path_delay max -fields {slew cap input_pins fanout} -digits 3 \
    > $out/${top}_setup.rpt
report_checks -path_delay min -fields {slew cap input_pins fanout} -digits 3 \
    > $out/${top}_hold.rpt
# The 10 worst endpoints as a table
report_checks -path_delay max -format end -group_path_count 10 -digits 3 \
    >> $out/${top}_setup.rpt
report_checks -path_delay min -format end -group_path_count 10 -digits 3 \
    >> $out/${top}_hold.rpt
# Paths through the SPI pins, with every clock edge shown, so the launch and
# capture edges chosen by the multicycle paths can be checked by eye.
set spi_ports [get_ports -quiet {mosi cs_n miso}]
if {[llength $spi_ports] > 0 && [llength [get_clocks -quiet sclk]] > 0} {
    foreach p {mosi cs_n} {
        report_checks -to [get_ports $p] -path_delay min_max -format full_clock_expanded \
            -digits 3 >> $out/${top}_spi_io.rpt
    }
    report_checks -from [get_ports miso] -path_delay min_max -format full_clock_expanded \
        -digits 3 >> $out/${top}_spi_io.rpt
}

# Design rule checks: slew, capacitance, fanout limits from the library
report_check_types -max_slew -max_capacitance -max_fanout -violators -digits 3 \
    > $out/${top}_drv.rpt

# Summary. Note: sta::worst_slack_cmd returns seconds, not ns, so use the
# report commands, which print in the library's time unit.
report_worst_slack -max -digits 3 >  $out/${top}_summary.txt
report_tns         -max -digits 3 >> $out/${top}_summary.txt
report_worst_slack -min -digits 3 >> $out/${top}_summary.txt

# ---------------- on-chip variation (OCV) ----------------
# Only the typical-corner library is available here, so approximate process,
# voltage and temperature spread on the die with derating: late (setup) paths
# 10% slower, early (hold) paths 10% faster, on cells and nets.
set_timing_derate -late  1.10
set_timing_derate -early 0.90
report_worst_slack -max -digits 3 >  $out/${top}_ocv_summary.txt
report_worst_slack -min -digits 3 >> $out/${top}_ocv_summary.txt
report_checks -path_delay min -digits 3 >> $out/${top}_ocv_summary.txt
exit

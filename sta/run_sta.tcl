# run_sta.tcl: static timing analysis with OpenSTA
# Environment variables: LIB (Liberty file), NETLIST, TOP, SDC, OUT (report dir)
read_liberty $::env(LIB)
read_verilog $::env(NETLIST)
link_design $::env(TOP)
# Optional clock period override (used by the fmax sweep)
if {[info exists ::env(CLK_PERIOD)]} { set CLK_PERIOD $::env(CLK_PERIOD) }
# CLK_DIV for the SDC comes from the netlist's own parameter record, written
# by synth.sh. A CLK_DIV given by hand must agree with it.
set params_file [file rootname $::env(NETLIST)].params.tcl
if {[file exists $params_file]} {
    source $params_file
    if {[info exists NETLIST_PARAM(CLK_DIV)]} {
        if {[info exists ::env(CLK_DIV)] && $::env(CLK_DIV) != $NETLIST_PARAM(CLK_DIV)} {
            puts "Error: CLK_DIV=$::env(CLK_DIV) given, but the netlist was built with CLK_DIV=$NETLIST_PARAM(CLK_DIV)"
            exit 1
        }
        set CLK_DIV $NETLIST_PARAM(CLK_DIV)
    }
} elseif {[info exists ::env(CLK_DIV)]} {
    set CLK_DIV $::env(CLK_DIV)
}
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

# Keep both setup and hold paths. A zero WNS can hide a very small positive margin.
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
# Spec check: the constraints must match the spec file (clock periods), and
# the listed ports must really be timed (no false path or missing delay
# hiding them). Not run when the fmax sweep overrides the period.
set spec_file [file rootname $::env(SDC)].spec
set spec_errors {}
if {[file exists $spec_file] && ![info exists ::env(CLK_PERIOD)]} {
    source $spec_file
    foreach {name period} $SPEC_CLOCKS {
        set c [get_clocks -quiet $name]
        if {[llength $c] == 0} {
            lappend spec_errors "clock $name is not defined"
        } elseif {abs([get_property $c period] - $period) > 1e-6} {
            lappend spec_errors "clock $name period is [get_property $c period] ns, spec says $period ns"
        }
    }
    # SPI pins: the launch and capture edges STA pairs must be the ones in
    # the real waveform: half an SCLK period apart, for setup and for hold.
    # (Multicycle values are easy to get wrong in a way that still passes.)
    if {[info exists SPEC_SPI_SEPARATION]} {
        foreach {p sep} $SPEC_SPI_SEPARATION {
            foreach d {max min} {
                set tmp $out/${top}_edges.tmp
                if {[get_property [get_ports $p] direction] eq "input"} {
                    report_checks -from [get_ports $p] -path_delay $d -format full_clock_expanded > $tmp
                } else {
                    report_checks -to [get_ports $p] -path_delay $d -format full_clock_expanded > $tmp
                }
                set fh [open $tmp]; set txt [read $fh]; close $fh; file delete $tmp
                set t {}
                foreach line [split $txt "\n"] {
                    if {[regexp {^\s*-?[0-9.]+\s+(-?[0-9.]+)\s+clock \S+ \((rise|fall) edge\)} $line -> tm]} {
                        lappend t $tm
                    }
                }
                if {[llength $t] < 2} {
                    lappend spec_errors "port $p: no $d path to check edge spacing on"
                    continue
                }
                lassign $t launch capture
                set got [expr {$d eq "max" ? $capture - $launch : $launch - $capture}]
                if {abs($got - $sep) > 0.01} {
                    set kind [expr {$d eq "max" ? "setup" : "hold"}]
                    lappend spec_errors "port $p: $kind check pairs edges $got ns apart, the waveform has $sep ns (multicycle or generated clock wrong?)"
                }
            }
        }
    }
    foreach p $SPEC_TIMED_PORTS {
        set paths [find_timing_paths -through [get_ports $p] -path_delay min_max]
        if {[llength $paths] == 0} {
            lappend spec_errors "port $p has no timed path (false path or missing delay?)"
        }
    }
}
set f [open $out/${top}_spec.rpt w]
foreach e $spec_errors { puts $f $e }
close $f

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

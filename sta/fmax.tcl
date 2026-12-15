# fmax.tcl: worst setup slack at one clock period, split by kind of path.
# Env: LIB NETLIST TOP SDC CLK_PERIOD. Prints one line:
#   RESULT <period> reg2reg <slack> io <slack> spi <slack> hold <slack>
# reg2reg: flop to flop.  io: paths from/to the user-side ports and reset.
# spi: paths through the SPI pins (master only).
read_liberty $::env(LIB)
read_verilog $::env(NETLIST)
link_design $::env(TOP)
set CLK_PERIOD $::env(CLK_PERIOD)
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
set_wire_load_model -name "Small"

proc worst {args} {
    # worst slack of the paths selected by args, or "-" if there are none
    set paths [find_timing_paths {*}$args -group_path_count 1 -sort_by_slack]
    if {[llength $paths] == 0} { return "-" }
    set s [get_property [lindex $paths 0] slack]
    return [format %.3f $s]   ;# already in ns (the library's time unit)
}
set regs_ck [all_registers -clock_pins]
set regs_d  [all_registers -data_pins]
set spi [get_ports -quiet {mosi cs_n miso}]
set r2r  [worst -path_delay max -from $regs_ck -to $regs_d]
set hold [worst -path_delay min]
if {[llength $spi] > 0} {
    set spi_s [worst -path_delay max -through $spi]
} else {
    set spi_s "-"
}
set spi_names {mosi cs_n miso sclk clk}
set user_in {}
foreach p [all_inputs] { if {[lsearch $spi_names [get_name $p]] < 0} { lappend user_in $p } }
set user_out {}
foreach p [all_outputs] { if {[lsearch $spi_names [get_name $p]] < 0} { lappend user_out $p } }
set io_a [worst -path_delay max -from $user_in]
set io_b [worst -path_delay max -to $user_out]
set io [expr {$io_a eq "-" ? $io_b : ($io_b eq "-" ? $io_a : min($io_a, $io_b))}]
puts "RESULT $CLK_PERIOD reg2reg $r2r io $io spi $spi_s hold $hold"
exit

# cdc_check.tcl: structural clock-domain-crossing check on the gate netlist.
# Env: LIB NETLIST TOP ASYNC_INPUTS (space-separated port names).
#
# STA cannot judge an asynchronous input: it has no clock relation to check,
# so those paths are cut with set_false_path. That makes it important to
# prove, separately, that every such input really goes through a synchronizer
# and that nothing else looks at it. Rules, checked on the synthesized netlist
# (so a synthesis tool that merged or rewired flops would be caught too):
#   R1  an asynchronous data input drives exactly one pin: the D of a flop
#       (no logic before the first synchronizer stage, no second user).
#   R2  that first-stage flop's Q drives exactly one pin: the D of another
#       flop (the possibly-metastable value is never used by logic).
#   R3  rst_n drives only the asynchronous clear/set pins of the reset
#       synchronizer's flops.
#   R4  the reset synchronizer's first flop drives only its second flop.
read_liberty $::env(LIB)
read_verilog $::env(NETLIST)
link_design $::env(TOP)

set errors 0
proc fail {msg} { global errors; incr errors; puts "  FAIL $msg" }
proc pass {msg} { puts "  ok   $msg" }
proc loads {net} {
    # input pins on a net (the pins it drives)
    set r {}
    foreach p [get_pins -quiet -of_objects $net] {
        if {[get_property $p direction] eq "input"} { lappend r $p }
    }
    return $r
}
proc is_flop {pin} {
    return [string match "sky130_fd_sc_hd__df*" \
        [get_property [get_cells -of_objects $pin] ref_name]]
}
proc pin_name {pin} { return [get_full_name $pin] }
proc only_flop_d {what net} {
    # returns the flop cell if net drives exactly one flop D pin, else ""
    set l [loads $net]
    if {[llength $l] != 1} {
        fail "$what drives [llength $l] pins, expected 1: [lmap p $l {pin_name $p}]"
        return ""
    }
    set p [lindex $l 0]
    if {![is_flop $p] || ![string match "*/D" [pin_name $p]]} {
        fail "$what drives [pin_name $p], not a flop D pin"
        return ""
    }
    return [get_cells -of_objects $p]
}

puts "CDC structural check: $::env(TOP)"
foreach port $::env(ASYNC_INPUTS) {
    set ff1 [only_flop_d "input $port" [get_nets $port]]
    if {$ff1 eq ""} { continue }
    pass "R1 $port -> [get_full_name $ff1]/D only"
    set q [get_nets -of_objects [get_pins -of_objects $ff1 -filter "direction == output"]]
    set ff2 [only_flop_d "first stage [get_full_name $ff1]" $q]
    if {$ff2 eq ""} { continue }
    pass "R2 [get_full_name $ff1] -> [get_full_name $ff2]/D only"
}

# reset synchronizer
set rl [loads [get_nets rst_n]]
set bad 0
foreach p $rl {
    set n [pin_name $p]
    if {![string match "u_reset_sync.*" $n] || ![regexp {/(RESET_B|SET_B)$} $n]} {
        fail "R3 rst_n drives $n"; set bad 1
    }
}
if {!$bad && [llength $rl] > 0} { pass "R3 rst_n -> [llength $rl] async pins, all inside u_reset_sync" }
set s0 [get_pins -quiet {u_reset_sync.release_meta*/Q}]
if {[llength $s0] != 1} {
    fail "R4 reset synchronizer first flop not found"
} else {
    set ff2 [only_flop_d "reset sync first stage" [get_nets -of_objects $s0]]
    if {$ff2 ne ""} { pass "R4 reset sync stage 1 -> [get_full_name $ff2]/D only" }
}

puts "CDC_RESULT $errors"
exit

// Minimal UVM harness for the regression interface, not a SPI DUT testbench.
`timescale 1ns/1ps
package regression_demo_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    class regression_smoke extends uvm_test;
        `uvm_component_utils(regression_smoke)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            int unsigned value;
            phase.raise_objection(this);
            if (!std::randomize(value))
                `uvm_fatal("RANDOMIZE", "Unable to randomize demonstration transaction")
            `uvm_info("SMOKE", $sformatf("Transaction data=%0h", value), UVM_LOW)
            $display("COVERAGE: bin=smoke.transaction hits=1");
            phase.drop_objection(this);
        endtask
    endclass

    class regression_negative extends uvm_test;
        `uvm_component_utils(regression_negative)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            phase.raise_objection(this);
            `uvm_error("DEMO_MISMATCH", "Scoreboard mismatch: expected 0xAB actual 0xCD")
            phase.drop_objection(this);
        endtask
    endclass
endpackage

module uvm_demo;
    import uvm_pkg::*;
    import regression_demo_pkg::*;
    initial run_test();
endmodule

// UVM SPI smoke test.
`timescale 1ns/1ps

interface spi_demo_if;
    logic m_clk = 0, s_clk = 0, rst_n = 0;
    logic start = 0, cpol = 0, cpha = 0;
    logic [7:0] m_tx = 0, s_tx = 0;
    wire [7:0] m_rx, s_rx;
    wire busy, done, s_valid, sclk, cs_n, mosi, miso_out, miso_oe;
    // Gate slave output.
    wire miso = miso_oe ? miso_out : 1'b0;
    // Independent clock domains.
    integer valid_count = 0;
    always #5 m_clk = ~m_clk;
    initial begin
        #1.3;
        forever #4 s_clk = ~s_clk;
    end
    always @(posedge s_clk) if (s_valid) valid_count = valid_count + 1;

    // Allow reset synchronization.
    task automatic reset();
        rst_n = 0;
        start = 0;
        repeat (5) @(negedge m_clk);
        rst_n = 1;
        repeat (5) @(negedge m_clk);
    endtask

    task automatic transfer(input bit [1:0] mode, input bit [7:0] mtx, stx,
                            output logic [7:0] mrx, srx,
                            output int received);
        // Wait for master idle.
        wait (!busy);
        @(negedge m_clk);
        cpol = mode[1];
        cpha = mode[0];
        m_tx = mtx;
        s_tx = stx;
        received = valid_count;
        start = 1;
        @(negedge cs_n);
        @(negedge m_clk);
        start = 0;
        // Wait for slave completion.
        @(posedge done);
        repeat (4) @(negedge s_clk);
        mrx = m_rx;
        srx = s_rx;
        received = valid_count - received;
    endtask
endinterface

package regression_demo_pkg;
    import uvm_pkg::*;
    `include "uvm_macros.svh"

    class regression_spi_base extends uvm_test;
        virtual spi_demo_if vif;
        bit inject_mismatch = 0;
        `uvm_component_utils(regression_spi_base)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual spi_demo_if)::get(this, "", "vif", vif))
                `uvm_fatal("NO_VIF", "SPI virtual interface not configured")
        endfunction

        task run_phase(uvm_phase phase);
            bit [7:0] mtx, stx, expected_mrx;
            logic [7:0] mrx, srx;
            int received, seed;
            bit injected = 0;
            bit inject_this;
            int hits[4];
            // Keep run phase active.
            phase.raise_objection(this);
            if ($value$plusargs("reg_seed=%d", seed))
                $display("Regression seed: %0d", seed);
            vif.reset();
            // Exercise all four modes.
            for (int mode = 0; mode < 4; mode++) begin
                hits[mode] = 0;
                repeat (4) begin
                    mtx = 8'($urandom_range(255,0));
                    stx = 8'($urandom_range(255,0));
                    // Record actual randomized payload.
                    $display("STIMULUS: mode=%0d mtx=%02h stx=%02h", mode, mtx, stx);
                    vif.transfer(2'(mode), mtx, stx, mrx, srx, received);
                    expected_mrx = stx;
                    // Inject one checker mismatch.
                    inject_this = inject_mismatch && !injected;
                    if (inject_this) begin
                        injected = 1;
                        expected_mrx = stx ^ 8'h01;
                    end
                    if (mrx !== expected_mrx || srx !== mtx || received !== 1) begin
                        if (inject_this && mrx === stx && srx === mtx && received === 1)
                            `uvm_error("DEMO_MISMATCH", $sformatf("Scoreboard mismatch: expected 0x%02h actual 0x%02h; slave expected 0x%02h actual 0x%02h; valid=%0d",
                                       expected_mrx,mrx,mtx,srx,received))
                        else
                            `uvm_error("SPI_MISMATCH", $sformatf("SPI mode %0d: expected 0x%02h actual 0x%02h; slave expected 0x%02h actual 0x%02h; valid=%0d",
                                       mode,expected_mrx,mrx,mtx,srx,received))
                    end else begin
                        hits[mode]++;
                        `uvm_info("SPI_OK", $sformatf("mode=%0d mtx=%02h stx=%02h",mode,mtx,stx), UVM_LOW)
                    end
                end
                // Export successful transfer count.
                $display("COVERAGE: bin=spi.mode%0d hits=%0d",mode,hits[mode]);
            end
            phase.drop_objection(this);
        endtask
    endclass

    class regression_smoke extends regression_spi_base;
        `uvm_component_utils(regression_smoke)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    class regression_negative extends regression_spi_base;
        `uvm_component_utils(regression_negative)
        function new(string name, uvm_component parent);
            super.new(name, parent);
            inject_mismatch = 1;
        endfunction
    endclass
endpackage

module uvm_demo;
    import uvm_pkg::*;
    import regression_demo_pkg::*;
    spi_demo_if bus();
    // Connect production RTL.
    spi_master master(
        .clk(bus.m_clk), .rst_n(bus.rst_n), .start(bus.start),
        .cpol(bus.cpol), .cpha(bus.cpha), .tx_data(bus.m_tx), .rx_data(bus.m_rx),
        .busy(bus.busy), .done(bus.done), .sclk(bus.sclk), .mosi(bus.mosi),
        .miso(bus.miso), .cs_n(bus.cs_n)
    );
    spi_slave slave(
        .clk(bus.s_clk), .rst_n(bus.rst_n), .cpol(bus.cpol), .cpha(bus.cpha),
        .tx_data(bus.s_tx), .rx_data(bus.s_rx), .rx_valid(bus.s_valid),
        .sclk(bus.sclk), .cs_n(bus.cs_n), .mosi(bus.mosi),
        .miso(bus.miso_out), .miso_oe(bus.miso_oe)
    );
    initial begin
        uvm_config_db#(virtual spi_demo_if)::set(null, "*", "vif", bus);
        run_test();
    end
    // Catch stalled simulations.
    initial begin
        #1000000;
        `uvm_fatal("WATCHDOG","SPI simulation timeout")
    end
endmodule

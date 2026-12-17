`timescale 1ns/1ps
// Two independent pin-level peers. No internal DUT signals or shared shift logic.
module tb_spi_boundaries;
    reg clk = 0, rst_n = 0, start = 0, pol = 0, phase_in = 0, miso = 0;
    wire busy, done, sclk, mosi, cs_n;
    wire [7:0] received;
    localparam [7:0] TX = 8'h96, RX = 8'h53;
    always #5 clk = ~clk;
    spi_master #(.CLK_DIV(5), .CS_SETUP(3), .CS_HOLD(2), .CS_IDLE(3)) master (
        .clk(clk), .rst_n(rst_n), .start(start), .cpol(pol), .cpha(phase_in),
        .tx_data(TX), .rx_data(received), .busy(busy), .done(done),
        .sclk(sclk), .mosi(mosi), .miso(miso), .cs_n(cs_n));

    reg ss = 1, serial = 0, din = 0;
    wire oe, valid, dout;
    wire [7:0] word_out;
    spi_slave slave (.clk(clk), .rst_n(rst_n), .cpol(1'b0), .cpha(1'b0),
        .tx_data(8'h81), .rx_data(word_out), .rx_valid(valid),
        .sclk(serial), .cs_n(ss), .mosi(din), .miso(dout), .miso_oe(oe));

    task automatic check(input logic ok, input string tag);
        if (ok !== 1'b1)
            $fatal(1, "CHECK[%s] t=%0t sclk=%b cs_n=%b mosi=%b rx=%h slave_rx=%h",
                   tag, $time, sclk, cs_n, mosi, received, word_out);
    endtask

    task automatic cycles(input integer n);
        repeat (n) @(negedge clk);
    endtask

    task automatic frame(input bit p, input bit h);
        integer e, gap;
        reg previous;
        begin
            pol = p; phase_in = h; start = 1; miso = RX[7];
            cycles(1); start = 0;
            check(busy && cs_n && sclk == p, "IDLE_POLARITY");
            cycles(1);
            check(!cs_n && sclk == p, "SELECT");
            if (!h) check(mosi == TX[7], "FIRST_BIT");
            // The master must use the accepted mode for the entire frame.
            phase_in = !h; pol = !p;
            for (e = 0; e < 16; e = e + 1) begin
                previous = sclk;
                gap = (e == 0) ? 3 : 5;
                repeat (gap - 1) begin
                    cycles(1);
                    check(sclk == previous && !cs_n && !done, "EDGE_EARLY");
                end
                if (e[0] == h) check(mosi == TX[7-e/2], "MOSI_ORDER");
                cycles(1);
                check(sclk == !previous && !cs_n && !done, "EDGE_DUE");
                if (e[0] != h && (h || e < 15))
                    miso = RX[7-(e+1)/2];
            end
            cycles(1); check(!done && !cs_n, "HOLD");
            cycles(1); check(done && cs_n && busy, "COMPLETE");
            check(received == RX, "MODE_CAPTURE");
            cycles(1); check(!done, "DONE_WIDTH");
            cycles(2); check(!busy, "REARM");
        end
    endtask

    integer pulses = 0;
    always @(posedge clk) if (valid) pulses <= pulses + 1;

    // Mode 0, six peripheral clocks per half-cycle, ample synchronizer margin.
    task automatic send_bits(input integer count, input reg [7:0] data);
        integer i;
        begin
            ss = 0; cycles(6);
            check(oe && dout, "SLAVE_PRELOAD");
            for (i = 0; i < count; i = i + 1) begin
                din = data[7-i]; cycles(6);
                serial = 1; cycles(6); serial = 0;
            end
            cycles(6); ss = 1; cycles(6);
            check(!oe, "MISO_RELEASE");
        end
    endtask

    initial begin
        cycles(3); rst_n = 1; cycles(5);
        frame(0,0); frame(0,1); frame(1,0); frame(1,1);
        send_bits(3, 8'he0);
        check(pulses == 0, "ABORT_VALID");
        send_bits(8, 8'h4b);
        check(pulses == 1, "VALID_WIDTH");
        check(word_out == 8'h4b, "RESTART_WORD");
        $display("BOUNDARIES_PASS");
        $finish;
    end
    initial #20000 $fatal(1, "Watchdog expired");
endmodule

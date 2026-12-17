`timescale 1ns / 1ps
module tb_rx_activity;
    reg clk = 0, rst_n = 0, start = 0;
    reg [1:0] mode = 0;
    reg [7:0] tx = 0;
    wire [7:0] shift_rx, indexed_rx;
    wire shift_busy, shift_done, shift_sclk, shift_mosi, shift_cs_n;
    wire indexed_busy, indexed_done, indexed_sclk, indexed_mosi, indexed_cs_n;
    always #5 clk = ~clk;

    // Loop each MOSI output back to its own MISO input.
    spi_master ref_dut (
        .clk(clk),
        .rst_n(rst_n),
        .start(start),
        .cpol(mode[1]),
        .cpha(mode[0]),
        .tx_data(tx),
        .rx_data(shift_rx),
        .busy(shift_busy),
        .done(shift_done),
        .sclk(shift_sclk),
        .cs_n(shift_cs_n),
        .mosi(shift_mosi),
        .miso(shift_mosi)
    );

    spi_master #(
        .RX_INDEXED(1)
    ) opt_dut (
        .clk(clk),
        .rst_n(rst_n),
        .start(start),
        .cpol(mode[1]),
        .cpha(mode[0]),
        .tx_data(tx),
        .rx_data(indexed_rx),
        .busy(indexed_busy),
        .done(indexed_done),
        .sclk(indexed_sclk),
        .cs_n(indexed_cs_n),
        .mosi(indexed_mosi),
        .miso(indexed_mosi)
    );

    integer trace_file, word_index, mode_index;
    reg sampled_bit;
    // Save the sampling decision before the edge counter advances. Read both registers a half-cycle later.
    always @(posedge clk) sampled_bit <= ref_dut.do_edge && ref_dut.sample_edge;
    reg recording = 0;
    always @(negedge clk)
        if (recording) begin
            if ({shift_rx, shift_busy, shift_done, shift_sclk, shift_mosi, shift_cs_n} !==
                {indexed_rx, indexed_busy, indexed_done, indexed_sclk, indexed_mosi, indexed_cs_n})
                $fatal(1, "Output mismatch at %t", $time);
            $fdisplay(trace_file, "%02h,%02h,%b,%b,%b", ref_dut.rx_shift, opt_dut.rx_shift, shift_done,
                      shift_busy, sampled_bit);
        end
    initial begin
        trace_file = $fopen("build/power/rx.csv", "w");
        if (trace_file == 0) $fatal(1, "Cannot open activity trace");
        repeat (4) @(negedge clk);
        rst_n = 1;
        repeat (4) @(negedge clk);
        #1 recording = 1;
        for (mode_index = 0; mode_index < 4; mode_index = mode_index + 1) begin
            mode = mode_index[1:0];
            for (word_index = 0; word_index < 256; word_index = word_index + 1) begin
                // Odd stride permutes all bytes exactly once per mode.
                tx = 8'(73 * word_index + 19);
                repeat (16) @(negedge clk);
                start = 1;
                @(negedge clk);
                start = 0;
                while (!shift_done) @(negedge clk);
                if (shift_rx !== tx || indexed_rx !== tx)
                    $fatal(1, "Bad loopback mode %d byte %h", mode, tx);
                while (shift_busy) @(negedge clk);
            end
        end
        #1 recording = 0;
        $fclose(trace_file);
        $display("PASS: 1024 loopbacks, all four modes");
        $finish;
    end
    initial #2000000 $fatal(1, "Timeout");
endmodule

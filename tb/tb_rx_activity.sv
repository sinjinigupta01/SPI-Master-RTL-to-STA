`timescale 1ns/1ps
module tb_rx_activity;
    reg clk = 0, rst_n = 0, start = 0;
    reg [1:0] mode = 0;
    reg [7:0] tx = 0;
    wire [7:0] a, b;
    wire busy, done, sclk, mosi, cs;
    wire busy_b, done_b, sclk_b, mosi_b, cs_b;
    always #5 clk = ~clk;

    // Each master receives its own MOSI stream through a wire loopback.
    spi_master ref_dut(clk, rst_n, start, mode[1], mode[0], tx, a,
                       busy, done, sclk, mosi, mosi, cs);
    spi_master #(.RX_INDEXED(1)) opt_dut(clk, rst_n, start, mode[1], mode[0], tx, b,
                       busy_b, done_b, sclk_b, mosi_b, mosi_b, cs_b);

    integer fd, i, m;
    reg sample;
    always @(posedge clk) sample <= ref_dut.do_edge && ref_dut.sample_edge;
    reg recording = 0;
    always @(negedge clk) if (recording) begin
        if ({a,busy,done,sclk,mosi,cs} !== {b,busy_b,done_b,sclk_b,mosi_b,cs_b})
            $fatal(1, "Output mismatch at %t", $time);
        $fdisplay(fd,"%02h,%02h,%b,%b,%b",ref_dut.rx_shift,opt_dut.rx_shift,done,busy,sample);
    end
    initial begin
        fd = $fopen("build/power/rx.csv","w");
        if (fd == 0) $fatal(1,"Cannot open activity trace");
        repeat (4) @(negedge clk);
        rst_n = 1;
        repeat (4) @(negedge clk);
        #1 recording = 1;
        for (m=0; m<4; m=m+1) begin
            mode = m[1:0];
            for (i=0; i<256; i=i+1) begin
                // Odd stride permutes all bytes exactly once per mode.
                tx = 8'(73*i + 19);
                repeat (16) @(negedge clk);
                start = 1;
                @(negedge clk);
                start = 0;
                while (!done) @(negedge clk);
                if (a !== tx || b !== tx) $fatal(1,"Bad loopback mode %d byte %h",mode,tx);
                while (busy) @(negedge clk);
            end
        end
        #1 recording = 0;
        $fclose(fd);
        $display("PASS: 1024 loopbacks, all four modes");
        $finish;
    end
    initial #2000000 $fatal(1,"Timeout");
endmodule

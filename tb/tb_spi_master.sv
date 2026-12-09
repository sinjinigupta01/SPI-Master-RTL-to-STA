// tb_spi_master.sv
// Day 1 testbench: drives the master and uses a tiny behavioral SPI slave
// (mode 0) that sends back a known byte. Checks both directions.

`timescale 1ns/1ps

module tb_spi_master;

    parameter DATA_W  = 8;
    parameter CLK_DIV = 4;

    reg               clk = 0;
    reg               rst_n = 0;
    reg               start = 0;
    reg  [DATA_W-1:0] tx_data = 0;
    wire [DATA_W-1:0] rx_data;
    wire              busy, done;
    wire              sclk, mosi, cs_n;
    wire              miso;

    always #5 clk = ~clk;   // 100 MHz system clock

    spi_master #(.DATA_W(DATA_W), .CLK_DIV(CLK_DIV)) dut (
        .clk(clk), .rst_n(rst_n),
        .start(start), .tx_data(tx_data), .rx_data(rx_data),
        .busy(busy), .done(done),
        .sclk(sclk), .mosi(mosi), .miso(miso), .cs_n(cs_n)
    );

    // ---------------- behavioral slave, mode 0 ----------------
    reg [DATA_W-1:0] slave_tx;      // what the slave will send
    reg [DATA_W-1:0] slave_shift;
    reg [DATA_W-1:0] slave_rx;      // what the slave received
    reg              slave_miso;
    integer          sclk_edges;    // rising SCLK edges seen while CS is low

    assign miso = cs_n ? 1'bz : slave_miso;

    // when CS goes low, put the first bit out right away
    always @(negedge cs_n) begin
        slave_shift = slave_tx;
        slave_miso  = slave_shift[DATA_W-1];
        slave_rx    = 0;
        sclk_edges  = 0;
    end

    always @(posedge sclk) if (!cs_n) begin
        slave_rx   = {slave_rx[DATA_W-2:0], mosi};
        sclk_edges = sclk_edges + 1;
    end

    always @(negedge sclk) if (!cs_n) begin
        slave_shift = slave_shift << 1;
        slave_miso  = slave_shift[DATA_W-1];
    end

    // ---------------- test sequence ----------------
    integer errors = 0;
    integer tests  = 0;

    task do_transfer(input [DATA_W-1:0] m_tx, input [DATA_W-1:0] s_tx);
        begin
            slave_tx = s_tx;
            @(posedge clk);
            tx_data <= m_tx;
            start   <= 1'b1;
            @(posedge clk);
            start   <= 1'b0;
            @(posedge done);
            @(negedge clk);
            tests = tests + 1;
            if (rx_data !== s_tx) begin
                $display("FAIL: master got %h, slave sent %h", rx_data, s_tx);
                errors = errors + 1;
            end
            if (sclk_edges !== DATA_W) begin
                $display("FAIL: saw %0d SCLK rising edges, expected %0d", sclk_edges, DATA_W);
                errors = errors + 1;
            end
            if (sclk !== 1'b0 || cs_n !== 1'b1) begin
                $display("FAIL: bus not idle after done (sclk=%b cs_n=%b)", sclk, cs_n);
                errors = errors + 1;
            end
            if (slave_rx !== m_tx) begin
                $display("FAIL: slave got %h, master sent %h", slave_rx, m_tx);
                errors = errors + 1;
            end
        end
    endtask

    integer i;
    initial begin
        $dumpfile("build/tb_spi_master.vcd");
        $dumpvars(0, tb_spi_master);

        repeat (3) @(posedge clk);
        rst_n = 1;

        do_transfer(8'hA5, 8'h3C);
        do_transfer(8'hFF, 8'h00);
        do_transfer(8'h00, 8'hFF);
        do_transfer(8'h81, 8'h7E);
        for (i = 0; i < 50; i = i + 1)
            do_transfer($random, $random);

        if (errors == 0) $display("PASS: %0d transfers, 0 errors", tests);
        else             $display("FAILED: %0d errors in %0d transfers", errors, tests);
        $finish;
    end

    // watchdog so a stuck design does not hang forever
    initial begin
        #1_000_000;
        $display("FAIL: timeout");
        $finish;
    end

endmodule

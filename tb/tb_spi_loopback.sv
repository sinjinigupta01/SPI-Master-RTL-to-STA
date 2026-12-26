// Exercise all four SPI modes.
// Use independent system clocks.

`timescale 1ns/1ps

module tb_spi_loopback;

    parameter DATA_W   = 8;
    parameter CLK_DIV  = 4;
    parameter CS_SETUP = 4;
    parameter CS_HOLD  = 4;
    parameter CS_IDLE  = 4;
    parameter real T_MCLK = 10.0;   // master system clock period, ns
    parameter real T_SCLK = 8.0;    // slave system clock period, ns

    reg m_clk = 0, s_clk = 0;
    reg rst_n = 0;

    // Default phase offset: 1.3 ns.
    // Seeds vary period and phase.
    // Period range: 0.6–1.0 × T_SCLK.
    integer seed = 0, seed0 = 0, r;
    real    t_s, phase;
    initial begin
        t_s   = T_SCLK;
        phase = 1.3;
        if ($value$plusargs("seed=%d", seed)) begin
            seed0 = seed;
            // Avoid correlated low bits.
            repeat (4) r = $random(seed);
            r     = $random(seed);
            t_s   = T_SCLK * (0.6 + 0.4 * ((r >> 12) & 1023) / 1023.0);
            r     = $random(seed);
            phase = t_s * (((r >> 12) & 1023) / 1024.0);
        end
        // Trace selected slave timing.
        if ($test$plusargs("reg_trace"))
            $display("STIMULUS: period=%0.3f phase=%0.3f", t_s, phase);
        $display("Slave clock: period %0.3f ns, phase %0.3f ns, seed %0d", t_s, phase, seed0);
    end

    always #(T_MCLK/2) m_clk = ~m_clk;
    initial begin
        #0;                           // Wait for clock selection.
        #(phase);
        forever #(t_s/2) s_clk = ~s_clk;
    end

    // master side
    reg               start = 0;
    reg               cpol = 0, cpha = 0;
    reg  [DATA_W-1:0] m_tx = 0;
    wire [DATA_W-1:0] m_rx;
    wire              busy, done;

    // slave side
    reg  [DATA_W-1:0] s_tx = 0;
    wire [DATA_W-1:0] s_rx;
    wire              s_valid;

    // bus
    wire sclk, mosi, cs_n, miso_out, miso_oe;
    wire miso = miso_oe ? miso_out : 1'bz;

`ifdef GLS
    // Netlists use fixed parameters.
    spi_master u_master (
`else
    spi_master #(
        .DATA_W(DATA_W), .CLK_DIV(CLK_DIV),
        .CS_SETUP(CS_SETUP), .CS_HOLD(CS_HOLD), .CS_IDLE(CS_IDLE)
    ) u_master (
`endif
        .clk(m_clk), .rst_n(rst_n),
        .start(start), .cpol(cpol), .cpha(cpha),
        .tx_data(m_tx), .rx_data(m_rx), .busy(busy), .done(done),
        .sclk(sclk), .mosi(mosi), .miso(miso), .cs_n(cs_n)
    );

`ifdef GLS
    spi_slave u_slave (
`else
    spi_slave #(.DATA_W(DATA_W)) u_slave (
`endif
        .clk(s_clk), .rst_n(rst_n),
        .cpol(cpol), .cpha(cpha),
        .tx_data(s_tx), .rx_data(s_rx), .rx_valid(s_valid),
        .sclk(sclk), .cs_n(cs_n), .mosi(mosi), .miso(miso_out), .miso_oe(miso_oe)
    );

    spi_protocol_checker #(.DATA_W(DATA_W)) u_checker (
        .rst_n(rst_n), .cpol(cpol), .cpha(cpha),
        .sclk(sclk), .cs_n(cs_n), .mosi(mosi), .miso(miso)
    );

    // Count completions per transfer.
    integer valid_count = 0;
    always @(posedge s_clk) if (s_valid) valid_count = valid_count + 1;

    integer errors = 0, tests = 0;

    task do_transfer(input [1:0] mode, input [DATA_W-1:0] mtx, input [DATA_W-1:0] stx);
        begin
            // Trace requested payload.
            if ($test$plusargs("reg_trace"))
                $display("STIMULUS: mode=%0d mtx=%h stx=%h", mode, mtx, stx);
            // Configure only between transfers.
            @(posedge m_clk);
            cpol  <= mode[1];
            cpha  <= mode[0];
            m_tx  <= mtx;
            s_tx  <= stx;
            start <= 1'b1;
            valid_count = 0;
            @(negedge cs_n);
            @(posedge m_clk);
            start <= 1'b0;
            @(posedge done);
            // Wait for synchronized CS release.
            repeat (4) @(posedge s_clk);
            tests = tests + 1;
            if (m_rx !== stx) begin
                $display("FAIL mode %0d: master got %h, slave sent %h", mode, m_rx, stx);
                errors = errors + 1;
            end
            if (s_rx !== mtx) begin
                $display("FAIL mode %0d: slave got %h, master sent %h", mode, s_rx, mtx);
                errors = errors + 1;
            end
            if (valid_count !== 1) begin
                $display("FAIL mode %0d: slave rx_valid pulsed %0d times", mode, valid_count);
                errors = errors + 1;
            end
        end
    endtask

    // Hold start across frames.
    // Minimum gap: CS_IDLE+2 clocks.
    localparam NBURST = 16;
    reg  [DATA_W-1:0] b_mtx [0:NBURST-1];
    reg  [DATA_W-1:0] b_stx [0:NBURST-1];
    integer b_srx_n = 0;
    reg  in_burst = 0;
    always @(posedge s_clk)
        if (in_burst && s_valid) begin
            if (b_srx_n >= NBURST) begin
                $display("FAIL burst: slave reported more than %0d words", NBURST);
                errors = errors + 1;
            end else if (s_rx !== b_mtx[b_srx_n]) begin
                $display("FAIL burst word %0d: slave got %h, master sent %h", b_srx_n, s_rx, b_mtx[b_srx_n]);
                errors = errors + 1;
            end
            b_srx_n = b_srx_n + 1;
        end

    task do_burst(input [1:0] mode);
        integer k;
        begin
            for (k = 0; k < NBURST; k = k + 1) begin
                b_mtx[k] = $random(seed);
                b_stx[k] = $random(seed);
                // Trace burst payload.
                if ($test$plusargs("reg_trace"))
                    $display("STIMULUS: burst mode=%0d word=%0d mtx=%h stx=%h", mode, k, b_mtx[k], b_stx[k]);
            end
            b_srx_n = 0;
            @(posedge m_clk);
            cpol  <= mode[1];
            cpha  <= mode[0];
            m_tx  <= b_mtx[0];
            s_tx  <= b_stx[0];
            in_burst = 1;
            start <= 1'b1;
            for (k = 0; k < NBURST; k = k + 1) begin
                @(posedge done);
                tests = tests + 1;
                if (m_rx !== b_stx[k]) begin
                    $display("FAIL burst mode %0d word %0d: master got %h, slave sent %h", mode, k, m_rx, b_stx[k]);
                    errors = errors + 1;
                end
                // Prepare both transmitters early.
                if (k + 1 < NBURST) begin
                    m_tx <= b_mtx[k + 1];
                    s_tx <= b_stx[k + 1];
                end else begin
                    start <= 1'b0;
                end
            end
            repeat (8) @(posedge s_clk);
            in_burst = 0;
            if (b_srx_n !== NBURST) begin
                $display("FAIL burst mode %0d: slave reported %0d words, expected %0d", mode, b_srx_n, NBURST);
                errors = errors + 1;
            end
        end
    endtask

    integer i, m;
    initial begin
        $dumpfile("build/tb_spi_loopback.vcd");
        $dumpvars(0, tb_spi_loopback);
        #33 rst_n = 1;

        for (m = 0; m < 4; m = m + 1) begin
            do_transfer(m, 8'hA5, 8'h3C);
            do_transfer(m, 8'hFF, 8'h00);
            do_transfer(m, 8'h00, 8'hFF);
            do_transfer(m, 8'h81, 8'h7E);
        end
        for (i = 0; i < 200; i = i + 1)
            do_transfer($random(seed), $random(seed), $random(seed));
        for (m = 0; m < 4; m = m + 1)
            do_burst(m);

        errors = errors + u_checker.errors;
        $display("Protocol checker: %0d frames checked, %0d errors", u_checker.frames, u_checker.errors);
        if (errors == 0) $display("PASS: %0d transfers, 0 errors", tests);
        else             $display("FAILED: %0d errors in %0d transfers", errors, tests);
        $finish;
    end

    initial begin
        #10_000_000;
        $display("FAIL: timeout");
        $finish;
    end

endmodule

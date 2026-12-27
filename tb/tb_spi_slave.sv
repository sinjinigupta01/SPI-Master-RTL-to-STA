// Standalone bench for spi_slave. The pins are driven by the bench, not by
// spi_master, at random speeds and phases that are unrelated to the slave clock.
//
// Two independent checks:
//   1. end to end: the word read back on MISO and the received word are correct
//   2. every clock: all outputs match a model of the documented latency

`timescale 1ns/1ps

module tb_spi_slave;
    parameter DATA_W = 8;
    parameter FRAMES = 400;
    localparam real T = 10.0;            // slave clock period

    reg clk = 0, rst_n = 0;
    reg cpol = 0, cpha = 0, sclk = 0, cs_n = 1, mosi = 0;
    reg  [DATA_W-1:0] tx_data = 0;
    wire [DATA_W-1:0] rx_data;
    wire rx_valid, miso, miso_oe;
    integer errors = 0;
    integer seed = 1, seed0;             // +seed=N gives another random sequence

    always #(T/2) clk = ~clk;

`ifdef GLS
    spi_slave dut (                      // netlist: default parameters only
`else
    spi_slave #(.DATA_W(DATA_W)) dut (
`endif
        .clk(clk), .rst_n(rst_n), .cpol(cpol), .cpha(cpha), .tx_data(tx_data),
        .rx_data(rx_data), .rx_valid(rx_valid), .sclk(sclk), .cs_n(cs_n),
        .mosi(mosi), .miso(miso), .miso_oe(miso_oe)
    );

    task fail(input [8*40-1:0] what);
        begin
            errors = errors + 1;
            if (errors <= 8) $display("FAIL t=%0t: %0s", $realtime, what);
        end
    endtask

    // ---------------------------------------------------------------- model
    // A pin change is acted on two clocks after the clock that first samples it.
    // Index 1 is the sample two clocks back, index 2 the one before that.
    reg [2:0] h_cs, h_sclk;
    reg [2:0] h_mosi;
    integer released = 0, sent = 0, got = 0, compared = 0, pulses = 0;
    reg settled = 0;
    reg [DATA_W-1:0] word, collected;
    reg [DATA_W-1:0] e_rx = 0;
    reg e_valid = 0, e_miso = 0;
    reg toggled, away, take;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            released = 0;
            h_cs = 3'b111; h_sclk = 0; h_mosi = 0;
            e_rx = 0; e_valid = 0; e_miso = 0; sent = 0; got = 0;
            if (clk) settled = 1;
        end else if (released < 2) released = released + 1;
        else begin
            e_valid = 0;
            toggled = h_sclk[2] != h_sclk[1];
            away    = h_sclk[1] != cpol;               // leading edge
            take    = away != cpha;                    // this edge samples
            if (h_cs[2] && !h_cs[1]) begin             // selected
                word = tx_data; sent = 0; got = 0;
                if (!cpha) begin e_miso = word[DATA_W-1]; sent = 1; end
            end else if (toggled) begin
                if (take && !h_cs[2]) begin
                    if (got < DATA_W) collected[DATA_W-1-got] = h_mosi[1];
                    got = got + 1;
                    if (got == DATA_W) begin e_rx = collected; e_valid = 1; end
                end
                if (!take && !h_cs[1]) begin
                    e_miso = (sent < DATA_W) ? word[DATA_W-1-sent] : 1'b0;
                    sent = sent + 1;
                end
            end
            h_cs = {h_cs[1:0], cs_n}; h_sclk = {h_sclk[1:0], sclk}; h_mosi = {h_mosi[1:0], mosi};
        end
    end

    always @(posedge clk) if (rx_valid) pulses = pulses + 1;

    // In gate-level runs a reset needs two 1 ns flop delays to reach the outputs.
`ifdef GLS
    localparam real RESET_DELAY = 2.5;
`else
    localparam real RESET_DELAY = 0.0;
`endif
    realtime t_reset = 0;
    always @(negedge rst_n) t_reset = $realtime;

    always @(negedge clk) if (settled && $realtime - t_reset >= RESET_DELAY) begin
        compared = compared + 1;
        if (rx_valid !== e_valid) fail("rx_valid differs from model");
        if (rx_data  !== e_rx)    fail("rx_data differs from model");
        if (miso     !== e_miso)  fail("miso differs from model");
        if (miso_oe  !== !h_cs[1]) fail("miso_oe differs from model");
    end

    // -------------------------------------------------------------- stimulus
    function real between(input real lo, input real hi);
        integer r;
        begin
            r = $random(seed);
            between = lo + (hi - lo) * ((r >> 8) & 16'hffff) / 65535.0;
        end
    endfunction

    integer cov_mode [0:3];
    integer cov_abort = 0, cov_extra = 0, cov_foreign = 0, cov_reset = 0, cov_corner = 0;

    // Clock and data for another slave on the same bus: must be ignored.
    task foreign_traffic;
        integer k;
        begin
            for (k = 0; k < 2 * DATA_W; k = k + 1) begin
                #(between(3.2, 5.0) * T) sclk = ~sclk;
                mosi = $random(seed);
            end
            cov_foreign = cov_foreign + 1;
        end
    endtask

    // kind 0: whole word, 1: aborted, 2: extra clocks, 3: reset while selected,
    // 4: reset in the very clock in which rx_valid is high
    task frame(input integer kind);
        real half;
        integer b, bits, before_;
        reg [DATA_W-1:0] m_word, s_word, back, old_rx;
        begin
            half   = between(3.2, 7.0) * T;
            m_word = $random(seed); s_word = $random(seed);
            if ($random(seed) % 8 == 0) begin m_word = {DATA_W{1'b1}}; s_word = 0; cov_corner = cov_corner + 1; end
            back = 0;
            {cpol, cpha} = $random(seed);
            sclk = cpol;
            tx_data = s_word;
            #(between(4.0, 6.0) * T);
            if ($random(seed) % 4 == 0) foreign_traffic;
            #(between(4.0, 6.0) * T);
            before_ = pulses; old_rx = rx_data;
            bits = (kind == 1) ? $unsigned($random(seed)) % DATA_W : (kind == 2) ? DATA_W + 1 + $unsigned($random(seed)) % 3 : DATA_W;
            if (kind == 4) armed = 1;
            cs_n = 0;
            if (!cpha) mosi = m_word[DATA_W-1];
            #(half + between(0.0, 3.0) * T);
            tx_data = $random(seed);                         // loaded at selection only
            for (b = 0; b < bits; b = b + 1) begin
                // leading edge
                sclk = !cpol;
                if (cpha) mosi = (b < DATA_W) ? m_word[DATA_W-1-b] : $random(seed);
                else if (b < DATA_W) back[DATA_W-1-b] = miso;
                if (kind == 3 && b == DATA_W / 2) begin
                    #(between(0.1, 2.0) * T) rst_n = 0;
                    #(between(1.2, 3.0) * T);
                    if ({miso, miso_oe, rx_valid} !== 0 || rx_data !== 0) fail("outputs not cleared by reset");
                    rst_n = 1;
                    cov_reset = cov_reset + 1;
                end
                if (!cpha) begin
                    // Shortest hold time that the synchronizer supports.
                    #(1.05 * T) mosi = (b < DATA_W - 1) ? m_word[DATA_W-2-b] : $random(seed);
                    #(half - 1.05 * T);
                end else #(half);
                // trailing edge
                sclk = cpol;
                if (cpha) begin
                    if (b < DATA_W) back[DATA_W-1-b] = miso;
                    #(1.05 * T) mosi = $random(seed);
                    #(half - 1.05 * T);
                end else #(half);
            end
            cs_n = 1;
            #(5.0 * T);
            if (miso_oe !== 0) fail("MISO still driven after release");
            if (kind == 0 || kind == 2) begin
                if (rx_data !== m_word)    fail("received word wrong");
                if (back    !== s_word)    fail("returned word wrong");
                if (pulses  !== before_ + 1) fail("rx_valid count wrong");
                cov_mode[{cpol, cpha}] = cov_mode[{cpol, cpha}] + 1;
            end
            if (kind == 1) begin
                if (pulses !== before_ || rx_data !== old_rx) fail("aborted frame was accepted");
                cov_abort = cov_abort + 1;
            end
            if (kind == 2) cov_extra = cov_extra + 1;
            #(between(0.0, 1.0) * T);                  // drift against the clock
        end
    endtask

    // Hits the one-clock rx_valid pulse with a reset.
    reg armed = 0;
    integer cov_valid_reset = 0;
    always @(posedge rx_valid) if (armed) begin
        armed = 0;
        #(0.05 * T) rst_n = 0;           // early enough for gate delays to settle
        #(0.3 * T);
        if (rx_valid !== 0) fail("reset did not clear rx_valid");
        #(2.0 * T) rst_n = 1;
        cov_valid_reset = cov_valid_reset + 1;
    end

    integer i, r;
    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        seed0 = seed;
        repeat (4) r = $random(seed);              // small seeds start out correlated
        $display("Slave clock: period %0.3f ns, seed %0d", T, seed0);
        for (i = 0; i < 4; i = i + 1) cov_mode[i] = 0;
        #(3.3 * T);
        if ({miso, miso_oe, rx_valid} !== 0 || rx_data !== 0) fail("outputs not zero in reset");
        rst_n = 1;
        #(6.0 * T);
        for (i = 0; i < FRAMES; i = i + 1) begin
            r = $unsigned($random(seed)) % 11;
            frame(r < 6 ? 0 : r - 6);
        end
        for (i = 0; i < 4; i = i + 1)
            if (cov_mode[i] < 10) fail("too few frames in a mode");
        if (cov_abort < 5 || cov_extra < 5 || cov_reset < 5 || cov_foreign < 5 || cov_corner < 5 || cov_valid_reset < 5)
            fail("a scenario was not exercised");
        $display("Frames per mode %0d %0d %0d %0d, aborted %0d, extra clocks %0d, foreign traffic %0d, resets %0d + %0d on rx_valid",
                 cov_mode[0], cov_mode[1], cov_mode[2], cov_mode[3], cov_abort, cov_extra, cov_foreign, cov_reset, cov_valid_reset);
        $display("Reference model: %0d clocks compared", compared);
        if (errors == 0) $display("PASS: %0d transfers, 0 errors", FRAMES);
        else             $display("FAILED: %0d errors in %0d transfers", errors, FRAMES);
        $finish;
    end

    initial begin
        #50_000_000;
        $display("FAIL: timeout");
        $finish;
    end
endmodule

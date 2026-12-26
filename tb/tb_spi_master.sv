// Check all four modes.
// Model the slave independently.
// Verify data and chip-select timing.

`timescale 1ns/1ps

module tb_spi_master;

    parameter DATA_W   = 8;
    parameter CLK_DIV  = 4;
    parameter CS_SETUP = 4;
    parameter CS_HOLD  = 4;
    parameter CS_IDLE  = 4;

    localparam real T_CLK = 10.0;   // 100 MHz system clock

    reg               clk = 0;
    reg               rst_n = 0;
    reg               start = 0;
    reg               cpol = 0, cpha = 0;
    reg  [DATA_W-1:0] tx_data = 0;
    wire [DATA_W-1:0] rx_data;
    wire              busy, done;
    wire              sclk, mosi, cs_n;
    wire              miso;

    always #(T_CLK/2) clk = ~clk;

`ifdef GLS
    // Netlist parameters are fixed.
    spi_master dut (
`else
    spi_master #(
        .DATA_W(DATA_W), .CLK_DIV(CLK_DIV),
        .CS_SETUP(CS_SETUP), .CS_HOLD(CS_HOLD), .CS_IDLE(CS_IDLE)
    ) dut (
`endif
        .clk(clk), .rst_n(rst_n),
        .start(start), .cpol(cpol), .cpha(cpha),
        .tx_data(tx_data), .rx_data(rx_data),
        .busy(busy), .done(done),
        .sclk(sclk), .mosi(mosi), .miso(miso), .cs_n(cs_n)
    );

    // Behavioral slave.
    reg              s_cpol, s_cpha;    // Expected slave mode.
    reg [DATA_W-1:0] slave_tx;          // what the slave will send
    reg [DATA_W-1:0] slave_shift;
    reg [DATA_W-1:0] slave_rx;          // what the slave received
    reg              slave_miso;
    integer          sclk_edges;        // Edges during chip selection.

    // timing measurements
    realtime t_cs_fall = -1.0e9, t_cs_rise = -1.0e9, t_first_edge, t_last_edge;
    realtime t_prev_cs_rise = -1.0e9;
    integer  timing_errors = 0;

    assign miso = cs_n ? 1'bz : slave_miso;

    // Check external bus timing.
    spi_protocol_checker #(.DATA_W(DATA_W)) u_checker (
        .rst_n(rst_n), .cpol(cpol), .cpha(cpha),
        .sclk(sclk), .cs_n(cs_n), .mosi(mosi), .miso(miso)
    );

    always @(negedge cs_n) begin
        t_cs_fall   = $realtime;
        sclk_edges  = 0;
        slave_rx    = 0;
        slave_shift = slave_tx;
        slave_miso  = s_cpha ? 1'b0 : slave_shift[DATA_W-1];
        if ((t_cs_fall - t_prev_cs_rise) < CS_IDLE * T_CLK) begin
            $display("FAIL: CS high for only %0.1f ns, need %0d clocks",
                     t_cs_fall - t_prev_cs_rise, CS_IDLE);
            timing_errors = timing_errors + 1;
        end
    end

    always @(posedge cs_n) begin
        t_cs_rise      = $realtime;
        // Ignore reset-induced CS release.
        if (rst_n) t_prev_cs_rise = t_cs_rise;
    end

    // Busy spans the idle gap.
    // Regression for early busy release.
    always @(negedge busy) begin
        if (rst_n && (cs_n !== 1'b1 || ($realtime - t_prev_cs_rise) < CS_IDLE * T_CLK)) begin
            $display("FAIL: busy fell %0.1f ns after CS rose, need %0d clocks of idle",
                     $realtime - t_prev_cs_rise, CS_IDLE);
            timing_errors = timing_errors + 1;
        end
    end

    // Count edges while selected.
    always @(sclk) if (cs_n === 1'b0) begin : slave_edge
        reg leading, sample;
        if (sclk_edges == 0) t_first_edge = $realtime;
        t_last_edge = $realtime;
        sclk_edges  = sclk_edges + 1;
        leading = (sclk !== s_cpol);          // moved away from idle level
        sample  = leading ^ s_cpha;
        if (sample) begin
            slave_rx = {slave_rx[DATA_W-2:0], mosi};
        end else if (s_cpha) begin
            // Launch on the leading edge.
            slave_miso  = slave_shift[DATA_W-1];
            slave_shift = slave_shift << 1;
        end else begin
            // Advance on the trailing edge.
            slave_shift = slave_shift << 1;
            slave_miso  = slave_shift[DATA_W-1];
        end
    end

    // Transfer sequence.
    integer errors = 0;
    integer tests  = 0;
    integer mode_tests [0:3];

    // Functional coverage.
    // Cross mode and data pattern.
    localparam [DATA_W-1:0] ALL0 = {DATA_W{1'b0}};
    localparam [DATA_W-1:0] ALL1 = {DATA_W{1'b1}};
    localparam [DATA_W-1:0] ALT  = {(DATA_W + 1) / 2{2'b01}};   // ...0101
    localparam [DATA_W-1:0] ALTN = ~ALT;                         // ...1010
    localparam NPAT = 4;
    integer cov_mode_pat [0:3][0:NPAT-1];
    integer cov_ignored_start = 0;   // Ignore starts while busy.
    integer cov_reset_mid     = 0;   // Recover from mid-frame reset.

    function integer pattern_class(input [DATA_W-1:0] d);
        if (d == ALL0)                    pattern_class = 0;
        else if (d == ALL1)               pattern_class = 1;
        else if (d == ALT || d == ALTN)   pattern_class = 2;
        else                              pattern_class = 3;
    endfunction

    task do_transfer(input [1:0] mode, input [DATA_W-1:0] m_tx, input [DATA_W-1:0] s_tx);
        realtime setup_t, hold_t;
        begin
            // Trace requested payload.
            if ($test$plusargs("reg_trace"))
                $display("STIMULUS: mode=%0d mtx=%h stx=%h", mode, m_tx, s_tx);
            // Request consecutive transfers.
            s_cpol   = mode[1];
            s_cpha   = mode[0];
            slave_tx = s_tx;
            @(posedge clk);
            cpol    <= mode[1];
            cpha    <= mode[0];
            tx_data <= m_tx;
            start   <= 1'b1;
            @(negedge cs_n);
            @(posedge clk);
            start   <= 1'b0;
            @(posedge done);
            @(negedge clk);
            tests = tests + 1;
            mode_tests[mode] = mode_tests[mode] + 1;
            cov_mode_pat[mode][pattern_class(m_tx)] = cov_mode_pat[mode][pattern_class(m_tx)] + 1;

            if (rx_data !== s_tx) begin
                $display("FAIL mode %0d: master got %h, slave sent %h", mode, rx_data, s_tx);
                errors = errors + 1;
            end
            if (slave_rx !== m_tx) begin
                $display("FAIL mode %0d: slave got %h, master sent %h", mode, slave_rx, m_tx);
                errors = errors + 1;
            end
            if (sclk_edges !== 2 * DATA_W) begin
                $display("FAIL mode %0d: saw %0d SCLK edges, expected %0d", mode, sclk_edges, 2 * DATA_W);
                errors = errors + 1;
            end
            if (sclk !== mode[1] || cs_n !== 1'b1) begin
                $display("FAIL mode %0d: bus not idle after done (sclk=%b cs_n=%b)", mode, sclk, cs_n);
                errors = errors + 1;
            end
            setup_t = t_first_edge - t_cs_fall;
            hold_t  = t_cs_rise - t_last_edge;
            if (setup_t != CS_SETUP * T_CLK) begin
                $display("FAIL mode %0d: CS setup %0.1f ns, expected %0d clocks", mode, setup_t, CS_SETUP);
                errors = errors + 1;
            end
            if (hold_t != CS_HOLD * T_CLK) begin
                $display("FAIL mode %0d: CS hold %0.1f ns, expected %0d clocks", mode, hold_t, CS_HOLD);
                errors = errors + 1;
            end
        end
    endtask

    // Change inputs while busy.
    // Preserve the original payload.
    task start_while_busy(input [DATA_W-1:0] m_tx, input [DATA_W-1:0] s_tx);
        integer frames_before;
        begin
            // Trace busy request.
            if ($test$plusargs("reg_trace"))
                $display("STIMULUS: busy mtx=%h stx=%h", m_tx, s_tx);
            frames_before = u_checker.frames;
            s_cpol = 0; s_cpha = 0;
            slave_tx = s_tx;
            @(posedge clk);
            cpol <= 0; cpha <= 0; tx_data <= m_tx; start <= 1'b1;
            @(negedge cs_n);
            @(posedge clk);
            start <= 1'b0;
            repeat (3 * CLK_DIV) @(posedge clk);       // well inside the frame
            tx_data <= ~m_tx;
            start   <= 1'b1;
            @(posedge clk);
            start   <= 1'b0;
            @(posedge done);
            while (busy) @(posedge clk);                // wait out the idle gap
            repeat (2) @(posedge clk);
            if (slave_rx !== m_tx || rx_data !== s_tx || cs_n !== 1'b1
                || u_checker.frames != frames_before + 1) begin
                $display("FAIL start-while-busy: slave got %h (sent %h), master got %h (sent %h), frames %0d",
                         slave_rx, m_tx, rx_data, s_tx, u_checker.frames - frames_before);
                errors = errors + 1;
            end else
                cov_ignored_start = cov_ignored_start + 1;
        end
    endtask

    // Reset halfway through transmission.
    // Check recovery next frame.
    task reset_mid_transfer(input [1:0] mode);
        begin
            // Trace interrupted frame.
            if ($test$plusargs("reg_trace"))
                $display("STIMULUS: reset mode=%0d", mode);
            s_cpol = mode[1]; s_cpha = mode[0];
            slave_tx = 8'h5A;
            @(posedge clk);
            cpol <= mode[1]; cpha <= mode[0]; tx_data <= 8'hC3; start <= 1'b1;
            @(negedge cs_n);
            @(posedge clk);
            start <= 1'b0;
            repeat (DATA_W * CLK_DIV) @(posedge clk);   // about half way
            #1 rst_n = 1'b0;                             // asynchronous, between clock edges
            // Allow gate delays to settle.
            // Check before the next clock.
            #3;
            if (cs_n !== 1'b1 || sclk !== 1'b0 || busy !== 1'b0 || done !== 1'b0) begin
                $display("FAIL reset-mid-transfer: bus not idle in reset (cs_n=%b sclk=%b busy=%b done=%b)",
                         cs_n, sclk, busy, done);
                errors = errors + 1;
            end
            repeat (3) @(posedge clk);
            #1 rst_n = 1'b1;
            // Verify the next transfer.
            do_transfer(mode, 8'h3C, 8'hA5);
            cov_reset_mid = cov_reset_mid + 1;
        end
    endtask

    integer i, m, p, holes;
    integer random_seed, initial_seed;
    reg seeded;
    reg [1:0] random_mode;
    reg [DATA_W-1:0] random_mosi, random_miso;
    initial begin
        // Capture requested random seed.
        seeded = $value$plusargs("seed=%d", random_seed);
        if (seeded) begin
            initial_seed = random_seed;
            $display("Regression seed: %0d", initial_seed);
        end
        $dumpfile("build/tb_spi_master.vcd");
        $dumpvars(0, tb_spi_master);
        for (m = 0; m < 4; m = m + 1) mode_tests[m] = 0;
        s_cpol = 0; s_cpha = 0;

        repeat (3) @(posedge clk);
        rst_n = 1;

        for (m = 0; m < 4; m = m + 1)
            for (p = 0; p < NPAT; p = p + 1)
                cov_mode_pat[m][p] = 0;

        for (m = 0; m < 4; m = m + 1) begin
            do_transfer(m, 8'hA5, 8'h3C);
            do_transfer(m, ALL1,  ALL0);
            do_transfer(m, ALL0,  ALL1);
            do_transfer(m, ALT,   ALTN);
            do_transfer(m, ALTN,  ALT);
            do_transfer(m, 8'h81, 8'h7E);
        end
        // Randomize back-to-back transfers.
        for (i = 0; i < 100; i = i + 1) begin
            // Advance seeded traffic.
            if (seeded) begin
                random_mode = $random(random_seed);
                random_mosi = $random(random_seed);
                random_miso = $random(random_seed);
                do_transfer(random_mode, random_mosi, random_miso);
            end else
                do_transfer($random, $random, $random);
        end

        // corner cases
        start_while_busy(8'h96, 8'h69);
        for (m = 0; m < 4; m = m + 1)
            reset_mid_transfer(m);

        // Check every reachable bin.
        holes = 0;
        $display("Coverage (transfers per mode x MOSI pattern):");
        $display("  mode   all-0  all-1  alternating  other");
        for (m = 0; m < 4; m = m + 1) begin
            $display("  %0d      %5d  %5d  %11d  %5d", m,
                     cov_mode_pat[m][0], cov_mode_pat[m][1], cov_mode_pat[m][2], cov_mode_pat[m][3]);
            // Two-bit words exhaust named patterns.
            // Exclude the unreachable remainder.
            for (p = 0; p < NPAT; p = p + 1)
                if (cov_mode_pat[m][p] == 0 && !(p == 3 && DATA_W == 2)) holes = holes + 1;
        end
        $display("  start ignored while busy: %0d, reset mid-transfer recovered: %0d",
                 cov_ignored_start, cov_reset_mid);
        if (cov_ignored_start == 0) holes = holes + 1;
        if (cov_reset_mid != 4)     holes = holes + 1;
        if (holes != 0) begin
            $display("FAIL: %0d coverage holes", holes);
            errors = errors + holes;
        end

        errors = errors + timing_errors + u_checker.errors;
        $display("Protocol checker: %0d frames checked, %0d errors", u_checker.frames, u_checker.errors);
        $display("Transfers per mode: %0d %0d %0d %0d",
                 mode_tests[0], mode_tests[1], mode_tests[2], mode_tests[3]);
        if (errors == 0) $display("PASS: %0d transfers, 0 errors", tests);
        else             $display("FAILED: %0d errors in %0d transfers", errors, tests);
        $finish;
    end

    // Catch stalled simulations.
    initial begin
        #5_000_000;
        $display("FAIL: timeout");
        $finish;
    end

endmodule

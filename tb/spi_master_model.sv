// Cycle-accurate reference model of spi_master.
// It has no state machine: every output is computed from the number of clocks
// since the frame was accepted, so it shares no structure with the design.
// All outputs are compared on every falling clock edge, also during reset.

`timescale 1ns/1ps

module spi_master_model #(
    parameter DATA_W = 8, CLK_DIV = 4, CS_SETUP = 4, CS_HOLD = 4, CS_IDLE = 4
) (
    input wire clk, rst_n, start, cpol, cpha, miso,
    input wire [DATA_W-1:0] tx_data,
    // design outputs to check
    input wire [DATA_W-1:0] rx_data,
    input wire busy, done, sclk, mosi, cs_n
);
    localparam integer FIRST = 1 + CS_SETUP;                          // first SCLK edge
    localparam integer LAST  = FIRST + (2 * DATA_W - 1) * CLK_DIV;    // last SCLK edge
    localparam integer RISE  = LAST + CS_HOLD;                        // CS rises, done pulses
    localparam integer FREE  = RISE + CS_IDLE;                        // busy falls

    integer errors = 0, compared = 0, accepted = 0;
    integer t = -1;             // clocks since acceptance, -1 when idle
    integer n;                  // SCLK edges so far
    integer released = 0;       // clocks since reset release
    reg settled = 0;            // the first clock has applied the reset
    reg pol = 0, pha = 0;
    reg [DATA_W-1:0] tx = 0, rx = 0;
    reg [DATA_W-1:0] e_rx = 0;
    reg e_busy = 0, e_done = 0, e_sclk = 0, e_mosi = 0, e_cs_n = 1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            released = 0;
            t = -1;
            {e_rx, e_busy, e_done, e_sclk, e_mosi} = 0;
            e_cs_n = 1;
            if (clk) settled = 1;
        end else if (released < 2) begin
            released = released + 1;         // two-flop reset synchronizer
        end else begin
            if (t >= 0) t = t + 1;
            if (t > FREE) t = -1;
            if (t < 0 && start) begin
                t = 0; pol = cpol; pha = cpha; tx = tx_data;
                accepted = accepted + 1;
            end
            e_done = 0;
            if (t >= 0) begin
                n = (t < FIRST) ? 0 : (t >= LAST) ? 2 * DATA_W : (t - FIRST) / CLK_DIV + 1;
                e_busy = (t < FREE);
                e_cs_n = (t < 1 || t >= RISE);
                e_done = (t == RISE);
                e_sclk = pol ^ n[0];
                // CPHA 0 shows bit k until trailing edge k; CPHA 1 from leading edge k.
                if (!pha)       e_mosi = tx[DATA_W - 1 - ((n / 2 < DATA_W) ? n / 2 : DATA_W - 1)];
                else if (n > 0) e_mosi = tx[DATA_W - 1 - (n - 1) / 2];
                // MISO is taken on leading edges for CPHA 0, trailing edges for CPHA 1.
                if (t >= FIRST && t <= LAST && (t - FIRST) % CLK_DIV == 0 && n[0] != pha)
                    rx[DATA_W - 1 - (n - 1) / 2] = miso;
                if (t == RISE) e_rx = rx;
            end
        end
    end

    always @(negedge clk) if (settled) begin
        compared = compared + 1;
        if ({busy, done, sclk, mosi, cs_n, rx_data} !== {e_busy, e_done, e_sclk, e_mosi, e_cs_n, e_rx}) begin
            errors = errors + 1;
            if (errors <= 5)
                $display("FAIL model t=%0t clock %0d of frame: busy %b/%b done %b/%b sclk %b/%b mosi %b/%b cs_n %b/%b rx %h/%h (saw/expected)",
                         $time, t, busy, e_busy, done, e_done, sclk, e_sclk, mosi, e_mosi, cs_n, e_cs_n, rx_data, e_rx);
        end
    end
endmodule

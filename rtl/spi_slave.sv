// spi_slave.sv
// SPI slave that runs on its own system clock and oversamples the bus.
//
// SCLK, CS and MOSI come from another chip, so they are asynchronous to clk.
// Each one goes through a two-flop synchronizer before any logic looks at it.
// SCLK edges are then found by comparing the synchronized value with the
// value one clock earlier.
//
// Because of the synchronizers, MISO changes 2 to 3 slave clk cycles after
// the SCLK edge (or CS fall) that caused it. The master samples MISO half an
// SCLK period later, so for this slave clock period T_S:
//     half SCLK period  > 3 * T_S
//     CS setup time     > 3 * T_S   (CPHA = 0 puts the first bit out at CS fall)
//
// The mode (cpol, cpha) must be stable while CS is low.

`timescale 1ns/1ps

module spi_slave #(
    parameter DATA_W = 8
) (
    input  wire              clk,
    input  wire              rst_n,

    // configuration and user side (clk domain)
    input  wire              cpol,
    input  wire              cpha,
    input  wire [DATA_W-1:0] tx_data,   // loaded when CS falls
    output reg  [DATA_W-1:0] rx_data,
    output reg               rx_valid,  // one-cycle pulse when rx_data is updated

    // SPI pins (asynchronous to clk)
    input  wire              sclk,
    input  wire              cs_n,
    input  wire              mosi,
    output reg               miso,
    output wire              miso_oe    // drive MISO only while selected
);
    // Internal reset: asserts as soon as rst_n falls, releases in step with clk.
    wire rst_n_s;
    reset_sync u_reset_sync (.clk(clk), .rst_n_in(rst_n), .rst_n_out(rst_n_s));


    localparam CNT_W = $clog2(DATA_W + 1);

    generate
        if (DATA_W < 2) begin : g_bad_data_w
            $error("spi_slave: DATA_W must be >= 2, got %0d", DATA_W);
            initial $fatal(1, "spi_slave: DATA_W must be >= 2, got %0d", DATA_W);
        end
    endgenerate

    // ---------------- synchronizers ----------------
    // [0] and [1] are the two synchronizer flops; [2] is the previous value
    // of [1], used only for edge detection.
    reg [2:0] sclk_s;
    reg [2:0] cs_s;
    reg [1:0] mosi_s;

    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) begin
            sclk_s <= 3'b000;
            cs_s   <= 3'b111;
            mosi_s <= 2'b00;
        end else begin
            sclk_s <= {sclk_s[1:0], sclk};
            cs_s   <= {cs_s[1:0],   cs_n};
            mosi_s <= {mosi_s[0],   mosi};
        end
    end

    wire selected  = ~cs_s[1];
    wire cs_fall   =  cs_s[2] & ~cs_s[1];
    wire sclk_rise = ~sclk_s[2] &  sclk_s[1];
    wire sclk_fall =  sclk_s[2] & ~sclk_s[1];

    wire leading   = cpol ? sclk_fall : sclk_rise;
    wire trailing  = cpol ? sclk_rise : sclk_fall;
    // Qualify samples with CS as it was one clock earlier. If the last SCLK
    // edge and the CS rising edge come out of the synchronizers in the same
    // clock, the last bit still counts.
    wire sample    = ~cs_s[2] & (cpha ? trailing : leading);
    wire shift     = selected & (cpha ? leading  : trailing);

    assign miso_oe = selected;

    // ---------------- shift registers ----------------
    reg [DATA_W-1:0] tx_shift;
    /* verilator lint_off UNUSEDSIGNAL */
    reg [DATA_W-1:0] rx_shift;    // top bit is never read: rx_data takes the last bit straight from MOSI
    /* verilator lint_on UNUSEDSIGNAL */
    reg [CNT_W-1:0]  bit_cnt;

    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) begin
            tx_shift <= 0;
            rx_shift <= 0;
            rx_data  <= 0;
            rx_valid <= 1'b0;
            bit_cnt  <= 0;
            miso     <= 1'b0;
        end else begin
            rx_valid <= 1'b0;

            if (cs_fall) begin
                bit_cnt <= 0;
                if (!cpha) begin
                    // cpha 0: first bit must be on MISO before the first edge
                    miso     <= tx_data[DATA_W-1];
                    tx_shift <= tx_data << 1;
                end else begin
                    tx_shift <= tx_data;
                end
            end else begin
                if (sample) begin
                    rx_shift <= {rx_shift[DATA_W-2:0], mosi_s[1]};
                    bit_cnt  <= bit_cnt + 1'b1;
                    if (bit_cnt == CNT_W'(DATA_W - 1)) begin
                        rx_data  <= {rx_shift[DATA_W-2:0], mosi_s[1]};
                        rx_valid <= 1'b1;
                    end
                end
                if (shift) begin
                    miso     <= tx_shift[DATA_W-1];
                    tx_shift <= tx_shift << 1;
                end
            end
        end
    end

endmodule

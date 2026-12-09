// spi_master.sv
// Day 1: a simple SPI master, mode 0 only (CPOL = 0, CPHA = 0).
//
//   - SCLK idles low.
//   - MOSI changes on the falling edge of SCLK.
//   - MISO is sampled on the rising edge of SCLK.
//   - The most significant bit is sent first.
//
// SCLK frequency = clk frequency / (2 * CLK_DIV).

`timescale 1ns/1ps

module spi_master #(
    parameter DATA_W  = 8,
    parameter CLK_DIV = 4      // system clocks per half SCLK period, must be >= 2
) (
    input  wire              clk,
    input  wire              rst_n,

    // user side
    input  wire              start,     // one-cycle pulse to begin a transfer
    input  wire [DATA_W-1:0] tx_data,
    output reg  [DATA_W-1:0] rx_data,
    output reg               busy,
    output reg               done,      // one-cycle pulse when rx_data is valid

    // SPI pins
    output reg               sclk,
    output reg               mosi,
    input  wire              miso,
    output reg               cs_n
);

    localparam CNT_W = $clog2(CLK_DIV);
    localparam BIT_W = $clog2(DATA_W + 1);

    reg [CNT_W-1:0]  div_cnt;
    reg [BIT_W-1:0]  bit_cnt;     // rising edges seen so far in this transfer
    reg [DATA_W-1:0] tx_shift;
    reg [DATA_W-1:0] rx_shift;

    // one-cycle pulse every CLK_DIV system clocks while busy
    wire half_tick = busy && (div_cnt == CNT_W'(CLK_DIV - 1));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_cnt  <= 0;
            bit_cnt  <= 0;
            tx_shift <= 0;
            rx_shift <= 0;
            rx_data  <= 0;
            busy     <= 1'b0;
            done     <= 1'b0;
            sclk     <= 1'b0;
            mosi     <= 1'b0;
            cs_n     <= 1'b1;
        end else begin
            done <= 1'b0;

            if (!busy) begin
                if (start) begin
                    busy     <= 1'b1;
                    cs_n     <= 1'b0;
                    div_cnt  <= 0;
                    bit_cnt  <= 0;
                    // mode 0: first bit must be on MOSI before the first rising edge
                    mosi     <= tx_data[DATA_W-1];
                    tx_shift <= tx_data << 1;
                end
            end else begin
                if (half_tick) begin
                    div_cnt <= 0;
                    sclk    <= ~sclk;

                    if (!sclk) begin
                        // rising edge of SCLK: sample MISO
                        rx_shift <= {rx_shift[DATA_W-2:0], miso};
                        bit_cnt  <= bit_cnt + 1'b1;
                    end else begin
                        // falling edge of SCLK: put the next bit on MOSI
                        if (bit_cnt == BIT_W'(DATA_W)) begin
                            // last falling edge: transfer is over
                            busy    <= 1'b0;
                            done    <= 1'b1;
                            cs_n    <= 1'b1;
                            rx_data <= rx_shift;
                        end else begin
                            mosi     <= tx_shift[DATA_W-1];
                            tx_shift <= tx_shift << 1;
                        end
                    end
                end else begin
                    div_cnt <= div_cnt + 1'b1;
                end
            end
        end
    end

endmodule

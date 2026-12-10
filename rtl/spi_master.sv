// spi_master.sv
// SPI master supporting all four SPI modes, with programmable CS timing.
//
// On start, SCLK moves to the new idle level (cpol) one clock before CS
// falls, so SCLK never changes in the same instant as CS.
//
//   cpol = idle level of SCLK.
//   cpha = 0: sample on the leading SCLK edge, change data on the trailing edge.
//              The first bit is on MOSI as soon as CS goes low.
//   cpha = 1: change data on the leading SCLK edge, sample on the trailing edge.
//
//   mode 0 = cpol 0, cpha 0     mode 1 = cpol 0, cpha 1
//   mode 2 = cpol 1, cpha 0     mode 3 = cpol 1, cpha 1
//
// Data is sent most significant bit first.
// SCLK frequency = clk frequency / (2 * CLK_DIV).
//
// CS timing, all in system clock cycles:
//   CS_SETUP: CS falling edge to first SCLK edge          (exact, >= 1)
//   CS_HOLD : last SCLK edge to CS rising edge            (exact, >= 1)
//   CS_IDLE : CS stays high at least this long between transfers (>= 1).
//             With start held high, the actual gap is CS_IDLE + 2 clocks.

`timescale 1ns/1ps

module spi_master #(
    parameter DATA_W   = 8,
    parameter CLK_DIV  = 4,     // system clocks per half SCLK period, >= 2
    parameter CS_SETUP = 4,
    parameter CS_HOLD  = 4,
    parameter CS_IDLE  = 4
) (
    input  wire              clk,
    input  wire              rst_n,

    // user side
    input  wire              start,     // begin a transfer; ignored while busy
    input  wire              cpol,      // sampled when start is accepted
    input  wire              cpha,      // sampled when start is accepted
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

    localparam [1:0] S_IDLE  = 2'd0,
                     S_SETUP = 2'd1,
                     S_XFER  = 2'd2,
                     S_HOLD  = 2'd3;

    localparam CNT_W  = $clog2(CLK_DIV);
    localparam WAIT_W = 8;                      // CS_SETUP/HOLD/IDLE up to 255
    localparam EDGE_W = $clog2(2 * DATA_W);
    localparam [EDGE_W-1:0] LAST_EDGE = EDGE_W'(2 * DATA_W - 1);

    reg [1:0]        state;
    reg [CNT_W-1:0]  div_cnt;
    reg [WAIT_W-1:0] wait_cnt;
    reg [EDGE_W-1:0] edge_cnt;    // which SCLK edge comes next, 0 .. 2*DATA_W-1
    reg              in_gap;      // CS just went high, waiting out CS_IDLE
    reg              cpha_q;
    reg [DATA_W-1:0] tx_shift;
    reg [DATA_W-1:0] rx_shift;

    // An SCLK edge happens on this clock. The first edge comes from the
    // SETUP state so that CS_SETUP is exact; the rest come from the divider.
    wire first_edge = (state == S_SETUP) && (wait_cnt == WAIT_W'(CS_SETUP));
    wire next_edge  = (state == S_XFER)  && (div_cnt  == CNT_W'(CLK_DIV - 1));
    wire do_edge    = first_edge || next_edge;

    // Even edges are leading edges, odd edges are trailing edges.
    wire leading     = ~edge_cnt[0];
    wire sample_edge = leading ^ cpha_q;   // cpha 0: leading, cpha 1: trailing

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= S_IDLE;
            div_cnt  <= 0;
            wait_cnt <= 0;
            edge_cnt <= 0;
            in_gap   <= 1'b0;
            cpha_q   <= 1'b0;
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

            case (state)
                S_IDLE: begin
                    if (in_gap) begin
                        // keep CS high for at least CS_IDLE clocks
                        if (wait_cnt == WAIT_W'(CS_IDLE)) begin
                            in_gap <= 1'b0;
                            busy   <= 1'b0;
                        end else begin
                            wait_cnt <= wait_cnt + 1'b1;
                        end
                    end else begin
                        if (start) begin
                            // Set SCLK to the new idle level now, but drop CS one
                            // clock later, so SCLK never moves in the same instant
                            // as CS (a slave could count that as an edge).
                            busy     <= 1'b1;
                            sclk     <= cpol;
                            cpha_q   <= cpha;
                            edge_cnt <= 0;
                            wait_cnt <= 0;
                            state    <= S_SETUP;
                            if (!cpha) begin
                                // cpha 0: first bit must be on MOSI before the first edge
                                mosi     <= tx_data[DATA_W-1];
                                tx_shift <= tx_data << 1;
                            end else begin
                                tx_shift <= tx_data;
                            end
                        end
                    end
                end

                S_SETUP: begin
                    if (wait_cnt == 0)
                        cs_n <= 1'b0;
                    if (!first_edge)
                        wait_cnt <= wait_cnt + 1'b1;
                end

                S_XFER: begin
                    if (!next_edge)
                        div_cnt <= div_cnt + 1'b1;
                end

                S_HOLD: begin
                    if (wait_cnt == WAIT_W'(CS_HOLD)) begin
                        cs_n     <= 1'b1;
                        done     <= 1'b1;
                        rx_data  <= rx_shift;
                        state    <= S_IDLE;
                        in_gap   <= 1'b1;
                        wait_cnt <= 1;
                    end else begin
                        wait_cnt <= wait_cnt + 1'b1;
                    end
                end
            endcase

            // ---------------- SCLK edge ----------------
            if (do_edge) begin
                sclk     <= ~sclk;
                div_cnt  <= 0;
                edge_cnt <= edge_cnt + 1'b1;

                if (sample_edge)
                    rx_shift <= {rx_shift[DATA_W-2:0], miso};
                else if (!(cpha_q == 1'b0 && edge_cnt == LAST_EDGE)) begin
                    // shift edge; with cpha 0 the last trailing edge has nothing left to send
                    mosi     <= tx_shift[DATA_W-1];
                    tx_shift <= tx_shift << 1;
                end

                if (edge_cnt == LAST_EDGE) begin
                    state    <= S_HOLD;
                    wait_cnt <= 1;
                end else begin
                    state    <= S_XFER;
                end
            end
        end
    end

endmodule

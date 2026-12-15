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
    parameter CS_IDLE  = 4,
    parameter RX_INDEXED = 0    // 1 writes just the sampled bit, MSB first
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
    // Internal reset: asserts as soon as rst_n falls, releases in step with clk.
    wire rst_n_s;
    reset_sync u_reset_sync (.clk(clk), .rst_n_in(rst_n), .rst_n_out(rst_n_s));


    localparam [1:0] S_IDLE  = 2'd0,
                     S_SETUP = 2'd1,
                     S_XFER  = 2'd2,
                     S_HOLD  = 2'd3;

    localparam CNT_W  = (CLK_DIV > 2) ? $clog2(CLK_DIV) : 1;   // never 0 bits, so the CLK_DIV check below can report
    localparam WAIT_W = 8;                      // CS_SETUP/HOLD/IDLE up to 255 (checked below)
    localparam EDGE_W = $clog2(2 * DATA_W);
    localparam [EDGE_W-1:0] LAST_EDGE = EDGE_W'(2 * DATA_W - 1);

    // ---------------- parameter checks ----------------
    // Stop at compile time on settings the logic cannot handle. Icarus 12
    // ignores elaboration-time $error, so each check also has a $fatal
    // at time 0 for simulation.
    generate
        if (DATA_W < 2) begin : g_bad_data_w
            $error("spi_master: DATA_W must be >= 2, got %0d", DATA_W);
            initial $fatal(1, "spi_master: DATA_W must be >= 2, got %0d", DATA_W);
        end
        if (CLK_DIV < 2) begin : g_bad_clk_div
            $error("spi_master: CLK_DIV must be >= 2, got %0d", CLK_DIV);
            initial $fatal(1, "spi_master: CLK_DIV must be >= 2, got %0d", CLK_DIV);
        end
        if (CS_SETUP < 1 || CS_SETUP > 255) begin : g_bad_cs_setup
            $error("spi_master: CS_SETUP must be 1..255, got %0d", CS_SETUP);
            initial $fatal(1, "spi_master: CS_SETUP must be 1..255, got %0d", CS_SETUP);
        end
        if (CS_HOLD < 1 || CS_HOLD > 255) begin : g_bad_cs_hold
            $error("spi_master: CS_HOLD must be 1..255, got %0d", CS_HOLD);
            initial $fatal(1, "spi_master: CS_HOLD must be 1..255, got %0d", CS_HOLD);
        end
        if (CS_IDLE < 1 || CS_IDLE > 255) begin : g_bad_cs_idle
            $error("spi_master: CS_IDLE must be 1..255, got %0d", CS_IDLE);
            initial $fatal(1, "spi_master: CS_IDLE must be 1..255, got %0d", CS_IDLE);
        end
    endgenerate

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
    //
    // Timing closure (day 8): comparing the 8-bit wait_cnt with CS_SETUP and
    // then steering every shift register from the result was the slowest
    // path in the block. The compare is now done one clock early (against
    // CS_SETUP - 1) and its result registered, so first_edge comes straight
    // from a flip-flop. Cycle behavior is unchanged.
    reg  first_edge_q;
    wire first_edge = first_edge_q;
    wire next_edge  = (state == S_XFER)  && (div_cnt  == CNT_W'(CLK_DIV - 1));
    wire do_edge    = first_edge || next_edge;

    // Even edges are leading edges, odd edges are trailing edges.
    wire leading     = ~edge_cnt[0];
    wire sample_edge = leading ^ cpha_q;   // cpha 0: leading, cpha 1: trailing

    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) begin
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
            first_edge_q <= 1'b0;
            sclk     <= 1'b0;
            mosi     <= 1'b0;
            cs_n     <= 1'b1;
        end else begin
            done         <= 1'b0;
            first_edge_q <= 1'b0;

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
                    if (!first_edge) begin
                        wait_cnt <= wait_cnt + 1'b1;
                        // wait_cnt reaches CS_SETUP next clock: flag it now
                        if (wait_cnt == WAIT_W'(CS_SETUP - 1))
                            first_edge_q <= 1'b1;
                    end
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

                if (sample_edge) begin
                    // Both edges of bit i share the same upper counter bits.
                    // All positions are overwritten before rx_data is committed.
                    if (RX_INDEXED != 0)
                        rx_shift[DATA_W-1-(32'(edge_cnt) >> 1)] <= miso;
                    else
                        rx_shift <= {rx_shift[DATA_W-2:0], miso};
                end else if (!(cpha_q == 1'b0 && edge_cnt == LAST_EDGE)) begin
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

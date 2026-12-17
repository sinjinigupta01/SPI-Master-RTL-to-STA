// Four SPI modes, MSB first.
// CPOL sets SCLK idle level.
// CPHA selects the sampling edge.
// Zero samples on leading edges.
// One samples on trailing edges.
// SCLK = clk/(2*CLK_DIV).
// CS timing uses system clocks.
// Continuous requests wait CS_IDLE+2 clocks.

`timescale 1ns/1ps

module spi_master #(
    parameter DATA_W   = 8,
    parameter CLK_DIV  = 4,     // Half-period, minimum two clocks.
    parameter CS_SETUP = 4,
    parameter CS_HOLD  = 4,
    parameter CS_IDLE  = 4,
    parameter RX_INDEXED = 0    // Update only the sampled bit.
) (
    input  wire              clk,
    input  wire              rst_n,

    // Local control signals.
    input  wire              start,     // Accept only when idle.
    input  wire              cpol,      // sampled when start is accepted
    input  wire              cpha,      // sampled when start is accepted
    input  wire [DATA_W-1:0] tx_data,
    output reg  [DATA_W-1:0] rx_data,
    output reg               busy,
    output reg               done,      // Pulse when RX completes.

    // SPI pins
    output reg               sclk,
    output reg               mosi,
    input  wire              miso,
    output reg               cs_n
);
    // Synchronize reset release.
    wire rst_n_s;
    reset_sync u_reset_sync (.clk(clk), .rst_n_in(rst_n), .rst_n_out(rst_n_s));


    localparam [1:0] S_IDLE  = 2'd0,
                     S_SETUP = 2'd1,
                     S_XFER  = 2'd2,
                     S_HOLD  = 2'd3;

    localparam CNT_W  = (CLK_DIV > 2) ? $clog2(CLK_DIV) : 1;   // Keep invalid widths representable.
    localparam WAIT_W = 8;                      // Timing limit: 255 cycles.
    localparam EDGE_W = $clog2(2 * DATA_W);
    localparam [EDGE_W-1:0] LAST_EDGE = EDGE_W'(2 * DATA_W - 1);

    // Validate parameters.
    // Icarus needs time-zero checks.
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
    reg [EDGE_W-1:0] edge_cnt;    // Next SCLK edge index.
    reg              in_gap;      // Enforce minimum CS idle time.
    reg              cpha_q;
    reg [DATA_W-1:0] tx_shift;
    reg [DATA_W-1:0] rx_shift;

    // Precompute the first edge.
    // Later edges use the divider.
    reg  first_edge_q;
    wire first_edge = first_edge_q;
    wire next_edge  = (state == S_XFER)  && (div_cnt  == CNT_W'(CLK_DIV - 1));
    wire do_edge    = first_edge || next_edge;

    // Even indices mark leading edges.
    wire leading     = ~edge_cnt[0];
    wire sample_edge = leading ^ cpha_q;   // CPHA selects the sampling edge.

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
                        // Keep CS high between frames.
                        if (wait_cnt == WAIT_W'(CS_IDLE)) begin
                            in_gap <= 1'b0;
                            busy   <= 1'b0;
                        end else begin
                            wait_cnt <= wait_cnt + 1'b1;
                        end
                    end else begin
                        if (start) begin
                            // Settle SCLK before asserting CS.
                            busy     <= 1'b1;
                            sclk     <= cpol;
                            cpha_q   <= cpha;
                            edge_cnt <= 0;
                            wait_cnt <= 0;
                            state    <= S_SETUP;
                            if (!cpha) begin
                                // Preload MOSI for CPHA zero.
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
                        // Flag the next cycle.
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

            // Advance on SCLK edges.
            if (do_edge) begin
                sclk     <= ~sclk;
                div_cnt  <= 0;
                edge_cnt <= edge_cnt + 1'b1;

                if (sample_edge) begin
                    // Two edges share each index.
                    // Every bit gets overwritten.
                    if (RX_INDEXED != 0)
                        rx_shift[DATA_W-1-(32'(edge_cnt) >> 1)] <= miso;
                    else
                        rx_shift <= {rx_shift[DATA_W-2:0], miso};
                end else if (!(cpha_q == 1'b0 && edge_cnt == LAST_EDGE)) begin
                    // Skip the final trailing shift.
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

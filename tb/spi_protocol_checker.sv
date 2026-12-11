// spi_protocol_checker.sv
// Watches the four SPI wires and checks the rules any SPI bus must follow,
// no matter which master or slave is connected. Used by both testbenches.
//
// Checks (each is an assertion that counts a failure):
//   1. SCLK and CS_N are never X or Z after reset.
//   2. SCLK never changes in the same instant CS_N changes.
//   3. MOSI never changes in the same instant as a sample edge.
//   4. MISO is 0 or 1 (not X or Z) at every sample edge.
//   5. Exactly 2 * DATA_W SCLK edges happen while CS_N is low.
//   6. SCLK is at the CPOL idle level when CS_N falls and when it rises.

`timescale 1ns/1ps

module spi_protocol_checker #(
    parameter DATA_W = 8
) (
    input wire rst_n,
    input wire cpol,     // mode the bus is supposed to be in
    input wire cpha,
    input wire sclk,
    input wire cs_n,
    input wire mosi,
    input wire miso
);

    integer errors = 0;
    integer frames = 0;      // completed CS-low windows

    realtime t_cs_change   = -1.0e9;
    realtime t_sclk_change = -1.0e9;
    realtime t_mosi_change = -1.0e9;
    realtime t_sample_edge = -1.0e9;
    integer  edges = 0;
    reg      f_cpol, f_cpha;  // mode captured when CS falls

    // 1. no X or Z on the control wires once out of reset.
    //    (Reduction XOR gives X if any bit is X or Z. Icarus 12 gets
    //    $isunknown wrong on concatenations, so it is not used here.)
    always @(sclk or cs_n) if (rst_n) begin
        assert ((^{sclk, cs_n}) !== 1'bx)
            else begin $error("checker: SCLK/CS_N unknown (sclk=%b cs_n=%b)", sclk, cs_n); errors = errors + 1; end
    end

    // 2. SCLK and CS_N never move together
    always @(cs_n) if (rst_n) begin
        t_cs_change = $realtime;
        assert (t_sclk_change != $realtime)
            else begin $error("checker: CS_N changed in the same instant as SCLK"); errors = errors + 1; end

        if (cs_n === 1'b0) begin
            f_cpol = cpol;
            f_cpha = cpha;
            edges  = 0;
            // 6. idle level at the start of a frame
            assert (sclk === cpol)
                else begin $error("checker: SCLK=%b at CS fall, CPOL=%b", sclk, cpol); errors = errors + 1; end
        end else if (cs_n === 1'b1) begin
            frames = frames + 1;
            // 5. edge count
            assert (edges == 2 * DATA_W)
                else begin $error("checker: %0d SCLK edges in frame, expected %0d", edges, 2 * DATA_W); errors = errors + 1; end
            // 6. idle level at the end of a frame
            assert (sclk === f_cpol)
                else begin $error("checker: SCLK=%b at CS rise, CPOL=%b", sclk, f_cpol); errors = errors + 1; end
        end
    end

    always @(sclk) if (rst_n) begin : sclk_edge
        reg leading;
        t_sclk_change = $realtime;
        assert (t_cs_change != $realtime)
            else begin $error("checker: SCLK changed in the same instant as CS_N"); errors = errors + 1; end

        if (cs_n === 1'b0) begin
            edges   = edges + 1;
            leading = (sclk !== f_cpol);
            if (leading ^ f_cpha) begin
                t_sample_edge = $realtime;
                // 3. MOSI stable at the sample edge
                assert (t_mosi_change != $realtime)
                    else begin $error("checker: MOSI changed on a sample edge"); errors = errors + 1; end
                // 4. MISO driven at the sample edge
                assert ((^miso) !== 1'bx)
                    else begin $error("checker: MISO is %b at a sample edge", miso); errors = errors + 1; end
            end
        end
    end

    always @(mosi) if (rst_n && cs_n === 1'b0) begin
        t_mosi_change = $realtime;
        assert (t_sample_edge != $realtime)
            else begin $error("checker: MOSI changed on a sample edge"); errors = errors + 1; end
    end

endmodule

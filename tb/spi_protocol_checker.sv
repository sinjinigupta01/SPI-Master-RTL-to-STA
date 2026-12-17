// Check externally visible SPI timing.

`timescale 1ns/1ps

module spi_protocol_checker #(
    parameter DATA_W = 8
) (
    input wire rst_n,
    input wire cpol,     // Expected clock polarity.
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

    // Reject unknown control signals.
    // Reduction XOR catches unknowns.
    always @(sclk or cs_n) if (rst_n) begin
        assert ((^{sclk, cs_n}) !== 1'bx)
            else begin $error("checker: SCLK/CS_N unknown (sclk=%b cs_n=%b)", sclk, cs_n); errors = errors + 1; end
    end

    // Separate SCLK and CS transitions.
    always @(cs_n) if (rst_n) begin
        t_cs_change = $realtime;
        assert (t_sclk_change != $realtime)
            else begin $error("checker: CS_N changed in the same instant as SCLK"); errors = errors + 1; end

        if (cs_n === 1'b0) begin
            f_cpol = cpol;
            f_cpha = cpha;
            edges  = 0;
            // Check initial clock polarity.
            assert (sclk === cpol)
                else begin $error("checker: SCLK=%b at CS fall, CPOL=%b", sclk, cpol); errors = errors + 1; end
        end else if (cs_n === 1'b1) begin
            frames = frames + 1;
            // Count both edges per bit.
            assert (edges == 2 * DATA_W)
                else begin $error("checker: %0d SCLK edges in frame, expected %0d", edges, 2 * DATA_W); errors = errors + 1; end
            // Check final clock polarity.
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
                // MOSI must remain stable.
                assert (t_mosi_change != $realtime)
                    else begin $error("checker: MOSI changed on a sample edge"); errors = errors + 1; end
                // MISO must be driven.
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

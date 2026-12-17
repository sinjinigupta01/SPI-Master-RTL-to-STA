// Assert immediately, even without clocks.
// Release after two rising edges.
`timescale 1ns/1ps

module reset_sync (
    input  wire clk,
    input  wire rst_n_in,    // asynchronous, from outside the block
    output wire rst_n_out    // asserts asynchronously, deasserts on clk
);

    reg release_meta, release_sync;

    always @(posedge clk or negedge rst_n_in) begin
        if (!rst_n_in) begin
            release_meta <= 1'b0;
            release_sync <= 1'b0;
        end else begin
            release_meta <= 1'b1;
            release_sync <= release_meta;
        end
    end

    // Only stage two drives reset.
    assign rst_n_out = release_sync;
endmodule

// Assert immediately, even without clocks.
// Release after two rising edges.
`timescale 1ns/1ps

module reset_sync (
    input  wire clk,
    input  wire rst_n_in,    // asynchronous, from outside the block
    // Preserve the synthesis selection target.
    (* keep *) output reg rst_n_out    // asserts asynchronously, deasserts on clk
);

    reg release_meta;

    always @(posedge clk or negedge rst_n_in) begin
        if (!rst_n_in) begin
            release_meta <= 1'b0;
            rst_n_out <= 1'b0;
        end else begin
            release_meta <= 1'b1;
            rst_n_out <= release_meta;
        end
    end

endmodule

// Assert reset immediately, even when the clock is stopped. On release,
// shift in two ones so only the second stage drives the local reset.
`timescale 1ns/1ps

module reset_sync (
    input  wire clk,
    input  wire rst_n_in,    // asynchronous, from outside the block
    output wire rst_n_out    // asserts asynchronously, deasserts on clk
);

    reg [1:0] sync;

    always @(posedge clk or negedge rst_n_in) begin
        if (!rst_n_in) sync <= 2'b00;
        else           sync <= {sync[0], 1'b1};
    end

    assign rst_n_out = sync[1];

endmodule

// reset_sync.sv
// Reset synchronizer: asynchronous assert, synchronous deassert.
//
// rst_n_in can go low at any time and rst_n_out follows at once (through
// the flops' asynchronous clear), so reset still works with no clock. When
// rst_n_in goes high, rst_n_out goes high only after two clk edges, always
// right after a clock edge. Every flop in the block then leaves reset in the
// same clock cycle, and none sees reset release too close to its clock edge
// (a recovery/removal violation that could leave flops in different states).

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

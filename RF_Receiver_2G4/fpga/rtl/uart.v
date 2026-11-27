// 8N1 UART, fixed divider. Default 100 MHz / 50 = 2 Mbaud (FT230X/CP2102N OK).
`timescale 1ps/1ps
`default_nettype none
module uart_rx #(parameter DIV = 50) (
    input  wire       clk,
    input  wire       rx_async,
    output reg  [7:0] data = 8'd0,
    output reg        valid = 1'b0
);
    wire rx;
    sync_bit #(.STAGES(2), .INIT(1'b1)) u_s (.clk(clk), .d(rx_async), .q(rx));
    reg [15:0] cnt = 0;
    reg [3:0]  bitn = 0;
    reg        busy = 0;
    reg [7:0]  sh = 0;
    always @(posedge clk) begin
        valid <= 1'b0;
        if (!busy) begin
            if (!rx) begin busy <= 1'b1; cnt <= DIV/2; bitn <= 0; end
        end else if (cnt == DIV - 1) begin
            cnt <= 0;
            bitn <= bitn + 1'b1;
            if (bitn == 0) begin
                if (rx) busy <= 1'b0;                       // false start
            end else if (bitn <= 8) sh <= {rx, sh[7:1]};
            else begin
                busy <= 1'b0;
                if (rx) begin data <= sh; valid <= 1'b1; end // stop bit OK
            end
        end else cnt <= cnt + 1'b1;
    end
endmodule

module uart_tx #(parameter DIV = 50) (
    input  wire       clk,
    input  wire [7:0] data,
    input  wire       start,
    output wire       ready,
    output reg        tx = 1'b1
);
    reg [15:0] cnt = 0;
    reg [3:0]  bitn = 0;
    reg [9:0]  sh = 10'h3FF;
    reg        busy = 0;
    assign ready = !busy;
    always @(posedge clk) begin
        if (!busy) begin
            if (start) begin sh <= {1'b1, data, 1'b0}; busy <= 1'b1; cnt <= 0; bitn <= 0; end
        end else if (cnt == DIV - 1) begin
            cnt <= 0;
            sh  <= {1'b1, sh[9:1]};
            bitn <= bitn + 1'b1;
            if (bitn == 9) busy <= 1'b0;
        end else cnt <= cnt + 1'b1;
        tx <= busy ? sh[0] : 1'b1;
    end
endmodule
`default_nettype wire

// Shared SPI master for the board's slow-control devices (mode 0, MSB first).
//
//   dev 0 : AD9467  3-wire (CSB, SCLK, SDIO bidirectional). 24-bit frames:
//           {R/W, W1:W0 = 00, A[12:0], D[7:0]}. For reads SDIO is released
//           after the 16-bit instruction and 8 bits are sampled on SCLK rise.
//   dev 1 : ADF4351 #1 (ADC sample clock)  -- CLK/DATA/LE, 32-bit words
//   dev 2 : ADF4351 #2 (LO)                -- CLK/DATA/LE, 32-bit words
//   dev 3 : HMC624A step attenuator        -- CLK/SERIN/LE, 6-bit words
//   ADF4351/HMC624A latch on the rising edge of LE after the last bit.
`timescale 1ps/1ps
`default_nettype none
module spi_master #(
    parameter HALF = 10                      // SCLK half period in clk cycles
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [1:0]  dev,
    input  wire [5:0]  nbits,                 // 1..32
    input  wire [31:0] data,                  // right-aligned
    input  wire        rd,                    // dev 0 only
    output reg         busy = 1'b0,
    output reg         done = 1'b0,
    output reg  [7:0]  rdata = 8'd0,

    output reg         sclk = 1'b0,
    output reg         mosi = 1'b0,
    output reg         sdio_o = 1'b0,
    output reg         sdio_oe = 1'b0,
    input  wire        sdio_i,
    output reg         adc_csb = 1'b1,
    output reg         le_clk = 1'b0,
    output reg         le_lo  = 1'b0,
    output reg         le_dsa = 1'b0
);
    localparam S_IDLE = 0, S_SETUP = 1, S_HIGH = 2, S_LOW = 3, S_LE = 4, S_END = 5;
    reg [2:0]  st = S_IDLE;
    reg [15:0] tick = 0;
    reg [31:0] sh = 0;
    reg [5:0]  left = 0;
    reg [5:0]  idx = 0;                       // bits already sent
    reg [1:0]  d = 0;
    reg        r = 0;
    wire       ht = (tick == HALF - 1);

    always @(posedge clk) begin
        done <= 1'b0;
        tick <= ht ? 16'd0 : tick + 1'b1;
        if (rst) begin
            st <= S_IDLE; busy <= 1'b0; adc_csb <= 1'b1; sclk <= 1'b0;
            le_clk <= 1'b0; le_lo <= 1'b0; le_dsa <= 1'b0; sdio_oe <= 1'b0;
        end else case (st)
        S_IDLE: if (start) begin
            busy <= 1'b1; d <= dev; r <= rd & (dev == 2'd0);
            sh   <= data << (6'd32 - nbits);
            left <= nbits; idx <= 0; tick <= 0;
            if (dev == 2'd0) adc_csb <= 1'b0;
            st <= S_SETUP;
        end
        S_SETUP: if (ht) begin
            if (d == 2'd0) begin
                sdio_o  <= sh[31];
                sdio_oe <= !(r && idx >= 16);
            end else mosi <= sh[31];
            st <= S_HIGH;
        end
        S_HIGH: if (ht) begin
            sclk <= 1'b1;
            if (r && idx >= 16) rdata <= {rdata[6:0], sdio_i};
            st <= S_LOW;
        end
        S_LOW: if (ht) begin
            sclk <= 1'b0;
            if (r && idx == 15) sdio_oe <= 1'b0;   // release SDIO on 16th falling edge
            sh   <= sh << 1;
            idx  <= idx + 1'b1;
            left <= left - 1'b1;
            st   <= (left == 1) ? S_LE : S_SETUP;
        end
        S_LE: if (ht) begin
            case (d)
                2'd0: begin adc_csb <= 1'b1; sdio_oe <= 1'b0; end
                2'd1: le_clk <= 1'b1;
                2'd2: le_lo  <= 1'b1;
                2'd3: le_dsa <= 1'b1;
            endcase
            st <= S_END;
        end
        S_END: if (ht) begin
            le_clk <= 1'b0; le_lo <= 1'b0; le_dsa <= 1'b0;
            busy <= 1'b0; done <= 1'b1; st <= S_IDLE;
        end
        default: st <= S_IDLE;
        endcase
    end
endmodule
`default_nettype wire

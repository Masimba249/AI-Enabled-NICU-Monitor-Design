// Dual-clock FIFO with Gray-coded pointers (Cummings style).
// Used to move ADC words from the regional BUFR domain (ISERDES CLKDIV) into
// the global DSP clock, which is the same frequency (MMCM locked to DCO) but
// has an unknown phase.
`timescale 1ps/1ps
`default_nettype none
module async_fifo #(
    parameter W  = 34,
    parameter AW = 4            // depth = 2**AW
) (
    input  wire          wclk,
    input  wire          wrst,
    input  wire          wen,
    input  wire [W-1:0]  wdata,
    output wire          wfull,

    input  wire          rclk,
    input  wire          rrst,
    input  wire          ren,
    output wire [W-1:0]  rdata,
    output wire          rempty
);
    reg [W-1:0] mem [0:(1<<AW)-1];

    reg [AW:0] wbin = 0, wgray = 0;
    reg [AW:0] rbin = 0, rgray = 0;
    (* ASYNC_REG = "TRUE" *) reg [AW:0] rgray_w1 = 0, rgray_w2 = 0;
    (* ASYNC_REG = "TRUE" *) reg [AW:0] wgray_r1 = 0, wgray_r2 = 0;

    wire [AW:0] wbin_n  = wbin + (wen & ~wfull);
    wire [AW:0] wgray_n = (wbin_n >> 1) ^ wbin_n;
    wire [AW:0] rbin_n  = rbin + (ren & ~rempty);
    wire [AW:0] rgray_n = (rbin_n >> 1) ^ rbin_n;

    always @(posedge wclk) begin
        if (wen & ~wfull) mem[wbin[AW-1:0]] <= wdata;
        if (wrst) begin wbin <= 0; wgray <= 0; end
        else      begin wbin <= wbin_n; wgray <= wgray_n; end
        {rgray_w2, rgray_w1} <= {rgray_w1, rgray};
    end
    assign wfull = (wgray == {~rgray_w2[AW:AW-1], rgray_w2[AW-2:0]});

    always @(posedge rclk) begin
        if (rrst) begin rbin <= 0; rgray <= 0; end
        else      begin rbin <= rbin_n; rgray <= rgray_n; end
        {wgray_r2, wgray_r1} <= {wgray_r1, wgray};
    end
    assign rempty = (rgray == wgray_r2);
    assign rdata  = mem[rbin[AW-1:0]];   // distributed RAM, async read
endmodule
`default_nettype wire

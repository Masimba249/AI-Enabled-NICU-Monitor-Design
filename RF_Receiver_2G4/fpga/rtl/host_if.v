// Host command interface over UART + register file (system clock domain).
//
// Binary protocol (all multi-byte values big-endian):
//   'W' addr d3 d2 d1 d0   -> write register, reply 'K'
//   'R' addr               -> reply d3 d2 d1 d0
//   'D'                    -> dump the capture buffer in time order:
//                             2**AW words x 4 bytes, starting at trig_addr-pretrig
//   'P'                    -> reply 'P' (link check)
//
// Register map
//   0x00 ID        RO  0x52583234 ("RX24")
//   0x01 STATUS    RO  [0] init_done [1] init_err [2] clk_ld [3] lo_ld
//                      [4] adc_mmcm_locked [5] cal_ok [6] cap_done [7] cap_armed
//                      [8] overrange (sticky) [9] adcspi_busy
//                      [15:12] init stage [23:16] err_code
//   0x02 CTRL      WO  [0] arm (pulse) [3] clear overrange (pulse) [4] reinit (pulse)
//                  RW  [1] mode 0=IQ 1=RAW  [2] trig 0=immediate 1=energy
//                      [5] ISERDES Q order reversed: only written when the same
//                          write sets [4] reinit, so arm/mode writes leave it alone
//   0x03 THRESH    RW  energy threshold (mean |x|^2 over 16 IQ samples)
//   0x04 PRETRIG   RW  pre-trigger samples
//   0x05 RSSI      RO  mean |x|^2 over 4096 IQ samples
//   0x06 CHANNEL   RW  Wi-Fi channel 1..14 (write retunes the LO)
//   0x07 ATTEN     RW  step attenuator, 0.5 dB units (0..63)
//   0x08 ADCSPI    W   [24] read [23:0] AD9467 frame; R: [31] busy [7:0] read data
//   0x09 TRIGADDR  RO
//   0x0A DEPTH     RO  2**AW
//   0x0B CALINFO   RO  [5:0] min eye (taps) [8] swap [9] rev
//   0x0C TAPS_LO   RO  IDELAY taps lanes 0..5 (5 bits each)
//   0x0D TAPS_HI   RO  IDELAY taps lanes 6..8
//   0x0E OFFSETS   RO  window offsets lanes 0..7 (4 bits each)
`timescale 1ps/1ps
`default_nettype none
module host_if #(
    parameter AW = 15,
    parameter BAUD_DIV = 50
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        uart_rx_i,
    output wire        uart_tx_o,

    // control out
    output reg         cap_arm = 1'b0,
    output reg         cap_mode = 1'b0,
    output reg         trig_mode = 1'b0,
    output reg  [31:0] thresh = 32'd1000000,
    output reg  [AW-1:0] pretrig = 0,
    output reg  [3:0]  channel = 4'd6,
    output reg         chan_req = 1'b0,
    output reg  [5:0]  atten = 6'd0,
    output reg         atten_req = 1'b0,
    output reg         clr_or = 1'b0,
    output reg         reinit = 1'b0,
    output reg         iserdes_rev = 1'b0,
    output reg         adcspi_req = 1'b0,
    output reg  [24:0] adcspi_word = 25'd0,

    // status in
    input  wire [31:0] status,
    input  wire [31:0] rssi,
    input  wire [AW-1:0] trig_addr,
    input  wire [31:0] calinfo,
    input  wire [31:0] taps_lo,
    input  wire [31:0] taps_hi,
    input  wire [31:0] offsets,
    input  wire [7:0]  adcspi_rdata,
    input  wire        adcspi_busy,

    // capture buffer read port
    output reg  [AW-1:0] raddr = 0,
    input  wire [31:0] rdata
);
    wire [7:0] rxd;
    wire       rxv;
    uart_rx #(.DIV(BAUD_DIV)) u_rx (.clk(clk), .rx_async(uart_rx_i), .data(rxd), .valid(rxv));

    reg  [7:0] txd = 0;
    reg        txs = 0;
    wire       txr;
    uart_tx #(.DIV(BAUD_DIV)) u_tx (.clk(clk), .data(txd), .start(txs), .ready(txr), .tx(uart_tx_o));

    function [31:0] rd_reg(input [7:0] a);
        case (a)
            8'h00: rd_reg = 32'h52583234;
            8'h01: rd_reg = status;
            8'h02: rd_reg = {26'd0, iserdes_rev, 2'd0, trig_mode, cap_mode, 1'b0};
            8'h03: rd_reg = thresh;
            8'h04: rd_reg = pretrig;
            8'h05: rd_reg = rssi;
            8'h06: rd_reg = channel;
            8'h07: rd_reg = atten;
            8'h08: rd_reg = {adcspi_busy, 23'd0, adcspi_rdata};
            8'h09: rd_reg = trig_addr;
            8'h0A: rd_reg = 32'd1 << AW;
            8'h0B: rd_reg = calinfo;
            8'h0C: rd_reg = taps_lo;
            8'h0D: rd_reg = taps_hi;
            8'h0E: rd_reg = offsets;
            default: rd_reg = 32'hDEADBEEF;
        endcase
    endfunction

    localparam H_CMD = 0, H_ADDR = 1, H_DATA = 2, H_TX = 3, H_DUMP_RD = 4,
               H_DUMP_W1 = 5, H_DUMP_W2 = 6;
    reg [2:0]  st = H_CMD;
    reg [7:0]  cmd = 0, addr = 0;
    reg [31:0] wdat = 0;
    reg [1:0]  nb = 0;
    reg [31:0] txbuf = 0;
    reg [2:0]  txn = 0;         // bytes left to send
    reg        dumping = 0;
    reg [AW:0] dcnt = 0;
    reg        txs_d = 0;

    always @(posedge clk) begin
        cap_arm <= 1'b0; chan_req <= 1'b0; atten_req <= 1'b0;
        clr_or <= 1'b0; reinit <= 1'b0; adcspi_req <= 1'b0;
        txs <= 1'b0;
        txs_d <= txs;
        if (rst) begin
            st <= H_CMD; txn <= 0; dumping <= 1'b0;
        end else case (st)
        H_CMD: if (rxv) begin
            cmd <= rxd;
            case (rxd)
                "W", "R": st <= H_ADDR;
                "P": begin txbuf <= {"P", 24'd0}; txn <= 1; st <= H_TX; end
                "D": begin
                    dumping <= 1'b1; dcnt <= 0;
                    raddr <= trig_addr - pretrig;
                    st <= H_DUMP_RD;
                end
                default: ;
            endcase
        end
        H_ADDR: if (rxv) begin
            addr <= rxd;
            if (cmd == "R") begin txbuf <= rd_reg(rxd); txn <= 4; st <= H_TX; end
            else begin nb <= 0; st <= H_DATA; end
        end
        H_DATA: if (rxv) begin
            wdat <= {wdat[23:0], rxd};
            nb <= nb + 1'b1;
            if (nb == 3) begin
                case (addr)
                8'h02: begin
                    cap_arm  <= rxd[0]; clr_or <= rxd[3]; reinit <= rxd[4];
                    cap_mode <= rxd[1]; trig_mode <= rxd[2];
                    if (rxd[4]) iserdes_rev <= rxd[5];   // only together with reinit
                end
                8'h03: thresh  <= {wdat[23:0], rxd};
                8'h04: pretrig <= {wdat[23:0], rxd};
                8'h06: begin
                    channel  <= (rxd[3:0] == 0 || rxd[3:0] > 14) ? 4'd6 : rxd[3:0];
                    chan_req <= 1'b1;
                end
                8'h07: begin atten <= rxd[5:0]; atten_req <= 1'b1; end
                8'h08: begin adcspi_word <= {wdat[16:0], rxd}; adcspi_req <= 1'b1; end
                default: ;
                endcase
                txbuf <= {"K", 24'd0}; txn <= 1; st <= H_TX;
            end
        end
        H_TX: begin
            if (txn == 0) st <= dumping ? H_DUMP_RD : H_CMD;
            else if (txr && !txs && !txs_d) begin
                txd <= txbuf[31:24]; txs <= 1'b1;
                txbuf <= {txbuf[23:0], 8'd0};
                txn <= txn - 1'b1;
            end
        end
        // ---- dump: BRAM read latency is 1 cycle
        H_DUMP_RD: begin
            if (dcnt == (1 << AW)) begin dumping <= 1'b0; st <= H_CMD; end
            else st <= H_DUMP_W1;
        end
        H_DUMP_W1: st <= H_DUMP_W2;
        H_DUMP_W2: begin
            txbuf <= rdata; txn <= 4;
            raddr <= raddr + 1'b1; dcnt <= dcnt + 1'b1;
            st <= H_TX;
        end
        default: st <= H_CMD;
        endcase
    end
endmodule
`default_nettype wire

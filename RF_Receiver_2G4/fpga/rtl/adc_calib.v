// LVDS link calibration for the AD9467 capture (runs in the clk_div domain).
//
// The eye scan needs to see BOTH kinds of bit boundary on each pair:
//   * word toggle  0x0000/0xFFFF : transitions only at SAMPLE boundaries
//   * checkerboard 0x5555/0xAAAA : transitions only at the MID-SAMPLE boundary
// With either pattern every lane shows a CONSTANT nibble per CLKDIV word that
// is a rotation of 0011, so "stable and valid" is easy to test per tap.
//
// cmd 1 SCAN_A : (toggle pattern)  sweep taps 0..31, record good/break maps
// cmd 0 SCAN_B : (checkerboard)    sweep again, AND/OR into the maps, then
//                pick the centre of the longest good, unbroken run per lane
//                and load the taps. ok = every lane's eye >= MIN_EYE taps.
// cmd 2 ALIGN  : (toggle pattern)  choose each lane's window offset so the
//                window reads 0011 (older sample = 0x0000), all lanes within
//                -2..+1 bit of lane 0 so they pick the same sample instance.
// cmd 3 VERIFY : (+FS, two's complement 0x7FFF) check s0 == s1 == 0x7FFF; if
//                not, flip 'swap' (even/odd bit order on DCO edges) and retry.
//
// "break" at tap t = the stable nibble differs from the one at tap t-1: the
// sampling point crossed a bit boundary even if no unstable tap was seen.
`timescale 1ps/1ps
`default_nettype none
module adc_calib #(
    parameter NL      = 8,
    parameter SETTLE  = 32,
    parameter NCHECK  = 256,
    parameter MIN_EYE = 5
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               start,
    input  wire [1:0]         cmd,
    output reg                busy = 1'b0,
    output reg                done = 1'b0,      // 1-cycle pulse
    output reg                ok   = 1'b0,      // result of the last command

    input  wire [4*(NL+1)-1:0] nib,
    input  wire [15:0]        s0, s1,

    output reg  [NL:0]        dly_ld = 0,
    output reg  [5*(NL+1)-1:0] dly_tap = 0,
    output reg  [4*(NL+1)-1:0] lane_off = 0,
    output reg                swap = 1'b0,
    output reg  [5:0]         min_eye = 6'd0     // debug: narrowest eye (taps)
);
    localparam S_IDLE = 0, S_LOAD = 1, S_SETTLE = 2, S_SAMPLE = 3, S_NEXT = 4,
               S_EVAL = 5, S_SETC = 6, S_ALIGN_W = 7, S_ALIGN = 8, S_VER_W = 9,
               S_VER = 10, S_DONE = 11;
    reg [3:0]  st = S_IDLE;
    reg [5:0]  tap = 0;
    reg [9:0]  cnt = 0;
    reg        scan_b = 1'b0;
    reg        swap_tried = 1'b0;
    reg        ver_good = 1'b0;

    reg [3:0]  refn  [0:NL-1];
    reg [3:0]  prevn [0:NL-1];
    reg        good  [0:NL-1];
    reg [31:0] gmap  [0:NL-1];
    reg [31:0] bmap  [0:NL-1];
    reg [5:0]  cur_s [0:NL-1];
    reg [5:0]  cur_l [0:NL-1];
    reg [5:0]  best_s[0:NL-1];
    reg [5:0]  best_l[0:NL-1];

    // rotation r (0..3) such that the window at offset r of {n,n,n} = 0011
    function [2:0] rot_of(input [3:0] n);   // bit2 = invalid
        integer o;
        reg [11:0] h;
        reg [3:0] w;
        begin
            rot_of = 3'b100;
            h = {n, n, n};
            for (o = 3; o >= 0; o = o - 1) begin
                w = h >> (8 - o);
                if (w == 4'b0011) rot_of = o[2:0];
            end
        end
    endfunction

    function valid_nib(input [3:0] n);
        valid_nib = (n == 4'b0011) | (n == 4'b0110) | (n == 4'b1100) | (n == 4'b1001);
    endfunction

    integer l;
    reg [3:0] o0, ol;
    reg [2:0] r;
    reg       aok, brk;
    reg [5:0] mn;

    always @(posedge clk) begin
        done   <= 1'b0;
        dly_ld <= 0;
        if (rst) begin
            st <= S_IDLE; busy <= 1'b0; ok <= 1'b0; swap <= 1'b0;
        end else case (st)
        S_IDLE: if (start) begin
            busy <= 1'b1; cnt <= 0; swap_tried <= 1'b0;
            case (cmd)
                2'd1, 2'd0: begin scan_b <= (cmd == 2'd0); tap <= 0; st <= S_LOAD; end
                2'd2:       st <= S_ALIGN_W;
                default:    st <= S_VER_W;
            endcase
        end
        // ---------------- tap sweep ----------------
        S_LOAD: begin
            for (l = 0; l <= NL; l = l + 1) dly_tap[5*l +: 5] <= tap[4:0];
            dly_ld <= {(NL+1){1'b1}};
            cnt <= 0; st <= S_SETTLE;
        end
        S_SETTLE: begin
            cnt <= cnt + 1'b1;
            if (cnt == SETTLE) begin
                for (l = 0; l < NL; l = l + 1) begin
                    refn[l] <= nib[4*l +: 4];
                    good[l] <= valid_nib(nib[4*l +: 4]);
                end
                cnt <= 0; st <= S_SAMPLE;
            end
        end
        S_SAMPLE: begin
            for (l = 0; l < NL; l = l + 1)
                if (nib[4*l +: 4] != refn[l]) good[l] <= 1'b0;
            cnt <= cnt + 1'b1;
            if (cnt == NCHECK - 1) st <= S_NEXT;
        end
        S_NEXT: begin
            for (l = 0; l < NL; l = l + 1) begin
                brk = (tap != 0) && (refn[l] != prevn[l]);
                prevn[l] <= refn[l];
                if (scan_b) begin
                    gmap[l][tap[4:0]] <= gmap[l][tap[4:0]] & good[l];
                    bmap[l][tap[4:0]] <= bmap[l][tap[4:0]] | brk;
                end else begin
                    gmap[l][tap[4:0]] <= good[l];
                    bmap[l][tap[4:0]] <= brk;
                end
            end
            if (tap != 31) begin tap <= tap + 1'b1; st <= S_LOAD; end
            else if (scan_b) begin
                tap <= 0;
                for (l = 0; l < NL; l = l + 1) begin
                    cur_l[l] <= 0; cur_s[l] <= 0; best_l[l] <= 0; best_s[l] <= 0;
                end
                st <= S_EVAL;
            end else begin ok <= 1'b1; st <= S_DONE; end
        end
        // ---------------- longest good, unbroken run (1 tap per clock) -----
        S_EVAL: begin
            for (l = 0; l < NL; l = l + 1) begin
                if (gmap[l][tap[4:0]]) begin
                    if (cur_l[l] == 0 || bmap[l][tap[4:0]]) begin
                        cur_s[l] <= tap; cur_l[l] <= 1;
                        if (best_l[l] == 0) begin best_l[l] <= 1; best_s[l] <= tap; end
                    end else begin
                        cur_l[l] <= cur_l[l] + 1'b1;
                        if (cur_l[l] + 1'b1 > best_l[l]) begin
                            best_l[l] <= cur_l[l] + 1'b1; best_s[l] <= cur_s[l];
                        end
                    end
                end else cur_l[l] <= 0;
            end
            if (tap == 31) st <= S_SETC; else tap <= tap + 1'b1;
        end
        S_SETC: begin
            mn = 6'd63; aok = 1'b1;
            for (l = 0; l < NL; l = l + 1) begin
                dly_tap[5*l +: 5] <= best_s[l] + ((best_l[l] - 1'b1) >> 1);
                if (best_l[l] < mn) mn = best_l[l];
                if (best_l[l] < MIN_EYE) aok = 1'b0;
            end
            dly_tap[5*NL +: 5] <= best_s[0] + ((best_l[0] - 1'b1) >> 1); // OR lane
            min_eye <= mn;
            dly_ld <= {(NL+1){1'b1}};
            ok <= aok;
            st <= S_DONE;
        end
        // ---------------- word alignment ----------------
        S_ALIGN_W: begin
            cnt <= cnt + 1'b1;
            if (cnt == SETTLE) st <= S_ALIGN;
        end
        S_ALIGN: begin
            aok = 1'b1;
            r = rot_of(nib[3:0]);
            if (r[2]) aok = 1'b0;
            o0 = (r[1:0] < 2) ? {2'b01, r[1:0]} : {2'b00, r[1:0]};  // 2..5
            for (l = 0; l < NL; l = l + 1) begin
                r = rot_of(nib[4*l +: 4]);
                if (r[2]) aok = 1'b0;
                ol = {2'b00, r[1:0]};
                if (ol + 2 < o0) ol = ol + 4;          // bring into [o0-2, o0+1]
                if (ol + 2 < o0) ol = ol + 4;
                if (ol > o0 + 1) aok = 1'b0;
                lane_off[4*l +: 4] <= ol;
            end
            lane_off[4*NL +: 4] <= o0;
            ok <= aok;
            st <= S_DONE;
        end
        // ---------------- verify (+FS pattern) ----------------
        S_VER_W: begin
            cnt <= cnt + 1'b1;
            if (cnt == SETTLE) begin cnt <= 0; ver_good <= 1'b1; st <= S_VER; end
        end
        S_VER: begin
            if (s0 != 16'h7FFF || s1 != 16'h7FFF) ver_good <= 1'b0;
            cnt <= cnt + 1'b1;
            if (cnt == NCHECK - 1) begin
                if (ver_good && (s0 == 16'h7FFF) && (s1 == 16'h7FFF)) begin
                    ok <= 1'b1; st <= S_DONE;
                end else if (!swap_tried) begin
                    swap <= ~swap; swap_tried <= 1'b1; cnt <= 0; st <= S_VER_W;
                end else begin
                    ok <= 1'b0; st <= S_DONE;
                end
            end
        end
        S_DONE: begin
            busy <= 1'b0; done <= 1'b1; st <= S_IDLE;
        end
        default: st <= S_IDLE;
        endcase
    end
endmodule
`default_nettype wire

// Digital down-converter: 240 MSPS real (2 samples/clock) -> 40 MSPS complex.
//
//   IF 150 MHz sampled at 240 MSPS aliases to 90 MHz = 3/8 Fs (non-inverted,
//   because the high-side LO inversion and the 2nd-Nyquist inversion cancel).
//
//   stage 1  mixer  : z[n] = x[n] * exp(-j*2*pi*3/8*n)   8-entry exact LUT
//   stage 2  HB/2   : 19-tap half-band, polyphase on the 2 parallel samples
//   stage 3  FIR/3  : 36-tap FIR, 12 multipliers per rail time-shared x3
//
// Fabric clock 120 MHz. Output: 16-bit I/Q, o_valid at 40 MHz average.
// Full-scale real tone in -> |I + jQ| = 2^14 out (6 dB headroom).
`timescale 1ps/1ps
`default_nettype none
module ddc (
    input  wire               clk,
    input  wire               rst,
    input  wire               i_valid,
    input  wire signed [15:0] i_s0,     // older sample, x[2k]
    input  wire signed [15:0] i_s1,     // x[2k+1]
    output reg                o_valid = 1'b0,
    output reg  signed [15:0] o_i = 0,
    output reg  signed [15:0] o_q = 0
);
`include "gen/ddc_coeffs.vh"

    // ------------------------------------------------------------ mixer
    localparam signed [17:0] P1 = 18'sd131071, M1 = -18'sd131071;
    localparam signed [17:0] PR = 18'sd92682,  MR = -18'sd92682;
    function signed [17:0] cosn(input [2:0] n);
        case (n) 3'd0: cosn = P1; 3'd1: cosn = MR; 3'd2: cosn = 0;  3'd3: cosn = PR;
                 3'd4: cosn = M1; 3'd5: cosn = PR; 3'd6: cosn = 0;  default: cosn = MR; endcase
    endfunction
    function signed [17:0] msinn(input [2:0] n);      // -sin(3*pi/4*n)
        case (n) 3'd0: msinn = 0;  3'd1: msinn = MR; 3'd2: msinn = P1; 3'd3: msinn = MR;
                 3'd4: msinn = 0;  3'd5: msinn = PR; 3'd6: msinn = M1; default: msinn = PR; endcase
    endfunction

    reg [1:0] ph = 0;
    reg signed [15:0] x0_r = 0, x1_r = 0;
    reg signed [17:0] c0 = 0, s0c = 0, c1 = 0, s1c = 0;
    reg v_m0 = 0, v_m1 = 0, v_m2 = 0;
    reg signed [33:0] pi0 = 0, pq0 = 0, pi1 = 0, pq1 = 0;
    reg signed [17:0] zi0 = 0, zq0 = 0, zi1 = 0, zq1 = 0;

    function signed [17:0] rnd15(input signed [33:0] v);
        reg signed [33:0] t;
        begin t = v + 34'sd16384; rnd15 = t[32:15]; end
    endfunction

    always @(posedge clk) begin
        v_m0 <= i_valid;  v_m1 <= v_m0;  v_m2 <= v_m1;
        if (rst) ph <= 0; else if (i_valid) ph <= ph + 1'b1;
        x0_r <= i_s0;  x1_r <= i_s1;
        c0  <= cosn({ph, 1'b0});  s0c <= msinn({ph, 1'b0});
        c1  <= cosn({ph, 1'b1});  s1c <= msinn({ph, 1'b1});
        pi0 <= x0_r * c0;  pq0 <= x0_r * s0c;
        pi1 <= x1_r * c1;  pq1 <= x1_r * s1c;
        zi0 <= rnd15(pi0); zq0 <= rnd15(pq0);
        zi1 <= rnd15(pi1); zq1 <= rnd15(pq1);
    end
    wire mix_v = v_m2;

    // ------------------------------------------------------------ half-band /2
    // y[k] = sum_{m=0}^{K-1} h[2m]*(z0[k-m] + z0[k-(2K-1)+m]) + 0.5*z1[k-K]
    localparam K = HB_K;
    reg signed [17:0] di [0:2*K-1];
    reg signed [17:0] dq [0:2*K-1];
    reg signed [17:0] ci [0:K];
    reg signed [17:0] cq [0:K];
    integer m;
    always @(posedge clk) if (mix_v) begin
        di[0] <= zi0; dq[0] <= zq0;
        for (m = 1; m < 2*K; m = m + 1) begin di[m] <= di[m-1]; dq[m] <= dq[m-1]; end
        ci[0] <= zi1; cq[0] <= zq1;
        for (m = 1; m <= K; m = m + 1) begin ci[m] <= ci[m-1]; cq[m] <= cq[m-1]; end
    end
    // after the shift that writes sample k: di[m] = z0[k-m], ci[m] = z1[k-m]
    reg signed [18:0] ai [0:K-1];
    reg signed [18:0] aq [0:K-1];
    reg signed [36:0] mi [0:K-1];
    reg signed [36:0] mq [0:K-1];
    reg signed [36:0] cti = 0, ctq = 0;
    reg signed [17:0] ctri = 0, ctrq = 0;
    reg hb_v1 = 0, hb_v2 = 0, hb_v3 = 0, hb_v4 = 0;
    reg signed [40:0] sumi = 0, sumq = 0;
    always @(posedge clk) begin
        hb_v1 <= mix_v; hb_v2 <= hb_v1; hb_v3 <= hb_v2; hb_v4 <= hb_v3;
        for (m = 0; m < K; m = m + 1) begin
            ai[m] <= di[m] + di[2*K-1-m];
            aq[m] <= dq[m] + dq[2*K-1-m];
            mi[m] <= ai[m] * hb_coef(m);
            mq[m] <= aq[m] * hb_coef(m);
        end
        ctri <= ci[K]; ctrq <= cq[K];              // z1[k-K], aligned with ai
        cti  <= $signed(ctri) <<< 16;              // x 0.5 in Q1.17
        ctq  <= $signed(ctrq) <<< 16;
        begin : sum_blk
            reg signed [40:0] ti, tq;
            ti = cti; tq = ctq;
            for (m = 0; m < K; m = m + 1) begin ti = ti + mi[m]; tq = tq + mq[m]; end
            sumi <= ti; sumq <= tq;
        end
    end
    function signed [17:0] sat18_17(input signed [40:0] v);   // (v + 2^16) >> 17, saturate
        reg signed [40:0] t;
        begin
            t = (v + 41'sd65536) >>> 17;
            if (t > 41'sd131071)       sat18_17 = 18'sd131071;
            else if (t < -41'sd131072) sat18_17 = -18'sd131072;
            else                       sat18_17 = t[17:0];
        end
    endfunction
    reg signed [17:0] wi = 0, wq = 0;
    reg w_v = 0;
    always @(posedge clk) begin
        w_v <= hb_v4;
        wi  <= sat18_17(sumi);
        wq  <= sat18_17(sumq);
    end

    // ------------------------------------------------------------ FIR /3
    localparam T  = F3_TAPS;       // 36
    localparam NM = T / 3;         // 12 multipliers per rail
    reg signed [17:0] sri  [0:T-1];
    reg signed [17:0] srq  [0:T-1];
    reg signed [17:0] spi  [0:T-1];
    reg signed [17:0] spq  [0:T-1];
    reg [1:0] dph = 0;
    reg [1:0] cc  = 2'd3;          // 0..2 computing, 3 idle
    reg       snap = 0;
    integer k;
    always @(posedge clk) begin
        snap <= 1'b0;
        if (rst) begin dph <= 0; end
        else if (w_v) begin
            sri[0] <= wi; srq[0] <= wq;
            for (k = 1; k < T; k = k + 1) begin sri[k] <= sri[k-1]; srq[k] <= srq[k-1]; end
            dph <= (dph == 2) ? 2'd0 : dph + 1'b1;
            if (dph == 2) snap <= 1'b1;
        end
        if (snap) begin
            for (k = 0; k < T; k = k + 1) begin spi[k] <= sri[k]; spq[k] <= srq[k]; end
        end
    end
    // compute: cycle c uses taps j + NM*c
    reg signed [35:0] pmi [0:NM-1];
    reg signed [35:0] pmq [0:NM-1];
    reg signed [39:0] aci [0:NM-1];
    reg signed [39:0] acq [0:NM-1];
    reg [1:0] cc_d = 2'd3;
    reg       acc_done = 0;
    integer j;
    always @(posedge clk) begin
        if (rst) cc <= 2'd3;
        else if (snap) cc <= 2'd0;
        else if (cc != 2'd3) cc <= cc + 1'b1;
        cc_d <= cc;
        for (j = 0; j < NM; j = j + 1) begin
            pmi[j] <= spi[j + NM*cc] * f3_coef(j + NM*cc);
            pmq[j] <= spq[j + NM*cc] * f3_coef(j + NM*cc);
        end
        acc_done <= 1'b0;
        if (cc_d != 2'd3) begin
            for (j = 0; j < NM; j = j + 1) begin
                aci[j] <= (cc_d == 0) ? pmi[j] : aci[j] + pmi[j];
                acq[j] <= (cc_d == 0) ? pmq[j] : acq[j] + pmq[j];
            end
            if (cc_d == 2) acc_done <= 1'b1;
        end
    end
    reg signed [43:0] toti = 0, totq = 0;
    reg tot_v = 0;
    always @(posedge clk) begin
        tot_v <= acc_done;
        if (acc_done) begin : tree
            reg signed [43:0] ti, tq;
            ti = 0; tq = 0;
            for (j = 0; j < NM; j = j + 1) begin ti = ti + aci[j]; tq = tq + acq[j]; end
            toti <= ti; totq <= tq;
        end
    end
    // scale: coef sum = 2^17 -> >>17 back to 18-bit, then >>2 to 16-bit
    function signed [15:0] sat16(input signed [43:0] v);
        reg signed [43:0] t;
        begin
            t = (v + 44'sd262144) >>> 19;
            if (t > 44'sd32767)       sat16 = 16'sd32767;
            else if (t < -44'sd32768) sat16 = -16'sd32768;
            else                      sat16 = t[15:0];
        end
    endfunction
    always @(posedge clk) begin
        o_valid <= tot_v & ~rst;
        if (tot_v) begin o_i <= sat16(toti); o_q <= sat16(totq); end
    end
endmodule
`default_nettype wire

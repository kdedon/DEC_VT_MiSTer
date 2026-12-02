//============================================================================
//  vsxxx_mouse.sv - a VSXXX-AA mouse on a serial line (4800, 8 bits, odd
//  parity) fed by the MiSTer's PS/2 mouse packets (hps_io ps2_mouse).
//
//  Adapted from vxt_dmouse.v of the VXT2000 MiSTer core (commit 480165a),
//  Copyright (c) 2025, Anders Magnusson.  Changes: SystemVerilog, active-low
//  synchronous reset (low = unplugged, buttons sampled), clock enable,
//  register/next-state split, motion limit and self-test fields as
//  parameters, T clears the mouse and restarts the self-test timer, P
//  selects prompt mode, commands other than T ignored during the self-test.
//
//  Commands from the host:  T self-test, R incremental mode, D prompt
//  mode, P one report and prompt mode. Others are ignored.
//  Self-test report, ST_MS after T and after reset (4 bytes):
//    A0 | REV, MFR << 4 | 2 (mouse), 00 (no error), buttons
//  Position report (3 bytes):
//    80 | X sign 10 (right) | Y sign 08 (up) | L 04 | M 02 | R 01,
//    |dx| (0-MAXMAG), |dy| (0-MAXMAG)
//  In incremental mode a report goes out when the line is free and the
//  mouse has moved or a button changed; motion beyond MAXMAG is left for
//  the next report. A button that changes twice between reports (a click
//  shorter than a report) is sent as two reports. The self-test leaves
//  the mouse in prompt mode.
//
//  SPDX-License-Identifier: BSD-2-Clause
//============================================================================

`default_nettype none

module vsxxx_mouse #(
	parameter int         CLK_HZ = 86666667,
	parameter int         BAUD   = 4800,
	parameter int         ST_MS  = 20,       // self-test time, 1..255 ms
	parameter logic [3:0] REV    = 4'h0,
	parameter logic [2:0] MFR    = 3'd1,
	parameter int         MAXMAG = 127       // motion per report, 1..127
) (
	input  logic        clk,
	input  logic        rst_n,       // low: unplugged (line idle high)
	input  logic        ce,          // clock enable, CLK_HZ per second

	input  logic [24:0] ps2_mouse,   // [24] toggle, [23:16] dy, [15:8] dx, [7:0] status

	input  logic        rxd,         // from the host
	output logic        txd          // to the host
);

	logic unused;
	assign unused = ^{ps2_mouse[7:6], ps2_mouse[3]};    // overflow, always-1

	// ------------------------------------------------------------ line
	logic [7:0] rx_data, tx_data;
	logic       rx_valid, tx_busy, tx_start;

	vsxxx_ser #(.CLKS((CLK_HZ + BAUD / 2) / BAUD)) u_ser (
		.clk, .rst_n, .ce,
		.tx_data, .tx_start, .tx_busy, .txd,
		.rxd, .rx_data, .rx_valid
	);

	// ------------------------------------------------------------ timing
	localparam int MS_CLKS = CLK_HZ / 1000;
	localparam int MW = $clog2(MS_CLKS);
	// Justification: (reg-a) millisecond divider and tick
	logic [MW-1:0] ms_div;
	logic          ms;
	wire t_cmd = rx_valid && rx_data == 8'h54;
	always_ff @(posedge clk) begin
		if (!rst_n || t_cmd) begin
			ms_div <= '0;
			ms     <= 1'b0;
		end else if (ce) begin
			ms <= ms_div == MW'(MS_CLKS - 1);
			ms_div <= (ms_div == MW'(MS_CLKS - 1)) ? '0 : ms_div + 1'b1;
		end
	end

	// ------------------------------------------------------------ state
	localparam logic signed [11:0] LIM = 12'(MAXMAG);
	localparam logic [7:0]         ST0 = 8'(ST_MS);

	// Justification: (reg-a) accumulated motion (right, up positive), button
	// state, buttons last reported, changes since then, PS/2 toggle, modes,
	// self-test timer, report bytes left and queued
	logic signed [11:0] ax, ay, ax_d, ay_d;
	logic [2:0]  btn, btn_sent, chg, btn_d, btn_sent_d, chg_d;     // L M R
	logic        m_tog;
	logic        incr, prompt, st_go, incr_d, prompt_d, st_go_d;
	logic [7:0]  st_t, st_t_d;
	logic [1:0]  n, n_d;
	logic [15:0] q, q_d;                                           // next bytes
	logic [7:0]  tx_data_d;
	logic        tx_start_d;

	// one PS/2 packet: 9-bit two's complement motion, buttons L R M in [2:0]
	wire               ev  = ps2_mouse[24] != m_tog;
	wire signed [11:0] pdx = {{3{ps2_mouse[4]}}, ps2_mouse[4], ps2_mouse[15:8]};
	wire signed [11:0] pdy = {{3{ps2_mouse[5]}}, ps2_mouse[5], ps2_mouse[23:16]};
	wire        [2:0]  bn  = ev ? {ps2_mouse[0], ps2_mouse[2], ps2_mouse[1]} : btn;

	// the next report's movement, at most LIM each way
	wire signed [11:0] mx = (ax > LIM) ? LIM : (ax < -LIM) ? -LIM : ax;
	wire signed [11:0] my = (ay > LIM) ? LIM : (ay < -LIM) ? -LIM : ay;
	wire        [6:0]  mag_x = mx[11] ? ~mx[6:0] + 7'd1 : mx[6:0];
	wire        [6:0]  mag_y = my[11] ? ~my[6:0] + 7'd1 : my[6:0];
	// each changed button's first change
	wire        [2:0]  btn_rep = btn_sent ^ chg;

	wire tx_free = !tx_busy && !tx_start;
	wire st_fire = n == 2'd0 && tx_free && st_go && st_t == 8'd0;
	wire rep_go  = n == 2'd0 && tx_free && !st_go &&
	               (prompt || incr && (ax != 12'sd0 || ay != 12'sd0 || chg != 3'd0));

	function automatic logic signed [11:0] sat_add(input logic signed [11:0] a, input logic signed [11:0] b);
		logic signed [12:0] s;
		s = {a[11], a} + {b[11], b};
		return (s > 13'sd2047) ? 12'sd2047 : (s < -13'sd2047) ? -12'sd2047 : s[11:0];
	endfunction

	always_comb begin
		ax_d = ax; ay_d = ay; btn_d = btn; btn_sent_d = btn_sent; chg_d = chg;
		incr_d = incr; prompt_d = prompt; st_go_d = st_go; st_t_d = st_t;
		n_d = n; q_d = q; tx_data_d = tx_data; tx_start_d = 1'b0;

		if (st_go && ms && st_t != 8'd0) st_t_d = st_t - 8'd1;

		// motion and buttons in, less what a report takes now
		ax_d = sat_add(ax - (rep_go ? mx : 12'sd0), ev ? pdx : 12'sd0);
		ay_d = sat_add(ay - (rep_go ? my : 12'sd0), ev ? pdy : 12'sd0);
		btn_d = bn;
		chg_d = rep_go ? bn ^ btn_rep : chg | (bn ^ btn);

		// a report: its first byte, then the rest as the line frees
		if (st_fire) begin
			st_go_d    = 1'b0;
			incr_d     = 1'b0;
			n_d        = 2'd3;
			tx_data_d  = {4'hA, REV};
			tx_start_d = 1'b1;
			q_d        = {1'b0, MFR, 4'h2, 8'h00};
			btn_sent_d = bn;
			chg_d      = 3'd0;
		end else if (rep_go) begin
			prompt_d   = 1'b0;
			n_d        = 2'd2;
			tx_data_d  = {3'b100, !mx[11], !my[11], btn_rep};
			tx_start_d = 1'b1;
			q_d        = {1'b0, mag_x, 1'b0, mag_y};
			btn_sent_d = btn_rep;
		end else if (n != 2'd0 && tx_free) begin
			n_d        = n - 2'd1;
			tx_start_d = 1'b1;
			tx_data_d  = q[15:8];
			q_d        = {q[7:0], 5'd0, btn};      // the self-test's last byte
		end

		if (rx_valid) begin
			if (t_cmd) begin                         // T: reset and self-test
				st_go_d  = 1'b1;
				st_t_d   = ST0;
				prompt_d = 1'b0;
				n_d      = 2'd0;
				ax_d     = 12'sd0;
				ay_d     = 12'sd0;
				chg_d    = 3'd0;
			end else if (!st_go) begin
				case (rx_data)
				8'h52: incr_d = 1'b1;                    // R
				8'h44: incr_d = 1'b0;                    // D
				8'h50: begin incr_d = 1'b0; prompt_d = 1'b1; end   // P
				default: ;
				endcase
			end
		end
	end

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			ax <= 12'sd0; ay <= 12'sd0; chg <= 3'd0;
			btn <= {ps2_mouse[0], ps2_mouse[2], ps2_mouse[1]};
			btn_sent <= {ps2_mouse[0], ps2_mouse[2], ps2_mouse[1]};
			m_tog <= ps2_mouse[24];
			incr <= 1'b0; prompt <= 1'b0; st_go <= 1'b1; st_t <= ST0;
			n <= 2'd0; q <= 16'd0; tx_data <= 8'h00; tx_start <= 1'b0;
		end else if (ce) begin
			ax <= ax_d; ay <= ay_d; btn <= btn_d; btn_sent <= btn_sent_d; chg <= chg_d;
			m_tog <= ps2_mouse[24];
			incr <= incr_d; prompt <= prompt_d; st_go <= st_go_d; st_t <= st_t_d;
			n <= n_d; q <= q_d; tx_data <= tx_data_d; tx_start <= tx_start_d;
		end
	end

endmodule

`default_nettype wire

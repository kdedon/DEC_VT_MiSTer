// VT510/VT520/VT525 tone generator: bell, keyclick, margin bell, DECPS.
// The firmware's sequencer times every note (50 Hz ticks); this block only
// turns the control and pitch registers into a square wave.
//
// VT520/VT525, 7FB3 control, 7FB4 pitch:
//   f = 57.6 kHz / pitch (0 counts as 256)
//   b7 on, b6 tone (1) or click (0), b5:4 level (3 loudest), b1 6 dB down
// VT510, 7FD0 b7:4 (no pitch register; the VT520 bell pitch 1Dh):
//   b7 tone on, b6 with b7 clear: click, b5:4 attenuation (0 loudest)
// A click is a 2 ms burst at the current pitch, started when the click
// state is entered.  Output level: 30720 >> attenuation (6 dB steps),
// VT520/VT525 attenuation = (3 - b5:4) + b1.
`default_nettype none

module vt5xx_tone #(
	parameter int CLK_HZ    = 86_666_667,
	parameter int TONE_HZ   = 57_600,
	parameter int CLICK_CLK = 173_333,     // 2 ms
	parameter int DIV510    = 29           // 1Dh
) (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        vt510,
	input  logic [7:0]  ctl,
	input  logic [7:0]  div,
	output logic [15:0] snd             // signed
);
	localparam int AW = $clog2(CLK_HZ) + 1;
	localparam int CW = $clog2(CLICK_CLK + 1);

	// half-period tick at 2 x TONE_HZ (phase accumulator, exact on average)
	// Justification: (reg-a) accumulator phase
	logic [AW-1:0] acc;
	logic          tick;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			acc <= '0; tick <= 1'b0;
		end else if (acc >= AW'(CLK_HZ - 2 * TONE_HZ)) begin
			acc <= acc - AW'(CLK_HZ - 2 * TONE_HZ); tick <= 1'b1;
		end else begin
			acc <= acc + AW'(2 * TONE_HZ); tick <= 1'b0;
		end
	end

	// decode
	logic       tone_on, click_st;
	logic [2:0] att;
	always_comb begin
		if (vt510) begin
			tone_on  = ctl[7];
			click_st = ctl[6] && !ctl[7];
			att      = {1'b0, ctl[5:4]};
		end else begin
			tone_on  = ctl[7] && ctl[6];
			click_st = ctl[7] && !ctl[6];
			att      = 3'(2'd3 - ctl[5:4]) + {2'd0, ctl[1]};
		end
	end
	wire [7:0] half = vt510 ? 8'(DIV510) : div;
	logic unused;
	assign unused = ^{ctl[3:2], ctl[0]};   // never set by the VT520 firmware; VT510 system bits

	// click one-shot
	// Justification: (reg-a) click state of the last cycle, burst time left
	logic          click_q;
	logic [CW-1:0] click_n;
	wire           click_go = click_st && !click_q;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			click_q <= 1'b0; click_n <= '0;
		end else begin
			click_q <= click_st;
			if (click_go)          click_n <= CW'(CLICK_CLK);
			else if (click_n != 0) click_n <= click_n - 1'b1;
		end
	end
	wire sound = tone_on || click_n != 0;

	// square wave: toggle every `half` ticks; phase restarts while silent
	// Justification: (reg-a) ticks into the half period, output phase
	logic [7:0] cnt;
	logic       sq;
	always_ff @(posedge clk) begin
		if (!rst_n || !sound) begin
			cnt <= 8'd0; sq <= 1'b0;
		end else if (tick) begin
			if (cnt >= half - 8'd1) begin cnt <= 8'd0; sq <= !sq; end
			else cnt <= cnt + 8'd1;
		end
	end

	wire [15:0] amp = 16'd30720 >> att;
	always_ff @(posedge clk) begin
		if (!rst_n || !sound) snd <= 16'd0;
		else                  snd <= sq ? amp : 16'd0 - amp;
	end
endmodule

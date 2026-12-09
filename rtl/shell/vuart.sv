// Virtual line for one terminal UART: the terminal's transmit line becomes
// bytes, bytes become its receive line.  Both directions run on that UART's
// own 16x clock enables and character format, so the rate is whatever the
// firmware programmed and nothing is configured here.
//
// fmt = {rx16, tx16, MR1[4:0]}: MR1[4:3] parity mode (00 with parity,
// 01 force, 10 none, 11 multidrop), MR1[2] parity type / forced value,
// MR1[1:0] bits per character - 5.
//
// Transmit side: start bit confirmed after 8 low samples, data sampled at
// bit centres, parity skipped.  A frame with all-zero data and a low stop
// bit is a break: tx_brk counts up once per break.  Other framing errors
// are dropped.  tx_valid strobes one clock per byte (only while on).
// Receive side: one frame per accepted byte (rx_valid && rx_ready), one
// stop bit.  rx_brk (one clock) sends a break of BRK_CLKS once the line is
// idle.
`default_nettype none

module vuart #(
	parameter int BRK_CLKS = 21666667      // 250 ms at 86.67 MHz
) (
	input  logic       clk,
	input  logic       rst_n,
	input  logic       on,
	input  logic [6:0] fmt,

	input  logic       line_tx,
	output logic       tx_valid,
	output logic [7:0] tx_data,
	output logic [7:0] tx_brk,

	input  logic       rx_valid,
	input  logic [7:0] rx_data,
	output logic       rx_ready,
	input  logic       rx_brk,
	output logic       line_rx
);
	wire       rx16 = fmt[6], tx16 = fmt[5];
	wire [3:0] nbits = 4'd5 + {2'b00, fmt[1:0]};
	wire       par_on = fmt[4:3] != 2'b10;

	// ------------------------------------------- terminal TX -> bytes
	typedef enum logic [2:0] {RIdle, RStart, RData, RPar, RStop, RWait} rst_e;
	rst_e        rs;
	// Justification: tick count within a bit, bits taken, shift register.
	logic [3:0]  rtk;
	logic [3:0]  rbit;
	logic [7:0]  rsh;
	logic        brk_on;
	wire  [7:0]  rbyte = rsh >> (4'd8 - nbits);

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			rs <= RIdle; rtk <= 4'd0; rbit <= 4'd0; rsh <= 8'h00; brk_on <= 1'b0;
			tx_valid <= 1'b0; tx_data <= 8'h00; tx_brk <= 8'd0;
		end else begin
			tx_valid <= 1'b0;
			if (tx16) begin
				unique case (rs)
					RIdle: if (!line_tx) begin rtk <= 4'd1; rs <= RStart; end
					RStart:
						if (line_tx) rs <= RIdle;
						else if (rtk == 4'd7) begin rtk <= 4'd0; rbit <= 4'd0; rs <= RData; end
						else rtk <= rtk + 4'd1;
					RData: begin
						rtk <= rtk + 4'd1;
						if (rtk == 4'd15) begin
							rsh <= {line_tx, rsh[7:1]};
							rbit <= rbit + 4'd1;
							if (rbit + 4'd1 == nbits) rs <= par_on ? RPar : RStop;
						end
					end
					RPar: begin
						rtk <= rtk + 4'd1;
						if (rtk == 4'd15) rs <= RStop;
					end
					RStop: begin
						rtk <= rtk + 4'd1;
						if (rtk == 4'd15) begin
							if (line_tx) begin
								tx_valid <= on;
								tx_data <= rbyte;
								brk_on <= 1'b0;
								rs <= RIdle;
							end else begin
								if (rbyte == 8'h00 && !brk_on) begin
									brk_on <= 1'b1;
									tx_brk <= tx_brk + 8'd1;
								end
								rs <= RWait;
							end
						end
					end
					RWait: if (line_tx) begin brk_on <= 1'b0; rs <= RIdle; end
					default: rs <= RIdle;
				endcase
			end
		end
	end

	// ------------------------------------------- bytes -> terminal RX
	function automatic logic [10:0] frame(input logic [7:0] d, input logic [4:0] f);
		logic [10:0] r;
		logic [3:0]  n;
		logic        p;
		n = 4'd5 + {2'b00, f[1:0]};
		p = (f[4:3] == 2'b00) ? (^(d & ~(8'hFF << n)) ^ f[2]) : (f[4:3] == 2'b01) ? f[2] : 1'b0;
		r = 11'h7FE;
		for (int i = 0; i < 8; i++) if (4'(i) < n) r[i + 1] = d[i];
		if (f[4:3] != 2'b10) r[n + 4'd1] = p;
		return r;
	endfunction

	// Justification: frame being sent, ticks within a bit, bits left,
	// break timer, break wanted.
	logic [10:0] tsh;
	logic [3:0]  ttk;
	logic [3:0]  tleft;
	logic [24:0] brk_t;
	logic        brk_req;
	wire         t_idle = tleft == 4'd0 && brk_t == 25'd0;
	assign rx_ready = on && t_idle && !brk_req && rx16;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			tsh <= 11'h7FF; ttk <= 4'd0; tleft <= 4'd0; brk_t <= 25'd0; brk_req <= 1'b0; line_rx <= 1'b1;
		end else begin
			if (rx_brk && on) brk_req <= 1'b1;
			if (brk_t != 25'd0) begin
				brk_t <= brk_t - 25'd1;
				line_rx <= brk_t == 25'd1;
			end else if (tleft == 4'd0 && brk_req) begin
				brk_req <= 1'b0;
				brk_t <= 25'(BRK_CLKS);
				line_rx <= 1'b0;
			end else if (rx_valid && rx_ready) begin
				// the start bit begins on the accepting tick: frames back to back
				tsh <= frame(rx_data, fmt[4:0]);
				tleft <= 4'd2 + nbits + {3'd0, par_on};
				ttk <= 4'd1;
				line_rx <= 1'b0;
			end else if (tleft != 4'd0 && rx16) begin
				line_rx <= tsh[0];
				ttk <= ttk + 4'd1;
				if (ttk == 4'd15) begin
					tsh <= {1'b1, tsh[10:1]};
					tleft <= tleft - 4'd1;
				end
			end
			if (!on) begin line_rx <= 1'b1; brk_req <= 1'b0; brk_t <= 25'd0; tleft <= 4'd0; end
		end
	end
endmodule

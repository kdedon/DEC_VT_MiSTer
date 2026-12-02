//============================================================================
//  vsxxx_ser.sv - the VSXXX mouse's serial line: 8 data bits, odd parity,
//  one stop bit, CLKS clock enables per bit.
//
//  Adapted from vxt_ser.v of the VXT2000 MiSTer core (commit 480165a),
//  Copyright (c) 2025, Anders Magnusson.  Changes: SystemVerilog, active-low
//  synchronous reset, clock enable, parity fixed on.
//
//  The receiver samples each bit in its middle and drops characters with a
//  bad stop bit; the parity bit is not checked.
//
//  SPDX-License-Identifier: BSD-2-Clause
//============================================================================

`default_nettype none

module vsxxx_ser #(
	parameter int CLKS = 18056
) (
	input  logic       clk,
	input  logic       rst_n,
	input  logic       ce,          // clock enable: CLKS counts ce cycles

	input  logic [7:0] tx_data,
	input  logic       tx_start,    // ignored while tx_busy
	output logic       tx_busy,
	output logic       txd,

	input  logic       rxd,
	output logic [7:0] rx_data,
	output logic       rx_valid     // one clock per character
);

	localparam int CW = $clog2(CLKS);
	localparam logic [CW-1:0] FULL = CW'(CLKS - 1);
	localparam logic [CW-1:0] HALF = CW'(CLKS / 2 - 1);
	localparam logic [3:0]    LAST = 4'd10;     // start, 8 data, parity, stop

	// ------------------------------------------------------------ transmit
	// Justification: (reg-a) bit timer, bit count, frame shifter, line
	logic [CW-1:0] t_cnt;
	logic [3:0]    t_bit;
	logic [10:0]   t_sh;
	logic          t_on;
	assign tx_busy = t_on;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			t_on <= 1'b0;
			txd  <= 1'b1;
			t_cnt <= '0;
			t_bit <= 4'd0;
			t_sh  <= 11'h7FF;
		end else if (!ce) begin
		end else if (!t_on) begin
			txd <= 1'b1;
			if (tx_start) begin
				t_on  <= 1'b1;
				t_cnt <= '0;
				t_bit <= 4'd0;
				t_sh  <= {1'b1, ~^tx_data, tx_data, 1'b0};
			end
		end else begin
			txd <= t_sh[0];
			if (t_cnt == FULL) begin
				t_cnt <= '0;
				t_sh  <= {1'b1, t_sh[10:1]};
				if (t_bit == LAST) t_on <= 1'b0;
				t_bit <= t_bit + 4'd1;
			end else
				t_cnt <= t_cnt + 1'b1;
		end
	end

	// ------------------------------------------------------------- receive
	// Justification: (reg-a) line sample, bit timer, bit count, data+parity
	logic          r_in;
	logic [CW-1:0] r_cnt;
	logic [3:0]    r_bit;
	logic [8:0]    r_sh;
	logic          r_on;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			r_in     <= 1'b1;
			r_on     <= 1'b0;
			r_cnt    <= '0;
			r_bit    <= 4'd0;
			r_sh     <= 9'd0;
			rx_data  <= 8'd0;
			rx_valid <= 1'b0;
		end else if (ce) begin
			r_in     <= rxd;
			rx_valid <= 1'b0;
			if (!r_on) begin
				if (!r_in) begin
					r_on  <= 1'b1;
					r_cnt <= '0;
					r_bit <= 4'd0;
				end
			end else if (r_cnt == (r_bit == 4'd0 ? HALF : FULL)) begin
				r_cnt <= '0;
				r_bit <= r_bit + 4'd1;
				if (r_bit == 4'd0) begin
					if (r_in) r_on <= 1'b0;             // a glitch, not a start bit
				end else if (r_bit == LAST) begin
					r_on <= 1'b0;
					if (r_in) begin
						rx_data  <= r_sh[7:0];
						rx_valid <= 1'b1;
					end
				end else
					r_sh <= {r_in, r_sh[8:1]};
			end else
				r_cnt <= r_cnt + 1'b1;
		end
	end

endmodule

`default_nettype wire

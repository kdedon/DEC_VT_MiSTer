// SPDX-License-Identifier: MIT
// Copyright (c) 2026 the VT420_MiSTer authors
//
// Host-side UART on a serial chip's real pins, for the MiSTer serial
// bridge (mstr_serial_ring): the chip's TxD becomes tx_* bytes, rx_* bytes
// become its RxD, so the chip model is never edited and RX pacing is the
// line rate.  All pins are synchronous to clk (synchronise first if not).
//
// Rate, a 16x tick shared by both directions:
//   rsrc 0  bclk: one tick per rising edge (the line's own x16 bit clock,
//           e.g. a CTC output or an SCC baud generator net);
//   rsrc 1  div:  a tick every div + 1 clocks (OSD rate);
//   rsrc 2  autobaud: the shortest low pulse on TxD (>= 32 clocks) is one
//           bit, tick = that / 16; div until the first pulse is measured.
// Framing fmt = {stop[1:0], parity[1:0], data bits[3:0]} (the bridge's
// descriptor +7 bits 39:32): stop 1, 2, 3 = 1.5; parity 0 none, 1 odd,
// 2 even, 3 mark/space (mark sent, not checked); data bits 5..8.
//
// TxD side: start bit confirmed at its middle, bits sampled at their
// middles, parity not checked.  A frame with zero data and a low stop bit
// is a break (tx_brk pulse); other framing errors are dropped.  One byte is
// held for tx_ready; a byte arriving while it is still held is dropped
// (tx_ovr pulse) - drive cts_n from the bridge's tx_space to avoid that.
// RxD side: a frame per accepted byte (rx_valid && rx_ready); rx_brk holds
// RxD low for BRK_CLKS after the current frame.
// Modem pins are plain inversions: dtr/rts out of the chip's DTR_n/RTS_n,
// dcd_n/dsr_n/ri_n into the chip, cts_n = !(cts && tx_space).
`default_nettype none

module mstr_pin_uart #(
	parameter int BRK_CLKS = 21666667      // 250 ms at 86.67 MHz
) (
	input  logic        clk,
	input  logic        rst_n,

	input  logic [1:0]  rsrc,
	input  logic        bclk,
	input  logic [15:0] div,
	input  logic [7:0]  fmt,
	output logic        ab_lock,           // autobaud has measured a bit
	output logic [15:0] ab_div,            // its divider (clocks per tick - 1)

	input  logic        txd,               // chip TxD
	output logic        rxd,               // chip RxD
	input  logic        dtr_n,
	input  logic        rts_n,
	output logic        dcd_n,
	output logic        cts_n,
	output logic        dsr_n,
	output logic        ri_n,

	output logic        tx_valid,          // bytes the chip sent
	output logic [7:0]  tx_data,
	input  logic        tx_ready,
	output logic        tx_brk,
	output logic        tx_ovr,
	input  logic        tx_space,
	input  logic        rx_valid,          // bytes for the chip
	input  logic [7:0]  rx_data,
	output logic        rx_ready,
	input  logic        rx_brk,

	output logic        dtr,
	output logic        rts,
	input  logic        dcd,
	input  logic        cts,
	input  logic        dsr,
	input  logic        ri
);
	assign dtr = !dtr_n;
	assign rts = !rts_n;
	assign dcd_n = !dcd;
	assign dsr_n = !dsr;
	assign ri_n = !ri;
	assign cts_n = !(cts && tx_space);

	wire [3:0] nb = (fmt[3:0] < 4'd5 || fmt[3:0] > 4'd8) ? 4'd8 : fmt[3:0];
	wire       par = fmt[5:4] != 2'd0;

	// ------------------------------------------------------ tick
	// Justification: bit clock edge detect, divider, autobaud low-pulse
	// counter and shortest pulse.
	logic        bclk_q;
	logic [15:0] dc;
	logic [19:0] lc, lmin;
	logic        txd_q;
	logic        tick;
	assign ab_lock = lmin != 20'hFFFFF;
	assign ab_div = (lmin[19:4] == 16'd0) ? 16'd0 : lmin[19:4] - 16'd1;
	wire [15:0] dv = (rsrc == 2'd2 && ab_lock) ? ab_div : div;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			bclk_q <= 1'b0; dc <= 16'd0; tick <= 1'b0;
		end else begin
			bclk_q <= bclk;
			if (rsrc == 2'd0) begin
				tick <= bclk && !bclk_q;
				dc <= 16'd0;
			end else if (dc >= dv) begin
				tick <= 1'b1; dc <= 16'd0;
			end else begin
				tick <= 1'b0; dc <= dc + 16'd1;
			end
		end
	end
	always_ff @(posedge clk) begin
		if (!rst_n || rsrc != 2'd2) begin
			txd_q <= 1'b1; lc <= 20'd0; lmin <= 20'hFFFFF;
		end else begin
			txd_q <= txd;
			if (!txd) begin
				if (lc != 20'hFFFFF) lc <= lc + 20'd1;
			end else begin
				lc <= 20'd0;
				if (!txd_q && lc >= 20'd32 && lc < lmin) lmin <= lc;
			end
		end
	end

	// ------------------------------------------------------ TxD -> bytes
	typedef enum logic [2:0] { RIdle, RStart, RBits, RWait } r_e;
	// Justification: receiver state, tick count within a bit, bit index,
	// shift register, held byte.
	r_e         rs;
	logic [3:0] rt, ri_bit;
	logic [7:0] rsh;
	wire [3:0]  rlast = nb + (par ? 4'd1 : 4'd0);   // index of the stop bit
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			rs <= RIdle; rt <= 4'd0; ri_bit <= 4'd0; rsh <= 8'd0;
			tx_valid <= 1'b0; tx_data <= 8'h00; tx_brk <= 1'b0; tx_ovr <= 1'b0;
		end else begin
			tx_brk <= 1'b0; tx_ovr <= 1'b0;
			if (tx_valid && tx_ready) tx_valid <= 1'b0;
			if (tick) unique case (rs)
				RIdle: if (!txd) begin rs <= RStart; rt <= 4'd0; end
				RStart: begin
					rt <= rt + 4'd1;
					if (rt == 4'd7) begin
						if (txd) rs <= RIdle;
						else begin rs <= RBits; rt <= 4'd0; ri_bit <= 4'd0; rsh <= 8'd0; end
					end
				end
				RBits: begin
					rt <= rt + 4'd1;
					if (rt == 4'd15) begin
						ri_bit <= ri_bit + 4'd1;
						if (ri_bit == rlast) begin
							if (txd) begin
								rs <= RIdle;
								if (tx_valid && !tx_ready) tx_ovr <= 1'b1;
								else begin tx_valid <= 1'b1; tx_data <= rsh; end
							end else begin
								if (rsh == 8'h00) tx_brk <= 1'b1;
								rs <= RWait;
							end
						end else if (ri_bit < nb) rsh[ri_bit[2:0]] <= txd;
					end
				end
				RWait: if (txd) rs <= RIdle;
				default: rs <= RIdle;
			endcase
		end
	end

	// ------------------------------------------------------ bytes -> RxD
	typedef enum logic [1:0] { TIdle, TFrame, TBrk } t_e;
	// Justification: transmitter state, frame shift register, ticks left in
	// the frame, break request and length.
	t_e          ts;
	logic [8:0]  fr;
	logic [7:0]  tleft;
	logic [3:0]  tt;
	logic        brk_req;
	logic [$clog2(BRK_CLKS + 1)-1:0] bc;
	wire [7:0]   dm = rx_data & (8'hFF >> (4'd8 - nb));
	wire         pb = (fmt[5:4] == 2'd1) ? !(^dm) : (fmt[5:4] == 2'd2) ? ^dm : 1'b1;
	// ticks in a frame: 16 per start/data/parity bit, then the stop bits
	wire [7:0]   ftk = {4'd0, 4'd1 + nb + (par ? 4'd1 : 4'd0)} * 8'd16 +
		((fmt[7:6] == 2'd2) ? 8'd32 : (fmt[7:6] == 2'd3) ? 8'd24 : 8'd16);
	// start, data, parity, then ones
	logic [9:0]  fr_c;
	always_comb begin
		fr_c = 10'h3FE;
		for (int i = 0; i < 8; i++) if (4'(i) < nb) fr_c[1 + i] = rx_data[i];
		if (par) fr_c[4'd1 + nb] = pb;
	end
	assign rx_ready = ts == TIdle && !brk_req && tick;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			ts <= TIdle; fr <= 9'h1FF; tleft <= 8'd0; tt <= 4'd0; brk_req <= 1'b0; bc <= '0; rxd <= 1'b1;
		end else begin
			if (rx_brk) brk_req <= 1'b1;
			unique case (ts)
				TIdle: begin
					rxd <= 1'b1;
					if (brk_req) begin
						brk_req <= 1'b0; ts <= TBrk; bc <= '0; rxd <= 1'b0;
					end else if (rx_valid && rx_ready) begin
						fr <= fr_c[9:1];
						ts <= TFrame; tleft <= ftk - 8'd1; tt <= 4'd0; rxd <= fr_c[0];
					end
				end
				TFrame: if (tick) begin
					tt <= tt + 4'd1;
					if (tt == 4'd15) begin fr <= {1'b1, fr[8:1]}; rxd <= fr[0]; end
					if (tleft == 8'd0) begin ts <= TIdle; rxd <= 1'b1; end
					else tleft <= tleft - 8'd1;
				end
				TBrk: begin
					bc <= bc + 1'b1;
					if (bc == $bits(bc)'(BRK_CLKS - 1)) begin ts <= TIdle; rxd <= 1'b1; end
				end
				default: ts <= TIdle;
			endcase
		end
	end
endmodule

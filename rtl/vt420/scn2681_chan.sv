// One SCN2681 serial channel: MR1/MR2, CSR, CR, SR, THR, RHR with the
// 3-deep receive FIFO (a fourth character waits in the shift register),
// parity/framing/break handling, the four channel modes (normal, auto echo,
// local loop, remote loop) and RTS/CTS control.
//
// Clocks arrive as 16x enables (rx16, tx16).  The receiver confirms a start
// bit after 8 low samples, then samples every 16 clocks (bit centre).  The
// transmitter shifts one bit per 16 clocks; the stop length follows MR2[3:0]
// in sixteenths of a bit.
`default_nettype none

module scn2681_chan (
	input  logic       clk,
	input  logic       rst,       // synchronous, active high (chip RESET)
	input  logic       rx16,
	input  logic       tx16,

	// register access (one-clock strobes)
	input  logic       wr_mr,
	input  logic       wr_csr,
	input  logic       wr_cr,
	input  logic       wr_thr,
	input  logic       rd_mr,
	input  logic       rd_rhr,
	input  logic [7:0] wdata,
	output logic [7:0] mr_q,      // MR1 or MR2 per the pointer
	output logic [7:0] sr,
	output logic [7:0] rhr,

	input  logic       rxd,
	output logic       txd,
	input  logic       cts_n,     // IP0 / IP1
	output logic       rts_clr,   // pulse: negate RTS (clear OPR bit)
	output logic       rts_set,   // pulse: assert RTS (set OPR bit)
	output logic       rxrdy_int, // RxRDY or FFULL per MR1[6]
	output logic       txrdy,
	output logic       dbreak,    // pulse: break start or end detected
	output logic [7:0] csr_q,
	output logic [4:0] fmt,       // MR1[4:0]: parity mode, parity type, bits
	output logic       loop_local
);

	logic [7:0] mr1, mr2;
	logic       mr_ptr;
	logic       rx_en, tx_en;
	logic [7:0] csr;
	assign csr_q = csr;
	assign fmt = mr1[4:0];
	assign mr_q = mr_ptr ? mr2 : mr1;

	wire [1:0] cmode = mr2[7:6];
	assign loop_local = cmode == 2'b10;
	wire [3:0] nbits = 4'd5 + {2'b00, mr1[1:0]};
	wire       par_on = mr1[4:3] == 2'b00 || mr1[4:3] == 2'b01 || mr1[4:3] == 2'b11;
	wire       par_force = mr1[4:3] == 2'b01;

	wire [2:0] misc = wdata[6:4];
	wire cmd_rst_mr   = wr_cr && misc == 3'd1;
	wire cmd_rst_rx   = wr_cr && misc == 3'd2;
	wire cmd_rst_tx   = wr_cr && misc == 3'd3;
	wire cmd_rst_err  = wr_cr && misc == 3'd4;
	wire cmd_brk_st   = wr_cr && misc == 3'd6;
	wire cmd_brk_sp   = wr_cr && misc == 3'd7;

	always_ff @(posedge clk) begin
		if (rst) begin
			mr1 <= 8'h00; mr2 <= 8'h00; mr_ptr <= 1'b0; csr <= 8'h00;
			rx_en <= 1'b0; tx_en <= 1'b0;
		end else begin
			if (wr_mr) begin
				if (mr_ptr) mr2 <= wdata; else mr1 <= wdata;
				mr_ptr <= 1'b1;
			end else if (rd_mr) begin
				mr_ptr <= 1'b1;
			end
			if (cmd_rst_mr) mr_ptr <= 1'b0;
			if (wr_csr) csr <= wdata;
			if (wr_cr) begin
				if (wdata[1]) rx_en <= 1'b0; else if (wdata[0]) rx_en <= 1'b1;
				if (wdata[3]) tx_en <= 1'b0; else if (wdata[2]) tx_en <= 1'b1;
			end
			if (cmd_rst_rx) rx_en <= 1'b0;
			if (cmd_rst_tx) tx_en <= 1'b0;
		end
	end

	// ---------------------------------------------------------- transmit
	logic [7:0] thr;
	logic       thr_full;
	logic       sh_busy;
	logic [10:0] sh;          // start, data, parity, stop (LSB first)
	logic [3:0] sh_bits;      // bits left before the stop bit
	logic [3:0] div_tx;
	logic [5:0] stop_cnt;     // stop length counter in 16x clocks
	logic       in_stop;
	logic       brk;
	logic       tx_line;
	logic       txd_int;

	wire cts_ok = !mr2[4] || !cts_n;
	wire [5:0] stop_len = (mr1[1:0] == 2'b00 && !mr2[3]) ? (6'd17 + {3'b000, mr2[2:0]}) :
	                      (mr2[3] ? (6'd25 + {3'b000, mr2[2:0]}) : (6'd9 + {3'b000, mr2[2:0]}));

	function automatic logic parity_of(input logic [7:0] d, input logic [3:0] n, input logic odd);
		logic p;
		p = odd;
		for (int i = 0; i < 8; i++) if (i < n) p = p ^ d[i];
		return p;
	endfunction

	wire tx_par = par_force ? mr1[2] : parity_of(thr, nbits, mr1[2]);
	// the next start bit begins on the tick that ends the stop bit
	wire stop_end = sh_busy && in_stop && stop_cnt + 6'd1 >= stop_len;
	wire tx_load = thr_full && cts_ok && !(wr_thr && tx_en) && (!sh_busy || stop_end);

	always_ff @(posedge clk) begin
		if (rst || cmd_rst_tx) begin
			thr_full <= 1'b0; sh_busy <= 1'b0; sh <= 11'h7FF; sh_bits <= 4'd0; div_tx <= 4'd0;
			stop_cnt <= 6'd0; in_stop <= 1'b0; tx_line <= 1'b1;
			if (rst) brk <= 1'b0;
		end else begin
			if (cmd_brk_st && tx_en) brk <= 1'b1;
			if (cmd_brk_sp) brk <= 1'b0;
			if (wr_thr && tx_en && cmode != 2'b01 && cmode != 2'b11) thr_full <= 1'b1;
			if (wr_thr && tx_en) thr <= wdata;
			if (tx16) begin
				if (tx_load) begin
					// start bit goes out now
					sh_busy <= 1'b1;
					thr_full <= 1'b0;
					tx_line <= 1'b0;
					div_tx <= 4'd0;
					in_stop <= 1'b0;
					sh <= (11'h7FE << nbits) | ({10'h000, tx_par} << nbits) |
					      ({3'b000, thr} & ~(11'h7FF << nbits));
					sh_bits <= nbits + (par_on ? 4'd1 : 4'd0);
				end else if (sh_busy) begin
					div_tx <= div_tx + 4'd1;
					if (in_stop) begin
						stop_cnt <= stop_cnt + 6'd1;
						if (stop_end) sh_busy <= 1'b0;
					end else if (div_tx == 4'd15) begin
						if (sh_bits == 4'd0) begin
							in_stop <= 1'b1;
							stop_cnt <= 6'd0;
							tx_line <= 1'b1;
						end else begin
							tx_line <= sh[0];
							sh <= {1'b1, sh[10:1]};
							sh_bits <= sh_bits - 4'd1;
						end
					end
				end
			end
		end
	end
	// data bits shift LSB first; with parity off the parity slot is skipped
	// because sh_bits counts only nbits.
	wire temt = !thr_full && !sh_busy;
	assign txrdy = tx_en && !thr_full;

	// TxRTS: negate RTS when the transmitter is disabled and empty
	logic temt_q;
	always_ff @(posedge clk) temt_q <= temt;
	logic rts_tx_clr;
	assign rts_tx_clr = mr2[5] && !tx_en && temt && !temt_q;

	// ----------------------------------------------------------- receive
	logic [10:0] fifo [3];     // {break, fe, pe, data}
	logic [1:0]  fcnt;
	logic [3:0]  div_rx;
	logic        rx_busy;
	logic [3:0]  rx_bits;     // data bits collected
	logic [7:0]  rx_sh;
	logic        rx_par_bit;
	logic        rx_in_par;
	logic        rx_in_stop;
	logic        ovr;
	logic        rx_line_q;
	logic        brk_now, brk_q;
	logic [2:0]  blk;         // block-mode error accumulator: rb fe pe

	// receive input per channel mode
	wire rx_in = (cmode == 2'b10) ? txd_int : rxd;

	wire rx_ce = (cmode == 2'b10) ? tx16 : rx16;
	wire [3:0] rx_need = nbits;

	logic push, rx_start;
	logic [10:0] push_w;
	always_ff @(posedge clk) begin
		if (rst || cmd_rst_rx) begin
			rx_busy <= 1'b0; div_rx <= 4'd0; rx_bits <= 4'd0; rx_sh <= 8'h00; rx_in_par <= 1'b0;
			rx_in_stop <= 1'b0; rx_par_bit <= 1'b0; rx_line_q <= 1'b1; push <= 1'b0; push_w <= 11'h000;
			brk_now <= 1'b0; rx_start <= 1'b0;
		end else begin
			push <= 1'b0;
			rx_start <= 1'b0;
			if (rx_ce) begin
				rx_line_q <= rx_in;
				if (!rx_busy) begin
					if (brk_now) begin
						if (rx_in) brk_now <= 1'b0;          // break ends on a mark
					end else if (!rx_in) begin
						div_rx <= div_rx + 4'd1;
						if (div_rx == 4'd7) begin            // start bit confirmed
							rx_busy <= 1'b1;
							rx_start <= 1'b1;
							div_rx <= 4'd0;
							rx_bits <= 4'd0;
							rx_in_par <= 1'b0;
							rx_in_stop <= 1'b0;
						end
					end else begin
						div_rx <= 4'd0;
					end
				end else begin
					div_rx <= div_rx + 4'd1;
					if (div_rx == 4'd15) begin
						if (rx_in_stop) begin
							rx_busy <= 1'b0;
							div_rx <= 4'd0;
							// break: all data zero, parity zero, stop zero
							if (!rx_in && rx_sh == 8'h00 && (!par_on || !rx_par_bit)) begin
								brk_now <= 1'b1;
								push <= rx_en;
								push_w <= {1'b1, 1'b0, 1'b0, 8'h00};
							end else begin
								push <= rx_en;
								push_w <= {1'b0, !rx_in,
								           par_on && !par_force && (parity_of(rx_sh, nbits, mr1[2]) != rx_par_bit) ||
								           par_on && par_force && (rx_par_bit != mr1[2]),
								           rx_sh};
							end
						end else if (rx_in_par) begin
							rx_par_bit <= rx_in;
							rx_in_par <= 1'b0;
							rx_in_stop <= 1'b1;
						end else begin
							// LSB first: shift into position rx_bits
							if (rx_bits == 4'd0) rx_sh <= {7'h00, rx_in};
							else rx_sh[rx_bits[2:0]] <= rx_in;
							rx_bits <= rx_bits + 4'd1;
							if (rx_bits + 4'd1 == rx_need) begin
								if (par_on) rx_in_par <= 1'b1; else rx_in_stop <= 1'b1;
							end
						end
					end
				end
			end
		end
	end

	// FIFO: index 0 is the top (oldest).  With the FIFO full a finished
	// character waits in the shift register (held) and moves up when the
	// RHR is read; the next start bit overwrites it and sets overrun.
	logic        held;
	logic [10:0] held_w;
	wire pop = rd_rhr && fcnt != 2'd0;
	wire ld = held || push;
	wire [10:0] ld_w = held ? held_w : push_w;
	wire ld_fifo = ld && (fcnt != 2'd3 || pop);
	always_ff @(posedge clk) begin
		if (rst || cmd_rst_rx) begin
			fcnt <= 2'd0; ovr <= 1'b0; held <= 1'b0; held_w <= 11'h000;
			fifo[0] <= 11'h000; fifo[1] <= 11'h000; fifo[2] <= 11'h000;
		end else begin
			if (cmd_rst_err) ovr <= 1'b0;
			if (pop) begin fifo[0] <= fifo[1]; fifo[1] <= fifo[2]; end
			if (ld_fifo) fifo[pop ? fcnt - 2'd1 : fcnt] <= ld_w;
			if (pop && !ld_fifo) fcnt <= fcnt - 2'd1;
			if (ld_fifo && !pop) fcnt <= fcnt + 2'd1;
			if (held && push) begin
				held_w <= push_w;
				if (!pop) ovr <= 1'b1;
			end else if (ld) begin
				held <= !ld_fifo;
				held_w <= ld_w;
			end
			if (rx_start && held && !pop) begin held <= 1'b0; ovr <= 1'b1; end
		end
	end

	// block error mode accumulates until reset error status
	always_ff @(posedge clk) begin
		if (rst || cmd_rst_rx || cmd_rst_err) blk <= 3'b000;
		else if (ld_fifo) blk <= blk | ld_w[10:8];
	end

	wire [2:0] err_now = (fcnt != 2'd0) ? (mr1[5] ? blk : fifo[0][10:8]) : (mr1[5] ? blk : 3'b000);
	assign rhr = fifo[0][7:0];
	assign sr = {err_now[2], err_now[1], err_now[0], ovr, temt && tx_en, txrdy, fcnt == 2'd3, fcnt != 2'd0};
	assign rxrdy_int = mr1[6] ? (fcnt == 2'd3) : (fcnt != 2'd0);

	// break change
	always_ff @(posedge clk) brk_q <= brk_now;
	assign dbreak = brk_now != brk_q;

	// RxRTS: negate RTS when the FIFO fills, assert again when a slot frees
	logic full_q;
	always_ff @(posedge clk) full_q <= (fcnt == 2'd3);
	assign rts_set = mr1[7] && !(fcnt == 2'd3) && full_q;
	assign rts_clr = rts_tx_clr || (mr1[7] && (fcnt == 2'd3) && !full_q);

	// ------------------------------------------------------------- TxD pin
	assign txd_int = brk ? 1'b0 : tx_line;
	always_comb begin
		unique case (cmode)
			2'b00: txd = txd_int;
			2'b01: txd = rxd;          // auto echo
			2'b10: txd = 1'b1;         // local loop: line held marking
			default: txd = rxd;        // remote loop
		endcase
	end

	logic unused;
	assign unused = rx_line_q;
endmodule

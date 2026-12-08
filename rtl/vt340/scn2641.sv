// SCN2641-type ACIA (VT340 printer port): one asynchronous channel with an
// internal baud-rate generator.
//
// Registers (addr): 0 RHR / THR, 1 SR (read), 2 MR1 / MR2 (pointer, toggled
// by each access, cleared by a CR access), 3 CR.
// SR: 0 TxRDY, 1 RxRDY, 2 TxEMT, 3 parity error, 4 overrun, 5 framing error.
// CR: 0 TxEN, 1 DTR, 2 RxEN, 3 break, 4 reset error flags, 5 RTS,
//     7:6 mode (00 normal, 01 auto echo, 10 local loop, 11 remote loop).
// MR1: 3:2 length 5-8, 4 parity on, 5 even, 7:6 stop (11 = 2, else 1).
// MR2: 3:0 rate (50 ... 19200 Bd); MR1 1:0 (clock factor) is not used, the
// channel always runs 16x from the generator.
//
// x1_ce is the 3.6864 MHz clock; the generator divides it by 16 x baud.
// Bus strobes are one clk wide; a read has its side effects (RxRDY clear,
// pointer) on the strobe and returns data combinationally from addr.
// intr = RxRDY | (TxEN & TxRDY).
// fmt = {16x tick, 16x tick, format as 2681 MR1[4:0]} for the virtual line.
`default_nettype none

module scn2641 (
	input  logic       clk,
	input  logic       rst,        // synchronous, active high
	input  logic       x1_ce,
	input  logic [1:0] addr,
	input  logic       rd,
	input  logic       wr,
	input  logic [7:0] wdata,
	output logic [7:0] rdata,
	input  logic       rxd,
	output logic       txd,
	output logic       dtr_n,
	output logic       rts_n,
	output logic       intr,
	output logic [6:0] fmt
);
	logic [7:0] mr1, mr2, cr, rhr;
	logic       mr_ptr;
	logic       rx_rdy, ovr, perr, ferr;

	// ---------------------------------------------- baud-rate generator
	logic [12:0] div;
	always_comb begin
		unique case (mr2[3:0])
			4'd0:  div = 13'd4608;   // 50
			4'd1:  div = 13'd3072;   // 75
			4'd2:  div = 13'd2095;   // 110
			4'd3:  div = 13'd1713;   // 134.5
			4'd4:  div = 13'd1536;   // 150
			4'd5:  div = 13'd768;    // 300
			4'd6:  div = 13'd384;    // 600
			4'd7:  div = 13'd192;    // 1200
			4'd8:  div = 13'd128;    // 1800
			4'd9:  div = 13'd115;    // 2000
			4'd10: div = 13'd96;     // 2400
			4'd11: div = 13'd64;     // 3600
			4'd12: div = 13'd48;     // 4800
			4'd13: div = 13'd32;     // 7200
			4'd14: div = 13'd24;     // 9600
			default: div = 13'd12;   // 19200
		endcase
	end
	logic [12:0] brg;
	logic        ce16;
	always_ff @(posedge clk) begin
		if (rst) begin brg <= 13'd0; ce16 <= 1'b0; end
		else begin
			ce16 <= 1'b0;
			if (x1_ce) begin
				if (brg >= div - 13'd1) begin brg <= 13'd0; ce16 <= 1'b1; end
				else brg <= brg + 13'd1;
			end
		end
	end

	// ------------------------------------------------------ format
	wire [3:0] nbits  = 4'd5 + {2'b00, mr1[3:2]};
	wire       par_on = mr1[4];
	wire       par_ev = mr1[5];
	wire       stop2  = mr1[7:6] == 2'b11;
	wire [1:0] cmode  = cr[7:6];
	wire       tx_en  = cr[0];
	wire       rx_en  = cr[2];

	// ------------------------------------------------- transmitter
	// Justification: (reg-a) holding register, shifter, bit timing
	logic [7:0] thr;
	logic       thr_full;
	logic [10:0] tsr;              // LSB first, stop bits as ones
	logic [3:0]  t_left, t_div;
	logic        t_busy, txo;
	wire  [7:0]  tmask = 8'hFF >> (4'd8 - nbits);
	wire  [7:0]  tdat  = thr & tmask;
	wire         tpar  = ^tdat ^ !par_ev;
	// the next start bit begins on the tick that ends the last stop bit
	wire         tload = thr_full && tx_en && (!t_busy || (t_div == 4'd15 && t_left == 4'd0));
	always_ff @(posedge clk) begin
		if (rst) begin
			thr <= 8'h00; thr_full <= 1'b0; tsr <= 11'h7FF; t_left <= 4'd0; t_div <= 4'd0;
			t_busy <= 1'b0; txo <= 1'b1;
		end else begin
			if (ce16) begin
				if (tload) begin
					// start, data, parity, stop(s)
					tsr <= (11'h7FF << (nbits + {3'd0, par_on})) |
					       (11'(tdat) | (par_on ? 11'(tpar) << nbits : 11'd0));
					t_left <= nbits + {3'd0, par_on} + (stop2 ? 4'd2 : 4'd1);
					t_busy <= 1'b1; thr_full <= 1'b0; t_div <= 4'd0; txo <= 1'b0;
				end else if (!t_busy) begin
					txo <= 1'b1;
				end else begin
					t_div <= t_div + 4'd1;
					if (t_div == 4'd15) begin
						if (t_left == 4'd0) begin t_busy <= 1'b0; txo <= 1'b1; end
						else begin
							txo <= tsr[0]; tsr <= {1'b1, tsr[10:1]}; t_left <= t_left - 4'd1;
						end
					end
				end
			end
			// THR loads while TxEN is off and is held until it is set again;
			// clearing TxEN lets the character in progress finish
			if (wr && addr == 2'd0) begin thr <= wdata; thr_full <= 1'b1; end
		end
	end
	wire tx_line = cr[3] ? 1'b0 : txo;

	// ---------------------------------------------------- receiver
	// Justification: (reg-a) synchroniser for the external pin, shifter, bit timing
	logic [1:0] rsync;
	always_ff @(posedge clk) rsync <= {rsync[0], rxd};
	wire rx_in = cmode == 2'b10 ? tx_line : rsync[1];
	logic [3:0] r_div, r_bit;
	logic       r_busy;
	logic [7:0] rsr;
	logic       rpar;
	always_ff @(posedge clk) begin
		if (rst) begin
			r_div <= 4'd0; r_bit <= 4'd0; r_busy <= 1'b0; rsr <= 8'd0; rpar <= 1'b0;
			rhr <= 8'h00; rx_rdy <= 1'b0; ovr <= 1'b0; perr <= 1'b0; ferr <= 1'b0;
		end else begin
			if (rd && addr == 2'd0) rx_rdy <= 1'b0;
			if (wr && addr == 2'd3 && wdata[4]) begin ovr <= 1'b0; perr <= 1'b0; ferr <= 1'b0; end
			if (!rx_en) r_busy <= 1'b0;
			else if (ce16) begin
				if (!r_busy) begin
					if (!rx_in) begin r_busy <= 1'b1; r_div <= 4'd0; r_bit <= 4'd0; rpar <= 1'b0; end
				end else begin
					r_div <= r_div + 4'd1;
					if (r_div == 4'd7) begin
						// bit centre: 0 start, 1..n data, n+1 parity, then stop
						if (r_bit == 4'd0) begin
							if (rx_in) r_busy <= 1'b0;        // false start
						end else if (r_bit <= nbits) begin
							rsr <= {rx_in, rsr[7:1]}; rpar <= rpar ^ rx_in;
						end else if (par_on && r_bit == nbits + 4'd1) begin
							rpar <= rpar ^ rx_in;
						end else begin
							rhr <= rsr >> (4'd8 - nbits);
							if (rx_rdy && !(rd && addr == 2'd0)) ovr <= 1'b1;
							rx_rdy <= 1'b1;
							ferr <= !rx_in;
							perr <= par_on && (rpar ^ !par_ev);
							r_busy <= 1'b0;
						end
						r_bit <= r_bit + 4'd1;
					end
				end
			end
		end
	end

	// --------------------------------------------- registers
	always_ff @(posedge clk) begin
		if (rst) begin
			mr1 <= 8'h00; mr2 <= 8'h00; mr_ptr <= 1'b0; cr <= 8'h00;
		end else if (wr) begin
			unique case (addr)
				2'd2: begin if (mr_ptr) mr2 <= wdata; else mr1 <= wdata; mr_ptr <= !mr_ptr; end
				2'd3: begin cr <= wdata; mr_ptr <= 1'b0; end
				default: ;
			endcase
		end else if (rd) begin
			if (addr == 2'd2) mr_ptr <= !mr_ptr;
			else if (addr == 2'd3) mr_ptr <= 1'b0;
		end
	end

	wire tx_rdy = tx_en && !thr_full;
	wire tx_emt = tx_en && !thr_full && !t_busy;
	wire [7:0] sr = {2'b00, ferr, ovr, perr, tx_emt, rx_rdy, tx_rdy};
	always_comb begin
		unique case (addr)
			2'd0: rdata = rhr;
			2'd1: rdata = sr;
			2'd2: rdata = mr_ptr ? mr2 : mr1;
			default: rdata = cr;
		endcase
	end

	assign txd   = cmode == 2'b10 ? 1'b1 : (cmode == 2'b01 ? rsync[1] : tx_line);
	assign dtr_n = !cr[1];
	assign rts_n = !cr[5];
	assign intr  = rx_rdy || tx_rdy;
	assign fmt   = {ce16, ce16, par_on ? 2'b00 : 2'b10, !par_ev, mr1[3:2]};
endmodule

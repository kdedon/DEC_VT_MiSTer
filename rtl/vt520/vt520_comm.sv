// One of the gate array's three comm channels: an async line, received
// bytes put by DMA into a ring in DRAM page 4, a transmit holding
// register.
//
// Fields (f, the register's role; addresses per channel in vt520_core):
//   0 mode    b1 two stop bits, b5 local loopback, b7:6/b4:2 format
//             (mode & DCh: D0 8E, D4 8O, 5C 7E, 58 7O, 50 7M, 54 7S, else 8N)
//             VT510: b0 8 bits, b4 parity, b3:2 even / odd / space / mark
//   1 baud    b3:0 rate code: 0-10 = 300 ... 115200, else 9600
//   3 txd     write: byte to send
//   5 intr    write: enables b1 XOFF level, b2 resume level, b3 transmitter
//             read: causes, b3 transmitter free (unmasked), b1/b2 masked
//   6 xoff, 7 resume   levels in units of 16 bytes
//   8 page    ring start page (offset bits 14:8 in DRAM page 4);
//             a write empties the ring, the next byte goes to offset 1
//   9 mask    ring size = (~mask + 1) pages; page bits under mask fixed
//   10 modem  write: b0 DTR, b1 RTS (0 = on); read: F0h | b0 CTS, b1 DSR,
//             b2 DCD, b3 RI, 0 = asserted
//   11 rxst   read: b7 a byte arrived, b6 ring not empty, b4 break,
//             framing error or overrun; others as written.  Write: b3
//             consume one byte, b4 clear the event, b7 clear arrived
//   12 stat2  read: b6 transmitter busy, b2 transmitter empty
// int_req: an enabled cause is active (the INT1 condition).
`default_nettype none

module vt520_comm (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        wr,
	input  logic [3:0]  f,
	input  logic [7:0]  wdata,
	output logic [7:0]  r_intr,
	output logic [7:0]  r_modem,
	output logic [7:0]  r_rxst,
	output logic [7:0]  r_stat2,
	output logic        int_req,

	output logic        dma_req,
	output logic [14:0] dma_addr,    // offset in DRAM page 4
	output logic [7:0]  dma_data,
	input  logic        dma_ack,

	output logic        txd,
	input  logic        rxd,
	output logic        rts_n,
	output logic        dtr_n,
	input  logic        cts_n,
	input  logic        dsr_n,
	input  logic        dcd_n,
	input  logic        ri_n,
	input  logic        vt510,
	output logic [6:0]  fmt          // {rx16, tx16, MR1[4:0]} for the virtual line
);
	logic [7:0] mode, baud, intr, xoff, resume, page, mask, modem, rxst_w;

	// ------------------------------------------------------- format
	logic       par_en, par_odd, par_force, bits7;
	always_comb begin
		par_en = 1'b1; par_odd = 1'b0; par_force = 1'b0; bits7 = 1'b0;
		case (mode & 8'hDC)
			8'hD0: ;
			8'hD4: par_odd = 1'b1;
			8'h5C: bits7 = 1'b1;
			8'h58: begin bits7 = 1'b1; par_odd = 1'b1; end
			8'h50: begin bits7 = 1'b1; par_force = 1'b1; par_odd = 1'b1; end   // mark
			8'h54: begin bits7 = 1'b1; par_force = 1'b1; end                   // space
			default: par_en = 1'b0;
		endcase
		if (vt510) begin
			bits7 = !mode[0]; par_en = mode[4]; par_force = mode[3]; par_odd = mode[2];
		end
	end
	wire stop2 = mode[1];
	wire loop  = mode[5];

	// ------------------------------------------------- 16x enable
	logic [23:0] nco;
	logic [19:0] inc;
	always_comb begin
		case (baud[3:0])
			4'd0: inc = 20'd929;     4'd1: inc = 20'd1858;    4'd2: inc = 20'd3717;
			4'd3: inc = 20'd7434;    4'd4: inc = 20'd14867;   4'd6: inc = 20'd59469;
			4'd7: inc = 20'd118938;  4'd8: inc = 20'd178406;  4'd9: inc = 20'd237875;
			4'd10: inc = 20'd356813; default: inc = 20'd29734;
		endcase
	end
	wire [24:0] nco_sum = {1'b0, nco} + {5'd0, inc};
	logic ce16;
	always_ff @(posedge clk) begin
		if (!rst_n) begin nco <= 24'd0; ce16 <= 1'b0; end
		else begin nco <= nco_sum[23:0]; ce16 <= nco_sum[24]; end
	end
	assign fmt = {ce16, ce16, par_en ? {par_force, 1'b0} : 2'b10, par_odd, 1'b1, !bits7};

	// --------------------------------------------------- transmitter
	logic       hold_full, sh_busy;
	logic [7:0] hold;
	logic [10:0] sh;                 // LSB first, shifted out
	logic [3:0] sh_n, tdiv;
	logic       tline;
	wire        tpar = par_force ? par_odd : (^(bits7 ? {1'b0, hold[6:0]} : hold)) ^ par_odd;
	// the next start bit begins on the tick that ends the last stop bit
	wire        tload = hold_full && !(wr && f == 4'd3) && (!sh_busy || (tdiv == 4'd15 && sh_n == 4'd0));
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			hold_full <= 1'b0; sh_busy <= 1'b0; tline <= 1'b1; sh_n <= 4'd0; tdiv <= 4'd0;
			hold <= 8'h00; sh <= 11'h7FF;
		end else begin
			if (wr && f == 4'd3) begin hold <= wdata; hold_full <= 1'b1; end
			if (ce16) begin
				if (tload) begin
					tdiv <= 4'd0;
					hold_full <= 1'b0; sh_busy <= 1'b1; tline <= 1'b0;
					// bits after the start bit; stop bits are the 1s shifted in
					if (bits7) begin
						sh <= par_en ? {3'b111, tpar, hold[6:0]} : {4'b1111, hold[6:0]};
						sh_n <= 4'd7 + {3'd0, par_en} + 4'd1 + {3'd0, stop2};
					end else begin
						sh <= par_en ? {2'b11, tpar, hold} : {3'b111, hold};
						sh_n <= 4'd8 + {3'd0, par_en} + 4'd1 + {3'd0, stop2};
					end
				end else if (!sh_busy) begin
					tdiv <= 4'd0;
				end else begin
					tdiv <= tdiv + 4'd1;
					if (tdiv == 4'd15) begin
						if (sh_n == 4'd0) sh_busy <= 1'b0;
						else begin
							tline <= sh[0]; sh <= {1'b1, sh[10:1]}; sh_n <= sh_n - 4'd1;
						end
					end
				end
			end
		end
	end
	assign txd = loop ? 1'b1 : tline;

	// ------------------------------------------------------ receiver
	wire  rline = loop ? tline : rxd;
	logic r_act, rx_stb, rx_bad;
	logic [3:0] rdiv, rn;
	logic [8:0] rsh;
	logic [7:0] rbyte;
	wire  [3:0] rbits = (bits7 ? 4'd7 : 4'd8) + {3'd0, par_en};
	always_ff @(posedge clk) begin
		rx_stb <= 1'b0;
		if (!rst_n) begin
			r_act <= 1'b0; rdiv <= 4'd0; rn <= 4'd0; rsh <= 9'd0; rbyte <= 8'h00; rx_bad <= 1'b0;
		end else if (ce16) begin
			if (!r_act) begin
				if (!rline) begin
					rdiv <= rdiv + 4'd1;
					if (rdiv == 4'd7) begin r_act <= 1'b1; rdiv <= 4'd0; rn <= 4'd0; end
				end else rdiv <= 4'd0;
			end else begin
				rdiv <= rdiv + 4'd1;
				if (rdiv == 4'd15) begin
					if (rn == rbits) begin
						// stop bit
						r_act <= 1'b0; rdiv <= 4'd0; rx_stb <= 1'b1; rx_bad <= !rline;
						rbyte <= bits7 ? {1'b0, (par_en ? rsh[7:1] : rsh[8:2])} :
						                 (par_en ? rsh[7:0] : rsh[8:1]);
					end else begin
						rsh <= {rline, rsh[8:1]}; rn <= rn + 4'd1;
					end
				end
			end
		end
	end

	// ------------------------------------------------------- the ring
	logic [16:0] pending;
	logic [6:0]  wpage;
	logic [7:0]  woff;
	logic        event_f, seen, ovf, dma_pend;
	wire  [16:0] ring = {1'b0, ~mask + 8'd1, 8'd0} | ((mask == 8'h00) ? 17'h10000 : 17'h0);
	wire  [11:0] xoff_l = {xoff, 4'd0};
	wire  [11:0] res_l  = {resume, 4'd0};
	wire         c_tx   = !hold_full;
	wire         c_xoff = xoff != 8'h00 && pending >= {5'd0, xoff_l};
	wire         c_res  = pending <= {5'd0, res_l};
	wire  [7:0]  cause  = {4'd0, c_tx, c_res & intr[2], c_xoff & intr[1], 1'b0};
	wire  [7:0]  en     = intr & 8'h0E;
	assign int_req = en != 8'h00 && ((en[3] && c_tx) || en[2] || pending >= 17'd16) && (cause & en) != 8'h00;
	assign r_intr  = cause;
	assign r_modem = {4'hF, ri_n, dcd_n, dsr_n, cts_n};
	assign r_rxst  = (rxst_w & 8'h2F) | {seen, pending != 17'd0, 1'b0, event_f, 4'd0};
	assign r_stat2 = hold_full ? 8'h40 : (sh_busy ? 8'h00 : 8'h04);
	assign rts_n = modem[1];
	assign dtr_n = modem[0];
	assign dma_addr = {wpage, woff};
	wire consume = wr && f == 4'd11 && wdata[3] && pending != 17'd0;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			mode <= 8'h00; baud <= 8'h05; intr <= 8'h00; xoff <= 8'h00; resume <= 8'h00;
			page <= 8'h00; mask <= 8'hFF; modem <= 8'hFF; rxst_w <= 8'h00;
			pending <= 17'd0; wpage <= 7'd0; woff <= 8'd0; event_f <= 1'b0; seen <= 1'b0;
			ovf <= 1'b0; dma_pend <= 1'b0; dma_req <= 1'b0; dma_data <= 8'h00;
		end else begin
			if (rx_stb) begin
				if (rx_bad) event_f <= 1'b1;
				if (pending + {16'd0, dma_pend} >= ring) begin
					if (!ovf) begin ovf <= 1'b1; event_f <= 1'b1; end
				end else if (!dma_pend) begin
					dma_pend <= 1'b1; dma_req <= 1'b1; dma_data <= rbyte;
				end else event_f <= 1'b1;            // previous byte not yet stored: overrun
			end
			if (dma_ack) begin
				dma_req <= 1'b0; dma_pend <= 1'b0;
				woff <= woff + 8'd1;
				if (woff == 8'hFF) wpage <= ((wpage + 7'd1) & ~mask[6:0]) | (page[6:0] & mask[6:0]);
				seen <= 1'b1;
			end
			if (dma_ack && !consume) pending <= pending + 17'd1;
			if (consume && !dma_ack) pending <= pending - 17'd1;
			if (consume && pending - 17'd1 <= {1'b0, ring[16:1]}) ovf <= 1'b0;
			if (wr) case (f)
				4'd0: mode <= wdata;
				4'd1: baud <= wdata;
				4'd5: intr <= wdata;
				4'd6: xoff <= wdata;
				4'd7: resume <= wdata;
				4'd8: begin
					page <= wdata; wpage <= wdata[6:0]; woff <= 8'd1;
					pending <= 17'd0; ovf <= 1'b0; seen <= 1'b0; event_f <= 1'b0;
				end
				4'd9: mask <= wdata;
				4'd10: modem <= wdata;
				4'd11: begin
					rxst_w <= wdata;
					if (wdata[4]) event_f <= 1'b0;
					if (wdata[7]) seen <= 1'b0;
				end
				default: ;
			endcase
		end
	end

	logic unused;
	assign unused = ^{baud[7:4], page[7], modem[7:2]};
endmodule

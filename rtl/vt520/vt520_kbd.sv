// The gate array's PS/2 keyboard port (7FF8-7FFB) with an MF2 keyboard
// (ID AB 83) behind it, at the byte level.
//
//   F8 KBD_TX   write: byte to the keyboard; the transmitter is busy for
//               TX_CLKS, then the keyboard answers
//   F9 KBD_LINE 00h inhibit (clock held low), 40h release
//   FA KBD_RX   the last byte received
//   FB KBD_STAT read: b0 DATA, b1 byte ready, b4 frame, b5 CLK, b6
//               transmitter idle.  Write: b1 ack rx, b4 ack frame.
//
// A keyboard byte goes out while the line is released and no byte waits
// to be read: 11 clock periods of 2 x HALF_CLKS, CLK low in every other
// half; the byte is latched at the eleventh falling edge (the firmware's
// power-up BAT wait counts the edges by polling CLK).  int_req = byte
// ready or frame.
//
// BAT: after power-up and after FF the keyboard ignores keys for BAT_CLKS,
// then queues AA.
//
// Keys: key_stb with a scan set 3 code and make (break = F0 prefix).
`default_nettype none

module vt520_kbd #(
	parameter int HALF_CLKS = 2600,    // 30 us at 86.67 MHz
	parameter int TX_CLKS   = 86667,   // 1 ms
	parameter int BAT_CLKS  = 43333333 // 500 ms
) (
	input  logic       clk,
	input  logic       rst_n,
	input  logic       wr,
	input  logic [1:0] a,              // register - F8
	input  logic [7:0] wdata,
	output logic [7:0] rdata,          // a = 2 / 3 (combinational)
	input  logic       frame,          // pulse: frame flag set
	output logic       int_req,
	input  logic       key_stb,
	input  logic [7:0] key_code,
	input  logic       key_make,
	output logic [2:0] leds            // Scroll, Num, Caps
);
	logic [7:0] q [16];
	logic [3:0] qh, qt;
	wire        q_empty = qh == qt;

	logic [7:0] rx, last, line, pend, scanset;
	logic       rx_rdy, frame_f, got;
	logic [4:0] half;                  // halves left, 0 = idle
	logic [$clog2(HALF_CLKS)-1:0] hcnt;
	logic [$clog2(TX_CLKS)-1:0]   tcnt;
	logic       tx_busy;
	logic [7:0] tx_byte;
	logic       bat;
	logic [$clog2(BAT_CLKS)-1:0] bcnt;
	wire        bat_end = bat && bcnt == BAT_CLKS[$bits(bcnt)-1:0] - 1'b1;

	// bytes queued this clock: a command's answer (up to three), then a key (up to two)
	logic [7:0] pb [5];
	logic [2:0] pn;
	logic       q_clr;
	wire        tx_end = tx_busy && tcnt == TX_CLKS[$bits(tcnt)-1:0] - 1'b1;
	wire        bat_go = tx_end && pend == 8'h00 && tx_byte == 8'hFF;
	always_comb begin
		for (int i = 0; i < 5; i++) pb[i] = 8'h00;
		pn = 3'd0;
		q_clr = 1'b0;
		if (tx_end) begin
			pb[0] = 8'hFA; pn = 3'd1;
			if (pend != 8'h00) begin
				if (pend == 8'hF0 && tx_byte == 8'h00) begin pb[1] = scanset; pn = 3'd2; end
			end else case (tx_byte)
				8'hFF: q_clr = 1'b1;
				8'hFE: pb[0] = last;
				8'hEE: pb[0] = 8'hEE;
				8'hF2: begin pb[1] = 8'hAB; pb[2] = 8'h83; pn = 3'd3; end
				8'hED, 8'hF0, 8'hF3, 8'hFB, 8'hFC, 8'hFD, 8'hF4, 8'hF5, 8'hF6, 8'hF7, 8'hF8, 8'hF9, 8'hFA: ;
				default: pb[0] = 8'hFE;
			endcase
		end
		if (bat_end && !bat_go) begin
			pb[pn] = 8'hAA; pn = pn + 3'd1;
		end else if (key_stb && !bat && !bat_go) begin
			if (key_make) begin
				pb[pn] = key_code; pn = pn + 3'd1;
			end else begin
				pb[pn] = 8'hF0; pb[pn + 3'd1] = key_code; pn = pn + 3'd2;
			end
		end
	end
	// the eleventh falling edge takes the byte at qt
	wire       q_pop  = half == 5'd2 && line[6] && hcnt == HALF_CLKS[$bits(hcnt)-1:0] - 1'b1;
	wire [3:0] q_base = q_clr ? qt + {3'd0, q_pop} : qh;

	wire kclk = (half == 5'd0) || !half[0];
	assign rdata = a[0] ? {1'b0, !tx_busy, kclk, frame_f, 2'b00, rx_rdy, 1'b1} : rx;
	assign int_req = rx_rdy || frame_f;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			qh <= 4'd0; qt <= 4'd0; bat <= 1'b1; bcnt <= '0; rx <= 8'h00; last <= 8'h00; line <= 8'h00; pend <= 8'h00;
			scanset <= 8'd2; rx_rdy <= 1'b0; frame_f <= 1'b0; got <= 1'b0; half <= 5'd0;
			hcnt <= '0; tcnt <= '0; tx_busy <= 1'b0; tx_byte <= 8'h00; leds <= 3'd0;
		end else begin
			if (frame) frame_f <= 1'b1;

			// bytes out of the keyboard
			if (half == 5'd0) begin
				got <= 1'b0;
				if (!q_empty && !rx_rdy && line[6] && !got) begin
					half <= 5'd22; hcnt <= '0;
				end
			end else if (!line[6]) begin
				half <= 5'd0;
			end else if (hcnt == HALF_CLKS[$bits(hcnt)-1:0] - 1'b1) begin
				hcnt <= '0;
				half <= half - 5'd1;
				if (half == 5'd2) begin        // eleventh falling edge
					rx <= q[qt]; last <= q[qt]; qt <= qt + 4'd1; rx_rdy <= 1'b1; got <= 1'b1;
				end
			end else hcnt <= hcnt + 1'b1;

			// keyboard answers and keys
			for (int i = 0; i < 5; i++)
				if (3'(i) < pn) q[q_base + 4'(i)] <= pb[i];
			qh <= q_base + {1'b0, pn};

			if (bat_go) begin bat <= 1'b1; bcnt <= '0; end
			else if (bat_end) bat <= 1'b0;
			else if (bat) bcnt <= bcnt + 1'b1;

			if (tx_end) begin
				tx_busy <= 1'b0;
				if (pend != 8'h00) begin
					pend <= 8'h00;
					if (pend == 8'hED) leds <= tx_byte[2:0];
					if (pend == 8'hF0 && tx_byte != 8'h00 && tx_byte <= 8'h03) scanset <= tx_byte;
				end else case (tx_byte)
					8'hFF: scanset <= 8'd2;
					8'hED, 8'hF0, 8'hF3, 8'hFB, 8'hFC, 8'hFD: pend <= tx_byte;
					default: ;
				endcase
			end else if (tx_busy) tcnt <= tcnt + 1'b1;

			if (wr) case (a)
				2'd0: begin tx_byte <= wdata; tx_busy <= 1'b1; tcnt <= '0; end
				2'd1: begin
					line <= wdata;
					if (!wdata[6]) got <= 1'b0;
				end
				2'd3: begin
					if (wdata[1]) rx_rdy <= 1'b0;
					if (wdata[4]) frame_f <= 1'b0;
				end
				default: ;
			endcase
		end
	end

	logic unused;
	assign unused = ^{line[7], line[5:0]};
endmodule

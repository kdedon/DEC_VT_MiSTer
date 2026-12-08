// Firmware download self-check.  Keeps the first 16 bytes the loader
// writes to a model field, reads that line back from SDRAM when the download ends
// and compares the eight beats:
//   code 0 'ok'   every beat matches
//   code 1 'E'    beat k holds word k-1: data sampled one clock early
//   code 2 'L'    beat k holds the next word of its burst: data sampled one
//                 clock late (each word is a single read with burst 4, so
//                 the word after 4j+3 is 4j)
//   code 3 'X'    anything else (corruption, bad phase, no write)
// The result is held on code/valid and sent once as a line at 9600 8N1 on
// txd ("SDRAM<n> ok" or "SDRAM<n> bad E/L/X", CR LF), n = model field; busy is
// high from the download end until the line has gone.  Bytes of the line
// the download did not write are not compared; a download that ends while
// a line is being sent is checked after it.
`default_nettype none

module sdram_check #(
	parameter int BAUD_DIV = 9028          // 86.67 MHz / 9600
) (
	input  logic        clk,
	input  logic        rst_n,

	input  logic        ld_we,
	input  logic [24:0] ld_addr,            // {model, 3'b000, offset[18:0]}
	input  logic [7:0]  ld_data,
	input  logic        done,               // one clock: download finished

	output logic        c_req,
	output logic [23:0] c_addr,             // word address of the line
	input  logic        c_ack,
	input  logic        c_rvalid,
	input  logic [15:0] c_rdata,

	output logic        busy,
	output logic        valid,
	output logic [1:0]  code,
	output logic        txd
);
	typedef enum logic [2:0] {StIdle, StReq, StRead, StCmp, StSend} st_e;
	st_e st;

	// Justification: expected line, line read back, field being written, field
	// of the checked download (the next download may start while sending).
	logic [7:0]  exp_b [16];
	logic [15:0] got [8];
	logic [2:0]  fld_q;
	logic [2:0]  fld_chk;
	logic [2:0]  beat;
	// Justification: bytes of the line written since the last download end;
	// those of the download being checked; a download end waiting, its field
	// and bytes.
	logic [15:0] exp_v, chk_v, pend_v;
	logic        pend;
	logic [2:0]  pend_fld;

	wire ld_line = ld_we && ld_addr[21:4] == 18'd0;
	always_ff @(posedge clk)
		if (ld_line) exp_b[ld_addr[3:0]] <= ld_data;

	function automatic int nx(input int k);
		return (k & 4) | ((k + 1) & 3);
	endfunction

	logic match, early, late;
	always_comb begin
		match = 1'b1; early = 1'b1; late = 1'b1;
		for (int k = 0; k < 8; k++)
			for (int h = 0; h < 2; h++) begin
				if (chk_v[2 * k + h] && got[k][8 * h +: 8] != exp_b[2 * k + h]) match = 1'b0;
				if (chk_v[2 * nx(k) + h] && got[k][8 * h +: 8] != exp_b[2 * nx(k) + h]) late = 1'b0;
			end
		for (int k = 1; k < 8; k++)
			for (int h = 0; h < 2; h++)
				if (chk_v[2 * k - 2 + h] && got[k][8 * h +: 8] != exp_b[2 * k - 2 + h]) early = 1'b0;
	end

	// message: "SDRAM" digit (" ok" | " bad " letter) CR LF
	logic [3:0] ch_i;
	logic [7:0] ch;
	logic       ch_last;
	always_comb begin
		ch = 8'h20; ch_last = 1'b0;
		unique case (ch_i)
			4'd0: ch = 8'h53;
			4'd1: ch = 8'h44;
			4'd2: ch = 8'h52;
			4'd3: ch = 8'h41;
			4'd4: ch = 8'h4D;
			4'd5: ch = 8'h30 + {5'd0, fld_chk};
			4'd6: ch = 8'h20;
			4'd7: ch = (code == 2'd0) ? 8'h6F : 8'h62;
			4'd8: ch = (code == 2'd0) ? 8'h6B : 8'h61;
			4'd9: ch = (code == 2'd0) ? 8'h0D : 8'h64;
			4'd10: begin ch = (code == 2'd0) ? 8'h0A : 8'h20; ch_last = code == 2'd0; end
			4'd11: unique case (code)
				2'd1: ch = 8'h45;
				2'd2: ch = 8'h4C;
				default: ch = 8'h58;
			endcase
			4'd12: ch = 8'h0D;
			4'd13: begin ch = 8'h0A; ch_last = 1'b1; end
			default: ch_last = 1'b1;
		endcase
	end

	// Justification: bit timer, bit index within the frame, frame shift register.
	logic [13:0] div;
	logic [3:0]  bit_n;
	logic [9:0]  sh;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			st <= StIdle; c_req <= 1'b0; c_addr <= 24'd0; fld_q <= 3'd0; fld_chk <= 3'd0; beat <= 3'd0;
			exp_v <= 16'd0; chk_v <= 16'd0; pend_v <= 16'd0; pend <= 1'b0; pend_fld <= 3'd0;
			valid <= 1'b0; code <= 2'd0; ch_i <= 4'd0; div <= 14'd0; bit_n <= 4'd0;
			sh <= 10'h3FF; txd <= 1'b1;
		end else begin
			unique case (st)
				StIdle: if (done || pend) begin
					c_req <= 1'b1; st <= StReq;
					c_addr <= {pend ? pend_fld : fld_q, 21'd0};
					fld_chk <= pend ? pend_fld : fld_q;
					chk_v <= pend ? pend_v : exp_v;
					pend <= 1'b0;
				end
				StReq: if (c_ack) begin c_req <= 1'b0; beat <= 3'd0; st <= StRead; end
				StRead: if (c_rvalid) begin
					beat <= beat + 3'd1;
					if (beat == 3'd7) st <= StCmp;
				end
				StCmp: begin
					valid <= 1'b1;
					code <= match ? 2'd0 : early ? 2'd1 : late ? 2'd2 : 2'd3;
					ch_i <= 4'd0; bit_n <= 4'd0; div <= 14'd0;
					st <= StSend;
				end
				StSend: begin
					if (bit_n == 4'd0 && div == 14'd0) begin
						sh <= {1'b1, ch, 1'b0};
						txd <= 1'b0;
						bit_n <= 4'd1;
						div <= 14'(BAUD_DIV - 1);
					end else if (div != 14'd0) begin
						div <= div - 14'd1;
					end else if (bit_n == 4'd10) begin
						bit_n <= 4'd0;
						if (ch_last) st <= StIdle; else ch_i <= ch_i + 4'd1;
					end else begin
						txd <= sh[bit_n];
						bit_n <= bit_n + 4'd1;
						div <= 14'(BAUD_DIV - 1);
					end
				end
				default: st <= StIdle;
			endcase
			if (ld_we) fld_q <= ld_addr[24:22];
			if (done) exp_v <= 16'd0;
			else if (ld_line) exp_v[ld_addr[3:0]] <= 1'b1;
			if (done && (st != StIdle || pend)) begin pend <= 1'b1; pend_fld <= fld_q; pend_v <= exp_v; end
		end
	end
	assign busy = st != StIdle;

	// the eight beats in order
	always_ff @(posedge clk) if (st == StRead && c_rvalid) got[beat] <= c_rdata;
endmodule

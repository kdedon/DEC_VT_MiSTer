// Firmware ROMs in SDRAM: the download loader (byte writes, ld_wait while a
// byte is pending) and the CPU line-cache fill port on one controller.
//
// SDRAM: 32 MB in eight 4 MB model fields (byte address bits 24:22).
//   0 VT420, 1 VT320, 2 VT510, 3 VT520, 4 VT525, 5 VT340/VT330:
//     firmware at {model, 3'b000, offset[18:0]}
//   6 VT340 bitmap (BM_BASE, 4 MB; vt_machines' vt340_bmem BASE equals it)
//   7 VT5xx terminal DRAM (byte port d_*): 28 MB + d_addr (20 x 32 KB);
//     keyboard ROMs at 30 MB (KB_BASE): LK201 + 0, LK401 + 4 KB
// Controller ports: 0 loader (only while the CPU is held in reset),
// 1 main CPU line fills, 2 the download self-check (sdram_check),
// 3 terminal DRAM, 4 the keyboard ROM copy; the bitmap port (VT340)
// between ports 1 and 2.
// The keyboard 8051 runs from one 4 KB block RAM.  After a keyboard ROM
// download or a kb_sel change the image kb_sel names is copied into it
// through kr_*; kr_busy is high meanwhile (the keyboard must be held in reset).
// A loader byte with ld_chr (VT340 character ROM, ld_addr[14:0] =
// {row, column}) is also written to the bitmap at BM_BASE: row 1000h + row,
// groups column + 32k (k = 0-3), plane 0 = the byte, planes 1-3 zero.
`default_nettype none

module rom_sdram #(
	parameter logic [23:0] BM_BASE = 24'hC00000,  // bitmap word address
	parameter logic [23:0] KB_BASE = 24'hF00000   // keyboard ROMs, word address
) (
	input  logic        clk,
	input  logic        rst_n,
	output logic        ready,      // SDRAM power-up done
	input  logic        clk_ram,
	input  logic        clk_ck,     // SDRAM_CLK = clk_ck inverted
	input  logic        rst_ram_n,

	// loader
	input  logic        ld_we,      // one clock per byte
	input  logic [24:0] ld_addr,    // byte address
	input  logic [7:0]  ld_data,
	input  logic        ld_chr,
	output logic        ld_wait,
	input  logic        ld_done,    // one clock at the end of a firmware download

	// keyboard ROMs: kb_addr[12] = image (0 LK201, 1 LK401); loader as ld_*
	input  logic        kb_we,
	input  logic [12:0] kb_addr,
	input  logic [7:0]  kb_data,
	input  logic        kb_done,    // one clock at the end of a keyboard ROM download
	input  logic        kb_sel,     // image for the keyboard: 0 LK201, 1 LK401
	output logic        kr_busy,
	output logic        kr_we,
	output logic [11:0] kr_addr,
	output logic [7:0]  kr_data,

	// self-check of the last download
	output logic        chk_busy,
	output logic        chk_valid,
	output logic [1:0]  chk_code,
	output logic        chk_txd,

	// main CPU lines: offset[18:4] in model field l_model
	input  logic [2:0]  l_model,
	input  logic        l_req,
	input  logic [14:0] l_addr,
	output logic        l_ack,
	output logic        l_rvalid,
	output logic [15:0] l_rdata,

	// terminal DRAM, bytes: d_addr held with d_req until d_ack (read data with it)
	input  logic        d_req,
	input  logic        d_we,
	input  logic [19:0] d_addr,
	input  logic [7:0]  d_wdata,
	output logic        d_ack,
	output logic [7:0]  d_rdata,

	// bitmap: vt_sdram's bm_* port
	input  logic        bm_req,
	input  logic        bm_we,
	input  logic [23:0] bm_addr,
	input  logic [7:0]  bm_n,
	output logic        bm_ack,
	output logic        bm_done,
	input  logic        bm_wb_we,
	input  logic [6:0]  bm_wb_a,
	input  logic [35:0] bm_wb_d,
	input  logic [6:0]  bm_rb_a,
	output logic [31:0] bm_rb_q,

	output logic        SDRAM_CLK,
	output logic        SDRAM_CKE,
	output logic [12:0] SDRAM_A,
	output logic [1:0]  SDRAM_BA,
	inout  wire  [15:0] SDRAM_DQ,
	output logic        SDRAM_DQML,
	output logic        SDRAM_DQMH,
	output logic        SDRAM_nCS,
	output logic        SDRAM_nRAS,
	output logic        SDRAM_nCAS,
	output logic        SDRAM_nWE
);
	// loader: one pending byte, then its bitmap words (lw_k = word index + 1)
	logic        lw_req;
	logic [23:0] lw_addr;
	logic [15:0] lw_data;
	logic [1:0]  lw_be;
	logic [3:0]  lw_k;
	logic [14:0] lw_crc;            // character ROM {row, column}
	logic [7:0]  lw_byte;
	logic [4:0]  ack, rvalid;
	logic        c_req;
	logic [23:0] c_addr;
	wire  [2:0]  lw_i = lw_k[2:0];  // next bitmap word: group k = lw_i[2:1], word lw_i[0]
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			lw_req <= 1'b0; lw_addr <= 24'd0; lw_data <= 16'h0000; lw_be <= 2'b00;
			lw_k <= 4'd0; lw_crc <= 15'd0; lw_byte <= 8'h00;
		end else if (ld_we || kb_we) begin
			lw_req <= 1'b1;
			lw_addr <= ld_we ? ld_addr[24:1] : KB_BASE | {12'd0, kb_addr[12:1]};
			lw_data <= ld_we ? {ld_data, ld_data} : {kb_data, kb_data};
			lw_be <= (ld_we ? ld_addr[0] : kb_addr[0]) ? 2'b10 : 2'b01;
			lw_k <= ld_we && ld_chr ? 4'd0 : 4'd8;
			lw_crc <= ld_addr[14:0];
			lw_byte <= ld_data;
		end else if (ack[0]) begin
			if (lw_k == 4'd8) lw_req <= 1'b0;
			else begin
				lw_addr <= BM_BASE + {3'b000, 3'b100, lw_crc[14:5], lw_i[2:1], lw_crc[4:0], lw_i[0]};
				lw_data <= lw_i[0] ? 16'h0000 : {8'h00, lw_byte};
				lw_be <= 2'b11;
				lw_k <= lw_k + 4'd1;
			end
		end
	end
	assign ld_wait = lw_req;

	wire [23:0] l_word = {l_model, 3'b000, l_addr, 3'b000};

	// DRAM: a read takes its word from the returned line.  The operation is
	// latched at accept; if d_req drops before the end (client reset) it
	// still runs to completion, but without d_ack.
	// Justification: (reg-a) operation in flight and its payload; client gone.
	logic        dr_req, dr_busy, dr_we, dr_orph;
	logic [2:0]  dr_beat;
	logic [19:0] dr_addr;
	logic [7:0]  dr_wdata;
	wire  [23:0] d_word = {5'b11100, dr_addr[19:1]};
	always_ff @(posedge clk) begin
		d_ack <= 1'b0;
		if (!rst_n) begin
			dr_req <= 1'b0; dr_busy <= 1'b0; dr_beat <= 3'd0; d_rdata <= 8'h00;
			dr_we <= 1'b0; dr_orph <= 1'b0; dr_addr <= 20'd0; dr_wdata <= 8'h00;
		end else if (!dr_busy) begin
			if (d_req && !d_ack) begin
				dr_req <= 1'b1; dr_busy <= 1'b1; dr_beat <= 3'd0; dr_orph <= 1'b0;
				dr_we <= d_we; dr_addr <= d_addr; dr_wdata <= d_wdata;
			end
		end else begin
			if (!d_req) dr_orph <= 1'b1;
			if (ack[3]) begin
				dr_req <= 1'b0;
				if (dr_we) begin d_ack <= d_req && !dr_orph; dr_busy <= 1'b0; end
			end
			if (rvalid[3]) begin
				dr_beat <= dr_beat + 3'd1;
				if (dr_beat == dr_addr[3:1]) d_rdata <= dr_addr[0] ? l_rdata[15:8] : l_rdata[7:0];
				if (dr_beat == 3'd7) begin d_ack <= d_req && !dr_orph; dr_busy <= 1'b0; end
			end
		end
	end

	// keyboard ROM copy: 256 lines read twice, even bytes (low half of each
	// word) on the first pass, odd on the second
	// Justification: copy wanted, copy running, image being copied, pass, line, beat.
	logic       kc_pend, kc_run, kc_sel, kc_req, kc_pass;
	logic [7:0] kc_line;
	logic [2:0] kc_beat;
	wire [23:0] kc_word = KB_BASE | {12'd0, kc_sel, kc_line, 3'b000};
	assign kr_busy = kc_run || kr_we || kc_pend || kb_done || kb_sel != kc_sel;
	always_ff @(posedge clk) begin
		kr_we <= 1'b0;
		if (!rst_n) begin
			kc_pend <= 1'b0; kc_sel <= 1'b0; kc_req <= 1'b0; kc_pass <= 1'b0;
			kc_line <= 8'd0; kc_beat <= 3'd0; kc_run <= 1'b0; kr_addr <= 12'd0; kr_data <= 8'h00;
		end else begin
			if (kb_done || kb_sel != kc_sel) kc_pend <= 1'b1;
			if (!kc_run) begin
				if (kc_pend && ready && !lw_req) begin
					kc_pend <= 1'b0; kc_sel <= kb_sel; kc_run <= 1'b1; kc_req <= 1'b1;
					kc_pass <= 1'b0; kc_line <= 8'd0; kc_beat <= 3'd0;
				end
			end else begin
				if (ack[4]) kc_req <= 1'b0;
				if (rvalid[4]) begin
					kr_we <= 1'b1;
					kr_addr <= {kc_line, kc_beat, kc_pass};
					kr_data <= kc_pass ? l_rdata[15:8] : l_rdata[7:0];
					kc_beat <= kc_beat + 3'd1;
					if (kc_beat == 3'd7) begin
						kc_line <= kc_line + 8'd1;
						if (kc_line == 8'hFF) kc_pass <= 1'b1;
						if (kc_line == 8'hFF && kc_pass) kc_run <= 1'b0;
						else kc_req <= 1'b1;
					end
				end
			end
		end
	end

	vt_sdram #(.NP(5), .BM(1'b1), .BM_PRIO(2)) u_sd (
		.clk, .rst_n, .ready, .clk_ram, .clk_ck, .rst_ram_n,
		.req({kc_req, dr_req, c_req, l_req, lw_req}), .we({1'b0, dr_we, 1'b0, 1'b0, 1'b1}),
		.addr({kc_word, d_word, c_addr, l_word, lw_addr}),
		.wdata({16'h0000, dr_wdata, dr_wdata, 16'h0000, 16'h0000, lw_data}), .wbe({2'b11, dr_addr[0], !dr_addr[0], 2'b11, 2'b11, lw_be}),
		.ack, .rvalid, .rdata(l_rdata),
		.bm_req, .bm_we, .bm_addr, .bm_n, .bm_ack, .bm_done, .bm_wb_we, .bm_wb_a, .bm_wb_d, .bm_rb_a, .bm_rb_q,
		.SDRAM_CLK, .SDRAM_CKE, .SDRAM_A, .SDRAM_BA, .SDRAM_DQ, .SDRAM_DQML, .SDRAM_DQMH,
		.SDRAM_nCS, .SDRAM_nRAS, .SDRAM_nCAS, .SDRAM_nWE
	);
	assign l_ack = ack[1];
	assign l_rvalid = rvalid[1];

	sdram_check u_chk (
		.clk, .rst_n, .ld_we, .ld_addr, .ld_data, .done(ld_done),
		.c_req, .c_addr, .c_ack(ack[2]), .c_rvalid(rvalid[2]), .c_rdata(l_rdata),
		.busy(chk_busy), .valid(chk_valid), .code(chk_code), .txd(chk_txd)
	);

	logic unused;
	assign unused = &{1'b0, rvalid[0]};
endmodule

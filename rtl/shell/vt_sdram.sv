// SDRAM port for the terminal: NP clients on clk (clk_sys) in front of the
// vendored single-word controller (sdram) on clk_ram.  The request and
// refresh scheduling follow the C900 core's c900_sdram, rebuilt for clocks
// that are not related.
//
// Client side (clk), fixed priority, 0 highest: req[p] is held with we,
// addr (word), wdata and wbe until ack[p] (one clock; everything is latched
// then).  A read returns the 8-word line holding addr (addr[2:0] ignored)
// as eight rvalid[p] strobes with rdata, word 0 first; a write is one word
// with byte enables wbe (1 = write the byte).  Nothing is acked before the
// controller's power-up sequence has ended (ready High).
//
// Crossing (one operation outstanding at a time):
//   clk:     operation and payload registered, req_t toggled
//   clk_ram: req_t through two flops; the payload has been stable for at
//            least one clk_ram clock when the controller takes it
//   clk_ram: w_t toggled per read word (word in rbuf) and at the end of a
//            write or refresh; at least 9 clk_ram clocks apart
//   clk:     w_t through two flops; rbuf is read one clock after the toggle
//            is seen and holds until the next word
//
// Controller timing (clk_ram clocks from its ACTIVE at A): READ at A + 2
// with auto-precharge, burst 4 in its mode register, the word in its DQ
// register with ready at A + 5.  After a READ with auto-precharge the chip
// takes no command for burst length + tRP (4 + 21 ns), so the next command
// is held back to A + 9 (READ + 7).  A write is over at A + 2.  A refresh
// is AUTO REFRESH plus 7 clocks; the next ACTIVE comes 9 or more clocks
// after it.
//
// Refresh (clk): due REF_DUE clocks after the last one, started while no
// operation is outstanding, right after a line read or a write (ahead of a
// waiting request, which then waits one refresh) or after IDLE_REF clocks
// without a request; forced at REF_FORCE.
// A request that arrives during a refresh waits for it (no deadline).
//
// Bitmap port (BM = 1): bm_req is held with bm_we, bm_addr (first word) and
// bm_n (words - 1, all in one 512-word row) until bm_ack; it wins over the
// ports BM_PRIO and above.  The buffers hold word pairs (entry i = words
// 2i, 2i + 1, the odd word high).  A write takes words 0..bm_n with their
// byte enables from the write buffer (bm_wb_*, {be[3:0], pair}, written on
// clk before the request); a read puts words 0..bm_n (rounded up to 4) in
// the read buffer (bm_rb_a in, bm_rb_q one clock later).  bm_done pulses when the row is
// closed and the read buffer is complete; a burst of more than 8 words
// starts only REF_EARLY clocks or more before a refresh is due (else the
// refresh goes first); the buffers must not be touched
// between bm_ack and bm_done.  One ACTIVE, the words on consecutive clocks
// (writes) or one BL4 READ per 4 clocks, auto-precharge on the last.
`default_nettype none

module vt_sdram #(
	parameter int NP          = 3,
	parameter int REF_DUE     = 448,     // 5.2 us at 86.67 MHz
	parameter int REF_FORCE   = 560,     // 6.5 us
	parameter int IDLE_REF    = 16,
	parameter int INIT_CYCLES = 12116,   // clk_ram; the controller's power-up is 12100
	parameter bit BM          = 1'b0,
	parameter int BM_PRIO     = 1,
	parameter int REF_EARLY   = 64
) (
	input  logic             clk,
	input  logic             rst_n,
	output logic             ready,

	input  logic [NP-1:0]    req,
	input  logic [NP-1:0]    we,
	input  logic [NP*24-1:0] addr,
	input  logic [NP*16-1:0] wdata,
	input  logic [NP*2-1:0]  wbe,
	output logic [NP-1:0]    ack,
	output logic [NP-1:0]    rvalid,
	output logic [15:0]      rdata,

	input  logic             bm_req,
	input  logic             bm_we,
	input  logic [23:0]      bm_addr,
	input  logic [7:0]       bm_n,
	output logic             bm_ack,
	output logic             bm_done,
	input  logic             bm_wb_we,
	input  logic [6:0]       bm_wb_a,
	input  logic [35:0]      bm_wb_d,
	input  logic [6:0]       bm_rb_a,
	output logic [31:0]      bm_rb_q,

	input  logic             clk_ram,
	input  logic             clk_ck,      // SDRAM_CLK = clk_ck inverted
	input  logic             rst_ram_n,

	output logic             SDRAM_CLK,
	output logic             SDRAM_CKE,
	output logic [12:0]      SDRAM_A,
	output logic [1:0]       SDRAM_BA,
	inout  wire  [15:0]      SDRAM_DQ,
	output logic             SDRAM_DQML,
	output logic             SDRAM_DQMH,
	output logic             SDRAM_nCS,
	output logic             SDRAM_nRAS,
	output logic             SDRAM_nCAS,
	output logic             SDRAM_nWE
);
	localparam int PW = (NP > 1) ? $clog2(NP) : 1;
	localparam int RCW = $clog2(REF_FORCE + 1);
	localparam int IW = $clog2(INIT_CYCLES + 1);

	typedef enum logic [1:0] {OpRead, OpWrite, OpRef, OpBurst} op_e;

	// ------------------------------------------------------------ clk side
	// Justification: operation in flight and its payload (held for clk_ram).
	logic          busy_q, req_t, op_end_q;
	op_e           op_q;
	logic [PW-1:0] port_q;
	logic [23:0]   addr_q;
	logic [15:0]   wdata_q;
	logic [1:0]    be_q;
	logic [2:0]    beat_q;
	logic          bwr_q;
	logic [7:0]    bn_q;
	logic [RCW-1:0] ref_cnt_q;
	logic [4:0]    idle_q;
	logic          w_s, w_old_q, ready_s;

	// clk_ram registers read here
	logic          w_t, init_ok_q;
	logic [15:0]   rbuf [8];

	cdc_bit_sync u_sync_w (.dst_clk(clk), .bit_in(w_t), .bit_out(w_s));
	cdc_bit_sync u_sync_i (.dst_clk(clk), .bit_in(init_ok_q), .bit_out(ready_s));
	assign ready = ready_s;

	logic [PW-1:0] gnt;
	always_comb begin
		gnt = '0;
		for (int p = NP - 1; p >= 0; p--) if (req[p]) gnt = PW'(p);
	end

	wire any_req = |req;
	wire w_ev    = w_s != w_old_q;
	wire free    = ready_s && !busy_q;
	wire ref_due = ref_cnt_q >= RCW'(REF_DUE);
	// a row burst (up to ~250 clocks) starts no later than REF_EARLY clocks
	// before the refresh is due, so that it is over before the deadline
	wire bm_long = BM && bm_req && bm_n[7:3] != 5'd0;
	wire ref_go  = free && (ref_cnt_q == RCW'(REF_FORCE) ||
	               (ref_due && (op_end_q || idle_q == 5'(IDLE_REF))) ||
	               (bm_long && ref_cnt_q >= RCW'(REF_DUE - REF_EARLY)));
	logic [NP-1:0] hi_mask;
	always_comb for (int p = 0; p < NP; p++) hi_mask[p] = p < BM_PRIO;
	wire bm_go   = BM && free && bm_req && !ref_go && !(|(req & hi_mask));
	wire start   = free && any_req && !ref_go && !bm_go;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			busy_q <= 1'b0; req_t <= 1'b0; w_old_q <= 1'b0; beat_q <= 3'd0;
			op_end_q <= 1'b0; ack <= '0; rvalid <= '0; op_q <= OpRead; port_q <= '0;
			bm_ack <= 1'b0; bm_done <= 1'b0;
		end else begin
			ack <= '0;
			rvalid <= '0;
			op_end_q <= 1'b0;
			bm_ack <= 1'b0;
			bm_done <= 1'b0;
			w_old_q <= w_s;
			if (ref_go) begin
				busy_q <= 1'b1; req_t <= ~req_t; op_q <= OpRef;
			end else if (bm_go) begin
				busy_q <= 1'b1; req_t <= ~req_t; op_q <= OpBurst; bm_ack <= 1'b1;
			end else if (start) begin
				busy_q <= 1'b1; req_t <= ~req_t; op_q <= we[gnt] ? OpWrite : OpRead;
				port_q <= gnt; ack[gnt] <= 1'b1; beat_q <= 3'd0;
			end else if (busy_q && w_ev) begin
				if (op_q == OpBurst) begin
					busy_q <= 1'b0; op_end_q <= 1'b1; bm_done <= 1'b1;
				end else if (op_q == OpRead) begin
					rvalid[port_q] <= 1'b1;
					beat_q <= beat_q + 3'd1;
					if (beat_q == 3'd7) begin busy_q <= 1'b0; op_end_q <= 1'b1; end
				end else begin
					busy_q <= 1'b0;
					op_end_q <= op_q == OpWrite;
				end
			end
		end
	end

	always_ff @(posedge clk) begin
		if (bm_go) begin
			addr_q <= bm_addr;
			bwr_q  <= bm_we;
			bn_q   <= bm_n;
		end else if (start) begin
			addr_q  <= addr[gnt * 24 +: 24];
			wdata_q <= wdata[gnt * 16 +: 16];
			be_q    <= wbe[gnt * 2 +: 2];
		end
		if (busy_q && w_ev && op_q == OpRead) rdata <= rbuf[beat_q];
	end

	always_ff @(posedge clk) begin
		if (!rst_n || !ready_s) ref_cnt_q <= RCW'(REF_FORCE);   // first refresh at once
		else if (ref_go) ref_cnt_q <= '0;
		else if (ref_cnt_q != RCW'(REF_FORCE)) ref_cnt_q <= ref_cnt_q + RCW'(1);
	end

	always_ff @(posedge clk) begin
		if (!rst_n || any_req || busy_q) idle_q <= 5'd0;
		else if (idle_q != 5'(IDLE_REF)) idle_q <= idle_q + 5'd1;
	end

	// -------------------------------------------------------- clk_ram side
	typedef enum logic [2:0] {RIdle, RIssue, RWait, RGap, RRef, RBIssue, RBWait} rst_e;
	rst_e        st;
	logic        req_s, seen_q, c_ref_q;
	logic [2:0]  k_q;
	logic [3:0]  cnt_q;
	logic [IW-1:0] init_cnt_q;
	logic        c_ready;
	logic [15:0] c_dout;

	cdc_bit_sync u_sync_r (.dst_clk(clk_ram), .bit_in(req_t), .bit_out(req_s));

	wire pend  = req_s != seen_q;
	wire op_wr = op_q == OpWrite;

	always_ff @(posedge clk_ram) begin
		if (!rst_ram_n) begin
			st <= RIdle; seen_q <= 1'b0; c_ref_q <= 1'b0; w_t <= 1'b0; k_q <= 3'd0; cnt_q <= 4'd0;
		end else begin
			unique case (st)
				RIdle: if (pend && init_ok_q) begin
					k_q <= op_wr ? 3'd7 : 3'd0;   // a write is one word
					if (op_q == OpRef) begin
						c_ref_q <= ~c_ref_q;
						cnt_q <= 4'd8;
						st <= RRef;
					end else if (op_q == OpBurst) st <= RBIssue;
					else st <= RIssue;
				end
				// the controller takes rd/wr in its IDLE and drops ready
				RIssue: if (!c_ready) st <= RWait;
				// ready again: write issued, or the read word in its DQ register
				RWait: if (c_ready) begin
					if (!op_wr || k_q == 3'd7) w_t <= ~w_t;
					cnt_q <= 4'd1;
					st <= RGap;
				end
				RGap: if (cnt_q != 4'd0) cnt_q <= cnt_q - 4'd1;
				else if (!op_wr && k_q != 3'd7) begin
					k_q <= k_q + 3'd1;
					st <= RIssue;
				end else begin
					seen_q <= ~seen_q;
					st <= RIdle;
				end
				// the controller takes bsel in its IDLE, bbusy until the row is closed
				RBIssue: if (c_bbusy) st <= RBWait;
				RBWait: if (!c_bbusy) begin
					w_t <= ~w_t;
					seen_q <= ~seen_q;
					st <= RIdle;
				end
				RRef: if (cnt_q != 4'd0) cnt_q <= cnt_q - 4'd1;
				else begin
					w_t <= ~w_t;
					seen_q <= ~seen_q;
					st <= RIdle;
				end
				default: st <= RIdle;
			endcase
		end
	end

	always_ff @(posedge clk_ram)
		if (st == RWait && c_ready && !op_wr) rbuf[k_q] <= c_dout;

	always_ff @(posedge clk_ram) begin
		if (!rst_ram_n) begin
			init_cnt_q <= '0;
			init_ok_q  <= 1'b0;
		end else if (init_cnt_q != IW'(INIT_CYCLES)) init_cnt_q <= init_cnt_q + IW'(1);
		else if (c_ready) init_ok_q <= 1'b1;
	end

	logic c_cprd, c_cpbusy, unused;
	assign unused = &{1'b0, c_cprd, c_cpbusy};

	// bitmap buffers: write buffer read and read buffer written on clk_ram
	logic        c_bbusy, c_bvalid;
	logic [7:0]  c_bidx, c_bri;
	logic [17:0] c_bq;
	generate
	if (BM) begin : g_bm
		// Justification: (reg-a) burst data buffers, one per direction
		logic [35:0] wbuf [128];
		logic [31:0] rbuf_b [128];
		// Justification: (reg-a) write buffer output, pair half, even read word
		logic [35:0] wq;
		logic        wsel;
		logic [15:0] rlo;
		always_ff @(posedge clk) if (bm_wb_we) wbuf[bm_wb_a] <= bm_wb_d;
		always_ff @(posedge clk_ram) begin wq <= wbuf[c_bidx[7:1]]; wsel <= c_bidx[0]; end
		assign c_bq = wsel ? {wq[35:34], wq[31:16]} : {wq[33:32], wq[15:0]};
		always_ff @(posedge clk_ram)
			if (c_bvalid) begin
				if (!c_bri[0]) rlo <= c_dout;
				else rbuf_b[c_bri[7:1]] <= {c_dout, rlo};
			end
		always_ff @(posedge clk) bm_rb_q <= rbuf_b[bm_rb_a];
	end else begin : g_nobm
		logic unused_bm;
		assign unused_bm = &{1'b0, bm_req, bm_we, bm_addr, bm_n, bm_wb_we, bm_wb_a, bm_wb_d, bm_rb_a,
		                     bwr_q, bn_q, c_bidx, c_bri, c_bvalid};
		assign c_bq = '0;
		assign bm_rb_q = '0;
	end
	endgenerate

	sdram_bm #(.BURST(BM)) u_ctrl (
		.init(!rst_ram_n),
		.clk(clk_ram),
		.clk_ck,
		.SDRAM_DQ, .SDRAM_A, .SDRAM_DQML, .SDRAM_DQMH, .SDRAM_BA, .SDRAM_nCS,
		.SDRAM_nWE, .SDRAM_nRAS, .SDRAM_nCAS, .SDRAM_CKE, .SDRAM_CLK,
		.SDRAM_EN(1'b1),
		.sel(1'b1),
		.addr({2'b00, addr_q[23:3], op_wr ? addr_q[2:0] : k_q}),
		.dout(c_dout),
		.din(wdata_q),
		.wr(st == RIssue && op_wr),
		.bs(be_q),
		.rd(st == RIssue && !op_wr),
		.ready(c_ready),
		.refresh(c_ref_q),
		.cpsel(1'b0),
		.cpaddr(26'h0),
		.cpdin(16'h0000),
		.cprd(c_cprd),
		.cpreq(1'b0),
		.cpbusy(c_cpbusy),
		.bsel(st == RBIssue),
		.bwr(bwr_q),
		.baddr({2'b00, addr_q}),
		.bn(bn_q),
		.bidx(c_bidx),
		.bq(c_bq),
		.bvalid(c_bvalid),
		.bri(c_bri),
		.bbusy(c_bbusy)
	);
endmodule

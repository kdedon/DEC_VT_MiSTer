// SCN2681 DUART: two channels, baud-rate generator (both ACR[7] sets),
// counter/timer (counter and timer modes, all six sources), input port with
// change detection (IPCR), output port (OPR set/reset, OPCR alternates),
// ISR/IMR and INTRN.
//
// x1_ce is the X1 crystal clock (3.6864 MHz).  Bus strobes are one clk wide;
// a read has its side effects (RHR pop, IPCR clear, MR pointer, C/T start
// and stop) on the strobe and returns data combinationally from addr.
`default_nettype none

module scn2681 (
	input  logic       clk,
	input  logic       rst,        // synchronous, active high (RESET pin)
	input  logic       x1_ce,

	input  logic [3:0] addr,
	input  logic       rd,
	input  logic       wr,
	input  logic [7:0] wdata,
	output logic [7:0] rdata,

	input  logic       rxd_a,
	input  logic       rxd_b,
	output logic       txd_a,
	output logic       txd_b,
	input  logic [6:0] ip,         // input port pins
	output logic [7:0] op,         // output port pins (complement of OPR)
	output logic       intr_n,
	// line format for a virtual line: {rx 16x, tx 16x, MR1[4:0]}
	output logic [6:0] fmt_a,
	output logic [6:0] fmt_b
);

	logic [7:0] acr, imr, opcr, opr;
	logic [15:0] ctr_preset;
	logic [15:0] ctr;
	logic        ct_run;           // counter mode running
	logic        ct_rdy;           // ISR[3]
	logic        ct_out;           // timer square wave
	logic [3:0]  ipcr_d;           // delta IP3..IP0
	logic [3:0]  ip_q;

	// ---------------------------------------------------- register decode
	wire wr_mra = wr && addr == 4'h0, wr_csra = wr && addr == 4'h1, wr_cra = wr && addr == 4'h2;
	wire wr_thra = wr && addr == 4'h3, wr_acr = wr && addr == 4'h4, wr_imr = wr && addr == 4'h5;
	wire wr_ctur = wr && addr == 4'h6, wr_ctlr = wr && addr == 4'h7, wr_mrb = wr && addr == 4'h8;
	wire wr_csrb = wr && addr == 4'h9, wr_crb = wr && addr == 4'hA, wr_thrb = wr && addr == 4'hB;
	wire wr_opcr = wr && addr == 4'hD, wr_sop = wr && addr == 4'hE, wr_rop = wr && addr == 4'hF;
	wire rd_mra = rd && addr == 4'h0, rd_rhra = rd && addr == 4'h3, rd_ipcr = rd && addr == 4'h4;
	wire rd_mrb = rd && addr == 4'h8, rd_rhrb = rd && addr == 4'hB;
	wire rd_start = rd && addr == 4'hE, rd_stop = rd && addr == 4'hF;

	// ----------------------------------------------------------- BRG
	// 16x clock divisors from X1 = 3.6864 MHz, index {ACR[7], code}
	function automatic logic [12:0] brg_div(input logic set2, input logic [3:0] code);
		logic [12:0] d;
		unique case (code)
			4'h0: d = set2 ? 13'd3072 : 13'd4608;   //   75 /   50
			4'h1: d = 13'd2095;                      //  110
			4'h2: d = 13'd1713;                      //  134.5
			4'h3: d = set2 ? 13'd1536 : 13'd1152;   //  150 /  200
			4'h4: d = 13'd768;                       //  300
			4'h5: d = 13'd384;                       //  600
			4'h6: d = 13'd192;                       // 1200
			4'h7: d = set2 ? 13'd115 : 13'd219;     // 2000 / 1050
			4'h8: d = 13'd96;                        // 2400
			4'h9: d = 13'd48;                        // 4800
			4'hA: d = set2 ? 13'd128 : 13'd32;      // 1800 / 7200
			4'hB: d = 13'd24;                        // 9600
			4'hC: d = set2 ? 13'd12 : 13'd6;        // 19.2k / 38.4k
			default: d = 13'd0;                      // C/T or external
		endcase
		return d;
	endfunction

	logic [7:0] csra, csrb;
	logic ct_tick16;     // C/T output as a 16x clock (rising edge of ct_out)

	// one divider per clock; code D selects the C/T, E/F external (none here)
	function automatic logic clk_sel(input logic [3:0] code, input logic brg_tick, input logic ct16);
		return (code == 4'hD) ? ct16 : ((code == 4'hE || code == 4'hF) ? 1'b0 : brg_tick);
	endfunction

	logic [12:0] dv_rxa, dv_txa, dv_rxb, dv_txb;
	logic t_rxa, t_txa, t_rxb, t_txb;
	wire [12:0] lim_rxa = brg_div(acr[7], csra[7:4]);
	wire [12:0] lim_txa = brg_div(acr[7], csra[3:0]);
	wire [12:0] lim_rxb = brg_div(acr[7], csrb[7:4]);
	wire [12:0] lim_txb = brg_div(acr[7], csrb[3:0]);
	always_ff @(posedge clk) begin
		if (rst) begin
			dv_rxa <= 13'd0; dv_txa <= 13'd0; dv_rxb <= 13'd0; dv_txb <= 13'd0;
		end else if (x1_ce) begin
			dv_rxa <= (dv_rxa + 13'd1 >= lim_rxa) ? 13'd0 : dv_rxa + 13'd1;
			dv_txa <= (dv_txa + 13'd1 >= lim_txa) ? 13'd0 : dv_txa + 13'd1;
			dv_rxb <= (dv_rxb + 13'd1 >= lim_rxb) ? 13'd0 : dv_rxb + 13'd1;
			dv_txb <= (dv_txb + 13'd1 >= lim_txb) ? 13'd0 : dv_txb + 13'd1;
		end
	end
	assign t_rxa = clk_sel(csra[7:4], x1_ce && dv_rxa == 13'd0 && lim_rxa != 13'd0, ct_tick16);
	assign t_txa = clk_sel(csra[3:0], x1_ce && dv_txa == 13'd0 && lim_txa != 13'd0, ct_tick16);
	assign t_rxb = clk_sel(csrb[7:4], x1_ce && dv_rxb == 13'd0 && lim_rxb != 13'd0, ct_tick16);
	assign t_txb = clk_sel(csrb[3:0], x1_ce && dv_txb == 13'd0 && lim_txb != 13'd0, ct_tick16);

	// ------------------------------------------------------------ channels
	logic [7:0] mra_q, sra, rhra, mrb_q, srb, rhrb;
	logic rts_clr_a, rts_set_a, rts_clr_b, rts_set_b;
	logic rxi_a, rxi_b, txr_a, txr_b, dbrk_a, dbrk_b;
	logic [7:0] csra_q, csrb_q;
	logic loop_a, loop_b;

	scn2681_chan u_a (
		.clk, .rst, .rx16(t_rxa), .tx16(t_txa),
		.wr_mr(wr_mra), .wr_csr(wr_csra), .wr_cr(wr_cra), .wr_thr(wr_thra), .rd_mr(rd_mra), .rd_rhr(rd_rhra),
		.wdata, .mr_q(mra_q), .sr(sra), .rhr(rhra),
		.rxd(rxd_a), .txd(txd_a), .cts_n(ip[0]), .rts_clr(rts_clr_a), .rts_set(rts_set_a),
		.rxrdy_int(rxi_a), .txrdy(txr_a), .dbreak(dbrk_a), .csr_q(csra_q), .fmt(fmt_a[4:0]), .loop_local(loop_a)
	);
	scn2681_chan u_b (
		.clk, .rst, .rx16(t_rxb), .tx16(t_txb),
		.wr_mr(wr_mrb), .wr_csr(wr_csrb), .wr_cr(wr_crb), .wr_thr(wr_thrb), .rd_mr(rd_mrb), .rd_rhr(rd_rhrb),
		.wdata, .mr_q(mrb_q), .sr(srb), .rhr(rhrb),
		.rxd(rxd_b), .txd(txd_b), .cts_n(ip[1]), .rts_clr(rts_clr_b), .rts_set(rts_set_b),
		.rxrdy_int(rxi_b), .txrdy(txr_b), .dbreak(dbrk_b), .csr_q(csrb_q), .fmt(fmt_b[4:0]), .loop_local(loop_b)
	);
	assign fmt_a[6:5] = {t_rxa, t_txa};
	assign fmt_b[6:5] = {t_rxb, t_txb};
	assign csra = csra_q;
	assign csrb = csrb_q;

	// ---------------------------------------------------------- C/T
	// ACR[6:4]: 0 counter IP2, 1 counter TxCA 1x, 2 counter TxCB 1x,
	// 3 counter X1/16, 4 timer IP2, 5 timer IP2/16, 6 timer X1, 7 timer X1/16
	logic [3:0] x1_pre, ip2_pre;
	logic ip2_q;
	logic [3:0] txca_pre, txcb_pre;
	always_ff @(posedge clk) begin
		if (rst) begin
			x1_pre <= 4'd0; ip2_pre <= 4'd0; ip2_q <= 1'b1; txca_pre <= 4'd0; txcb_pre <= 4'd0;
		end else begin
			if (x1_ce) x1_pre <= x1_pre + 4'd1;
			ip2_q <= ip[2];
			if (ip2_q && !ip[2]) ip2_pre <= ip2_pre + 4'd1;
			if (t_txa) txca_pre <= txca_pre + 4'd1;
			if (t_txb) txcb_pre <= txcb_pre + 4'd1;
		end
	end
	wire ip2_fall = ip2_q && !ip[2];
	logic ct_src;
	always_comb begin
		unique case (acr[6:4])
			3'd0, 3'd4: ct_src = ip2_fall;
			3'd1: ct_src = t_txa && txca_pre == 4'd15;
			3'd2: ct_src = t_txb && txcb_pre == 4'd15;
			3'd3, 3'd7: ct_src = x1_ce && x1_pre == 4'd15;
			3'd5: ct_src = ip2_fall && ip2_pre == 4'd15;
			default: ct_src = x1_ce;                  // 6: timer X1
		endcase
	end
	wire timer_mode = acr[6];

	always_ff @(posedge clk) begin
		if (rst) begin
			ctr <= 16'h0000; ct_run <= 1'b0; ct_rdy <= 1'b0; ct_out <= 1'b1; ctr_preset <= 16'h0000;
		end else begin
			if (wr_ctur) ctr_preset[15:8] <= wdata;
			if (wr_ctlr) ctr_preset[7:0] <= wdata;
			if (timer_mode) begin
				// free-running square wave: half period = preset counts
				if (rd_start) begin
					ctr <= ctr_preset; ct_out <= 1'b1;
				end else if (ct_src) begin
					if (ctr <= 16'd1) begin
						ctr <= ctr_preset;
						ct_out <= !ct_out;
						if (!ct_out) ct_rdy <= 1'b1;     // once per full cycle
					end else begin
						ctr <= ctr - 16'd1;
					end
				end
				if (rd_stop) ct_rdy <= 1'b0;
			end else begin
				if (rd_start) begin
					ctr <= ctr_preset; ct_run <= 1'b1;
				end else if (ct_src && ct_run) begin
					ctr <= ctr - 16'd1;
					if (ctr == 16'd1) ct_rdy <= 1'b1;
				end
				if (rd_stop) begin
					ct_run <= 1'b0; ct_rdy <= 1'b0;
				end
			end
		end
	end
	logic ct_out_q;
	always_ff @(posedge clk) ct_out_q <= ct_out;
	assign ct_tick16 = timer_mode && ct_out && !ct_out_q;

	// --------------------------------------------------------- input port
	// ISR[7] latches a change on an input enabled in ACR at that moment
	logic ipc_int;
	wire  ipc_set = |((ip_q ^ ip[3:0]) & acr[3:0]);
	always_ff @(posedge clk) begin
		if (rst) begin
			ip_q <= ip[3:0]; ipcr_d <= 4'h0; ipc_int <= 1'b0;
		end else begin
			ip_q <= ip[3:0];
			if (rd_ipcr) ipcr_d <= ip_q ^ ip[3:0];
			else ipcr_d <= ipcr_d | (ip_q ^ ip[3:0]);
			if (rd_ipcr) ipc_int <= ipc_set;
			else if (ipc_set) ipc_int <= 1'b1;
		end
	end

	// -------------------------------------------------------- output port
	always_ff @(posedge clk) begin
		if (rst) begin
			opr <= 8'h00; acr <= 8'h00; imr <= 8'h00; opcr <= 8'h00;
		end else begin
			if (wr_acr) acr <= wdata;
			if (wr_imr) imr <= wdata;
			if (wr_opcr) opcr <= wdata;
			if (wr_sop) opr <= opr | wdata;
			else if (wr_rop) opr <= opr & ~wdata;
			else begin
				if (rts_set_a) opr[0] <= 1'b1;
				if (rts_clr_a) opr[0] <= 1'b0;
				if (rts_set_b) opr[1] <= 1'b1;
				if (rts_clr_b) opr[1] <= 1'b0;
			end
		end
	end
	always_comb begin
		op = ~opr;
		unique case (opcr[3:2])
			2'b01: op[3] = ct_out;
			2'b10: op[3] = 1'b0;
			2'b11: op[3] = 1'b0;
			default: ;
		endcase
		if (opcr[4]) op[4] = !rxi_a;
		if (opcr[5]) op[5] = !rxi_b;
		if (opcr[6]) op[6] = !txr_a;
		if (opcr[7]) op[7] = !txr_b;
	end

	// ------------------------------------------------------- interrupts
	logic brk_a, brk_b;
	always_ff @(posedge clk) begin
		if (rst) begin brk_a <= 1'b0; brk_b <= 1'b0; end
		else begin
			if (dbrk_a) brk_a <= 1'b1; else if (wr_cra && wdata[6:4] == 3'd5) brk_a <= 1'b0;
			if (dbrk_b) brk_b <= 1'b1; else if (wr_crb && wdata[6:4] == 3'd5) brk_b <= 1'b0;
		end
	end
	wire [7:0] isr = {ipc_int, brk_b, rxi_b, txr_b, ct_rdy, brk_a, rxi_a, txr_a};
	assign intr_n = !(|(isr & imr));

	// ---------------------------------------------------------- readback
	always_comb begin
		unique case (addr)
			4'h0: rdata = mra_q;
			4'h1: rdata = sra;
			4'h2: rdata = 8'h00;
			4'h3: rdata = rhra;
			4'h4: rdata = {ipcr_d, ip[3:0]};
			4'h5: rdata = isr;
			4'h6: rdata = ctr[15:8];
			4'h7: rdata = ctr[7:0];
			4'h8: rdata = mrb_q;
			4'h9: rdata = srb;
			4'hA: rdata = 8'h00;
			4'hB: rdata = rhrb;
			4'hC: rdata = 8'h00;
			4'hD: rdata = {1'b1, ip};
			default: rdata = 8'hFF;
		endcase
	end

	logic unused;
	assign unused = ^{loop_a, loop_b, opcr[1:0]};
endmodule

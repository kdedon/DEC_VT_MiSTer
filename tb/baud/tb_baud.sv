// Bit rate of every host speed: SCN2681 channel A (VT320, VT330, VT340,
// VT420: every CSR code of both ACR sets and the C/T at 38400) and the
// VT5xx comm channel (codes 0-10).  Per rate: the transmitted bit period
// against nominal (clk_sys = 86.6667 MHz), then 16 bytes received from a
// host at nominal and at +-2.5 % and sent back (round trip).  Then the same
// UART on the network line (vuart, paced by the UART's own 16x clock): 24
// bytes from the ring must arrive one per character time and come back
// (fewer below 1200 Bd).
`default_nettype none
`timescale 1ps/1ps
module tb_baud;
	localparam real FCLK = 86666666.67;
	logic clk = 1'b0;
	always #5769 clk = ~clk;
	longint cyc = 0;
	always @(posedge clk) cyc <= cyc + 1;
	logic rst = 1'b1;

	// X1 = 3.6864 MHz NCO, as the cores
	logic [23:0] nco = 24'd0;
	wire  [24:0] sum = {1'b0, nco} + 25'd713627;
	always_ff @(posedge clk) nco <= sum[23:0];
	wire x1 = sum[24];

	// ---------------------------------------------------------- DUTs
	logic [3:0] d_addr = 4'd0;
	logic d_rd = 1'b0, d_wr = 1'b0;
	logic [7:0] d_wdata = 8'd0, d_rdata;
	logic d_txd, host_line = 1'b1, net = 1'b0, v_line;
	logic [6:0] d_fmt, c_fmt;
	wire  rx_line = net ? v_line : host_line;
	scn2681 u_duart (.clk, .rst, .x1_ce(x1), .addr(d_addr), .rd(d_rd), .wr(d_wr), .wdata(d_wdata),
		.rdata(d_rdata), .rxd_a(rx_line), .rxd_b(1'b1), .txd_a(d_txd), .txd_b(), .ip(7'h7F), .op(),
		.intr_n(), .fmt_a(d_fmt), .fmt_b());

	logic       c_wr = 1'b0;
	logic [3:0] c_f = 4'd0;
	logic [7:0] c_wdata = 8'd0;
	logic       c_req, c_ack = 1'b0, c_txd;
	logic [7:0] c_data, c_rxst;
	logic [7:0] c_q [$];
	vt520_comm u_comm (.clk, .rst_n(!rst), .wr(c_wr), .f(c_f), .wdata(c_wdata), .r_intr(), .r_modem(),
		.r_rxst(c_rxst), .r_stat2(), .int_req(), .dma_req(c_req), .dma_addr(), .dma_data(c_data), .dma_ack(c_ack),
		.txd(c_txd), .rxd(rx_line), .rts_n(), .dtr_n(), .cts_n(1'b0), .dsr_n(1'b0), .dcd_n(1'b0), .ri_n(1'b0),
		.vt510(1'b0), .fmt(c_fmt));
	always_ff @(posedge clk) begin
		c_ack <= c_req && !c_ack;
		if (c_req && !c_ack) c_q.push_back(c_data);
	end

	logic sel5 = 1'b0;          // 1: the VT5xx channel is on test
	wire  tline = sel5 ? c_txd : d_txd;

	// network line: ring bytes in nq, accept times in nt, terminal bytes in tq
	logic [7:0] nq [$], tq [$];
	longint     nt [$];
	logic       v_txv, v_rdy;
	logic [7:0] v_txd;
	vuart u_vuart (.clk, .rst_n(!rst), .on(net), .fmt(sel5 ? c_fmt : d_fmt), .line_tx(tline),
		.tx_valid(v_txv), .tx_data(v_txd), .tx_brk(), .rx_valid(nq.size() > 0), .rx_data(nq.size() ? nq[0] : 8'h00),
		.rx_ready(v_rdy), .rx_brk(1'b0), .line_rx(v_line));
	// the accept seen on a rising edge; the byte leaves nq on the falling edge after it
	bit v_acc = 1'b0;
	always @(posedge clk) v_acc <= v_rdy && nq.size() > 0;
	always @(negedge clk) begin
		if (v_acc) begin void'(nq.pop_front()); nt.push_back(cyc); end
		if (v_txv) tq.push_back(v_txd);
	end

	task automatic dw(input logic [3:0] a, input logic [7:0] v);
		@(negedge clk); d_addr = a; d_wdata = v; d_wr = 1'b1;
		@(negedge clk); d_wr = 1'b0;
	endtask
	task automatic dr(input logic [3:0] a, output logic [7:0] v);
		@(negedge clk); d_addr = a; d_rd = 1'b1; #1 v = d_rdata;
		@(negedge clk); d_rd = 1'b0;
	endtask
	task automatic cw(input logic [3:0] f, input logic [7:0] v);
		@(negedge clk); c_f = f; c_wdata = v; c_wr = 1'b1;
		@(negedge clk); c_wr = 1'b0;
	endtask
	task automatic send_byte(input logic [7:0] v);
		if (sel5) cw(4'd3, v); else dw(4'h3, v);
	endtask

	// host transmitter: 8N1 at FCLK / bitc clocks per bit (fractional, exact on average)
	task automatic host_tx(input logic [7:0] v, input real bitc);
		logic [9:0] f;
		real acc;
		f = {1'b1, v, 1'b0};
		acc = 0.0;
		for (int k = 0; k < 10; k++) begin
			longint n;
			host_line = f[k];
			acc += bitc;
			n = longint'(acc);
			acc -= real'(n);
			repeat (n) @(posedge clk);
		end
	endtask

	// one byte on the terminal's TxD: start-bit fall to stop-bit rise, 0x55 = 9 bits
	task automatic tx_period(output real bit_clk);
		longint t0, t1;
		@(negedge tline); t0 = cyc;
		for (int e = 0; e < 9; e++) @(tline);
		t1 = cyc;
		bit_clk = real'(t1 - t0) / 9.0;
	endtask
	// decode one byte from TxD at nominal rate
	task automatic tx_decode(input real bitc, output logic [7:0] v, output bit ferr);
		@(negedge tline);
		repeat (int'(bitc * 1.5)) @(posedge clk);
		for (int i = 0; i < 8; i++) begin v[i] = tline; repeat (int'(bitc)) @(posedge clk); end
		ferr = !tline;
	endtask

	int fails = 0, nrate = 0;
	real worst = 0.0;
	task automatic one_rate(input string name, input real baud);
		real bc, nom, err;
		logic [7:0] got, sent [16], back [16];
		bit fe;
		int bad, nb, nn;
		nom = FCLK / baud;
		nb = baud < 300 ? 2 : (baud < 1200 ? 4 : 16);    // round-trip bytes per pass
		nn = baud < 300 ? 4 : (baud < 1200 ? 8 : 32);    // network bytes
		// transmit: four 0x55, the period of each
		fork
			begin repeat (4) begin send_byte(8'h55); wait_tx_free(); end end
			begin
				real s = 0.0, b;
				for (int i = 0; i < 4; i++) begin tx_period(b); s += b; end
				bc = s / 4.0;
			end
		join
		err = 100.0 * (nom / bc - 1.0);      // rate error
		if ((err < 0 ? -err : err) > worst) worst = err < 0 ? -err : err;
		// receive at nominal and +-2.5 %, echo each byte, decode the echo at nominal
		bad = 0;
		foreach (sent[i]) sent[i] = 8'($urandom);
		for (int pass = 0; pass < 3; pass++) begin
			real m = pass == 0 ? 1.0 : (pass == 1 ? 1.025 : 0.975);
			for (int i = 0; i < nb; i++) begin
				host_tx(sent[i], nom * m);
				repeat (int'(nom)) @(posedge clk);
				rx_byte(got, longint'(nom * 30.0));
				if (!rx_ok) bad++;
				fork
					send_byte(got);
					tx_decode(nom, back[i], fe);
				join
				if (back[i] !== sent[i] || fe) bad++;
			end
		end
		// network line: 24 bytes from the ring, back through the transmitter
		begin
			real per, perr;
			int nbad;
			nbad = 0;
			// the last echo's stop bit ends; drop anything left in the receiver
			repeat (int'(nom) * 2) @(posedge clk);
			begin
				logic [7:0] v;
				rx_byte(v, 4);
				while (rx_ok) begin $display("  leftover %02X", v); rx_byte(v, 4); end
			end
			net = 1'b1; nt.delete(); tq.delete();
			for (int i = 0; i < nn / 2; i++) begin nq.push_back(sent[i]); nq.push_back(~sent[i]); end
			for (int i = 0; i < nn; i++) begin
				rx_byte(got, longint'(nom * 30.0));
				if (got !== (i % 2 ? ~sent[i / 2] : sent[i / 2])) begin
					if (nbad == 0) $display("  net rx %0d: %02X expected %02X", i, got, i % 2 ? ~sent[i / 2] : sent[i / 2]);
					nbad++;
				end
			end
			for (int i = 0; i < nn; i++) begin send_byte(i % 2 ? ~sent[i / 2] : sent[i / 2]); wait_tx_free(); end
			for (int w = 0; w < 40 && tq.size() < nn; w++) repeat (int'(nom) * 10) @(posedge clk);
			foreach (tq[i]) if (i < nn && tq[i] !== (i % 2 ? ~sent[i / 2] : sent[i / 2])) begin
				if (nbad == 0) $display("  net tx %0d: %02X expected %02X", i, tq[i], i % 2 ? ~sent[i / 2] : sent[i / 2]);
				nbad++;
			end
			if (tq.size() != nn) begin $display("  net tx: %0d of %0d bytes", tq.size(), nn); nbad++; end
			per = real'(nt[nn - 1] - nt[1]) / real'(nn - 2);   // clocks per byte while the ring has data
			perr = 100.0 * (per / (nom * 10.0) - 1.0);
			net = 1'b0;
			nrate++;
			$display("%s %7.1f Bd  bit %9.2f clk (nominal %9.2f)  error %7.4f %%  round trip %0d/%0d  net: char %8.1f clk (%7.4f %%) %0d/%0d %s",
				name, baud, bc, nom, err, 3 * nb - bad, 3 * nb, per, perr, 2 * nn - nbad, 2 * nn,
				(bad == 0 && nbad == 0 && (err < 0 ? -err : err) < 0.5 && (perr < 0 ? -perr : perr) < 0.5) ? "ok" : "FAIL");
			if (bad != 0 || nbad != 0 || (err < 0 ? -err : err) >= 0.5 || (perr < 0 ? -perr : perr) >= 0.5) fails++;
			$fflush;
		end
	endtask

	task automatic wait_tx_free();
		logic [7:0] s;
		if (sel5) begin
			do @(posedge clk); while (u_comm.hold_full);
		end else begin
			do dr(4'h1, s); while (!s[2]);
		end
	endtask
	// wait up to lim clocks for a received byte; rx_ok = 0 when none came
	bit rx_ok;
	task automatic rx_byte(output logic [7:0] v, input longint lim);
		logic [7:0] s;
		longint t0;
		t0 = cyc;
		v = 8'h00;
		if (sel5) begin
			while (c_q.size() == 0 && cyc - t0 < lim) @(posedge clk);
			rx_ok = c_q.size() != 0;
			if (rx_ok) v = c_q.pop_front();
		end else begin
			do dr(4'h1, s); while (!s[0] && cyc - t0 < lim);
			rx_ok = s[0];
			if (rx_ok) dr(4'h3, v);
		end
	endtask

	// SCN2681 channel A setup as the firmware: reset, MR1 8N1, MR2 1 stop, ACR, CSR, enable
	task automatic duart_set(input logic [7:0] acr, input logic [7:0] csr);
		dw(4'h2, 8'h20); dw(4'h2, 8'h30); dw(4'h2, 8'h10);
		dw(4'h0, 8'h13); dw(4'h0, 8'h07);
		dw(4'h4, acr); dw(4'h1, csr);
		dw(4'h2, 8'h05);
	endtask

	localparam real R1 [13] = '{50, 110, 134.5, 200, 300, 600, 1200, 1050, 2400, 4800, 7200, 9600, 38400};
	localparam real R2 [13] = '{75, 110, 134.5, 150, 300, 600, 1200, 2000, 2400, 4800, 1800, 9600, 19200};
	localparam real R5 [11] = '{300, 600, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 76800, 115200};
	initial begin
		logic [7:0] s;
		logic [7:0] qc;
		repeat (20) @(posedge clk);
		rst = 1'b0;
		repeat (20) @(posedge clk);
		// +quick=<ACR7><code>: that 2681 rate only (e.g. +quick=0C)
		if ($value$plusargs("quick=%h", qc)) begin
			duart_set(qc[4] ? 8'hF0 : 8'h70, {qc[3:0], qc[3:0]});
			one_rate("2681 quick", qc[4] ? R2[qc[3:0]] : R1[qc[3:0]]);
			$finish;
		end
		sel5 = 1'b1;
		cw(4'd0, 8'h00); cw(4'd9, 8'hFC); cw(4'd8, 8'h00);
		for (int c = 10; c >= 0; c--) begin
			cw(4'd1, {4'(c), 4'(c)});          // receive and transmit code, as the firmware
			repeat (200) @(posedge clk);
			one_rate($sformatf("VT5xx comm code %0d", c), R5[c]);
		end
		sel5 = 1'b0;
		// ACR[7] = 1 only where its rate differs from set 1
		for (int set = 0; set < 2; set++)
			for (int c = 12; c >= 0; c--) if (!set || c inside {0, 3, 7, 10, 12}) begin
				duart_set(set ? 8'hF0 : 8'h70, {4'(c), 4'(c)});
				one_rate($sformatf("2681 ACR7=%0d CSR %X", set, 4'(c)), set ? R2[c] : R1[c]);
			end
		// C/T timer, X1 clock, preset 3: the VT420 firmware's 38400
		dw(4'h6, 8'h00); dw(4'h7, 8'h03);
		duart_set(8'hE0, 8'hDD);
		dr(4'hE, s);
		one_rate("2681 C/T preset 3", 38400);
		$display("%0d rates, worst rate error %.4f %%", nrate, worst);
		if (fails == 0) $display("PASS"); else $display("FAIL %0d", fails);
		$finish;
	end
endmodule

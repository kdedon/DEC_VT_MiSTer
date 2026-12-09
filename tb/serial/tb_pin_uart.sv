// SPDX-License-Identifier: MIT
// mstr_pin_uart bench: a chip model drives TxD and decodes RxD.
// Per case (rate source, divider, framing): 24 random bytes each way, data
// and parity bits checked, stop length checked on RxD; then breaks both
// ways, overrun, x16 bit clock input, autobaud.
`default_nettype none

module tb_pin_uart;
	localparam int BRK = 3000;
	logic clk = 1'b0;
	always #5 clk = !clk;
	logic rst_n = 1'b0;

	logic [1:0]  rsrc = 2'd1;
	logic        bclk = 1'b0;
	logic [15:0] div = 16'd7;
	logic [7:0]  fmt = 8'h48;
	logic        ab_lock;
	logic [15:0] ab_div;
	logic        txd = 1'b1, rxd;
	logic        dcd_n, cts_n, dsr_n, ri_n, dtr, rts;
	logic        tx_valid, tx_ready = 1'b1, tx_brk, tx_ovr, rx_valid = 1'b0, rx_ready, rx_brk = 1'b0;
	logic [7:0]  tx_data, rx_data = 8'h00;

	mstr_pin_uart #(.BRK_CLKS(BRK)) dut (
		.clk, .rst_n, .rsrc, .bclk, .div, .fmt, .ab_lock, .ab_div,
		.txd, .rxd, .dtr_n(1'b0), .rts_n(1'b1), .dcd_n, .cts_n, .dsr_n, .ri_n,
		.tx_valid, .tx_data, .tx_ready, .tx_brk, .tx_ovr, .tx_space(1'b1),
		.rx_valid, .rx_data, .rx_ready, .rx_brk,
		.dtr, .rts, .dcd(1'b1), .cts(1'b1), .dsr(1'b0), .ri(1'b0)
	);

	bit bclk_on = 1'b0, brk_test = 1'b0;
	always begin repeat (3) @(posedge clk); if (bclk_on) bclk = !bclk; end
	int errors = 0, n_brk = 0, n_ovr = 0;
	byte got [$];
	always @(posedge clk) begin
		if (tx_valid && tx_ready) got.push_back(byte'(tx_data));
		if (tx_brk) n_brk++;
		if (tx_ovr) n_ovr++;
	end
	task automatic fail(input string s); errors++; $display("ERROR %0t: %s", $time, s); if (errors > 10) $fatal(1, "errors"); endtask

	function automatic int nbits(); return (fmt[3:0] < 4'd5 || fmt[3:0] > 4'd8) ? 8 : int'(fmt[3:0]); endfunction
	function automatic bit parbit(input logic [7:0] dm);
		return (fmt[5:4] == 2'd1) ? !(^dm) : (fmt[5:4] == 2'd2) ? ^dm : 1'b1;
	endfunction
	function automatic int stop16(); return (fmt[7:6] == 2'd2) ? 32 : (fmt[7:6] == 2'd3) ? 24 : 16; endfunction

	// chip TxD: one frame at bit time b clocks
	task automatic send_txd(input logic [7:0] v, input int b);
		logic [7:0] dm = v & (8'hFF >> (8 - nbits()));
		txd = 1'b0; repeat (b) @(posedge clk);
		for (int i = 0; i < nbits(); i++) begin txd = dm[i]; repeat (b) @(posedge clk); end
		if (fmt[5:4] != 2'd0) begin txd = parbit(dm); repeat (b) @(posedge clk); end
		txd = 1'b1; repeat (b * stop16() / 16) @(posedge clk);
	endtask

	// chip RxD decoder
	byte want [$];
	int  n_dec = 0, bt = 128;
	initial forever begin
		logic [7:0] v;
		@(negedge rxd);
		if (!rst_n) continue;
		repeat (bt / 2) @(posedge clk);
		if (rxd) begin fail("RxD start glitch"); continue; end
		if (brk_test) begin @(posedge rxd); continue; end
		v = 8'h00;
		for (int i = 0; i < nbits(); i++) begin repeat (bt) @(posedge clk); v[i] = rxd; end
		if (fmt[5:4] != 2'd0) begin repeat (bt) @(posedge clk); if (rxd != parbit(v)) fail("RxD parity"); end
		repeat (bt) @(posedge clk);
		if (!rxd) fail("RxD stop bit");
		if (stop16() > 16) begin repeat (bt * (stop16() - 16) / 16 - bt / 4) @(posedge clk); if (!rxd) fail("RxD second stop"); end
		if (want.size() == 0) fail("RxD byte not sent");
		else begin
			byte e = want.pop_front();
			if (v != (8'(e) & (8'hFF >> (8 - nbits())))) fail($sformatf("RxD %02x, expected %02x", v, e));
		end
		n_dec++;
	end

	// driven and checked on the falling edge: rx_ready there is what the next rising edge takes
	task automatic send_rx(input logic [7:0] v);
		@(negedge clk);
		rx_valid = 1'b1; rx_data = v;
		forever begin if (rx_ready) break; @(negedge clk); end
		want.push_back(byte'(v));
		@(negedge clk);
		rx_valid = 1'b0;
	endtask

	task automatic run_case(input logic [1:0] src, input int dv, input logic [7:0] f, input int b);
		rsrc = src; div = 16'(dv); fmt = f; bt = b;
		repeat (b * 4) @(posedge clk);
		got.delete(); want.delete(); n_dec = 0;
		fork
			begin
				byte sent [$];
				for (int i = 0; i < 24; i++) begin
					logic [7:0] v = 8'($urandom);
					send_txd(v, b);
					sent.push_back(byte'(v & (8'hFF >> (8 - nbits()))));
					repeat ($urandom_range(0, b)) @(posedge clk);
				end
				repeat (b * 2) @(posedge clk);
				if (got.size() != 24) fail($sformatf("TxD: %0d bytes of 24", got.size()));
				else for (int i = 0; i < 24; i++) if (got[i] != sent[i]) fail($sformatf("TxD byte %0d: %02x, sent %02x", i, got[i], sent[i]));
			end
			begin
				for (int i = 0; i < 24; i++) send_rx(8'($urandom));
				repeat (b * 14) @(posedge clk);
				if (n_dec != 24 || want.size() != 0) fail($sformatf("RxD: %0d frames", n_dec));
			end
		join
		$display("case src %0d div %0d fmt %02x: ok", src, dv, f);
	endtask

	initial begin
		repeat (5) @(posedge clk);
		rst_n = 1'b1;
		run_case(2'd1, 7, 8'h48, 128);     // 8N1
		run_case(2'd1, 3, 8'h67, 64);      // 7E1
		run_case(2'd1, 11, 8'h95, 192);    // 5O2
		run_case(2'd1, 5, 8'hC8, 96);      // 8N1.5
		run_case(2'd1, 9, 8'h76, 160);     // 6, mark
		run_case(2'd1, 0, 8'h48, 16);      // fastest
		// x16 bit clock: a rising edge every 6 clocks
		bclk_on = 1'b1;
		run_case(2'd0, 999, 8'h48, 96);
		bclk_on = 1'b0;
		// breaks
		fmt = 8'h48; rsrc = 2'd1; div = 16'd7; bt = 128;
		repeat (512) @(posedge clk);
		got.delete();
		txd = 1'b0; repeat (128 * 12) @(posedge clk); txd = 1'b1; repeat (128 * 2) @(posedge clk);
		if (n_brk != 1 || got.size() != 0) fail($sformatf("TxD break: %0d breaks, %0d bytes", n_brk, got.size()));
		brk_test = 1'b1;
		@(posedge clk) rx_brk = 1'b1;
		@(posedge clk) rx_brk = 1'b0;
		begin
			int low = 0;
			repeat (BRK + 200) begin @(posedge clk); if (!rxd) low++; end
			if (low < BRK - 2 || low > BRK + 2) fail($sformatf("RxD break %0d clocks", low));
		end
		brk_test = 1'b0;
		// overrun: two bytes while not ready
		got.delete();
		tx_ready = 1'b0;
		send_txd(8'h41, 128); send_txd(8'h42, 128);
		if (n_ovr != 1) fail("no overrun");
		tx_ready = 1'b1; repeat (4) @(posedge clk);
		if (got.size() != 1 || got[0] != 8'h41) fail("held byte after overrun");
		$display("breaks and overrun ok");
		// autobaud: true divider 13 (bit 224), fallback 40
		rsrc = 2'd2; div = 16'd40; fmt = 8'h48;
		repeat (10) @(posedge clk);
		if (ab_lock) fail("autobaud locked before a pulse");
		send_txd(8'h55, 224);
		repeat (224) @(posedge clk);
		if (!ab_lock || ab_div != 16'd13) fail($sformatf("autobaud div %0d lock %0d", ab_div, ab_lock));
		run_case(2'd2, 40, 8'h48, 224);
		if (errors != 0) $fatal(1, "%0d errors", errors);
		$display("PASS");
		$finish;
	end
endmodule

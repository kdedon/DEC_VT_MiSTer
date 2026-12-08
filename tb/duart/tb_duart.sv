// SCN2681 bench: register programming as the VT420 firmware does it,
// local loopback, a byte on the line checked bit by bit at the programmed
// rate (BRG 9600, C/T 38400), back-to-back frames, the receiver's fourth
// (shift register) stage and overrun, ISR[7] latching, RxRDY interrupt,
// counter mode.
`default_nettype none
`timescale 1ps/1ps
module tb_duart;
	logic clk = 1'b0;
	always #5769 clk = ~clk;
	logic rst = 1'b1;
	logic [23:0] nco = 24'd0;
	wire [24:0] sum = {1'b0, nco} + 25'd713627;
	always_ff @(posedge clk) nco <= sum[23:0];
	wire x1 = sum[24];
	logic [3:0] addr = 4'd0;
	logic rd = 1'b0, wr = 1'b0;
	logic [7:0] wdata = 8'd0, rdata;
	logic txd_a, txd_b, intr_n;
	logic [7:0] op;
	logic rxd_a;
	logic [6:0] ip = 7'h7F;
	scn2681 dut (.clk, .rst, .x1_ce(x1), .addr, .rd, .wr, .wdata, .rdata, .rxd_a, .rxd_b(txd_b),
	             .txd_a, .txd_b, .ip, .op, .intr_n, .fmt_a(), .fmt_b());
	assign rxd_a = txd_a;            // external loop for normal mode
	int fails = 0;

	// bus driven on the falling edge, sampled by the DUT on the rising one
	task automatic w(input logic [3:0] a, input logic [7:0] d);
		@(negedge clk); addr = a; wdata = d; wr = 1'b1;
		@(negedge clk); wr = 1'b0;
	endtask
	task automatic r(input logic [3:0] a, output logic [7:0] d);
		@(negedge clk); addr = a; rd = 1'b1;
		#1; d = rdata;
		@(negedge clk); rd = 1'b0;
	endtask
	task automatic chk(input string what, input logic [7:0] got, input logic [7:0] exp);
		if (got !== exp) begin $display("FAIL %s: %02X expected %02X", what, got, exp); fails++; end
		else $display("ok   %s: %02X", what, got);
	endtask
	task automatic wait_us(input int n);
		repeat (n) repeat (87) @(posedge clk);
	endtask

	// measure the first start bit and decode the byte on txd_a
	longint t_fall, t_rise;
	task automatic line_byte(output logic [7:0] b, output int bit_clk);
		longint t0;
		@(negedge txd_a); t0 = $time;
		@(posedge txd_a);
		bit_clk = int'(($time - t0) / 11538);
		// sample mid-bits assuming the measured length is one bit (data bit 0 = 1)
		for (int i = 0; i < 8; i++) begin
			#((longint'(bit_clk) * 11538) * (i == 0 ? 1 : 1) / 2);
			b[i] = txd_a;
			#((longint'(bit_clk) * 11538) / 2);
		end
	endtask

	task automatic send(input logic [7:0] b);
		logic [7:0] s;
		do r(4'h1, s); while (!s[2]);
		w(4'h3, b);
	endtask
	// start bit to start bit of two frames sent back to back
	longint t_s1, t_s2;
	task automatic two_starts();
		@(negedge txd_a); t_s1 = $time;
		@(negedge txd_a); t_s2 = $time;
	endtask

	logic [7:0] v;
	int bc;
	initial begin
		repeat (5) @(posedge clk);
		rst = 1'b0;
		// channel A: reset MR pointer, MR1 8N1, MR2 1 stop + local loop
		w(4'h2, 8'h10); w(4'h0, 8'h13); w(4'h0, 8'h87);
		w(4'h4, 8'h80); w(4'h1, 8'hBB); w(4'h5, 8'h02); w(4'h2, 8'h05);
		r(4'h2 - 4'h2, v); r(4'h0, v); chk("MR2A readback", v, 8'h87);
		r(4'h1, v); chk("SRA idle (TxRDY TxEMT)", v & 8'h0F, 8'h0C);
		chk("INTRN idle", {7'd0, intr_n}, 8'h01);
		w(4'h3, 8'h5A);
		wait_us(1300);
		r(4'h1, v); chk("SRA RxRDY after loop", v & 8'h01, 8'h01);
		chk("INTRN on RxRDY", {7'd0, intr_n}, 8'h00);
		r(4'h5, v); chk("ISR", v & 8'h02, 8'h02);
		r(4'h3, v); chk("RHRA loop data", v, 8'hA5 ^ 8'hFF);
		chk("INTRN released", {7'd0, intr_n}, 8'h01);
		chk("TxD marking in local loop", {7'd0, txd_a}, 8'h01);
		// normal mode on the line at 9600: bit time 9028 clocks
		w(4'h2, 8'h10); w(4'h0, 8'h13); w(4'h0, 8'h07);
		fork
			w(4'h3, 8'h55);
			line_byte(v, bc);
		join
		$display("9600: bit %0d clocks (expect 9028)", bc);
		if (bc < 9000 || bc > 9060) begin $display("FAIL baud"); fails++; end
		chk("line data", v, 8'h55);
		wait_us(1300);
		r(4'h3, v); chk("RHRA via external loop", v, 8'h55);
		// back to back: 160 16x ticks (90278 clocks) per 10-bit frame
		fork
			begin send(8'hFF); send(8'hFF); end
			two_starts();
		join
		bc = int'((t_s2 - t_s1) / 11538);
		$display("frame %0d clocks (expect 90278)", bc);
		if (bc < 90200 || bc > 90360) begin $display("FAIL frame length"); fails++; end
		wait_us(1300);
		r(4'h3, v); r(4'h3, v);
		// four characters fit: three in the FIFO, one held in the shift register
		send(8'h01); send(8'h02); send(8'h03); send(8'h04);
		wait_us(2500);
		r(4'h1, v); chk("SRA FFULL, no overrun", v & 8'h13, 8'h03);
		r(4'h3, v); chk("RHR 1", v, 8'h01);
		r(4'h1, v); chk("FFULL kept by the held char", v & 8'h02, 8'h02);
		r(4'h3, v); chk("RHR 2", v, 8'h02);
		r(4'h3, v); chk("RHR 3", v, 8'h03);
		r(4'h3, v); chk("RHR 4", v, 8'h04);
		r(4'h1, v); chk("SRA empty", v & 8'h13, 8'h00);
		// a fifth overruns: the held char is lost, the newest kept
		send(8'h11); send(8'h12); send(8'h13); send(8'h14); send(8'h15);
		wait_us(2500);
		r(4'h1, v); chk("SRA overrun", v & 8'h13, 8'h13);
		r(4'h3, v); chk("RHR 11", v, 8'h11);
		r(4'h3, v); chk("RHR 12", v, 8'h12);
		r(4'h3, v); chk("RHR 13", v, 8'h13);
		r(4'h3, v); chk("RHR 15", v, 8'h15);
		w(4'h2, 8'h40);
		r(4'h1, v); chk("reset error status", v & 8'h13, 8'h00);
		// ISR[7]: a change seen with ACR[0] off stays off when ACR[0] is set later
		@(negedge clk); ip = 7'h7E; wait_us(2);
		w(4'h4, 8'h81);
		r(4'h5, v); chk("ISR[7] after late ACR enable", v & 8'h80, 8'h00);
		@(negedge clk); ip = 7'h7F; wait_us(2);
		r(4'h5, v); chk("ISR[7] on enabled change", v & 8'h80, 8'h80);
		r(4'h4, v); chk("IPCR delta IP0", v & 8'h10, 8'h10);
		r(4'h5, v); chk("IPCR read clears ISR[7]", v & 8'h80, 8'h00);
		w(4'h4, 8'h80);
		// C/T timer mode, X1, preset 3 as both clocks: 38400 -> 2257 clocks
		w(4'h4, 8'hE0); w(4'h6, 8'h00); w(4'h7, 8'h03); r(4'hE, v);
		w(4'h1, 8'hDD);
		fork
			w(4'h3, 8'h55);
			line_byte(v, bc);
		join
		$display("38400 via C/T: bit %0d clocks (expect 2257)", bc);
		if (bc < 2240 || bc > 2275) begin $display("FAIL C/T baud"); fails++; end
		chk("line data C/T", v, 8'h55);
		// counter mode X1/16, preset 100: ready after 1600 X1 = 434 us
		r(4'hF, v); w(4'h4, 8'h30); w(4'h6, 8'h00); w(4'h7, 8'd100); r(4'hE, v);
		wait_us(300); r(4'h5, v); chk("C/T not ready at 300 us", v & 8'h08, 8'h00);
		wait_us(200); r(4'h5, v); chk("C/T ready at 500 us", v & 8'h08, 8'h08);
		r(4'hF, v); r(4'h5, v); chk("stop clears ready", v & 8'h08, 8'h00);
		// output port set/reset (pins inverted)
		w(4'hE, 8'h70); chk("OP pins after set", op & 8'h70, 8'h00);
		w(4'hF, 8'h20); chk("OP5 after reset", op & 8'h20, 8'h20);
		if (fails == 0) $display("PASS"); else $display("FAIL %0d", fails);
		$finish;
	end
endmodule

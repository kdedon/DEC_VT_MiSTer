// VSXXX-AA mouse model against a host line as CPU B drives it (8031 mode 3,
// TH1 F3h, SMOD: 4807.7 baud, 9th bit = odd parity).  Every byte from the
// mouse is checked for start, odd parity and stop bit, and compared with
// the expected reports in order.
`timescale 1ps/1ps
`default_nettype none

module tb_vsxxx;
	localparam int CLK_HZ  = 86666667;
	localparam int H_BIT   = 18027;           // host bit, clocks (208 us)
	localparam int M_BIT   = 18056;           // mouse bit (4800 baud)
	localparam int MS      = 86667;

	logic clk = 1'b0;
	always #5769 clk = !clk;
	logic        rst_n = 1'b0, ce = 1'b1;
	logic [24:0] ps2 = 25'd0;
	logic        h_txd = 1'b1, m_txd;
	longint      cyc = 0;
	always_ff @(posedge clk) cyc <= cyc + 1;

	vsxxx_mouse #(.CLK_HZ(CLK_HZ)) dut (
		.clk, .rst_n, .ce(ce), .ps2_mouse(ps2), .rxd(h_txd), .txd(m_txd)
	);

	// ------------------------------------------------ host transmitter
	task automatic host_tx(input logic [7:0] v, input bit bad_par = 1'b0, input bit bad_stop = 1'b0);
		logic [10:0] f;
		f = {!bad_stop, (~^v) ^ bad_par, v, 1'b0};
		for (int i = 0; i < 11; i++) begin
			h_txd <= f[i];
			repeat (H_BIT) @(posedge clk);
		end
		h_txd <= 1'b1;
		repeat (H_BIT) @(posedge clk);
	endtask

	// ------------------------------------------------ mouse line monitor
	logic [7:0] rq [$];
	longint     rt [$];
	initial begin
		forever begin
			logic [8:0] d;
			longint     t0;
			@(negedge m_txd);
			t0 = cyc;
			repeat (M_BIT / 2) @(posedge clk);
			if (m_txd !== 1'b0) $fatal(1, "start bit glitch at %0d", cyc);
			for (int i = 0; i < 9; i++) begin
				repeat (M_BIT) @(posedge clk);
				d[i] = m_txd;
			end
			repeat (M_BIT) @(posedge clk);
			if (m_txd !== 1'b1) $fatal(1, "stop bit 0, byte %02X", d[7:0]);
			if (^d !== 1'b1) $fatal(1, "parity not odd: byte %02X parity %b", d[7:0], d[8]);
			rq.push_back(d[7:0]);
			rt.push_back(t0);
		end
	end

	// ------------------------------------------------ PS/2 packets (hps_io)
	task automatic mv(input int dx, input int dy, input logic [2:0] lmr);
		logic [8:0] x, y;
		x = 9'(dx); y = 9'(dy);
		ps2 <= {!ps2[24], y[7:0], x[7:0], 2'b00, y[8], x[8], 1'b1, lmr[1], lmr[0], lmr[2]};
		@(posedge clk);
	endtask

	int nchk = 0;
	// expect bytes within ms; returns the first byte's start cycle
	task automatic want(input string what, input logic [7:0] b [], input int ms, output longint t);
		longint lim;
		lim = cyc + longint'(ms) * MS;
		while (rq.size() < b.size() && cyc < lim) @(posedge clk);
		if (rq.size() < b.size()) $fatal(1, "%s: %0d of %0d bytes in %0d ms", what, rq.size(), b.size(), ms);
		t = rt[0];
		for (int i = 0; i < b.size(); i++) begin
			if (rq[0] !== b[i]) $fatal(1, "%s: byte %0d is %02X, expected %02X", what, i, rq[0], b[i]);
			if (i > 0 && (rt[0] - t < longint'(i) * 11 * M_BIT || rt[0] - t > longint'(i) * (11 * M_BIT + 4)))
				$fatal(1, "%s: byte %0d starts %0d clocks after the first", what, i, rt[0] - t);
			void'(rq.pop_front()); void'(rt.pop_front());
		end
		nchk++;
		$display("ok  %s", what);
	endtask
	task automatic quiet(input string what, input int ms);
		repeat (ms) repeat (MS) @(posedge clk);
		if (rq.size() != 0) $fatal(1, "%s: unexpected byte %02X", what, rq[0]);
		nchk++;
		$display("ok  %s (quiet %0d ms)", what, ms);
	endtask

	longint t, t_cmd;
	initial begin
		repeat (20) @(posedge clk);
		// unplugged: line idle high
		repeat (MS) @(posedge clk);
		if (m_txd !== 1'b1) $fatal(1, "line not idle in reset");
		rst_n <= 1'b1;
		t_cmd = cyc;
		// power-up self-test report, 20 ms after power, buttons up
		want("power-up self-test A0 12 00 00", '{8'hA0, 8'h12, 8'h00, 8'h00}, 30, t);
		if (t - t_cmd < 20 * MS - 100 || t - t_cmd > 20 * MS + MS / 10)
			$fatal(1, "power-up report after %0d us", (t - t_cmd) * 1000 / MS);
		// prompt mode: motion stays until P
		mv(10, 5, 3'b000);
		quiet("prompt mode, no report on motion", 30);
		host_tx("P");
		want("P: right 10, up 5", '{8'h98, 8'h0A, 8'h05}, 10, t);
		host_tx("P");
		want("P: no motion", '{8'h98, 8'h00, 8'h00}, 10, t);
		mv(-20, -7, 3'b100);
		host_tx("P");
		want("P: left 20, down 7, L", '{8'h84, 8'h14, 8'h07}, 10, t);
		mv(0, 0, 3'b000);
		host_tx("P");
		want("P: L released", '{8'h98, 8'h00, 8'h00}, 10, t);
		// limit per report, remainder carried
		mv(200, -250, 3'b000);
		mv(100, 0, 3'b000);
		host_tx("P");
		want("P: 300,-250 -> 127,-127", '{8'h90, 8'h7F, 8'h7F}, 10, t);
		host_tx("P");
		want("P: -> 127,-123", '{8'h90, 8'h7F, 8'h7B}, 10, t);
		host_tx("P");
		want("P: -> 46,0", '{8'h98, 8'h2E, 8'h00}, 10, t);
		// a click shorter than a poll: press, then release
		mv(0, 0, 3'b001);
		mv(0, 0, 3'b000);
		host_tx("P");
		want("P: short R click, pressed", '{8'h99, 8'h00, 8'h00}, 10, t);
		host_tx("P");
		want("P: short R click, released", '{8'h98, 8'h00, 8'h00}, 10, t);
		// incremental mode
		host_tx("R");
		quiet("R, idle", 20);
		mv(5, 0, 3'b000);
		want("R: report on motion", '{8'h98, 8'h05, 8'h00}, 10, t);
		mv(0, 0, 3'b010);
		want("R: report on M", '{8'h9A, 8'h00, 8'h00}, 10, t);
		quiet("R, held still", 20);
		mv(-150, 0, 3'b010);
		mv(-150, 0, 3'b010);
		want("R: -300 first report", '{8'h8A, 8'h7F, 8'h00}, 10, t);
		want("R: -300 second report", '{8'h8A, 8'h7F, 8'h00}, 10, t);
		want("R: -300 third report", '{8'h8A, 8'h2E, 8'h00}, 10, t);
		quiet("R, done", 20);
		// D: prompt mode again
		host_tx("D");
		mv(3, 3, 3'b010);
		quiet("D, no report on motion", 20);
		// T clears motion, reports the buttons held, leaves prompt mode
		host_tx("R");
		want("R: pending motion with M", '{8'h9A, 8'h03, 8'h03}, 10, t);
		mv(0, 0, 3'b001);
		want("R: M released, R pressed", '{8'h99, 8'h00, 8'h00}, 10, t);
		host_tx("D");
		mv(7, 7, 3'b001);
		quiet("D again", 10);
		host_tx("T");
		t_cmd = cyc;
		want("T: A0 12 00 01 (R held)", '{8'hA0, 8'h12, 8'h00, 8'h01}, 30, t);
		if (t - t_cmd < 19 * MS || t - t_cmd > 20 * MS) $fatal(1, "T reply after %0d us", (t - t_cmd) * 1000 / MS);
		quiet("after T: prompt mode", 20);
		host_tx("P");
		want("P after T: motion cleared, R held", '{8'h99, 8'h00, 8'h00}, 10, t);
		// commands during the self-test are ignored
		mv(0, 0, 3'b000);
		host_tx("T");
		host_tx("P");
		want("T then P: self-test only", '{8'hA0, 8'h12, 8'h00, 8'h00}, 30, t);
		quiet("P during self-test dropped", 20);
		// receiver: parity not checked, bad stop bit drops the byte
		host_tx("P", 1'b1);
		want("P with even parity", '{8'h98, 8'h00, 8'h00}, 10, t);
		host_tx("P", 1'b0, 1'b1);
		quiet("P with a bad stop bit", 20);
		// unplug and plug in: idle line, then the power-up report
		rst_n <= 1'b0;
		repeat (MS) @(posedge clk);
		if (m_txd !== 1'b1) $fatal(1, "line not idle unplugged");
		mv(9, 9, 3'b100);
		rst_n <= 1'b1;
		want("plug in: self-test report, L held", '{8'hA0, 8'h12, 8'h00, 8'h04}, 30, t);
		host_tx("P");
		want("P after plug in: motion while unplugged dropped", '{8'h9C, 8'h00, 8'h00}, 10, t);
		$display("PASS %0d checks", nchk);
		$finish;
	end
	initial begin
		repeat (5000) repeat (MS) @(posedge clk);
		$fatal(1, "timeout");
	end
endmodule

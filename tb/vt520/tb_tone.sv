// vt5xx_tone unit bench: register values the firmware writes, output in
// the tb_vt520 +snd= format for cmpsnd.py.  +snd=<file>
`timescale 1ps/1ps
`default_nettype none

module tb_tone;
	logic clk = 1'b0;
	always #5769 clk = !clk;            // 86.67 MHz
	logic rst_n = 1'b0, vt510 = 1'b0;
	logic [7:0] ctl = 8'h00, div = 8'h00;
	logic [15:0] snd, snd_q = 16'd0;
	longint clks = 0;
	int sf;
	string fn;

	vt5xx_tone dut (.clk, .rst_n, .vt510, .ctl, .div, .snd);

	always_ff @(posedge clk) begin
		if (rst_n) clks <= clks + 1;
		snd_q <= snd;
		if (snd != snd_q) $fwrite(sf, "%0d %0d\n", clks, $signed(snd));
	end

	task automatic hold(input int ms);
		repeat (ms * 86667) @(posedge clk);
	endtask
	task automatic note(input logic m510, input logic [7:0] c, input logic [7:0] d, input logic [7:0] off, input int ms);
		vt510 <= m510; div <= d; ctl <= c;
		hold(ms);
		ctl <= off;
		hold(10);
	endtask

	initial begin
		if (!$value$plusargs("snd=%s", fn)) $fatal(1, "+snd=");
		sf = $fopen(fn, "w");
		repeat (10) @(posedge clk);
		rst_n <= 1'b1;
		hold(10);
		note(1'b0, 8'hE0, 8'h1D, 8'h60, 120);   //  10 VT520 bell high
		note(1'b0, 8'hE2, 8'h1D, 8'h62, 120);   // 140 VT520 bell low
		note(1'b0, 8'hA0, 8'h1D, 8'h20, 20);    // 270 VT520 click high: 2 ms
		note(1'b0, 8'hA2, 8'h1D, 8'h22, 20);    // 300 VT520 click low
		note(1'b0, 8'hE0, 8'h6E, 8'h60, 100);   // 330 DECPS C5
		note(1'b0, 8'hE0, 8'h1B, 8'h60, 100);   // 440 DECPS C7
		note(1'b0, 8'hF0, 8'h1D, 8'h70, 50);    // 550 VT525 high
		note(1'b0, 8'hD2, 8'h1D, 8'h52, 50);    // 610 VT525 bell low
		note(1'b0, 8'hC2, 8'h1D, 8'h42, 50);    // 670 VT525 alarm low
		note(1'b0, 8'hB2, 8'h1D, 8'h32, 20);    // 730 VT525 click low
		note(1'b1, 8'hC4, 8'h00, 8'h04, 120);   // 760 VT510 bell high
		note(1'b1, 8'hF4, 8'h00, 8'h34, 120);   // 890 VT510 bell low
		note(1'b1, 8'h64, 8'h00, 8'h04, 20);    // 1020 VT510 click high
		note(1'b1, 8'h74, 8'h00, 8'h04, 20);    // 1050 VT510 click low
		note(1'b1, 8'hE4, 8'h00, 8'h04, 100);   // 1080 VT510 power-up beep
		$fclose(sf);
		$finish;
	end
endmodule

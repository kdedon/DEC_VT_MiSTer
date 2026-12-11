// crt_whine at VT320 timing, through the framework's audio_out (default
// filter) to 48 kHz.  Writes the core output at 384 kHz (+raw=) and the
// 48 kHz output (+pcm=), the tick part alone at 384 kHz (+tk=), all
// 16-bit little-endian.
//   +level=<0-3> +ms=<n> +rstms=<n> (reset again at n ms)
`timescale 1ps/1ps
module tb_whine;
	logic clk = 0, aclk = 0;
	always #5769 clk = ~clk;         // 86.67 MHz
	always #20345 aclk = ~aclk;      // 24.576 MHz

	// VT320 dot enable (NCO) and hsync, dot 1260..1359 of 1395
	logic [23:0] nco = 0;
	logic        ce;
	logic [10:0] hc = 0;
	logic        hs = 0;
	always_ff @(posedge clk) begin
		{ce, nco} <= {1'b0, nco} + 25'd5104016;
		if (ce) begin
			hc <= (hc == 11'd1394) ? 11'd0 : hc + 11'd1;
			hs <= hc >= 11'd1260 && hc < 11'd1360;
		end
	end

	logic rst_n = 0;
	logic [1:0] level;
	logic signed [15:0] snd;
	crt_whine #(.SLOW_W(`SLOW_W)) dut (.clk(clk), .rst_n(rst_n), .en(1'b1), .level(level), .ce(ce), .hs(hs), .snd(snd));

	// framework audio path, power-up coefficients, volume 0 dB
	audio_out ao (
		.reset(1'b0), .clk(aclk), .sample_rate(1'b0),
		.flt_rate(32'd7056000), .cx(40'd4258969), .cx0(8'd3), .cx1(8'd3), .cx2(8'd1),
		.cy0(-24'd6216759), .cy1(24'd6143386), .cy2(-24'd2023767),
		.att(5'd0), .boost(2'd0), .mix(2'd0), .is_signed(1'b1),
		.core_l(snd), .core_r(snd), .alsa_l(16'd0), .alsa_r(16'd0),
		.i2s_bclk(), .i2s_lrclk(), .i2s_data(), .spdif(), .dac_l(), .dac_r()
	);

	integer fr, fp, ft = 0, ms, rstms, lv, nz = 0;
	string raw, pcm, tkf;
	logic [7:0] rdiv = 0;
	always_ff @(posedge clk) rdiv <= (rdiv == 8'd225) ? 8'd0 : rdiv + 8'd1;   // 383.5 kHz
	always @(posedge clk) if (rst_n && rdiv == 0) begin
		$fwrite(fr, "%c%c", snd[7:0], snd[15:8]);
		if (snd != 0) nz++;
		if (ft != 0) $fwrite(ft, "%c%c", dut.tk[7:0], dut.tk[15:8]);
	end
	always @(posedge aclk) if (ao.sample_ce) $fwrite(fp, "%c%c", ao.al[7:0], ao.al[15:8]);

	always @(posedge dut.burst) $display("tick at %0d us", $time / 1000000);

	initial begin
		if (!$value$plusargs("level=%d", lv)) lv = 3;
		if (!$value$plusargs("ms=%d", ms)) ms = 1000;
		if (!$value$plusargs("rstms=%d", rstms)) rstms = 0;
		if (!$value$plusargs("raw=%s", raw)) raw = "raw.bin";
		if (!$value$plusargs("pcm=%s", pcm)) pcm = "pcm.bin";
		level = 2'(lv);
		fr = $fopen(raw, "wb");
		fp = $fopen(pcm, "wb");
		if ($value$plusargs("tk=%s", tkf)) ft = $fopen(tkf, "wb");
		#1000000000;
		rst_n = 1;
		if (rstms > 0) begin
			#(64'(rstms) * 64'd1000000000);
			rst_n = 0;
			#1000000;
			rst_n = 1;
			#(64'(ms - rstms) * 64'd1000000000);
		end else
			#(64'(ms) * 64'd1000000000);
		$fclose(fr);
		$fclose(fp);
		if (ft != 0) $fclose(ft);
		$display("level %0d: %0d nonzero samples", lv, nz);
		if (lv == 0 && nz != 0) $display("FAIL: whine off but output not zero");
		$finish;
	end
endmodule

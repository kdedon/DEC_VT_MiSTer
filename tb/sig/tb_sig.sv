// 7FF6 signature against the reference checkerboard vectors (three
// self-test tables: register sweep, row attributes, split position).
`default_nettype none
`timescale 1ns/1ps
module tb_sig;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	logic [7:0] vram [65536];
	logic [7:0] r3, r4;
	logic rq, rvalid;
	logic [15:0] raddr;
	logic [7:0] rdata;
	logic [3:0] sig;
	always_ff @(posedge clk) begin
		rvalid <= rq;
		rdata <= vram[raddr];
	end
	dc7166_sig u (.clk, .rst_n, .r3, .r4, .rq, .raddr, .gnt(rq), .rvalid, .rdata, .signature(sig));

	byte rows [27] = '{8'h01,8'h02,8'h04,8'h08,8'h05,8'h10,8'h20,8'h40,8'h50,8'h70,8'h11,8'h22,8'h44,8'h2a,8'h55,
	                   8'h03,8'h06,8'h0c,8'h18,8'h30,8'h60,8'h07,8'h0e,8'h1c,8'h38,8'h0f,8'h1e};
	logic [7:0] even_row [256], odd_row [256];
	initial begin
		$readmemh("even.hex", even_row);
		$readmemh("odd.hex", odd_row);
	end

	task automatic settle();
		// two full passes with the new registers
		@(posedge clk);
		wait (u.st == 3'd6); @(posedge clk);
		wait (u.st == 3'd6); @(posedge clk);
		wait (u.st == 3'd6); @(posedge clk); @(posedge clk);
	endtask

	int fails = 0;
	task automatic check(input string what, input int i, input logic [3:0] exp);
		if (sig !== exp) begin
			$display("FAIL %s[%0d]: got %h expected %h", what, i, sig, exp);
			fails++;
		end
	endtask

	logic [7:0] ea [32] = '{8'h0b,8'h0b,8'h0b,8'h0d,8'h0b,8'h04,8'h0b,8'h0d,8'h03,8'h03,8'h03,8'h0d,8'h03,8'h01,8'h03,8'h0d,
	                       8'h0b,8'h0b,8'h0b,8'h0d,8'h0b,8'h04,8'h0b,8'h0d,8'h03,8'h03,8'h03,8'h0d,8'h03,8'h01,8'h03,8'h0d};
	logic [7:0] eb [4] = '{8'h0a, 8'h00, 8'h05, 8'h0b};
	logic [7:0] ec [26] = '{8'h04,8'h06,8'h08,8'h0a,8'h0c,8'h0e,8'h0f,8'h00,8'h01,8'h02,8'h03,8'h05,8'h07,8'h09,8'h0b,8'h0d,
	                       8'h0e,8'h0f,8'h00,8'h01,8'h02,8'h04,8'h06,8'h08,8'h0a,8'h0c};
	logic [7:0] rattr [4] = '{8'h0c, 8'h08, 8'h04, 8'h00};

	task automatic init_board();
		for (int i = 0; i < 65536; i++) vram[i] = 8'h00;
		for (int i = 0; i < 27; i++) begin
			vram[i * 2] = rows[i] << 1;
			for (int j = 0; j < 256; j++)
				vram[rows[i] * 256 + j] = ((i / 5) % 2 == 0) ? even_row[j] : odd_row[j];
		end
	endtask

	initial begin
		r3 = 8'h00; r4 = 8'h00;
		init_board();
		repeat (3) @(posedge clk);
		rst_n = 1'b1;
		// A: register sweep (same construction as the reference test)
		begin
			logic [7:0] m3, m4;
			m3 = 8'h00; m4 = 8'h00;
			for (int i = 0; i < 32; i++) begin
				logic i2, i3;
				i2 = (i & 4) != 0; i3 = (i & 8) != 0;
				m3 = m3 & 8'hBF;
				if (i & 2) m3 = m3 | 8'h40;
				m3 = m3 | 8'h08;
				m3 = (m3 & 8'hF4) | {7'd0, i3} | {6'd0, i2, 1'b0};
				m4 = m4 & 8'hF7;
				if (i & 1) m4 = m4 | 8'h08;
				if (i & 16) m4 = (m4 & 8'hFC) | {7'd0, i3} | {6'd0, i2, 1'b0};
				r3 = m3; r4 = m4;
				settle();
				check("A", i, ea[i][3:0]);
			end
		end
		// B: row attributes
		for (int k = 0; k < 4; k++) begin
			for (int r = 0; r < 26; r++) vram[r * 2 + 1] = rattr[k];
			r3 = 8'h04; r4 = 8'h1b;
			settle();
			check("B", k, eb[k][3:0]);
		end
		// C: split position, scanning up
		init_board();
		r3 = 8'h04; r4 = 8'h13;
		for (int i = 25; i >= 0; i--) begin
			vram[i * 2 + 1] = vram[i * 2 + 1] ^ 8'h02;
			vram[i * 2 + 3] = 8'h00;
			settle();
			check("C", i, ec[i][3:0]);
		end
		if (fails == 0) $display("PASS"); else $display("FAIL %0d", fails);
		$finish;
	end
endmodule

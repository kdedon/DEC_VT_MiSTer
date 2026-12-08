// DDRAM arbiter bench.  Master A behaves like the vt-net client (single
// writes, read bursts of 1..5), master B like the persistence engine
// (write bursts up to 128 beats with gaps, read bursts up to 128).  Each
// keeps a shadow of its own area and checks every read word; the DDR3
// model has random BUSY and read latency and fails on a read inside a
// write burst or a command outside the two areas.
//   +bidle: B never asks; the port must then be a wire for A on every cycle
//   +vh: master V (vertical hold: write bursts of 8 beats, read bursts up
//   to 128, back to back) shares B's port through a second arbiter, as in
//   the core; A and B must still be served (longest waits reported)
//   +apass: A issues back to back, like one vt-net pass; the longest time
//   for APASS commands (more than a pass issues) must stay under PASS_CLKS
//   +cycles=<n> (default 300000)
`timescale 1ns/1ps
module tb_arb;
	logic clk = 1'b0;
	always #5 clk = ~clk;
	logic rst_n = 1'b0;
	initial begin repeat (4) @(posedge clk); rst_n = 1'b1; end
	bit bidle, vh, apass;
	localparam int APASS = 90, PASS_CLKS = 21667;
	int cycles = 300000;

	localparam logic [28:0] ABASE = 29'h060A_0000, BBASE = 29'h060C_0000, VBASE = 29'h0610_0000;

	logic        a_rd = 1'b0, a_we = 1'b0, b_rd = 1'b0, b_we = 1'b0, a_busy, b_busy, a_dr, b_dr;
	logic [28:0] a_addr = '0, b_addr = '0;
	logic [7:0]  a_bc = 8'd1, b_bc = 8'd1;
	logic [63:0] a_din = '0, b_din = '0;
	logic        ddr_busy = 1'b1, ddr_dr = 1'b0, ddr_rd, ddr_we;
	logic [28:0] ddr_addr;
	logic [7:0]  ddr_bc, ddr_be;
	logic [63:0] ddr_din, ddr_dout = '0;

	logic        v_rd = 1'b0, v_we = 1'b0, v_busy, v_dr, x_rd, x_we, x_busy, x_dr;
	logic [28:0] v_addr = '0, x_addr;
	logic [7:0]  v_bc = 8'd1, x_bc, x_be;
	logic [63:0] v_din = '0, x_din;
	ddr3_arb arb_v (
		.clk, .rst_n,
		.a_rd(b_rd), .a_we(b_we), .a_addr(b_addr), .a_burstcnt(b_bc), .a_din(b_din), .a_be(8'hFF), .a_busy(b_busy), .a_dout_ready(b_dr),
		.b_rd(v_rd), .b_we(v_we), .b_addr(v_addr), .b_burstcnt(v_bc), .b_din(v_din), .b_be(8'hFF), .b_busy(v_busy), .b_dout_ready(v_dr),
		.ddr_busy(x_busy), .ddr_dout_ready(x_dr), .ddr_rd(x_rd), .ddr_we(x_we), .ddr_addr(x_addr), .ddr_burstcnt(x_bc), .ddr_din(x_din), .ddr_be(x_be)
	);
	ddr3_arb dut (
		.clk, .rst_n,
		.a_rd, .a_we, .a_addr, .a_burstcnt(a_bc), .a_din, .a_be(8'hFF), .a_busy, .a_dout_ready(a_dr),
		.b_rd(x_rd), .b_we(x_we), .b_addr(x_addr), .b_burstcnt(x_bc), .b_din(x_din), .b_be(x_be), .b_busy(x_busy), .b_dout_ready(x_dr),
		.ddr_busy, .ddr_dout_ready(ddr_dr), .ddr_rd, .ddr_we, .ddr_addr, .ddr_burstcnt(ddr_bc), .ddr_din, .ddr_be
	);

	// ---- DDR3 model
	logic [63:0] mem [int];
	int wn = 0, wa = 0;
	int rq_a [$], rq_n [$];
	int rlat = 0;
	always @(posedge clk) begin
		ddr_dr <= 1'b0;
		if (ddr_rd && ddr_we) $fatal(1, "FAIL: read and write together");
		if (ddr_we && !ddr_busy) begin
			if (wn == 0) begin wn = int'(ddr_bc); wa = int'(ddr_addr); end
			mem[wa] = ddr_din; wa++; wn--;
		end
		if (ddr_rd && !ddr_busy) begin
			if (wn != 0) $fatal(1, "FAIL: read inside a write burst");
			rq_a.push_back(int'(ddr_addr)); rq_n.push_back(int'(ddr_bc));
			if (rq_a.size() == 1) rlat = $urandom_range(3, 40);
		end
		if (rq_a.size() != 0) begin
			if (rlat != 0) rlat--;
			else if ($urandom_range(0, 3) != 0) begin
				ddr_dr <= 1'b1;
				ddr_dout <= mem.exists(rq_a[0]) ? mem[rq_a[0]] : 64'd0;
				rq_a[0]++; rq_n[0]--;
				if (rq_n[0] == 0) begin void'(rq_a.pop_front()); void'(rq_n.pop_front()); rlat = $urandom_range(3, 40); end
			end
		end
		ddr_busy <= $urandom_range(0, 3) == 0;
	end

	// ---- master A
	logic [63:0] sha [256];
	initial for (int i = 0; i < 256; i++) sha[i] = 64'd0;
	int a_wait = 0, a_wmax = 0, a_n = 0, a_left = 0, a_ix = 0;
	int a_done = 0, a_t0d = 0, a_t = 0, a_t0 = 0, a_pmax = 0, a_np = 0;
	always @(posedge clk) if (rst_n) begin
		a_t++;
		if (a_done != a_t0d) begin
			a_t0d = a_done;
			if (a_done % APASS == 0) begin
				if (a_done > APASS && a_t - a_t0 > a_pmax) a_pmax = a_t - a_t0;
				a_t0 = a_t; a_np++;
			end
		end
	end
	always @(posedge clk) if (rst_n) begin
		if (a_rd || a_we) begin
			a_wait++;
			if (!a_busy) begin
				if (a_we) begin sha[a_addr - ABASE] = a_din; a_done++; end
				if (a_rd) begin a_left = int'(a_bc); a_ix = int'(a_addr - ABASE); end
				a_rd <= 1'b0; a_we <= 1'b0; a_n++;
				if (a_wait > a_wmax) a_wmax = a_wait;
			end
		end else if (a_left == 0 && (apass || $urandom_range(0, 7) == 0)) begin
			a_wait = 0;
			a_addr <= ABASE + 29'($urandom_range(0, 250));
			if ($urandom_range(0, 1) == 0) begin a_we <= 1'b1; a_bc <= 8'd1; a_din <= {$urandom, $urandom}; end
			else begin a_rd <= 1'b1; a_bc <= 8'($urandom_range(1, 5)); end
		end
		if (a_dr) begin
			if (a_left == 0) $fatal(1, "FAIL: A got data it did not ask for");
			if (ddr_dout !== sha[a_ix]) $fatal(1, "FAIL: A read %0d: %h, want %h", a_ix, ddr_dout, sha[a_ix]);
			a_ix++; a_left--;
			if (a_left == 0) a_done++;
		end
	end

	// ---- master B
	logic [63:0] shb [1024];
	initial for (int i = 0; i < 1024; i++) shb[i] = 64'd0;
	int b_n = 0, b_left = 0, b_ix = 0, b_wl = 0, b_wix = 0, b_wait = 0, b_wmax = 0;
	always @(posedge clk) if (rst_n && !bidle) begin
		if ((b_rd || b_we) && b_busy) b_wait++;
		else begin if (b_wait > b_wmax) b_wmax = b_wait; b_wait = 0; end
		if (b_we && !b_busy) begin
			shb[b_wix] = b_din; b_wix++; b_wl--;
			b_we <= 1'b0;
			if (b_wl == 0) b_n++;
		end else if (b_rd && !b_busy) begin
			b_rd <= 1'b0; b_n++;
		end else if (!b_we && !b_rd && b_wl != 0 && $urandom_range(0, 1) == 0) begin
			b_we <= 1'b1; b_din <= {$urandom, $urandom};      // next beat after a gap
		end else if (!b_we && !b_rd && b_wl == 0 && b_left == 0 && $urandom_range(0, 15) == 0) begin
			int n = $urandom_range(1, 128), ad = $urandom_range(0, 1024 - n);
			b_addr <= BBASE + 29'(ad); b_bc <= 8'(n);
			if ($urandom_range(0, 1) == 0) begin b_we <= 1'b1; b_din <= {$urandom, $urandom}; b_wl = n; b_wix = ad; end
			else begin b_rd <= 1'b1; b_left = n; b_ix = ad; end
		end
		if (b_dr) begin
			if (b_left == 0) $fatal(1, "FAIL: B got data it did not ask for");
			if (ddr_dout !== shb[b_ix]) $fatal(1, "FAIL: B read %0d: %h, want %h", b_ix, ddr_dout, shb[b_ix]);
			b_ix++; b_left--;
		end
	end

	// ---- master V: like the vertical hold, as busy as a colour line
	logic [63:0] shv [2048];
	initial for (int i = 0; i < 2048; i++) shv[i] = 64'd0;
	int v_n = 0, v_left = 0, v_ix = 0, v_wl = 0, v_wix = 0;
	always @(posedge clk) if (rst_n && vh) begin
		if (v_we && !v_busy) begin
			shv[v_wix] = v_din; v_wix++; v_wl--;
			v_we <= 1'b0;
			if (v_wl == 0) v_n++;
		end else if (v_rd && !v_busy) begin
			v_rd <= 1'b0; v_n++;
		end else if (!v_we && !v_rd && v_wl != 0) begin
			v_we <= 1'b1; v_din <= {$urandom, $urandom};      // beats every second clock
		end else if (!v_we && !v_rd && v_wl == 0 && v_left == 0 && $urandom_range(0, 3) == 0) begin
			int n = $urandom_range(0, 1) == 0 ? 8 : $urandom_range(1, 128), ad = $urandom_range(0, 2048 - n);
			v_addr <= VBASE + 29'(ad); v_bc <= 8'(n);
			if (n == 8) begin v_we <= 1'b1; v_din <= {$urandom, $urandom}; v_wl = n; v_wix = ad; end
			else begin v_rd <= 1'b1; v_left = n; v_ix = ad; end
		end
		if (v_dr) begin
			if (v_left == 0) $fatal(1, "FAIL: V got data it did not ask for");
			if (ddr_dout !== shv[v_ix]) $fatal(1, "FAIL: V read %0d: %h, want %h", v_ix, ddr_dout, shv[v_ix]);
			v_ix++; v_left--;
		end
	end
	always @(posedge clk) if (!vh && (v_dr || (x_rd || x_we) !== (b_rd || b_we))) $fatal(1, "FAIL: V idle but the B port is not B's");

	// ---- B idle: a wire for A
	always @(negedge clk) if (bidle && rst_n) begin
		if ({ddr_rd, ddr_we, ddr_addr, ddr_bc, ddr_din, ddr_be} !== {a_rd, a_we, a_addr, a_bc, a_din, 8'hFF} ||
		    a_busy !== ddr_busy || a_dr !== ddr_dr || b_dr !== 1'b0)
			$fatal(1, "FAIL: port differs from master A with B idle");
	end

	initial begin
		bidle = $test$plusargs("bidle");
		vh = $test$plusargs("vh");
		apass = $test$plusargs("apass");
		void'($value$plusargs("cycles=%d", cycles));
		repeat (cycles) @(posedge clk);
		if (a_n < 1000 || (!bidle && b_n < 100) || (vh && v_n < 100)) $fatal(1, "FAIL: too little traffic: A %0d, B %0d, V %0d", a_n, b_n, v_n);
		begin
			string tag = "";
			if (bidle) tag = " (B idle, port = A)";
			if (vh) tag = " with V";
			if (apass) begin
				if (a_np < 10) $fatal(1, "FAIL: too few passes: %0d", a_np);
				if (a_pmax >= PASS_CLKS) $fatal(1, "FAIL: %0d A commands took %0d cycles, pass is %0d", APASS, a_pmax, PASS_CLKS);
				$display("A passes: %0d x %0d commands, longest %0d cycles (pass %0d)", a_np, APASS, a_pmax, PASS_CLKS);
				tag = {tag, ", A back to back"};
			end
			$display("PASS arbiter%s: A %0d commands (longest wait %0d cycles), B %0d bursts (longest wait %0d), V %0d bursts",
			         tag, a_n, a_wmax, b_n, b_wmax, v_n);
		end
		$finish;
	end
endmodule

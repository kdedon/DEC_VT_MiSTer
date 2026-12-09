// SDR SDRAM model for the benches (AS4C32M16SB-7): 4 banks, 8192 rows,
// 1024 columns x 16 (column bit 9 unused here), with the I/O timing of the
// FPGA pads, the board and the chip.
// Mode register: CAS latency and burst length (sequential, wrapping inside
// the burst); write burst single location.
// Checks: mode set before use, chip select, ACTIVE on an idle bank,
// READ/WRITE on an open bank no earlier than tRCD, auto-precharge (a read's
// starts BL clocks after the READ, a write's tWR after the data and not
// before tRAS), tRP, tRC, tRFC (in ps), the refresh interval, DQ
// contention, and tIS/tIH of every input at the chip clock edge.
//
// Times in ps, relative to clk (the controller clock) at the FPGA I/O
// registers (plusargs):
//   +sdlead=<ps>    chip clock = clk with that lead (default 4166: the
//                   controller's DDIO clock output, clk inverted and 1042 ps
//                   later; 5208 is clk inverted)
//   +corner=fast    FPGA pad delays of the fast corner (default slow)
// The chip clock and the outputs reach the chip T_CKO + T_BRD after the clk
// edge; beat n of a burst is driven tAC after chip edge READ + CL - 1 + n and
// held until tOH after the next edge; outside that window DQ carries the
// inverted word, so a sample outside the window reads wrong data.  DQ
// reaches the controller's input register T_BRD + T_DI after the chip.
`default_nettype none

module sdram_model #(
	parameter int T_RCD = 2,          // clocks (the controller gives 2: 20.8 ns at 96 MHz)
	parameter longint T_RP  = 21000,  // ps
	parameter longint T_RC  = 63000,
	parameter longint T_RFC = 63000,
	parameter longint T_RAS = 42000,
	parameter longint T_WR  = 14000,
	parameter longint REF_MAX = 7800000
) (
	input  logic        clk,
	input  int          period,      // clk period, ps
	input  logic        cs_n,
	input  logic [12:0] a,
	input  logic [1:0]  ba,
	input  logic        ras_n,
	input  logic        cas_n,
	input  logic        we_n,
	input  logic [1:0]  dqm,
	input  logic [15:0] dq_o,
	input  logic        dq_oe,
	output logic [15:0] dq_i,
	output longint      n_read,
	output longint      n_write,
	output longint      n_ref
);
	logic [15:0] mem [1 << 24];
	logic [12:0] row [4];
	logic [3:0]  open_b;
	longint      t = 0, t_act [4], t_pre [4], t_ref = -1000000, t_last_ref = 0;
	longint      ap_edge [4];        // read auto-precharge starts at this edge
	longint      ap_time [4];        // write auto-precharge starts at this time
	bit          ap [4];
	longint      n_late_ref = 0, max_ref = 0, t_actn [4];
	int          cl = 0, bl = 0;
	bit          mode_ok = 0;
	// read pipeline
	int          rd_left = 0, rd_wait = 0;
	logic [23:0] rd_word;
	logic [1:0]  rd_bank;
	bit          rd_ap = 0;
	bit          driving = 0, rel = 0;
	// I/O timing (ps)
	int          lead = 4166, t_cko = 3760, t_do = 3760, t_di = 2360, t_brd = 300;
	int          t_ac = 5400, t_oh = 2500, t_is = 1500, t_ih = 800;
	string       corner = "slow";
	logic        ck = 1'b0;
	logic [12:0] a_c;
	logic [1:0]  ba_c, dqm_c;
	logic        ras_n_c = 1'b1, cas_n_c = 1'b1, we_n_c = 1'b1, dq_oe_c = 1'b0;
	logic [15:0] dq_o_c, dq_chip = 16'h0000;
	longint      t_chg = 0, t_edge = 0;

	initial begin
		n_read = 0; n_write = 0; n_ref = 0; open_b = 4'd0; dq_i = 16'h0000;
		for (int i = 0; i < 4; i++) begin t_act[i] = -1000000; t_pre[i] = -1000000; ap[i] = 0; end
		void'($value$plusargs("sdlead=%d", lead));
		void'($value$plusargs("corner=%s", corner));
		// pad delays from the timing analysis of the fit
		if (corner == "fast") begin t_cko = 1290; t_do = 1290; t_di = 640; end
		$display("sdram: clock %s, corner %s, CKO %0d DO %0d DI %0d board %0d tAC %0d (CL3; 6000 at CL2) tOH %0d ps",
			$sformatf("clk lead %0d ps", lead), corner, t_cko, t_do, t_di, t_brd, t_ac, t_oh);
	end

	// chip clock, outputs at the chip, DQ back at the FPGA register
	int ck_dly;
	always @(clk) begin
		ck_dly = period - lead + t_cko + t_brd;
		ck <= #(ck_dly) clk;
	end
	logic cs_n_c = 1'b1;
	always @(cs_n, a, ba, ras_n, cas_n, we_n, dqm, dq_o, dq_oe)
		{cs_n_c, a_c, ba_c, ras_n_c, cas_n_c, we_n_c, dqm_c, dq_o_c, dq_oe_c} <= #(t_do + t_brd) {cs_n, a, ba, ras_n, cas_n, we_n, dqm, dq_o, dq_oe};
	always @(dq_chip) dq_i <= #(t_brd + t_di) dq_chip;

	// input setup / hold at the chip
	always @(cs_n_c, a_c, ba_c, ras_n_c, cas_n_c, we_n_c, dqm_c, dq_o_c, dq_oe_c) begin
		if (t > 2 && $time - t_edge < t_ih) $fatal(1, "sdram: tIH violated at %0t (%0d ps after the edge)", $time, $time - t_edge);
		t_chg = $time;
	end

	wire [2:0] cmd = cs_n_c ? 3'b111 : {ras_n_c, cas_n_c, we_n_c};

	always @(posedge ck) begin
		t = t + 1;
		t_edge = $time;
		if (t > 2 && $time - t_chg < t_is) $fatal(1, "sdram: tIS violated at %0t (%0d ps before the edge)", $time, $time - t_chg);
		// auto-precharges that start at this edge
		for (int i = 0; i < 4; i++)
			if (ap[i] && ((ap_edge[i] >= 0 && t >= ap_edge[i]) || (ap_edge[i] < 0 && $time >= ap_time[i]))) begin
				ap[i] = 0; open_b[i] = 1'b0;
				t_pre[i] = (ap_edge[i] >= 0) ? $time : ap_time[i];
			end
		// read data first: launch the beat sampled at the next edge
		driving = 0;
		if (rel) begin dq_chip <= #(t_oh) ~dq_chip; rel = 0; end
		if (rd_left > 0) begin
			if (rd_wait > 0) rd_wait = rd_wait - 1;
			if (rd_wait == 0) begin
				dq_chip <= #(t_oh) ~mem[rd_word];
				dq_chip <= #(t_ac) mem[rd_word];
				driving = 1;
				rd_word = (rd_word & ~24'(bl - 1)) | ((rd_word + 24'd1) & 24'(bl - 1));
				rd_left = rd_left - 1;
				if (rd_left == 0) rel = 1;
			end
		end
		if (dq_oe_c && (driving || rel)) $fatal(1, "sdram: DQ contention");
		if (mode_ok && $time - t_last_ref > REF_MAX) $fatal(1, "sdram: refresh overdue (%0d ps)", $time - t_last_ref);
		unique case (cmd)
			3'b111: ;
			3'b000: begin   // load mode
				if (open_b != 4'd0) $fatal(1, "sdram: MRS with open bank");
				cl = int'(a_c[6:4]); bl = 1 << a_c[2:0];
				if (!a_c[9]) $fatal(1, "sdram: expected single-location writes");
				mode_ok = 1; t_last_ref = $time;
				t_ac = (cl == 2) ? 6000 : 5400;   // tAC of the -7 part at CL2 / CL3
				$display("sdram: mode CL%0d BL%0d", cl, bl);
			end
			3'b001: begin   // refresh
				if (open_b != 4'd0) $fatal(1, "sdram: REF with open bank at %0t", $time);
				for (int i = 0; i < 4; i++) if ($time - t_pre[i] < T_RP) $fatal(1, "sdram: REF inside tRP at %0t", $time);
				if ($time - t_ref < T_RFC) $fatal(1, "sdram: REF inside tRFC");
				if (mode_ok && n_ref > 2 && $time - t_last_ref > max_ref) max_ref = $time - t_last_ref;
				t_ref = $time; t_last_ref = $time; n_ref = n_ref + 1;
			end
			3'b010: begin   // precharge
				for (int i = 0; i < 4; i++) if (ap[i] && (a_c[10] || ba_c == 2'(i))) $fatal(1, "sdram: PRECHARGE during auto-precharge");
				if (a_c[10]) begin open_b = 4'd0; for (int i = 0; i < 4; i++) t_pre[i] = $time; end
				else begin open_b[ba_c] = 1'b0; t_pre[ba_c] = $time; end
			end
			3'b011: begin   // active
				if (!mode_ok) $fatal(1, "sdram: ACT before MRS");
				if (open_b[ba_c]) $fatal(1, "sdram: ACT on open bank %0d at %0t", ba_c, $time);
				if ($time - t_pre[ba_c] < T_RP) $fatal(1, "sdram: ACT inside tRP at %0t (%0d ps)", $time, $time - t_pre[ba_c]);
				if ($time - t_act[ba_c] < T_RC) $fatal(1, "sdram: ACT inside tRC");
				if ($time - t_ref < T_RFC) $fatal(1, "sdram: ACT inside tRFC at %0t", $time);
				open_b[ba_c] = 1'b1; row[ba_c] = a_c; t_act[ba_c] = $time; t_actn[ba_c] = t;
			end
			3'b101, 3'b100: begin   // read, write
				if (!open_b[ba_c]) $fatal(1, "sdram: column command on closed bank %0d", ba_c);
				if (ap[ba_c]) $fatal(1, "sdram: column command during auto-precharge");
				if (t - t_actn[ba_c] < T_RCD) $fatal(1, "sdram: tRCD");
				if (rd_left > 0) $fatal(1, "sdram: command during a read burst");
				if (cmd == 3'b101) begin
					if (a_c[9]) $fatal(1, "sdram: column bit 9 outside the model");
					rd_word = {ba_c, row[ba_c], a_c[8:0]};
					rd_left = bl; rd_wait = cl - 1; rd_bank = ba_c; rd_ap = a_c[10];
					if (a_c[10]) begin ap[ba_c] = 1; ap_edge[ba_c] = t + longint'(bl); end
					n_read = n_read + 1;
				end else begin
					if (!dq_oe_c) $fatal(1, "sdram: WRITE without data");
					if (!dqm_c[0]) mem[{ba_c, row[ba_c], a_c[8:0]}][7:0] = dq_o_c[7:0];
					if (!dqm_c[1]) mem[{ba_c, row[ba_c], a_c[8:0]}][15:8] = dq_o_c[15:8];
					n_write = n_write + 1;
					if (a_c[10]) begin
						ap[ba_c] = 1; ap_edge[ba_c] = -1;
						ap_time[ba_c] = ($time + T_WR > t_act[ba_c] + T_RAS) ? $time + T_WR : t_act[ba_c] + T_RAS;
					end
				end
			end
			default: $fatal(1, "sdram: unsupported command %b", cmd);
		endcase
	end
	final $display("sdram: longest refresh interval %0d ns", max_ref / 1000);
endmodule

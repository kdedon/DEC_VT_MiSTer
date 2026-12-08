// ER5911 serial EEPROM, 128 x 8 (ORG low), on the DUART output port.
//
// CS rising starts a command; DI is shifted on SK rising.  After 13 clocks
// the low 12 bits are decoded: start(1), opcode(4), address(7):
//   1000 READ    a dummy 0, then 8 data bits MSB first on SK falling, then
//                the next address
//   x100 WRITE   8 data bits, then the cell is programmed
//   0011 EWEN, 0010 EWDS, 0001 ERAL (all 0xFF)
// CS low returns to idle.  Programming takes BUSY_CLKS clocks of real time;
// RDY is low meanwhile, whatever CS does (the firmware waits for RDY to fall
// with CS high, drops CS, and polls RDY before the next command).
//
// Port B gives the host (save file) access to the array.
`default_nettype none

module er5911 #(
	parameter int BUSY_CLKS = 346667      // 4 ms at 86.67 MHz
) (
	input  logic       clk,
	input  logic       rst_n,
	input  logic       cs,
	input  logic       sk,
	input  logic       di,
	output logic       dout,
	output logic       rdy,
	output logic       wrote,         // pulse: a cell (or all) programmed

	input  logic [6:0] h_addr,
	input  logic       h_we,
	input  logic [7:0] h_wdata,
	output logic [7:0] h_rdata
);

	(* ramstyle = "no_rw_check" *) logic [7:0] mem [128];
	logic       a_we;
	logic [6:0] a_addr;
	logic [7:0] a_wdata, a_q;

	always_ff @(posedge clk) begin
		if (a_we) mem[a_addr] <= a_wdata;
		a_q <= mem[a_addr];
	end
	always_ff @(posedge clk) begin
		if (h_we) mem[h_addr] <= h_wdata;
		h_rdata <= mem[h_addr];
	end

	typedef enum logic [2:0] {StIdle, StCmd, StRead, StWrite, StBusy, StEral} st_e;
	st_e st;
	logic        cs_q, sk_q;
	logic [10:0] sh;
	logic [3:0]  nbit;
	logic [6:0]  addr;
	logic [6:0]  data;
	logic        wen;
	logic [18:0] busy_cnt;
	logic        busy;

	wire sk_rise = cs && sk && !sk_q;
	wire sk_fall = cs && !sk && sk_q;

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			cs_q <= 1'b0; sk_q <= 1'b0;
		end else begin
			cs_q <= cs; sk_q <= sk;
		end
	end

	// programming timer, independent of CS
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			busy <= 1'b0; busy_cnt <= 19'd0;
		end else if (wrote) begin
			busy <= 1'b1; busy_cnt <= 19'(BUSY_CLKS);
		end else if (busy) begin
			busy_cnt <= busy_cnt - 19'd1;
			if (busy_cnt == 19'd1) busy <= 1'b0;
		end
	end
	assign rdy = !busy;

	logic [7:0] eral_n;
	always_ff @(posedge clk) begin
		if (!rst_n) begin
			st <= StIdle; sh <= 11'd0; nbit <= 4'd0; addr <= 7'd0; data <= 7'd0; wen <= 1'b0; dout <= 1'b0;
			eral_n <= 8'd0;
		end else if (st == StEral) begin
			// clears the array one cell per clock, then reports
			eral_n <= eral_n + 8'd1;
			if (eral_n == 8'd127) st <= StBusy;
		end else if (!cs) begin
			st <= StIdle;
			dout <= 1'b0;
		end else begin
			if (cs && !cs_q) begin
				st <= StCmd; nbit <= 4'd0; sh <= 11'd0; dout <= 1'b0;
			end else if (sk_rise) begin
				unique case (st)
					StCmd: begin
						sh <= {sh[9:0], di};
						nbit <= nbit + 4'd1;
						if (nbit == 4'd12) begin
							// decode {sh[10:0], di}: start = bit 11, op = 10:7, addr = 6:0
							if (!sh[10]) st <= StIdle;
							else begin
								addr <= {sh[5:0], di};
								unique casez (sh[9:6])
									4'b1000: begin st <= StRead; nbit <= 4'd0; end
									4'b?100: begin st <= wen ? StWrite : StIdle; nbit <= 4'd0; end
									4'b0011: begin wen <= 1'b1; st <= StIdle; end
									4'b0010: begin wen <= 1'b0; st <= StIdle; end
									4'b0001: begin
										if (wen) begin st <= StEral; eral_n <= 8'd0; end
										else st <= StIdle;
									end
									default: st <= StIdle;
								endcase
							end
						end
					end
					StWrite: begin
						data <= {data[5:0], di};
						nbit <= nbit + 4'd1;
						if (nbit == 4'd7) st <= StBusy;
					end
					default: ;
				endcase
			end else if (sk_fall && st == StRead) begin
				// bit 0: dummy zero; 1..8: data MSB first; then next address
				if (nbit == 4'd0) dout <= 1'b0;
				else dout <= a_q[3'(4'd8 - nbit)];
				if (nbit == 4'd8) begin
					nbit <= 4'd0;
					addr <= addr + 7'd1;
				end else begin
					nbit <= nbit + 4'd1;
				end
			end
		end
	end

	always_comb begin
		a_we = 1'b0; a_addr = addr; a_wdata = 8'hFF;
		if (st == StEral) begin
			a_we = 1'b1; a_addr = eral_n[6:0];
		end else if (st == StWrite && sk_rise && nbit == 4'd7) begin
			a_we = 1'b1; a_wdata = {data[6:0], di};
		end
	end
	assign wrote = (st == StWrite && sk_rise && nbit == 4'd7) || (st == StEral && eral_n == 8'd127);

endmodule

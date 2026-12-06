// 24C16 serial EEPROM (2 KB, I2C slave A0-AF): device byte bits 3:1 are
// address bits 10:8.  Byte and 16-byte page writes, current, random and
// sequential reads.  No write-cycle busy time.  The host port reads and
// writes the array for NVR load and save.
//
// scl and sda are the master's lines (open drain, 1 = released); sda_oe
// pulls the bus low.  Both are driven from clk, so no synchronizer.
`default_nettype none

module i2c_24c16 (
	input  logic        clk,
	input  logic        rst_n,
	input  logic        scl,
	input  logic        sda,
	output logic        sda_oe,
	output logic        wrote,      // pulse: a byte was written by the bus

	input  logic [10:0] h_addr,
	input  logic        h_we,
	input  logic [7:0]  h_wdata,
	output logic [7:0]  h_rdata
);
	(* ramstyle = "M10K" *) logic [7:0] mem [2048];
	// A new part reads 0xFF everywhere (until an image is loaded)
	initial for (int i = 0; i < 2048; i++) mem[i] = 8'hFF;

	typedef enum logic [2:0] {SIdle, SDev, SWa, SWr, SRd} st_e;
	st_e        st;
	logic       scl_q, sda_q, ack_ph, mack;
	logic [3:0] cnt;
	logic [7:0] sh, rbyte, q;
	logic [2:0] hi;
	logic [10:0] cur;
	logic       we;
	logic [10:0] wa;

	wire start = scl && scl_q && sda_q && !sda;
	wire stop  = scl && scl_q && !sda_q && sda;
	wire rise  = scl && !scl_q;
	wire fall  = !scl && scl_q;

	// True dual-port M10K, one address per port.  Port A writes the bus byte
	// at wa, otherwise reads cur; q is sampled only in SRd, where no write
	// occurs, and cur settles at least one SCL bit before q is used.
	wire [10:0] a_addr = we ? wa : cur;
	always_ff @(posedge clk) begin
		if (we) begin
			mem[a_addr] <= sh;
			q <= sh;
		end else q <= mem[a_addr];
	end
	always_ff @(posedge clk) begin
		if (h_we) begin
			mem[h_addr] <= h_wdata;
			h_rdata <= h_wdata;
		end else h_rdata <= mem[h_addr];
	end

	always_ff @(posedge clk) begin
		we <= 1'b0;
		if (!rst_n) begin
			st <= SIdle; scl_q <= 1'b1; sda_q <= 1'b1; sda_oe <= 1'b0; ack_ph <= 1'b0;
			mack <= 1'b0; cnt <= 4'd0; sh <= 8'h00; rbyte <= 8'hFF; hi <= 3'd0; cur <= 11'd0;
			wa <= 11'd0;
		end else begin
			scl_q <= scl;
			sda_q <= sda;
			if (start) begin
				st <= SDev; cnt <= 4'd0; ack_ph <= 1'b0; sda_oe <= 1'b0;
			end else if (stop) begin
				st <= SIdle; sda_oe <= 1'b0; ack_ph <= 1'b0;
			end else if (st == SRd) begin
				if (rise && ack_ph && cnt == 4'd8) mack <= !sda;
				if (fall) begin
					if (ack_ph && cnt == 4'd8 && !mack) begin
						st <= SIdle; sda_oe <= 1'b0;
					end else if (ack_ph) begin
						rbyte <= q; sda_oe <= !q[7]; cur <= cur + 11'd1; cnt <= 4'd1; ack_ph <= 1'b0;
					end else if (cnt == 4'd8) begin
						sda_oe <= 1'b0; ack_ph <= 1'b1;
					end else begin
						sda_oe <= !rbyte[3'd7 - cnt[2:0]]; cnt <= cnt + 4'd1;
					end
				end
			end else if (st != SIdle) begin
				if (rise && !ack_ph && cnt != 4'd8) begin
					sh <= {sh[6:0], sda}; cnt <= cnt + 4'd1;
				end
				if (fall && ack_ph) begin
					sda_oe <= 1'b0; ack_ph <= 1'b0; cnt <= 4'd0;
				end else if (fall && cnt == 4'd8) begin
					ack_ph <= 1'b1; sda_oe <= 1'b1;
					case (st)
						SDev:
							if (sh[7:4] == 4'hA) begin
								hi <= sh[3:1];
								if (sh[0]) begin
									st <= SRd; cur <= {sh[3:1], cur[7:0]}; cnt <= 4'd0;
								end else st <= SWa;
							end else begin
								st <= SIdle; ack_ph <= 1'b0; sda_oe <= 1'b0;
							end
						SWa: begin cur <= {hi, sh}; st <= SWr; end
						SWr: begin
							we <= 1'b1; wa <= cur;
							cur <= {cur[10:4], cur[3:0] + 4'd1};
						end
						default: ;
					endcase
				end
			end
		end
	end
	assign wrote = we;
endmodule

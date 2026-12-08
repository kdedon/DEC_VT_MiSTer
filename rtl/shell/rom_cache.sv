// Direct-mapped read-only line cache between a CPU code bus and a line
// memory (SDRAM): 16-byte lines, 2^IW lines, data RAM 16 bits wide.
//
// CPU side, req/ack: c_addr is held with c_req until c_ack (one cycle),
// c_data is valid with c_ack and holds until the next ack.  A hit is acked
// in 3 clocks (RAM read, tag compare, ack).  A miss requests the line
// (m_req held until m_ack), writes the eight returned words (m_rvalid,
// beat 0 first), writes the tag, then looks up again.
//
// Reset clears every tag (2^IW clocks).  The clear runs while rst_n is low;
// requests wait until one whole pass has been made since reset began.
`default_nettype none

module rom_cache #(
	parameter int AW = 19,   // byte address width
	parameter int IW = 8     // index bits (lines = 2^IW)
) (
	input  logic          clk,
	input  logic          rst_n,

	input  logic          c_req,
	input  logic [AW-1:0] c_addr,
	output logic          c_ack,
	output logic [7:0]    c_data,

	output logic          m_req,
	output logic [AW-5:0] m_addr,     // line address
	input  logic          m_ack,
	input  logic          m_rvalid,
	input  logic [15:0]   m_rdata,

	output logic          dbg_hit,    // pulse per lookup that hit
	output logic          dbg_miss    // pulse per line fill started
);
	localparam int TW = AW - 4 - IW;   // tag bits

	typedef enum logic [2:0] {StClear, StIdle, StLook, StAck, StFill} st_e;
	st_e st;

	logic [AW-1:0] a_q;     // address being looked up / filled
	logic [IW-1:0] clr_idx;
	logic          clr_done;   // a whole clear pass since reset began
	logic [2:0]    beat;

	wire [IW-1:0] a_idx = a_q[IW+3:4];
	wire [TW-1:0] a_tag = a_q[AW-1:IW+4];

	// data RAM: write from the fill, read for the CPU
	(* ramstyle = "M10K, no_rw_check" *) logic [15:0] dmem [2**(IW+3)];
	logic [15:0] d_q;
	wire         d_we = st == StFill && m_rvalid && !m_req;
	always_ff @(posedge clk) begin
		if (d_we) dmem[{a_idx, beat}] <= m_rdata;
		d_q <= dmem[c_addr[IW+3:1]];
	end

	// tag RAM: {valid, tag}
	(* ramstyle = "no_rw_check" *) logic [TW:0] tmem [2**IW];
	logic [TW:0]   t_q;
	logic          t_we;
	logic [IW-1:0] t_waddr;
	logic [TW:0]   t_wdata;
	always_comb begin
		t_we = 1'b0; t_waddr = a_idx; t_wdata = {1'b1, a_tag};
		if (st == StClear) begin t_we = 1'b1; t_waddr = clr_idx; t_wdata = '0; end
		else if (d_we && beat == 3'd7) t_we = 1'b1;
	end
	always_ff @(posedge clk) begin
		if (t_we) tmem[t_waddr] <= t_wdata;
		t_q <= tmem[c_addr[IW+3:4]];
	end

	wire hit = t_q == {1'b1, a_tag};

	always_ff @(posedge clk) begin
		if (!rst_n) begin
			st <= StClear; c_ack <= 1'b0; m_req <= 1'b0; beat <= 3'd0;
		end else begin
			c_ack <= 1'b0;
			unique case (st)
				StClear: if (&clr_idx || clr_done) st <= StIdle;
				StIdle: if (c_req) st <= StLook;
				StLook: begin
					if (hit) begin
						c_ack <= 1'b1;
						st <= StAck;
					end else begin
						m_req <= 1'b1;
						beat <= 3'd0;
						st <= StFill;
					end
				end
				StAck: st <= StIdle;
				StFill: begin
					if (m_ack) m_req <= 1'b0;
					if (d_we) begin
						beat <= beat + 3'd1;
						if (beat == 3'd7) st <= StIdle;
					end
				end
				default: st <= StIdle;
			endcase
		end
	end

	// the clear index runs through reset so a held reset ends with a clean pass
	always_ff @(posedge clk) begin
		if (st == StClear) clr_idx <= clr_idx + 1'b1;
		else clr_idx <= '0;
		if (st != StClear) clr_done <= 1'b0;
		else if (&clr_idx) clr_done <= 1'b1;
	end

	always_ff @(posedge clk) begin
		if (st == StIdle && c_req) a_q <= c_addr;
		if (st == StLook && hit) c_data <= a_q[0] ? d_q[15:8] : d_q[7:0];
	end

	assign m_addr = a_q[AW-1:4];
	assign dbg_hit = st == StLook && hit;
	assign dbg_miss = st == StLook && !hit;

	logic unused;
	assign unused = ^a_q[3:1];
endmodule

// Adder line walker: one Bresenham axis pair (fast or slow vector) over the
// linear bitmap address (pix = y * 1024 + x, 8192 rows).  A step moves one
// unit along the major axis (Y when |dx| = |dy|) and the minor axis when the
// error term goes positive; the walker is done after |major| steps, then
// returns to its start (x = y = 0, pix = start).  The error term is kept
// across lines.  A null vector is done at once.  zero clears x and y; reload
// sets pix and the start address.  GPL-3.0-or-later.
`default_nettype none

module vt340_walk (
	input  logic               clk,
	input  logic               init,      // load dx_i, dy_i, err_i (alt: the _a set), pix_i
	input  logic               alt,
	input  logic signed [15:0] dx_i,
	input  logic signed [15:0] dy_i,
	input  logic signed [15:0] err_i,     // added to the initial error
	input  logic signed [15:0] dx_a,
	input  logic signed [15:0] dy_a,
	input  logic signed [15:0] err_a,
	input  logic [22:0]        pix_i,
	input  logic               step,
	input  logic [3:0]         n,         // steps at once (horizontal vectors only)
	input  logic [3:0]         nt,        // n for fin (equal to n on a step)
	input  logic               zero,      // x <= 0, y <= 0
	input  logic               reload,    // pix, start <= rpix
	input  logic [22:0]        rpix,
	output logic signed [15:0] x,         // offset from the start
	output logic signed [15:0] y,
	output logic [22:0]        pix,
	output logic [22:0]        pix_n,     // pix after a step now
	output logic               fin,       // a step now ends the vector
	output logic               hz,        // horizontal: dy = 0, dx != 0
	output logic               xneg,      // dx < 0
	output logic [15:0]        xrem       // horizontal steps left to the end
);
	typedef struct packed {
		logic               xm;          // |dx| > |dy|
		logic               nul, hz, vt, sx, sy;   // dx = dy = 0, dy = 0 only, dx = 0, signs
		logic [15:0]        maj;         // major axis length
		logic signed [17:0] amin, kd;    // 2 |minor|, 2 |minor| - 2 |major|
		logic signed [17:0] err;         // error term (stepped)
	} vset_t;

	// vector set-up for both input sets, selected at init (alt may come late)
	function automatic vset_t vsetup(input logic signed [15:0] vx, input logic signed [15:0] vy,
		input logic signed [15:0] ve);
		logic signed [15:0] mx, my;
		logic signed [17:0] e, nd;
		vset_t v;
		mx = (vx < 0) ? -vx : vx;
		my = (vy < 0) ? -vy : vy;
		// both differences and both error terms in parallel; the compare only selects
		e  = 18'(my) - 18'(mx);
		nd = 18'(mx) - 18'(my);
		v.xm = e[17];                    // mx > my
		v.nul = vx == 16'sd0 && vy == 16'sd0;
		v.hz = vy == 16'sd0 && vx != 16'sd0;
		v.vt = vx == 16'sd0;
		v.sx = vx < 0;
		v.sy = vy < 0;
		v.maj = v.xm ? mx : my;
		v.amin = (v.xm ? 18'(my) : 18'(mx)) <<< 1;
		v.kd = v.xm ? e <<< 1 : nd <<< 1;   // 2 |minor| - 2 |major|
		v.err = v.xm ? 18'(ve) - 18'(mx) : 18'(ve) - 18'(my);
		return v;
	endfunction
	vset_t vs_i, vs_a, vs;
	assign vs_i = vsetup(dx_i, dy_i, err_i);
	assign vs_a = vsetup(dx_a, dy_a, err_a);
	assign vs   = alt ? vs_a : vs_i;

	// Justification: (reg-a) vector constants and error, position, major steps left, start address
	vset_t              v;
	logic signed [17:0] err_n;
	logic [15:0]        r;           // major steps left to the end
	logic               fs;          // fin with the step count n
	logic signed [15:0] x_n, y_n;
	logic [22:0]        spix;

	assign hz = v.hz;
	assign xneg = v.sx;
	assign xrem = r;
	wire [22:0] pxd = v.sx ? 23'h7FFFFF : 23'd1;
	wire [22:0] pyd = v.sy ? 23'h7FFC00 : 23'd1024;
	wire signed [15:0] xd = v.sx ? -16'sd1 : 16'sd1;
	wire signed [15:0] yd = v.sy ? -16'sd1 : 16'sd1;
	wire diag = !v.vt && !v.hz;

	// the end test counts major steps (independent of the error term); the minor step and
	// the next error come from one add each, both next addresses are formed in parallel
	always_comb begin
		logic signed [17:0] e1;
		logic               mn;
		logic [22:0]        dp;
		logic signed [15:0] x1, y1;
		e1 = v.err + v.amin;
		mn = diag && !e1[17] && e1 != 18'sd0;
		if (v.vt) dp = pyd;
		else if (v.hz) dp = v.sx ? -(23'(n)) : 23'(n);
		else dp = v.xm ? pxd : pyd;
		x1 = x; y1 = y;
		if (v.hz) x1 = v.sx ? x - 16'(n) : x + 16'(n);
		else if (!v.vt && (v.xm || mn)) x1 = x + xd;
		if (v.vt || (diag && (!v.xm || mn))) y1 = y + yd;
		fs = v.nul || r == (v.hz ? 16'(n) : 16'd1);
		fin = v.nul || r == (v.hz ? 16'(nt) : 16'd1);
		err_n = !diag ? v.err : mn ? v.err + v.kd : e1;
		if (fs) begin x_n = 16'sd0; y_n = 16'sd0; pix_n = spix; end
		else begin x_n = x1; y_n = y1; pix_n = mn ? pix + (pxd + pyd) : pix + dp; end
	end

	always_ff @(posedge clk) begin
		if (init) begin
			v <= vs; r <= vs.maj; x <= 16'sd0; y <= 16'sd0;
			pix <= pix_i; spix <= pix_i;
		end else begin
			if (step) begin
				x <= x_n; y <= y_n; v.err <= err_n; pix <= pix_n;
				r <= fs ? v.maj : r - (v.hz ? 16'(n) : 16'd1);
			end
			if (zero) begin x <= 16'sd0; y <= 16'sd0; r <= v.maj; end
			if (reload) begin pix <= rpix; spix <= rpix; end
		end
	end
endmodule

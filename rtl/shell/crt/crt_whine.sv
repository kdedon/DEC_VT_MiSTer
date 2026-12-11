// VT320 flyback whine: a sine at the line rate, its phase taken from the
// dot position in the line, so it follows the raster exactly.
//  - level: off, low, medium, high = off, -36, -27, -18 dBFS peak
//  - wobble: the level drifts at random by about +-1 dB, new target every
//    ~0.1 s, smoothed (time constant ~50 ms); it also fades in after reset
//  - ticks: rare 6-10 kHz noise bursts, about 4 ms, ~18 dB under the
//    whine: about one per 25 s for 2 minutes after reset, then one per
//    ~25 minutes
// snd is 0 while off or not enabled.
`default_nettype none

module crt_whine #(
	parameter int SLOW_W = 16          // slow tick = 2^SLOW_W clocks (0.76 ms at 86.67 MHz)
) (
	input  wire               clk,
	input  wire               rst_n,   // terminal reset: restarts the warm-up
	input  wire               en,      // the VT320 runs
	input  wire        [1:0]  level,   // off, low, medium, high
	input  wire               ce,      // dot clock
	input  wire               hs,
	output logic signed [15:0] snd
);
	localparam int HTOT = 1395;        // dots per line
	localparam int WARM = 158730;      // slow ticks in 2 minutes

	wire on = en && level != 2'd0;

	// ---- phase: idx = floor(dot * 1024 / HTOT), restarted at hsync
	// Justification: (reg-a) phase index, its remainder, hs edge
	logic [9:0]  idx;
	logic [10:0] rem;
	logic        hs_q;
	wire  [11:0] rem_n = {1'b0, rem} + 12'd1024;
	always_ff @(posedge clk) if (ce) begin
		hs_q <= hs;
		if (hs && !hs_q) begin
			idx <= 10'd0;
			rem <= 11'd0;
		end else if (rem_n >= 12'(HTOT)) begin
			idx <= idx + 10'd1;
			rem <= 11'(rem_n - 12'(HTOT));
		end else
			rem <= rem_n[10:0];
	end

	// ---- random source
	// Justification: (reg-a) LFSR state; XNOR feedback, so state 0 runs
	logic [31:0] lfsr;
	always_ff @(posedge clk)
		lfsr <= {lfsr[30:0], ~(lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0])};

	// ---- slow tick, time since reset
	// Justification: (reg-a) slow divider; warm-up count
	logic [SLOW_W-1:0] sdiv;
	logic [17:0]       age;
	wire slow = &sdiv;
	always_ff @(posedge clk) begin
		sdiv <= sdiv + 1'b1;
		if (!rst_n || !en) age <= 18'd0;
		else if (slow && age != 18'(WARM)) age <= age + 18'd1;
	end

	// ---- level with wobble.  base: 4096 (high), 1536 (mid), 512 (low);
	// target = base * (1 + u / 4096), u random in -512..511
	logic signed [9:0]  u;
	logic signed [14:0] base, wob, tgt;
	wire  signed [14:0] uw = 15'(u);
	always_comb begin
		unique case (level)
			2'd3:    begin base = 15'sd4096; wob = uw; end
			2'd2:    begin base = 15'sd1536; wob = (uw >>> 2) + (uw >>> 3); end
			2'd1:    begin base = 15'sd512;  wob = uw >>> 3; end
			default: begin base = 15'sd0;    wob = 15'sd0; end
		endcase
		tgt = (on && rst_n) ? base + wob : 15'sd0;
	end
	// gain in 1/64 steps: g += (tgt - g) / 64 per slow tick
	// Justification: (reg-a) wobble target and its interval; smoothed gain
	logic [6:0]         wcnt;
	logic signed [20:0] g;
	wire  signed [20:0] g_d = {tgt, 6'd0} - g;
	always_ff @(posedge clk) begin
		if (!on) begin
			g <= 21'sd0;
		end else if (slow) begin
			g <= g + (g_d >>> 6);
			wcnt <= wcnt + 7'd1;
			if (wcnt == 7'd0) u <= $signed(lfsr[9:0]);
		end
	end

	// ---- tick trigger: 1 in 2^15 slow ticks while warm, then 1 in 2^21
	// Justification: (reg-a) burst running, its envelope step and position
	logic       burst;
	logic [3:0] sh;
	logic [6:0] bpos;
	wire warm = age != 18'(WARM);
	wire fire = slow && (warm ? lfsr[30:16] == 15'd0 : lfsr[31:11] == 21'd0);

	// ---- 192 kHz rate for the tick resonator
	// Justification: (reg-a) divider
	logic [8:0] rdiv;
	wire rce = rdiv == 9'd450;
	always_ff @(posedge clk) rdiv <= rce ? 9'd0 : rdiv + 9'd1;

	// burst: noise halved every 0.5 ms, 4 ms long
	always_ff @(posedge clk) begin
		if (!on) begin
			burst <= 1'b0;
		end else if (fire && !burst) begin
			burst <= 1'b1;
			sh    <= 4'd0;
			bpos  <= 7'd0;
		end else if (rce && burst) begin
			bpos <= (bpos == 7'd95) ? 7'd0 : bpos + 7'd1;
			if (bpos == 7'd95) begin
				sh <= sh + 4'd1;
				if (sh == 4'd7) burst <= 1'b0;
			end
		end
	end
	// two-pole resonator near 7.6 kHz, bandwidth ~4 kHz:
	// y = 1.8125 y1 - 0.875 y2 + x
	// Justification: (reg-a) resonator state
	logic signed [19:0] y1, y2;
	wire  signed [19:0] nz = 20'($signed(lfsr[27:16]));
	wire  signed [19:0] x  = burst ? nz >>> sh : 20'sd0;
	wire  signed [19:0] yn = (y1 <<< 1) - (y1 >>> 3) - (y1 >>> 4) - y2 + (y2 >>> 3) + x;
	always_ff @(posedge clk) begin
		if (!on) begin
			y1 <= 20'sd0;
			y2 <= 20'sd0;
		end else if (rce) begin
			y1 <= yn;
			y2 <= y1;
		end
	end
	// tick level: 3/64 y at high, scaled like base
	logic signed [15:0] tk;
	always_comb begin
		unique case (level)
			2'd3:    tk = 16'(y1 >>> 4) - 16'(y1 >>> 6);
			2'd2:    tk = 16'(y1 >>> 6) + 16'(y1 >>> 9);
			2'd1:    tk = 16'(y1 >>> 8) + 16'(y1 >>> 9);
			default: tk = 16'sd0;
		endcase
	end

	// ---- quarter-wave sine: sin((k + 1/2) pi / 512) * 4095
	// Justification: (reg-a) slot counter, table output, product, sign
	logic [3:0]  slot;
	logic [7:0]  qa;
	logic [11:0] sq;
	logic        neg, neg_q;
	always_ff @(posedge clk) begin
		slot <= slot + 4'd1;
		if (slot == 4'd0) begin
			qa  <= idx[8] ? ~idx[7:0] : idx[7:0];
			neg <= idx[9];
		end
	end
	always_ff @(posedge clk) begin
		case (qa)
			8'd0: sq <= 12'd13; 8'd1: sq <= 12'd38; 8'd2: sq <= 12'd63; 8'd3: sq <= 12'd88; 8'd4: sq <= 12'd113; 8'd5: sq <= 12'd138; 8'd6: sq <= 12'd163; 8'd7: sq <= 12'd188;
			8'd8: sq <= 12'd213; 8'd9: sq <= 12'd239; 8'd10: sq <= 12'd264; 8'd11: sq <= 12'd289; 8'd12: sq <= 12'd314; 8'd13: sq <= 12'd339; 8'd14: sq <= 12'd364; 8'd15: sq <= 12'd389;
			8'd16: sq <= 12'd414; 8'd17: sq <= 12'd439; 8'd18: sq <= 12'd464; 8'd19: sq <= 12'd489; 8'd20: sq <= 12'd514; 8'd21: sq <= 12'd539; 8'd22: sq <= 12'd564; 8'd23: sq <= 12'd588;
			8'd24: sq <= 12'd613; 8'd25: sq <= 12'd638; 8'd26: sq <= 12'd663; 8'd27: sq <= 12'd688; 8'd28: sq <= 12'd712; 8'd29: sq <= 12'd737; 8'd30: sq <= 12'd762; 8'd31: sq <= 12'd787;
			8'd32: sq <= 12'd811; 8'd33: sq <= 12'd836; 8'd34: sq <= 12'd860; 8'd35: sq <= 12'd885; 8'd36: sq <= 12'd909; 8'd37: sq <= 12'd934; 8'd38: sq <= 12'd958; 8'd39: sq <= 12'd983;
			8'd40: sq <= 12'd1007; 8'd41: sq <= 12'd1032; 8'd42: sq <= 12'd1056; 8'd43: sq <= 12'd1080; 8'd44: sq <= 12'd1104; 8'd45: sq <= 12'd1128; 8'd46: sq <= 12'd1153; 8'd47: sq <= 12'd1177;
			8'd48: sq <= 12'd1201; 8'd49: sq <= 12'd1225; 8'd50: sq <= 12'd1249; 8'd51: sq <= 12'd1273; 8'd52: sq <= 12'd1296; 8'd53: sq <= 12'd1320; 8'd54: sq <= 12'd1344; 8'd55: sq <= 12'd1368;
			8'd56: sq <= 12'd1391; 8'd57: sq <= 12'd1415; 8'd58: sq <= 12'd1439; 8'd59: sq <= 12'd1462; 8'd60: sq <= 12'd1485; 8'd61: sq <= 12'd1509; 8'd62: sq <= 12'd1532; 8'd63: sq <= 12'd1555;
			8'd64: sq <= 12'd1579; 8'd65: sq <= 12'd1602; 8'd66: sq <= 12'd1625; 8'd67: sq <= 12'd1648; 8'd68: sq <= 12'd1671; 8'd69: sq <= 12'd1694; 8'd70: sq <= 12'd1717; 8'd71: sq <= 12'd1739;
			8'd72: sq <= 12'd1762; 8'd73: sq <= 12'd1785; 8'd74: sq <= 12'd1807; 8'd75: sq <= 12'd1830; 8'd76: sq <= 12'd1852; 8'd77: sq <= 12'd1875; 8'd78: sq <= 12'd1897; 8'd79: sq <= 12'd1919;
			8'd80: sq <= 12'd1941; 8'd81: sq <= 12'd1964; 8'd82: sq <= 12'd1986; 8'd83: sq <= 12'd2007; 8'd84: sq <= 12'd2029; 8'd85: sq <= 12'd2051; 8'd86: sq <= 12'd2073; 8'd87: sq <= 12'd2094;
			8'd88: sq <= 12'd2116; 8'd89: sq <= 12'd2137; 8'd90: sq <= 12'd2159; 8'd91: sq <= 12'd2180; 8'd92: sq <= 12'd2201; 8'd93: sq <= 12'd2223; 8'd94: sq <= 12'd2244; 8'd95: sq <= 12'd2265;
			8'd96: sq <= 12'd2285; 8'd97: sq <= 12'd2306; 8'd98: sq <= 12'd2327; 8'd99: sq <= 12'd2348; 8'd100: sq <= 12'd2368; 8'd101: sq <= 12'd2389; 8'd102: sq <= 12'd2409; 8'd103: sq <= 12'd2429;
			8'd104: sq <= 12'd2449; 8'd105: sq <= 12'd2470; 8'd106: sq <= 12'd2490; 8'd107: sq <= 12'd2509; 8'd108: sq <= 12'd2529; 8'd109: sq <= 12'd2549; 8'd110: sq <= 12'd2569; 8'd111: sq <= 12'd2588;
			8'd112: sq <= 12'd2608; 8'd113: sq <= 12'd2627; 8'd114: sq <= 12'd2646; 8'd115: sq <= 12'd2665; 8'd116: sq <= 12'd2684; 8'd117: sq <= 12'd2703; 8'd118: sq <= 12'd2722; 8'd119: sq <= 12'd2741;
			8'd120: sq <= 12'd2759; 8'd121: sq <= 12'd2778; 8'd122: sq <= 12'd2796; 8'd123: sq <= 12'd2815; 8'd124: sq <= 12'd2833; 8'd125: sq <= 12'd2851; 8'd126: sq <= 12'd2869; 8'd127: sq <= 12'd2887;
			8'd128: sq <= 12'd2904; 8'd129: sq <= 12'd2922; 8'd130: sq <= 12'd2940; 8'd131: sq <= 12'd2957; 8'd132: sq <= 12'd2974; 8'd133: sq <= 12'd2992; 8'd134: sq <= 12'd3009; 8'd135: sq <= 12'd3026;
			8'd136: sq <= 12'd3043; 8'd137: sq <= 12'd3059; 8'd138: sq <= 12'd3076; 8'd139: sq <= 12'd3093; 8'd140: sq <= 12'd3109; 8'd141: sq <= 12'd3125; 8'd142: sq <= 12'd3141; 8'd143: sq <= 12'd3157;
			8'd144: sq <= 12'd3173; 8'd145: sq <= 12'd3189; 8'd146: sq <= 12'd3205; 8'd147: sq <= 12'd3221; 8'd148: sq <= 12'd3236; 8'd149: sq <= 12'd3251; 8'd150: sq <= 12'd3267; 8'd151: sq <= 12'd3282;
			8'd152: sq <= 12'd3297; 8'd153: sq <= 12'd3311; 8'd154: sq <= 12'd3326; 8'd155: sq <= 12'd3341; 8'd156: sq <= 12'd3355; 8'd157: sq <= 12'd3370; 8'd158: sq <= 12'd3384; 8'd159: sq <= 12'd3398;
			8'd160: sq <= 12'd3412; 8'd161: sq <= 12'd3426; 8'd162: sq <= 12'd3439; 8'd163: sq <= 12'd3453; 8'd164: sq <= 12'd3466; 8'd165: sq <= 12'd3480; 8'd166: sq <= 12'd3493; 8'd167: sq <= 12'd3506;
			8'd168: sq <= 12'd3519; 8'd169: sq <= 12'd3532; 8'd170: sq <= 12'd3544; 8'd171: sq <= 12'd3557; 8'd172: sq <= 12'd3569; 8'd173: sq <= 12'd3581; 8'd174: sq <= 12'd3594; 8'd175: sq <= 12'd3606;
			8'd176: sq <= 12'd3617; 8'd177: sq <= 12'd3629; 8'd178: sq <= 12'd3641; 8'd179: sq <= 12'd3652; 8'd180: sq <= 12'd3663; 8'd181: sq <= 12'd3675; 8'd182: sq <= 12'd3686; 8'd183: sq <= 12'd3696;
			8'd184: sq <= 12'd3707; 8'd185: sq <= 12'd3718; 8'd186: sq <= 12'd3728; 8'd187: sq <= 12'd3739; 8'd188: sq <= 12'd3749; 8'd189: sq <= 12'd3759; 8'd190: sq <= 12'd3769; 8'd191: sq <= 12'd3778;
			8'd192: sq <= 12'd3788; 8'd193: sq <= 12'd3798; 8'd194: sq <= 12'd3807; 8'd195: sq <= 12'd3816; 8'd196: sq <= 12'd3825; 8'd197: sq <= 12'd3834; 8'd198: sq <= 12'd3843; 8'd199: sq <= 12'd3851;
			8'd200: sq <= 12'd3860; 8'd201: sq <= 12'd3868; 8'd202: sq <= 12'd3876; 8'd203: sq <= 12'd3884; 8'd204: sq <= 12'd3892; 8'd205: sq <= 12'd3900; 8'd206: sq <= 12'd3908; 8'd207: sq <= 12'd3915;
			8'd208: sq <= 12'd3922; 8'd209: sq <= 12'd3929; 8'd210: sq <= 12'd3936; 8'd211: sq <= 12'd3943; 8'd212: sq <= 12'd3950; 8'd213: sq <= 12'd3957; 8'd214: sq <= 12'd3963; 8'd215: sq <= 12'd3969;
			8'd216: sq <= 12'd3975; 8'd217: sq <= 12'd3981; 8'd218: sq <= 12'd3987; 8'd219: sq <= 12'd3993; 8'd220: sq <= 12'd3998; 8'd221: sq <= 12'd4004; 8'd222: sq <= 12'd4009; 8'd223: sq <= 12'd4014;
			8'd224: sq <= 12'd4019; 8'd225: sq <= 12'd4023; 8'd226: sq <= 12'd4028; 8'd227: sq <= 12'd4033; 8'd228: sq <= 12'd4037; 8'd229: sq <= 12'd4041; 8'd230: sq <= 12'd4045; 8'd231: sq <= 12'd4049;
			8'd232: sq <= 12'd4053; 8'd233: sq <= 12'd4056; 8'd234: sq <= 12'd4059; 8'd235: sq <= 12'd4063; 8'd236: sq <= 12'd4066; 8'd237: sq <= 12'd4069; 8'd238: sq <= 12'd4071; 8'd239: sq <= 12'd4074;
			8'd240: sq <= 12'd4076; 8'd241: sq <= 12'd4079; 8'd242: sq <= 12'd4081; 8'd243: sq <= 12'd4083; 8'd244: sq <= 12'd4085; 8'd245: sq <= 12'd4087; 8'd246: sq <= 12'd4088; 8'd247: sq <= 12'd4089;
			8'd248: sq <= 12'd4091; 8'd249: sq <= 12'd4092; 8'd250: sq <= 12'd4093; 8'd251: sq <= 12'd4093; 8'd252: sq <= 12'd4094; 8'd253: sq <= 12'd4095; 8'd254: sq <= 12'd4095; 8'd255: sq <= 12'd4095;
			default: sq <= 12'd0;
		endcase
	end

	// ---- |sine| * gain / 4096, shift-add over slots 3..14; out at slot 15
	// Justification: (reg-a) multiplier operands and sum
	logic [11:0] ma;
	logic [24:0] mb, acc;
	always_ff @(posedge clk) begin
		if (slot == 4'd2) begin
			ma    <= sq;
			mb    <= {12'd0, g[18:6]};
			acc   <= 25'd0;
			neg_q <= neg;
		end else if (slot >= 4'd3 && slot <= 4'd14) begin
			if (ma[0]) acc <= acc + mb;
			ma <= ma >> 1;
			mb <= mb << 1;
		end
	end
	wire signed [15:0] wv = {3'd0, acc[24:12]};
	always_ff @(posedge clk) begin
		if (!on) snd <= 16'sd0;
		else if (slot == 4'd15) snd <= (neg_q ? -wv : wv) + tk;
	end
endmodule

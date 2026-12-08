-- The scaler with a scanline filter: sys/ascal.vhd under GHDL scales an
-- IW x IH picture (PIC: one hex RGB word per pixel, row-major) to OW x OH
-- centred in HD x 1080 (HT x 1125 total), polyphase with the coefficient
-- writes in COEF ("address value" per line, as the menu firmware sends
-- them).  Writes the active pixels of frame FRAMES to DUMP, one hex word
-- per pixel.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_ascal_sl is
	generic (IW : natural := 154; IH : natural := 499; OW : natural := 240; OH : natural := 1080;
	         HD : natural := 280; HT : natural := 340; FRAMES : natural := 2;
	         PIC : string := "pic.hex"; COEF : string := "coef.txt"; DUMP : string := "out.hex");
end entity;

architecture sim of tb_ascal_sl is
	constant IHT : natural := IW + 40;
	constant IVT : natural := IH + 13;
	constant VD : natural := 1080;
	constant HMIN : natural := (HD - OW) / 2;
	constant VMIN : natural := (VD - OH) / 2;
	type pic_t is array (0 to IW * IH - 1) of std_logic_vector(23 downto 0);

	impure function load_pic return pic_t is
		file f : text;
		variable l : line;
		variable p : pic_t;
		variable st : file_open_status;
	begin
		file_open(st, f, PIC, read_mode);
		if st /= open_ok then return p; end if;
		for i in p'range loop
			readline(f, l);
			hread(l, p(i));
		end loop;
		return p;
	end function;

	constant img : pic_t := load_pic;
	signal i_clk, o_clk, avl_clk : std_logic := '0';
	signal reset_na : std_logic := '0';
	signal ih_c, iv_c : natural := 0;
	signal i_r, i_g, i_b : unsigned(7 downto 0);
	signal i_hs, i_vs, i_de : std_logic;
	signal o_r, o_g, o_b : unsigned(7 downto 0);
	signal o_hs, o_vs, o_de, o_vbl, o_brd : std_logic;
	signal poly_a : unsigned(11 downto 0) := (others => '0');
	signal poly_dw : unsigned(9 downto 0) := (others => '0');
	signal poly_wr : std_logic := '0';

	signal avl_wait, avl_rv : std_logic := '0';
	signal avl_rd_data : std_logic_vector(127 downto 0);
	signal avl_bc : std_logic_vector(7 downto 0);
	signal avl_wd : std_logic_vector(127 downto 0);
	signal avl_a : std_logic_vector(27 downto 0);
	signal avl_w, avl_r : std_logic;
	signal avl_be : std_logic_vector(15 downto 0);
	signal done : boolean := false;
begin
	i_clk <= not i_clk after 5.8 ns when not done;
	o_clk <= not o_clk after 3.367 ns when not done;
	avl_clk <= not avl_clk after 4 ns when not done;

	process (i_clk)
		variable p : std_logic_vector(23 downto 0);
	begin
		if rising_edge(i_clk) then
			if ih_c = IHT - 1 then
				ih_c <= 0;
				iv_c <= (iv_c + 1) mod IVT;
			else
				ih_c <= ih_c + 1;
			end if;
			i_de <= '0';
			p := (others => '0');
			if ih_c < IW and iv_c < IH then
				i_de <= '1';
				p := img(iv_c * IW + ih_c);
			end if;
			i_hs <= '0';
			if ih_c >= IW + 10 and ih_c < IW + 30 then i_hs <= '1'; end if;
			i_vs <= '0';
			if iv_c >= IH + 3 and iv_c < IH + 5 then i_vs <= '1'; end if;
			i_r <= unsigned(p(23 downto 16));
			i_g <= unsigned(p(15 downto 8));
			i_b <= unsigned(p(7 downto 0));
		end if;
	end process;

	process
		file f : text;
		variable l : line;
		variable a, d : integer;
	begin
		file_open(f, COEF, read_mode);
		while not endfile(f) loop
			readline(f, l);
			read(l, a);
			read(l, d);
			wait until rising_edge(o_clk);
			poly_a <= to_unsigned(a, 12);
			poly_dw <= to_unsigned(d, 10);
			poly_wr <= '1';
			wait until rising_edge(o_clk);
			poly_wr <= '0';
		end loop;
		reset_na <= '1';
		wait;
	end process;

	-- DDR3: waitrequest during read bursts, 8-cycle read latency
	process (avl_clk)
		type mem_t is array (0 to 2**19 - 1) of std_logic_vector(127 downto 0);
		variable mem : mem_t;
		variable wa, wn, ra, rn, lat : natural := 0;
	begin
		if rising_edge(avl_clk) then
			avl_rv <= '0';
			if rn > 0 then
				if lat > 0 then
					lat := lat - 1;
				else
					avl_rd_data <= mem(ra mod 2**19);
					avl_rv <= '1';
					ra := ra + 1;
					rn := rn - 1;
					if rn = 0 then avl_wait <= '0'; end if;
				end if;
			elsif avl_w = '1' and avl_wait = '0' then
				if wn = 0 then
					wa := to_integer(unsigned(avl_a));
					wn := to_integer(unsigned(avl_bc));
				end if;
				mem(wa mod 2**19) := avl_wd;
				wa := wa + 1;
				wn := wn - 1;
			elsif avl_r = '1' and avl_wait = '0' then
				ra := to_integer(unsigned(avl_a));
				rn := to_integer(unsigned(avl_bc));
				lat := 8;
				avl_wait <= '1';
			end if;
		end if;
	end process;

	process (o_clk)
		file f : text open write_mode is DUMP;
		variable l : line;
		variable fr : integer := 0;
		variable ovs : std_logic := '0';
	begin
		if rising_edge(o_clk) then
			if o_vs = '1' and ovs = '0' then
				fr := fr + 1;
				if fr = FRAMES + 1 then done <= true; end if;
			end if;
			ovs := o_vs;
			if fr = FRAMES and o_de = '1' and o_brd = '0' then
				hwrite(l, std_logic_vector(o_r & o_g & o_b));
				writeline(f, l);
			end if;
		end if;
	end process;

	u : entity work.ascal
		generic map (RAMBASE => x"00000000", RAMSIZE => x"00200000", FRAC => 8, N_DW => 128, N_AW => 28,
		             PALETTE => false, PALETTE2 => false, ADAPTIVE => true, OHRES => 2048, IHRES => 2048)
		port map (
			i_r => i_r, i_g => i_g, i_b => i_b, i_hs => i_hs, i_vs => i_vs, i_fl => '0', i_de => i_de,
			i_ce => '1', i_clk => i_clk,
			o_r => o_r, o_g => o_g, o_b => o_b, o_hs => o_hs, o_vs => o_vs, o_de => o_de, o_vbl => o_vbl,
			o_brd => o_brd, o_ce => '1', o_clk => o_clk,
			o_lltune => open, iauto => '1', i_hdmax => open, i_vdmax => open,
			run => '1', freeze => '0', mode => "01100",
			htotal => HT, hsstart => HD + 16, hsend => HD + 40, hdisp => HD, hmin => HMIN, hmax => HMIN + OW - 1,
			vtotal => 1125, vsstart => 1084, vsend => 1089, vdisp => VD, vmin => VMIN, vmax => VMIN + OH - 1,
			poly_clk => o_clk, poly_dw => poly_dw, poly_a => poly_a, poly_wr => poly_wr,
			avl_clk => avl_clk, avl_waitrequest => avl_wait, avl_readdata => avl_rd_data,
			avl_readdatavalid => avl_rv, avl_burstcount => avl_bc, avl_writedata => avl_wd,
			avl_address => avl_a, avl_write => avl_w, avl_read => avl_r, avl_byteenable => avl_be,
			reset_na => reset_na);
end architecture;

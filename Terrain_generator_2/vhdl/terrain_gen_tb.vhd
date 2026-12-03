library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Testbench for the terrain generator 2 core (128 x 128, smoothed).
--
--     terrain_gen ==> image_0.bmp .. image_3.bmp
--
-- Like Lab 4, the testbench plays the part of hdmi itself: it generates
-- frame_sync and pixel_req with the real 800 x 525 raster timing at
-- PIX_DIV = 4 on a 100 MHz video clock, and samples `pixel` on the edge
-- pixel_req is high -- exactly what hdmi's transmit register does.  The
-- vertical blank is therefore its real length, which is the point: the
-- design depends on generation finishing inside it.
--
-- The raster starts at the top of a vertical blank so the first terrain
-- is generated straight away instead of after a wasted frame.
--
-- WHAT IS CHECKED, AUTOMATICALLY
--
--   1. Every pixel of every frame, against a reference model written
--      here in plain integer arithmetic (a different code path from the
--      RTL: an integer floor-lerp instead of lerp8, a flat heightmap
--      instead of four banks, clamped edges instead of zeroed weights,
--      no colour ROM, no run-ahead pipeline).
--   2. Optionally, frame 0 against the Python model's golden file:
--          cd sim
--          python ../model/terrain_model_128.py --sw 0x2A5 --dump-dir golden
--      If golden/pixels.hex is not there, this check is skipped (noted).
--   3. The engine is never busy during active video (no tearing).
--   4. The right number of generations: every key press makes a new
--      terrain, even with unchanged switches; a switch change WITHOUT a
--      press does nothing.
--   5. Key bounce: every press is simulated with contact bounce.
--   6. The seed, READ BACK OFF HEX5..HEX0, is exactly
--      mix(SW at the press, entropy counter at the last bounce).  The tb
--      keeps a replica of the counter to predict it, and its own
--      integer version of the mix.  Every frame is then checked against
--      the reference model drawn from that displayed seed -- which also
--      proves the display alone is enough to reproduce a map.
--   7. Power-up: the seed is mix(SW, 0), i.e. reproducible.
--
-- SCENARIO
--
--   reset, SW = 0x2A5         -> generation 1 in vblank 0: mix(0x2A5, 0)
--   frame 0: press KEY0, SW still 0x2A5; then SW -> 0x155, no press
--   frame 1: new seed (same SW, new press time).  Press KEY0 (SW 0x155),
--            then SW -> 0x3FF, no press
--   frame 2: new seed from 0x155
--   frame 3: unchanged -- the last switch move had no press
--
-- RUNTIME: four full frames, about 7 million video clocks.
--------------------------------------------------------------------------
entity terrain_gen_tb is
    generic (
        GOLDEN_FILE : string := "golden/pixels.hex"    -- for SEED_A
    );
end entity terrain_gen_tb;


architecture behavioral of terrain_gen_tb is

    ----------------------------------------------------------------------
    -- Clocks and video timing (the board's values)
    ----------------------------------------------------------------------
    constant ENGINE_PERIOD : time := 20 ns;          -- 50 MHz
    constant VIDEO_PERIOD  : time := 10 ns;          -- 100 MHz
    constant PIX_DIV       : natural := 4;           -- 25 MHz pixels

    constant H_TOTAL  : natural := 800;              -- 640 + 16 + 96 + 48
    constant V_TOTAL  : natural := 525;              -- 480 + 10 +  2 + 33
    constant N_PIXELS : natural := IMG_W * IMG_H;

    constant SEED_A : natural := 16#2A5#;
    constant SEED_B : natural := 16#155#;
    constant SEED_C : natural := 16#3FF#;

    type frame_t is array (0 to N_PIXELS - 1) of std_logic_vector(23 downto 0);
    type char_file_t is file of character;
    type int_array_t is array (natural range <>) of integer;

    ----------------------------------------------------------------------
    -- DUT signals
    ----------------------------------------------------------------------
    signal clk_engine   : std_logic := '0';
    signal clk_video    : std_logic := '0';
    signal reset_engine : std_logic := '1';
    signal reset_video  : std_logic := '1';
    signal sw           : std_logic_vector(SW_BITS - 1 downto 0) := (others => '0');
    signal key0_n       : std_logic := '1';
    signal hex0, hex1, hex2, hex3, hex4, hex5 : std_logic_vector(6 downto 0);
    signal engine_busy  : std_logic;
    signal frame_sync   : std_logic := '1';
    signal pixel_req    : std_logic := '0';
    signal pixel        : std_logic_vector(PIXEL_WIDTH - 1 downto 0);

    ----------------------------------------------------------------------
    -- Testbench bookkeeping
    ----------------------------------------------------------------------
    signal running      : boolean := true;
    signal expect_seed  : natural := SEED_A;
    signal frame_count  : natural := 0;          -- frames checked so far
    signal pixel_errors : natural := 0;
    signal gen_count    : natural := 0;          -- generations started
    signal check_errors : natural := 0;          -- from the stimulus checks
    signal tear_errors  : natural := 0;          -- from the engine monitor
    signal tb_ctr       : natural := 0;          -- replica of the entropy counter

    ----------------------------------------------------------------------
    -- Reference model, integer arithmetic
    ----------------------------------------------------------------------
    function floordiv (n, d : integer) return integer is
    begin
        if n >= 0 then
            return n / d;
        else
            return -((-n + d - 1) / d);
        end if;
    end function floordiv;

    function ilerp (a, b, t : integer) return integer is
    begin
        return a + floordiv((b - a) * t, 256);
    end function ilerp;

    function bilinear (g : int_array_t; n, hx, hy : natural) return integer is
        constant SP : natural := HM_SIZE / (n - 1);   -- grid spacing
        variable gx, gy, tx, ty, i, top, bot : integer;
    begin
        gx := hx / SP;
        gy := hy / SP;
        tx := (hx mod SP) * (256 / SP);
        ty := (hy mod SP) * (256 / SP);
        i  := gy * n + gx;
        top := ilerp(g(i),     g(i + 1),     tx);
        bot := ilerp(g(i + n), g(i + n + 1), tx);
        return ilerp(top, bot, ty);
    end function bilinear;

    function model_color (h : natural) return std_logic_vector is
        variable band, width, t : natural;
        variable rgb : std_logic_vector(23 downto 0);
    begin
        band := 0;
        for i in 0 to N_BANDS - 1 loop
            if h >= BAND_START(i) then
                band := i;
            end if;
        end loop;
        if band = N_BANDS - 1 then
            width := 256 - BAND_START(band);
        else
            width := BAND_START(band + 1) - BAND_START(band);
        end if;
        t := ((h - BAND_START(band)) * (65536 / width)) / 256;
        if t > 255 then
            t := 255;
        end if;
        for ch in 0 to 2 loop
            rgb(23 - 8 * ch downto 16 - 8 * ch) := std_logic_vector(to_unsigned(
                ilerp(BAND_LO(band)(ch), BAND_HI(band)(ch), t), 8));
        end loop;
        return rgb;
    end function model_color;

    procedure model_frame (constant seed : in natural; variable img : out frame_t) is
        variable st : unsigned(31 downto 0);
        variable g1 : int_array_t(0 to GRID1_N * GRID1_N - 1);
        variable g2 : int_array_t(0 to GRID2_N * GRID2_N - 1);
        variable g3 : int_array_t(0 to GRID3_N * GRID3_N - 1);
        variable g4 : int_array_t(0 to GRID4_N * GRID4_N - 1);
        variable hm : int_array_t(0 to HM_SIZE * HM_SIZE - 1);
        variable acc, h, s : integer;
        variable u, v, hx0, hy0, hx1, hy1, tx, ty, top, bot : integer;

        procedure prng_next is
        begin
            st := st xor (st sll 13);
            st := st xor (st srl 17);
            st := st xor (st sll 5);
        end procedure prng_next;
    begin
        -- PRNG and grids
        st := to_unsigned(seed, 32) xor x"9E3779B9";
        for i in 1 to WARMUP loop
            prng_next;
        end loop;
        for i in g1'range loop prng_next; g1(i) := to_integer(st(31 downto 24)); end loop;
        for i in g2'range loop prng_next; g2(i) := to_integer(st(31 downto 24)); end loop;
        for i in g3'range loop prng_next; g3(i) := to_integer(st(31 downto 24)); end loop;
        for i in g4'range loop prng_next; g4(i) := to_integer(st(31 downto 24)); end loop;

        -- Interpolate and combine
        for hy in 0 to HM_SIZE - 1 loop
            for hx in 0 to HM_SIZE - 1 loop
                acc := bilinear(g1, GRID1_N, hx, hy) * WEIGHT1
                     + bilinear(g2, GRID2_N, hx, hy) * WEIGHT2
                     + bilinear(g3, GRID3_N, hx, hy) * WEIGHT3
                     + bilinear(g4, GRID4_N, hx, hy) * WEIGHT4;
                h := acc / 256;
                s := 128 + floordiv((h - 128) * STRETCH_NUM, 4);
                if s < 0 then s := 0; elsif s > 255 then s := 255; end if;
                hm(hy * HM_SIZE + hx) := s;
            end loop;
        end loop;

        -- Render, smoothed.  The 8.8 fixed-point mapping is the spec (it
        -- is what the Python model defines); the neighbour on the right /
        -- below is CLAMPED to the edge here, where the RTL instead zeroes
        -- its weight -- two different ways to the same answer.
        for y in 0 to IMG_H - 1 loop
            v   := (y * CM_Y_MUL) / 2 ** CM_SHIFT;
            hy0 := v / 256;
            ty  := v mod 256;
            hy1 := hy0 + 1;
            if hy1 > HM_SIZE - 1 then hy1 := HM_SIZE - 1; end if;
            for x in 0 to IMG_W - 1 loop
                u   := (x * CM_X_MUL) / 2 ** CM_SHIFT;
                hx0 := u / 256;
                tx  := u mod 256;
                hx1 := hx0 + 1;
                if hx1 > HM_SIZE - 1 then hx1 := HM_SIZE - 1; end if;
                top := ilerp(hm(hy0 * HM_SIZE + hx0), hm(hy0 * HM_SIZE + hx1), tx);
                bot := ilerp(hm(hy1 * HM_SIZE + hx0), hm(hy1 * HM_SIZE + hx1), tx);
                img(y * IMG_W + x) := model_color(ilerp(top, bot, ty));
            end loop;
        end loop;
    end procedure model_frame;

    ----------------------------------------------------------------------
    -- Seven segment, as digit_display.vhd (active low "gfedcba")
    ----------------------------------------------------------------------
    type seg_table_t is array (0 to 15) of std_logic_vector(6 downto 0);
    constant SEG : seg_table_t := (
        "1000000", "1111001", "0100100", "0110000", "0011001", "0010010",
        "0000010", "1111000", "0000000", "0010000", "0001000", "0000011",
        "1000110", "0100001", "0000110", "0001110");

    ----------------------------------------------------------------------
    -- BMP writer (as Lab 4)
    ----------------------------------------------------------------------
    procedure put_le (file f : char_file_t; constant value : in natural;
                      constant byte_count : in positive) is
        variable t : natural := value;
    begin
        for i in 1 to byte_count loop
            write(f, character'val(t mod 256));
            t := t / 256;
        end loop;
    end procedure put_le;

    procedure write_bmp (constant file_name : in string; variable img : in frame_t) is
        file f          : char_file_t;
        variable status : file_open_status;
        variable p      : std_logic_vector(23 downto 0);
        constant IMAGE_SIZE : natural := IMG_W * 3 * IMG_H;    -- no padding at 640
    begin
        file_open(status, f, file_name, write_mode);
        assert status = open_ok report "Could not open " & file_name severity failure;
        write(f, character'('B'));
        write(f, character'('M'));
        put_le(f, 54 + IMAGE_SIZE, 4);
        put_le(f, 0, 2);
        put_le(f, 0, 2);
        put_le(f, 54, 4);
        put_le(f, 40, 4);
        put_le(f, IMG_W, 4);
        put_le(f, IMG_H, 4);
        put_le(f, 1, 2);
        put_le(f, 24, 2);
        put_le(f, 0, 4);
        put_le(f, IMAGE_SIZE, 4);
        put_le(f, 2835, 4);
        put_le(f, 2835, 4);
        put_le(f, 0, 4);
        put_le(f, 0, 4);
        for y in IMG_H - 1 downto 0 loop
            for x in 0 to IMG_W - 1 loop
                p := to_01(img(y * IMG_W + x));
                write(f, character'val(to_integer(unsigned(p( 7 downto  0)))));
                write(f, character'val(to_integer(unsigned(p(15 downto  8)))));
                write(f, character'val(to_integer(unsigned(p(23 downto 16)))));
            end loop;
        end loop;
        file_close(f);
        report "Wrote " & file_name severity note;
    end procedure write_bmp;

    function hex6 (n : natural) return string is
        constant D : string(1 to 16) := "0123456789ABCDEF";
        variable s : string(1 to 8) := "0x000000";
    begin
        for i in 0 to 5 loop
            s(8 - i) := D((n / 16 ** i) mod 16 + 1);
        end loop;
        return s;
    end function hex6;

    ----------------------------------------------------------------------
    -- Seed mix, written independently of terrain_pkg.seed_mix: integer
    -- arithmetic for the placement, rotate and negate.
    ----------------------------------------------------------------------
    function model_mix (sw, ctr : natural) return natural is
        constant M : natural := 2 ** SEED_BITS;
        variable x : natural;
        variable u : unsigned(SEED_BITS - 1 downto 0);
    begin
        -- SW in bits 23:14 and 9:0, XORed with the counter
        u := to_unsigned(ctr, SEED_BITS) xor
             to_unsigned(sw * 2 ** (SEED_BITS - SW_BITS) + sw, SEED_BITS);
        x := to_integer(u);
        x := (x * 128) mod M + x / 2 ** (SEED_BITS - 7);   -- rotate left 7
        x := (M - x) mod M;                                 -- negate
        u := to_unsigned(x, SEED_BITS);
        u := u xor to_unsigned(x / 2048, SEED_BITS);        -- x ^= x >> 11
        return to_integer(u);
    end function model_mix;

    -- The seed as read back off HEX5..HEX0; -1 if a digit is not a
    -- valid hex pattern.
    impure function displayed_seed return integer is
        type digits_t is array (0 to 5) of std_logic_vector(6 downto 0);
        variable d : digits_t;
        variable v, nib : integer;
    begin
        d := (hex0, hex1, hex2, hex3, hex4, hex5);
        v := 0;
        for i in 5 downto 0 loop
            nib := -1;
            for k in 0 to 15 loop
                if d(i) = SEG(k) then
                    nib := k;
                end if;
            end loop;
            if nib < 0 then
                return -1;
            end if;
            v := v * 16 + nib;
        end loop;
        return v;
    end function displayed_seed;

begin

    clk_engine <= not clk_engine after ENGINE_PERIOD / 2 when running;
    clk_video  <= not clk_video  after VIDEO_PERIOD  / 2 when running;

    ----------------------------------------------------------------------
    -- DUT
    ----------------------------------------------------------------------
    dut : entity work.terrain_gen
        port map (
            clk_engine   => clk_engine,
            reset_engine => reset_engine,
            sw           => sw,
            key0_n       => key0_n,
            hex0         => hex0,
            hex1         => hex1,
            hex2         => hex2,
            hex3         => hex3,
            hex4         => hex4,
            hex5         => hex5,
            engine_busy  => engine_busy,
            clk_video    => clk_video,
            reset_video  => reset_video,
            frame_sync   => frame_sync,
            pixel_req    => pixel_req,
            pixel        => pixel
        );

    ----------------------------------------------------------------------
    -- Raster generator, pixel capture and frame check (video domain).
    -- Mirrors hdmi.vhd: pix_ce on the last clock of each pixel period,
    -- pixel_req = pix_ce and active, frame_sync = vertical blank, and the
    -- pixel sampled on the edge where pixel_req is high.
    ----------------------------------------------------------------------
    raster : process (clk_video) is
        variable div      : natural := 0;
        variable h        : natural := 0;
        variable v        : natural := IMG_H;      -- start in vertical blank
        variable cap_idx  : natural := 0;
        variable captured : frame_t;
        variable expected : frame_t;
        variable golden   : frame_t;
        variable exp_seed : integer := -1;
        variable errs     : natural;
        variable new_frame_done : boolean;

        file     gf       : text;
        variable gstatus  : file_open_status;
        variable gline    : line;
        variable gval     : std_logic_vector(23 downto 0);
        variable golden_ok : boolean;
    begin
        if rising_edge(clk_video) and reset_video = '0' then
            new_frame_done := false;

            -- Sample the pixel exactly as hdmi's transmit register does.
            if ( pixel_req = '1' ) then
                captured(cap_idx) := pixel;
                cap_idx := cap_idx + 1;
            end if;

            -- Advance the raster.
            if ( div = PIX_DIV - 1 ) then
                div := 0;
                if ( h = H_TOTAL - 1 ) then
                    h := 0;
                    if ( v = V_TOTAL - 1 ) then
                        v := 0;
                    else
                        v := v + 1;
                    end if;
                    if ( v = IMG_H ) then
                        new_frame_done := true;    -- last active line finished
                    end if;
                else
                    h := h + 1;
                end if;
            else
                div := div + 1;
            end if;

            if ( div = PIX_DIV - 1 and h < IMG_W and v < IMG_H ) then
                pixel_req <= '1';
            else
                pixel_req <= '0';
            end if;
            if ( v >= IMG_H ) then
                frame_sync <= '1';
            else
                frame_sync <= '0';
            end if;

            -- A complete frame has been captured: check it.
            if ( new_frame_done ) then
                assert cap_idx = N_PIXELS
                    report "captured " & integer'image(cap_idx) & " pixels, expected "
                         & integer'image(N_PIXELS) severity error;

                if ( exp_seed /= expect_seed ) then
                    report "computing reference frame for seed " & hex6(expect_seed);
                    model_frame(expect_seed, expected);
                    exp_seed := expect_seed;
                end if;

                errs := 0;
                for i in 0 to N_PIXELS - 1 loop
                    if ( captured(i) /= expected(i) ) then
                        if ( errs < 10 ) then
                            report "frame " & integer'image(frame_count)
                                 & " pixel (" & integer'image(i mod IMG_W) & ","
                                 & integer'image(i / IMG_W) & "): got "
                                 & to_hstring(captured(i)) & " expected "
                                 & to_hstring(expected(i)) severity error;
                        end if;
                        errs := errs + 1;
                    end if;
                end loop;
                report "frame " & integer'image(frame_count) & " (seed "
                     & hex6(expect_seed) & "): " & integer'image(errs)
                     & " pixel mismatches against the reference model";
                pixel_errors <= pixel_errors + errs;

                -- Python golden file, frame 0 only
                if ( frame_count = 0 and GOLDEN_FILE'length > 0 ) then
                    file_open(gstatus, gf, GOLDEN_FILE, read_mode);
                    if ( gstatus = open_ok ) then
                        golden_ok := true;
                        for i in 0 to N_PIXELS - 1 loop
                            if endfile(gf) then
                                golden_ok := false;
                                exit;
                            end if;
                            readline(gf, gline);
                            hread(gline, gval);
                            golden(i) := gval;
                        end loop;
                        file_close(gf);
                        errs := 0;
                        if golden_ok then
                            for i in 0 to N_PIXELS - 1 loop
                                if ( captured(i) /= golden(i) ) then
                                    errs := errs + 1;
                                end if;
                            end loop;
                            report "frame 0 vs Python golden file " & GOLDEN_FILE
                                 & ": " & integer'image(errs) & " mismatches";
                        else
                            report "golden file " & GOLDEN_FILE & " is short" severity error;
                            errs := 1;
                        end if;
                        pixel_errors <= pixel_errors + errs;
                    else
                        report "no Python golden file (" & GOLDEN_FILE
                             & ") -- that check skipped" severity note;
                    end if;
                end if;

                write_bmp("image_" & integer'image(frame_count) & ".bmp", captured);
                cap_idx := 0;
                frame_count <= frame_count + 1;
            end if;
        end if;
    end process raster;

    ----------------------------------------------------------------------
    -- Replica of the DUT's free-running entropy counter: same reset, same
    -- clock, so it holds the same value on every edge.  Lets the stimulus
    -- predict the exact seed a press will produce.
    ----------------------------------------------------------------------
    tb_counter : process (clk_engine, reset_engine) is
    begin
        if ( reset_engine = '1' ) then
            tb_ctr <= 0;
        elsif rising_edge(clk_engine) then
            tb_ctr <= (tb_ctr + 1) mod 2 ** SEED_BITS;
        end if;
    end process tb_counter;

    ----------------------------------------------------------------------
    -- Engine monitor: count generations, time them, and make sure none
    -- ever overlaps active video.
    ----------------------------------------------------------------------
    monitor : process (clk_engine) is
        variable busy_prev : std_logic := '0';
        variable t_start   : time;
    begin
        if rising_edge(clk_engine) then
            if ( engine_busy = '1' and busy_prev = '0' ) then
                t_start := now;
                gen_count <= gen_count + 1;
                report "generation started";
            elsif ( engine_busy = '0' and busy_prev = '1' ) then
                report "generation finished in " & time'image(now - t_start)
                     & " (vertical blank is 1440 us)";
            end if;
            if ( engine_busy = '1' and frame_sync = '0' ) then
                report "engine busy during active video -- would tear" severity error;
                tear_errors <= tear_errors + 1;
            end if;
            busy_prev := engine_busy;
        end if;
    end process monitor;

    ----------------------------------------------------------------------
    -- Stimulus
    ----------------------------------------------------------------------
    stimulus : process is

        variable press_sw   : natural;     -- SW at the last press
        variable press_ctr  : natural;     -- tb_ctr at its last falling edge
        variable prev_seed  : natural;
        variable shown      : integer;

        -- A press with contact bounce on both edges.  Every falling edge
        -- re-captures the counter in the DUT, so the LAST one counts.
        procedure press_key is
        begin
            press_sw := to_integer(unsigned(sw));
            for i in 1 to 4 loop
                key0_n <= '0'; press_ctr := tb_ctr; wait for 7 us;
                key0_n <= '1';                      wait for 5 us;
            end loop;
            key0_n <= '0'; press_ctr := tb_ctr; wait for 500 us;     -- held
            for i in 1 to 3 loop
                key0_n <= '1';                      wait for 6 us;
                key0_n <= '0'; press_ctr := tb_ctr; wait for 4 us;
            end loop;
            key0_n <= '1';
        end procedure press_key;

        procedure check (constant cond : in boolean; constant msg : in string) is
        begin
            if not cond then
                report "CHECK FAILED: " & msg severity error;
                check_errors <= check_errors + 1;
            else
                report "check ok: " & msg;
            end if;
        end procedure check;

        -- The press is seen by the DUT after its two-flop synchronizer, a
        -- couple of clocks after the tb drove it; accept a small window
        -- and report the offset that matched.
        procedure check_press_seed (constant seed : in integer) is
            variable found : integer := -1;
        begin
            for k in 0 to 4 loop
                if seed = model_mix(press_sw, (press_ctr + k) mod 2 ** SEED_BITS) then
                    found := k;
                end if;
            end loop;
            check(found >= 0, "seed " & hex6(seed) & " = mix(SW " & hex6(press_sw)
                  & ", counter " & integer'image(press_ctr) & " + "
                  & integer'image(found) & " synchronizer clocks)");
        end procedure check_press_seed;

    begin
        sw <= std_logic_vector(to_unsigned(SEED_A, SW_BITS));
        wait for 200 ns;
        wait until falling_edge(clk_engine);
        reset_engine <= '0';
        reset_video  <= '0';

        -- ---- frame 0: power-up terrain, from the switches alone ----
        wait until frame_sync = '0';                     -- active video begins
        shown := displayed_seed;
        expect_seed <= shown;
        check(gen_count = 1, "one generation after reset");
        check(shown = model_mix(SEED_A, 0),
              "power-up seed " & hex6(shown) & " = mix(SW " & hex6(SEED_A)
              & ", counter 0) -- reproducible");
        prev_seed := shown;

        wait for 2 ms;
        report "pressing KEY0 with SW unchanged (" & hex6(SEED_A) & ")";
        press_key;
        wait for 1 ms;
        report "moving SW to " & hex6(SEED_B) & " after the press";
        sw <= std_logic_vector(to_unsigned(SEED_B, SW_BITS));

        -- ---- frame 1: the same-switch press still made a new terrain ----
        wait until frame_count = 1;
        wait until frame_sync = '0';
        shown := displayed_seed;
        expect_seed <= shown;
        check(gen_count = 2, "press with unchanged SW generated a new terrain");
        check(shown /= prev_seed, "new seed differs from the previous one");
        check_press_seed(shown);              -- uses SW captured AT the press
        prev_seed := shown;

        wait for 2 ms;
        report "pressing KEY0 with SW = " & hex6(SEED_B);
        press_key;
        wait for 1 ms;
        report "moving SW to " & hex6(SEED_C) & " without pressing";
        sw <= std_logic_vector(to_unsigned(SEED_C, SW_BITS));

        -- ---- frame 2: new switches + new press time ----
        wait until frame_count = 2;
        wait until frame_sync = '0';
        shown := displayed_seed;
        expect_seed <= shown;
        check(gen_count = 3, "second press generated in the next vertical blank");
        check(shown /= prev_seed, "new seed differs from the previous one");
        check_press_seed(shown);
        prev_seed := shown;

        -- ---- frame 3: no press, so nothing may change ----
        wait until frame_count = 3;
        wait until frame_sync = '0';
        check(gen_count = 3, "switch change without a press does nothing");
        check(displayed_seed = prev_seed, "display still shows " & hex6(prev_seed));

        wait until frame_count = 4;
        wait for 1 us;

        report "==============================================";
        if ( pixel_errors = 0 and check_errors = 0 and tear_errors = 0 ) then
            report "TERRAIN TB PASSED: 4 frames, all pixels match";
        else
            report "TERRAIN TB FAILED: " & integer'image(pixel_errors)
                 & " pixel errors, " & integer'image(check_errors + tear_errors)
                 & " other errors" severity error;
        end if;
        report "==============================================";
        running <= false;
        stop;
    end process stimulus;

end architecture behavioral;

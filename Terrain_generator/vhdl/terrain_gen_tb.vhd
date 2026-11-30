library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Testbench for the terrain generator core.
--
--     terrain_gen ==> image_0.bmp, image_1.bmp, image_2.bmp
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
--      RTL's numeric_std pipeline: real divides instead of the
--      multiply-and-shift coordinate mapper, an integer floor-lerp
--      instead of lerp8, no colour ROM).
--   2. Optionally, frame 0 against the Python model's golden file:
--          cd sim
--          python ../model/terrain_model.py --sw 0x2A5 --dump-dir golden
--      If golden/pixels.hex is not there, this check is skipped (noted).
--   3. The engine is never busy during active video (no tearing).
--   4. The right number of generations: a key press with an UNCHANGED
--      seed and a switch change WITHOUT a key press must both do nothing.
--   5. Key bounce: every press is simulated with contact bounce.
--   6. HEX2..HEX0 show the seed.
--
-- SCENARIO
--
--   reset, SW = 0x2A5                -> generation 1 in vblank 0
--   frame 0 (active): press KEY0 with SW still 0x2A5   (must be ignored)
--                     then move SW to 0x155, no press  (must be ignored)
--   frame 1: still 0x2A5.  Press KEY0 (SW = 0x155)
--   frame 2: 0x155                   -> generation 2 in vblank 2
--
-- RUNTIME: three full frames, about 5 million video clocks.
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
    signal sw           : std_logic_vector(SEED_BITS - 1 downto 0) := (others => '0');
    signal key0_n       : std_logic := '1';
    signal hex0, hex1, hex2 : std_logic_vector(6 downto 0);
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
        variable hm : int_array_t(0 to HM_SIZE * HM_SIZE - 1);
        variable acc, h, s : integer;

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

        -- Interpolate and combine
        for hy in 0 to HM_SIZE - 1 loop
            for hx in 0 to HM_SIZE - 1 loop
                acc := bilinear(g1, GRID1_N, hx, hy) * WEIGHT1
                     + bilinear(g2, GRID2_N, hx, hy) * WEIGHT2
                     + bilinear(g3, GRID3_N, hx, hy) * WEIGHT3;
                h := acc / 256;
                s := 128 + floordiv((h - 128) * STRETCH_NUM, 4);
                if s < 0 then s := 0; elsif s > 255 then s := 255; end if;
                hm(hy * HM_SIZE + hx) := s;
            end loop;
        end loop;

        -- Render, with real divides for the coordinate mapping
        for y in 0 to IMG_H - 1 loop
            for x in 0 to IMG_W - 1 loop
                img(y * IMG_W + x) :=
                    model_color(hm(((y * HM_SIZE) / IMG_H) * HM_SIZE + (x * HM_SIZE) / IMG_W));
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

    function hex3 (n : natural) return string is
        constant D : string(1 to 16) := "0123456789ABCDEF";
    begin
        return "0x" & D(n / 256 mod 16 + 1) & D(n / 16 mod 16 + 1) & D(n mod 16 + 1);
    end function hex3;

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
                    report "computing reference frame for seed " & hex3(expect_seed);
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
                     & hex3(expect_seed) & "): " & integer'image(errs)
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
                report "generation started, seed " & hex3(to_integer(unsigned(sw)));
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

        -- A press with contact bounce on both edges.
        procedure press_key is
        begin
            for i in 1 to 4 loop
                key0_n <= '0'; wait for 7 us;
                key0_n <= '1'; wait for 5 us;
            end loop;
            key0_n <= '0'; wait for 500 us;               -- held
            for i in 1 to 3 loop
                key0_n <= '1'; wait for 6 us;
                key0_n <= '0'; wait for 4 us;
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

        procedure check_hex (constant seed : in natural) is
        begin
            check(hex0 = SEG(seed mod 16) and hex1 = SEG(seed / 16 mod 16) and
                  hex2 = SEG(seed / 256), "HEX2..HEX0 show " & hex3(seed));
        end procedure check_hex;

    begin
        sw <= std_logic_vector(to_unsigned(SEED_A, SEED_BITS));
        wait for 200 ns;
        wait until falling_edge(clk_engine);
        reset_engine <= '0';
        reset_video  <= '0';

        -- ---- frame 0 ----
        wait until frame_sync = '0';                     -- active video begins
        check(gen_count = 1, "one generation after reset");
        check_hex(SEED_A);

        wait for 2 ms;
        report "pressing KEY0 with SW unchanged (" & hex3(SEED_A) & ")";
        press_key;
        wait for 1 ms;
        report "moving SW to " & hex3(SEED_B) & " without pressing";
        sw <= std_logic_vector(to_unsigned(SEED_B, SEED_BITS));

        -- ---- frame 1 ----
        wait until frame_count = 1;
        wait until frame_sync = '0';
        check(gen_count = 1, "no generation for same-seed press or unpressed switch change");
        check_hex(SEED_A);

        wait for 2 ms;
        report "pressing KEY0 with SW = " & hex3(SEED_B);
        press_key;

        -- ---- frame 2 ----
        wait until frame_count = 2;                      -- frame 1 checked as A
        expect_seed <= SEED_B;
        wait until frame_sync = '0';
        check(gen_count = 2, "new seed generated in the next vertical blank");
        check_hex(SEED_B);

        wait until frame_count = 3;
        wait for 1 us;

        report "==============================================";
        if ( pixel_errors = 0 and check_errors = 0 and tear_errors = 0 ) then
            report "TERRAIN TB PASSED: 3 frames, all pixels match";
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

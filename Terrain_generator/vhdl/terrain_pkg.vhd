library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- Terrain generator: shared constants and arithmetic.
--
-- Every number here has a twin in model/terrain_model.py.  Change one,
-- change the other, or the testbench's golden-file check will fail.
--
-- FIXED POINT CONVENTIONS
--
-- Heights, grid values and colour channels are all 8-bit unsigned.
-- Interpolation fractions are 8-bit too: t = 0..255 means 0 .. 255/256.
-- lerp8 below is the single interpolation primitive used everywhere -- in
-- the three bilinear interpolators and in building the colour ROM.
--------------------------------------------------------------------------
package terrain_pkg is

    ----------------------------------------------------------------------
    -- Screen -- same 640 x 480 @ 60 Hz as every other lab
    ----------------------------------------------------------------------
    constant IMG_W       : natural := 640;
    constant IMG_H       : natural := 480;
    constant PIXEL_WIDTH : natural := 24;

    ----------------------------------------------------------------------
    -- Seed
    --
    -- SW_BITS of switches are combined with the value of a free-running
    -- clock counter, captured the instant KEY0 is pressed, into a
    -- SEED_BITS mixed seed.  24 bits is exactly what HEX5..HEX0 can show,
    -- so the number on the display identifies the terrain completely and
    -- the Python model can redraw any map seen on the board.
    --
    -- The counter wraps every 2^24 / 50 MHz = 0.34 s, far faster than a
    -- person can time a press, so the captured value is effectively
    -- random: about 24 bits of entropy from human timing alone.
    ----------------------------------------------------------------------
    constant SW_BITS   : natural := 10;
    constant SEED_BITS : natural := 24;

    ----------------------------------------------------------------------
    -- PRNG (xorshift32).  The seed is XORed with PRNG_SEED_MIX so the
    -- state can never be zero (xorshift's one fixed point), then the
    -- generator is stepped WARMUP times and those outputs thrown away:
    -- seeds that differ in one bit give near-identical first outputs.
    ----------------------------------------------------------------------
    constant PRNG_SEED_MIX : unsigned(31 downto 0) := x"9E3779B9";
    constant WARMUP        : natural := 32;

    ----------------------------------------------------------------------
    -- Heightmap: HM_SIZE x HM_SIZE x 8 bit = 4,096 bytes
    ----------------------------------------------------------------------
    constant HM_BITS      : natural := 6;
    constant HM_SIZE      : natural := 2 ** HM_BITS;          -- 64
    constant HM_ADDR_BITS : natural := 2 * HM_BITS;           -- 12

    ----------------------------------------------------------------------
    -- Grid RAMs.  (N - 1) must be a power of two that divides 64, so
    -- the grid spacing on the heightmap is a power of two: 8, 4, 2.
    ----------------------------------------------------------------------
    constant GRID1_N : natural := 9;      -- RAM1    81 B
    constant GRID2_N : natural := 17;     -- RAM2   289 B
    constant GRID3_N : natural := 33;     -- RAM3 1,089 B

    ----------------------------------------------------------------------
    -- Octave combiner.  Weights sum to 256, so the divide is ">> 8".
    -- Then a contrast stretch about 128 by STRETCH_NUM / 4.
    ----------------------------------------------------------------------
    constant WEIGHT1     : natural := 160;
    constant WEIGHT2     : natural := 64;
    constant WEIGHT3     : natural := 32;
    constant STRETCH_NUM : natural := 7;

    ----------------------------------------------------------------------
    -- Coordinate mapper: screen pixel -> heightmap cell without dividers.
    --     hx = floor(x * 64 / 640) = (x * 205)  >> 11   for x < 640
    --     hy = floor(y * 64 / 480) = (y * 8739) >> 16   for y < 480
    -- Exact over the whole screen; the testbench checks this against a
    -- real division, and so does the Python model.
    ----------------------------------------------------------------------
    constant CM_X_MUL   : natural := 205;
    constant CM_X_SHIFT : natural := 11;
    constant CM_Y_MUL   : natural := 8739;
    constant CM_Y_SHIFT : natural := 16;

    ----------------------------------------------------------------------
    -- Colour mapper biome bands, on the 8-bit height.  Inside a band the
    -- colour is lerped from BAND_LO to BAND_HI.
    ----------------------------------------------------------------------
    constant N_BANDS : natural := 7;
    type nat_array_t is array (natural range <>) of natural;
    type rgb_t is array (0 to 2) of natural;
    type rgb_array_t is array (natural range <>) of rgb_t;

    --                                         deep  shallow beach grass forest rock snow
    constant BAND_START : nat_array_t(0 to N_BANDS - 1) := (0,   96,  118, 128, 165, 195, 225);
    constant BAND_LO    : rgb_array_t(0 to N_BANDS - 1) := (
        (  8,  24,  80),    -- deep water
        ( 20,  60, 140),    -- shallow water
        (200, 190, 130),    -- beach
        ( 80, 150,  60),    -- grassland
        ( 40, 100,  35),    -- forest
        (110,  95,  80),    -- rock
        (225, 225, 230));   -- snow
    constant BAND_HI    : rgb_array_t(0 to N_BANDS - 1) := (
        ( 20,  60, 140),
        ( 50, 120, 190),
        (225, 215, 160),
        ( 50, 120,  40),
        ( 30,  75,  30),
        (140, 130, 120),
        (255, 255, 255));

    type color_rom_t is array (0 to 255) of std_logic_vector(PIXEL_WIDTH - 1 downto 0);

    ----------------------------------------------------------------------
    -- Functions
    ----------------------------------------------------------------------
    function log2ceil (n : positive) return natural;

    -- log2 of the grid spacing on the heightmap: 3, 2, 1 for 9, 17, 33.
    function grid_step_bits (n : positive) return natural;

    -- Mix the switches and the captured counter into the 24-bit seed.
    -- Shift, rotate, negate -- every step is a bijection on 24 bits, so
    -- for a fixed switch setting each counter value gives its own seed.
    function seed_mix (sw  : std_logic_vector(SW_BITS - 1 downto 0);
                       ctr : unsigned(SEED_BITS - 1 downto 0)) return unsigned;

    -- One xorshift32 step: x ^= x << 13; x ^= x >> 17; x ^= x << 5.
    function xorshift32 (s : unsigned(31 downto 0)) return unsigned;

    -- a + floor((b - a) * t / 256).  Result always between a and b.
    function lerp8 (a, b, t : unsigned(7 downto 0)) return unsigned;

    -- The 256-entry colour ROM, computed at elaboration time.
    function build_color_rom return color_rom_t;

end package terrain_pkg;


package body terrain_pkg is

    function log2ceil (n : positive) return natural is
        variable r : natural := 0;
        variable v : natural := 1;
    begin
        while v < n loop
            v := v * 2;
            r := r + 1;
        end loop;
        return r;
    end function log2ceil;

    function grid_step_bits (n : positive) return natural is
    begin
        assert 2 ** log2ceil(n - 1) = n - 1 and n - 1 <= HM_SIZE
            report "grid size - 1 must be a power of two <= HM_SIZE"
            severity failure;
        return HM_BITS - log2ceil(n - 1);
    end function grid_step_bits;

    function seed_mix (sw  : std_logic_vector(SW_BITS - 1 downto 0);
                       ctr : unsigned(SEED_BITS - 1 downto 0)) return unsigned is
        variable s : unsigned(SEED_BITS - 1 downto 0);
        variable x : unsigned(SEED_BITS - 1 downto 0);
    begin
        -- 1. place the switches at both ends: SW in bits 23:14 and 9:0
        s := shift_left(resize(unsigned(sw), SEED_BITS), SEED_BITS - SW_BITS)
             or resize(unsigned(sw), SEED_BITS);
        x := ctr xor s;
        -- 2. rotate, so the counter's fast-changing low bits reach the top
        x := rotate_left(x, 7);
        -- 3. negate (two's complement): carries smear each bit upward
        x := (not x) + 1;
        -- 4. xorshift right: lets the top bits fold back down
        x := x xor shift_right(x, 11);
        return x;
    end function seed_mix;

    function xorshift32 (s : unsigned(31 downto 0)) return unsigned is
        variable x : unsigned(31 downto 0) := s;
    begin
        x := x xor shift_left(x, 13);
        x := x xor shift_right(x, 17);
        x := x xor shift_left(x, 5);
        return x;
    end function xorshift32;

    function lerp8 (a, b, t : unsigned(7 downto 0)) return unsigned is
        variable d : signed(9 downto 0);
        variable p : signed(19 downto 0);
        variable r : signed(9 downto 0);
    begin
        d := signed(resize(b, 10)) - signed(resize(a, 10));   -- -255..255
        p := d * signed(resize(t, 10));                       -- signed product
        r := signed(resize(a, 10)) + resize(shift_right(p, 8), 10);  -- floor
        return unsigned(r(7 downto 0));
    end function lerp8;

    function build_color_rom return color_rom_t is
        variable rom   : color_rom_t;
        variable band  : natural;
        variable width : natural;
        variable inv   : natural;
        variable t     : natural;
        variable c     : unsigned(7 downto 0);
    begin
        for h in 0 to 255 loop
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
            inv := 65536 / width;                     -- per-band constant
            t   := ((h - BAND_START(band)) * inv) / 256;
            if t > 255 then
                t := 255;
            end if;
            for ch in 0 to 2 loop
                c := lerp8(to_unsigned(BAND_LO(band)(ch), 8),
                           to_unsigned(BAND_HI(band)(ch), 8),
                           to_unsigned(t, 8));
                rom(h)(23 - 8 * ch downto 16 - 8 * ch) := std_logic_vector(c);
            end loop;
        end loop;
        return rom;
    end function build_color_rom;

end package body terrain_pkg;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- Terrain generator 2 (128 x 128, smoothed): shared constants and
-- arithmetic.
--
-- Every number here has a twin in model/terrain_model_128.py (or, for the
-- seed and colours, in model/terrain_model.py, which it imports).  Change
-- one, change the other, or the testbench's golden-file check will fail.
--
-- WHAT CHANGED FROM TERRAIN GENERATOR 1
--
--                         v1 (64 x 64)            v2 (this)
--   heightmap             64 x 64, 1 bank         128 x 128, 4 banks
--   grid RAMs             9, 17, 33               9, 17, 33, 65 (2 read ports)
--   octave weights        160, 64, 32             144, 64, 32, 16
--   clocks per cell       4                       2
--   display               nearest cell            bilinear between cells,
--                                                 computed ahead of the raster
--
-- FIXED POINT CONVENTIONS
--
-- Heights, grid values and colour channels are 8-bit unsigned.
-- Interpolation fractions are 8-bit too: t = 0..255 means 0 .. 255/256.
-- lerp8 is the single interpolation primitive used everywhere.
--------------------------------------------------------------------------
package terrain_pkg is

    ----------------------------------------------------------------------
    -- Screen -- same 640 x 480 @ 60 Hz as every other lab
    ----------------------------------------------------------------------
    constant IMG_W       : natural := 640;
    constant IMG_H       : natural := 480;
    constant PIXEL_WIDTH : natural := 24;

    ----------------------------------------------------------------------
    -- Seed: SW_BITS of switches mixed with a free-running counter
    -- captured at the key press, into a SEED_BITS seed shown on HEX5..0.
    -- (Unchanged from v1.)
    ----------------------------------------------------------------------
    constant SW_BITS   : natural := 10;
    constant SEED_BITS : natural := 24;

    ----------------------------------------------------------------------
    -- PRNG (xorshift32).  (Unchanged from v1.)
    ----------------------------------------------------------------------
    constant PRNG_SEED_MIX : unsigned(31 downto 0) := x"9E3779B9";
    constant WARMUP        : natural := 32;

    ----------------------------------------------------------------------
    -- Heightmap: HM_SIZE x HM_SIZE x 8 bit = 16,384 bytes, stored as four
    -- 64 x 64 banks by (row parity, column parity).  See heightmap_bram.
    ----------------------------------------------------------------------
    constant HM_BITS        : natural := 7;
    constant HM_SIZE        : natural := 2 ** HM_BITS;          -- 128
    constant HM_ADDR_BITS   : natural := 2 * HM_BITS;           -- 14
    constant HM_BANK_BITS   : natural := 2 * (HM_BITS - 1);     -- 12 per bank

    type bank_addr_t is array (0 to 3) of std_logic_vector(HM_BANK_BITS - 1 downto 0);
    type bank_data_t is array (0 to 3) of std_logic_vector(7 downto 0);

    ----------------------------------------------------------------------
    -- Grid RAMs.  (N - 1) must be a power of two that divides 128, so the
    -- grid spacing on the heightmap is a power of two: 16, 8, 4, 2.
    ----------------------------------------------------------------------
    constant GRID1_N : natural := 9;      -- RAM1    81 B
    constant GRID2_N : natural := 17;     -- RAM2   289 B
    constant GRID3_N : natural := 33;     -- RAM3 1,089 B
    constant GRID4_N : natural := 65;     -- RAM4 4,225 B

    ----------------------------------------------------------------------
    -- Octave combiner.  Weights sum to 256, so the divide is ">> 8".
    ----------------------------------------------------------------------
    constant WEIGHT1     : natural := 144;
    constant WEIGHT2     : natural := 64;
    constant WEIGHT3     : natural := 32;
    constant WEIGHT4     : natural := 16;
    constant STRETCH_NUM : natural := 7;

    ----------------------------------------------------------------------
    -- Coordinate mapper: screen pixel -> heightmap position, 8.8 fixed
    -- point (integer part = cell, fraction = bilinear weight):
    --     U = (x * 52429) >> 10  ~  x * 128/640 * 256
    --     V = (y * 69906) >> 10  ~  y * 128/480 * 256
    -- Both rounded UP from the exact 52428.8 and 69905.07, so the cell
    -- index equals floor(exact) on every pixel (the Python model checks).
    ----------------------------------------------------------------------
    constant CM_X_MUL : natural := 52429;
    constant CM_Y_MUL : natural := 69906;
    constant CM_SHIFT : natural := 10;

    ----------------------------------------------------------------------
    -- Run-ahead renderer (see coordinate_mapper).
    --   RENDER_DEPTH  pixels allowed in flight + buffered ahead of the
    --                 raster.  Pipeline latency must be <= 4*DEPTH - 2.
    --   RENDER_GUARD  video clocks to wait after vertical blank starts
    --                 before trusting "engine not busy" -- longer than the
    --                 engine takes to see the blank and raise busy.
    ----------------------------------------------------------------------
    constant RENDER_DEPTH : natural := 4;
    constant RENDER_GUARD : natural := 256;

    ----------------------------------------------------------------------
    -- Colour mapper biome bands, on the 8-bit height.  (Unchanged.)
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

    -- log2 of the grid spacing on the heightmap: 4, 3, 2, 1 for 9..65.
    function grid_step_bits (n : positive) return natural;

    function seed_mix (sw  : std_logic_vector(SW_BITS - 1 downto 0);
                       ctr : unsigned(SEED_BITS - 1 downto 0)) return unsigned;

    function xorshift32 (s : unsigned(31 downto 0)) return unsigned;

    -- a + floor((b - a) * t / 256).  Result always between a and b.
    function lerp8 (a, b, t : unsigned(7 downto 0)) return unsigned;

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
        s := shift_left(resize(unsigned(sw), SEED_BITS), SEED_BITS - SW_BITS)
             or resize(unsigned(sw), SEED_BITS);
        x := ctr xor s;
        x := rotate_left(x, 7);
        x := (not x) + 1;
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
        d := signed(resize(b, 10)) - signed(resize(a, 10));
        p := d * signed(resize(t, 10));
        r := signed(resize(a, 10)) + resize(shift_right(p, 8), 10);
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
            inv := 65536 / width;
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

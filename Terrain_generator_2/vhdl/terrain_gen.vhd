library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Terrain generator 2 core: 128 x 128, smoothed.  Two clock domains.
-- STRUCTURAL ONLY.
--
--  ===== engine domain, 50 MHz =====  |  =========== video domain, 100 MHz ===========
--                                     |
--  sw, key0_n                         |   frame_sync, pixel_req (from hdmi)
--      |                              |        |
--  +---v--------------+ seed +------+ |  +-----v-------------+ 4 addresses
--  | input_controller |----->|digit | |  | coordinate_mapper |---------+
--  +--+---------^-----+      |disp  | |  | run-ahead issue,  |         |
--     | seed,   | busy       | x6   | |  | 8.8 map, banking  |         v
--     | start   |            +--+---+ |  +--+----------+-----+  +------------------+
--  +--v---------+----+          |     |     | tx,ty,   | flush  | heightmap_bram   |
--  |  terrain_engine |  hex5..hex0    |     | parity   |        | 4 banks 64x64    |
--  +--------+--------+                |     v          |        | wr 50 / rd 100   |
--           | hm_wr_*  ---------------+--------------------------->                |
--           |                         |  +----------------+     +--------+---------+
--      busy +------------------------>|  | display_interp |<--- 4 heights
--                       (2FF)         |  +-------+--------+
--                                     |          | height
--                                     |  +-------v------+   +------------+
--                                     |  | color_mapper |-->| pixel_fifo |--> pixel (to hdmi)
--                                     |  +--------------+   +------------+
--
-- Crossings between the domains:
--   frame_sync    video -> engine, two flops (input_controller)
--   engine_busy   engine -> video, two flops (coordinate_mapper)
--   the heightmap through the dual-clock banks
--------------------------------------------------------------------------
entity terrain_gen is
    port (
        -- ---- engine domain ----
        clk_engine   : in  std_logic;
        reset_engine : in  std_logic;
        sw           : in  std_logic_vector(SW_BITS - 1 downto 0);
        key0_n       : in  std_logic;
        hex0         : out std_logic_vector(6 downto 0);
        hex1         : out std_logic_vector(6 downto 0);
        hex2         : out std_logic_vector(6 downto 0);
        hex3         : out std_logic_vector(6 downto 0);
        hex4         : out std_logic_vector(6 downto 0);
        hex5         : out std_logic_vector(6 downto 0);
        engine_busy  : out std_logic;

        -- ---- video domain ----
        clk_video    : in  std_logic;
        reset_video  : in  std_logic;
        frame_sync   : in  std_logic;
        pixel_req    : in  std_logic;
        pixel        : out std_logic_vector(PIXEL_WIDTH - 1 downto 0)
    );
end entity terrain_gen;


architecture structural of terrain_gen is

    signal seed  : std_logic_vector(SEED_BITS - 1 downto 0);
    signal start : std_logic;
    signal busy  : std_logic;

    signal hm_wr_en   : std_logic;
    signal hm_wr_addr : std_logic_vector(HM_ADDR_BITS - 1 downto 0);
    signal hm_wr_data : std_logic_vector(7 downto 0);

    signal bank_addr  : bank_addr_t;
    signal bank_data  : bank_data_t;
    signal tx, ty     : unsigned(7 downto 0);
    signal p0x, p0y   : std_logic;
    signal map_valid  : std_logic;
    signal flush      : std_logic;

    signal height       : std_logic_vector(7 downto 0);
    signal height_valid : std_logic;
    signal color        : std_logic_vector(PIXEL_WIDTH - 1 downto 0);
    signal color_valid  : std_logic;

begin

    engine_busy <= busy;

    ----------------------------------------------------------------------
    -- Engine domain
    ----------------------------------------------------------------------
    u_input : entity work.input_controller
        port map (
            clock       => clk_engine,
            reset       => reset_engine,
            sw          => sw,
            key0_n      => key0_n,
            frame_sync  => frame_sync,
            engine_busy => busy,
            seed        => seed,
            start       => start
        );

    u_engine : entity work.terrain_engine
        port map (
            clock      => clk_engine,
            reset      => reset_engine,
            seed       => seed,
            start      => start,
            busy       => busy,
            hm_wr_en   => hm_wr_en,
            hm_wr_addr => hm_wr_addr,
            hm_wr_data => hm_wr_data
        );

    -- The full 24-bit mixed seed on HEX5..HEX0, one hex digit each.
    u_hex0 : entity work.digit_display
        port map (clock => clk_engine, reset => reset_engine,
                  din => seed(3 downto 0), dout => hex0);
    u_hex1 : entity work.digit_display
        port map (clock => clk_engine, reset => reset_engine,
                  din => seed(7 downto 4), dout => hex1);
    u_hex2 : entity work.digit_display
        port map (clock => clk_engine, reset => reset_engine,
                  din => seed(11 downto 8), dout => hex2);
    u_hex3 : entity work.digit_display
        port map (clock => clk_engine, reset => reset_engine,
                  din => seed(15 downto 12), dout => hex3);
    u_hex4 : entity work.digit_display
        port map (clock => clk_engine, reset => reset_engine,
                  din => seed(19 downto 16), dout => hex4);
    u_hex5 : entity work.digit_display
        port map (clock => clk_engine, reset => reset_engine,
                  din => seed(23 downto 20), dout => hex5);

    ----------------------------------------------------------------------
    -- The crossing
    ----------------------------------------------------------------------
    u_heightmap : entity work.heightmap_bram
        port map (
            wr_clock => clk_engine,
            wr_en    => hm_wr_en,
            wr_addr  => hm_wr_addr,
            wr_data  => hm_wr_data,
            rd_clock => clk_video,
            rd_addr  => bank_addr,
            rd_data  => bank_data
        );

    ----------------------------------------------------------------------
    -- Video domain: run-ahead smoothed renderer
    ----------------------------------------------------------------------
    u_coord : entity work.coordinate_mapper
        port map (
            clock       => clk_video,
            reset       => reset_video,
            frame_sync  => frame_sync,
            pixel_req   => pixel_req,
            engine_busy => busy,
            rd_addr     => bank_addr,
            tx          => tx,
            ty          => ty,
            p0x         => p0x,
            p0y         => p0y,
            valid       => map_valid,
            flush       => flush
        );

    u_interp : entity work.display_interp
        port map (
            clock     => clk_video,
            reset     => reset_video,
            bank_data => bank_data,
            tx        => tx,
            ty        => ty,
            p0x       => p0x,
            p0y       => p0y,
            in_valid  => map_valid,
            height    => height,
            out_valid => height_valid
        );

    u_color : entity work.color_mapper
        port map (
            clock     => clk_video,
            reset     => reset_video,
            height    => height,
            in_valid  => height_valid,
            pixel     => color,
            out_valid => color_valid
        );

    u_fifo : entity work.pixel_fifo
        port map (
            clock     => clk_video,
            reset     => reset_video,
            flush     => flush,
            wr_en     => color_valid,
            wr_data   => color,
            pixel_req => pixel_req,
            pixel     => pixel
        );

end architecture structural;

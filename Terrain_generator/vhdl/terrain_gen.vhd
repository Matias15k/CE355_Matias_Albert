library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Terrain generator core.  Two clock domains.  STRUCTURAL ONLY.
--
--  ======== engine domain, 50 MHz ========  |  ====== video domain, 100 MHz ======
--                                           |
--  sw, key0_n                               |             frame_sync, pixel_req
--      |                                    |                    |   (from hdmi)
--  +---v--------------+ seed  +---------+   |           +--------v----------+
--  | input_controller |------>| digit   |   |           | coordinate_mapper |
--  |  sync, edge,     |       | display |   |           +--------+----------+
--  |  arm, launch     |       |   x6    |-->hex5..hex0  |        | rd_addr
--  +--+--------^------+       +---------+   |           |        v
--     | seed,  | busy  ^ frame_sync (2FF)   |   +-------+------------------+
--     | start  |       +--------------------+---| heightmap_bram 64x64x8   |
--  +--v--------+-----+   hm_wr_*            |   | write: 50 MHz            |
--  |  terrain_engine |------------------------->| read:  100 MHz           |
--  +-----------------+                      |   +-------+------------------+
--                                           |           | height
--                                           |   +-------v------+
--                                           |   | color_mapper |---> pixel (to hdmi)
--                                           |   +--------------+
--
-- Everything that can be simulated is in here; the PLL and the HDMI
-- controller are outside, in terrain_gen_system.  The testbench drives
-- frame_sync / pixel_req itself, exactly as Lab 4's did.
--
-- Only two things cross between the domains:
--   frame_sync   video -> engine, a level, through two flops
--   the heightmap               through the dual-clock BRAM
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
    signal hm_rd_addr : std_logic_vector(HM_ADDR_BITS - 1 downto 0);
    signal height     : std_logic_vector(7 downto 0);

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

    -- The full 24-bit mixed seed on HEX5..HEX0, one hex digit each.  It
    -- identifies the map completely: give it to the Python model
    -- (--seed 0x......) to redraw what is on the screen.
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
            rd_addr  => hm_rd_addr,
            rd_data  => height
        );

    ----------------------------------------------------------------------
    -- Video domain: HDMI rendering engine (minus the provided controller)
    ----------------------------------------------------------------------
    u_coord : entity work.coordinate_mapper
        port map (
            clock      => clk_video,
            reset      => reset_video,
            frame_sync => frame_sync,
            pixel_req  => pixel_req,
            rd_addr    => hm_rd_addr
        );

    u_color : entity work.color_mapper
        port map (
            clock  => clk_video,
            height => height,
            pixel  => pixel
        );

end architecture structural;

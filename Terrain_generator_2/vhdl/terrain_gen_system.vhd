library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Terrain generator: board top level (DE25-Standard).  STRUCTURAL ONLY.
--
--                         +--------------- terrain_gen ----------------+
--   sw(9:0) ------------->|                                            |--> hex5..hex0
--   key0_n -------------->|  input_controller, terrain_engine,         |
--                         |  heightmap_bram, coordinate_mapper,        |
--                         |  color_mapper, digit_display x3            |
--                         +--^--------------^-----------------+--------+
--                            | clk_engine   | clk_video       | pixel  ^ frame_sync,
--                            | 50 MHz       | 100 MHz         v        | pixel_req
--   clk_50 --> +-------------+--------------+-+         +-------------+------+
--              |         TERRAIN_PLL          |         |       hdmi         |--> hdmi_tx_*
--              |  outclk_0 50 MHz  (engine)   |         |  640x480 @ 60 Hz   |<-> hdmi_i2c_*
--              |  outclk_1 100 MHz (video)    |-------->|  PIX_DIV = 4       |
--              +--------------+---------------+         +--------------------+
--                             | locked
--   reset_n --> not --> or -->+--> reset_sync x2 --> reset_engine, reset_video
--
-- CLOCKS -- AND WHY THE VIDEO SIDE IS 100 MHz, NOT 25
--
-- hdmi.vhd has no separate pixel clock: it divides its input clock by
-- PIX_DIV and uses that as a clock ENABLE (25 MHz here), and it needs
-- `pixel` valid on the very edge it raises pixel_req.  The smoothed
-- rendering path is six clocks deep, so v2 computes pixels AHEAD of the
-- raster into a small FIFO (see coordinate_mapper).  The faster video
-- clock is what lets that pipeline stay ahead: at PIX_DIV = 4 a pixel is
-- consumed every 4 clocks, and a 4-deep run-ahead covers up to 14 clocks
-- of latency.  It also gives the 4 heightmap banks a whole clock per read.
--
-- The terrain engine keeps the 50 MHz of the architecture diagram.  Both
-- come from the same PLL.  The design does not rely on that -- every
-- crossing is synchronized -- but it does mean the two clocks start
-- together when the PLL locks.
--
-- RESET
--
-- Held while the button is down OR the PLL is not locked, then released
-- separately, and synchronously, in each domain.
--------------------------------------------------------------------------
entity terrain_gen_system is
    port (
        clk_50       : in    std_logic;                      -- CLOCK2_50
        reset_n      : in    std_logic;                      -- CPU_RESET_n

        sw           : in    std_logic_vector(9 downto 0);   -- base seed
        key0_n       : in    std_logic;                      -- KEY0: new terrain

        hex0         : out   std_logic_vector(6 downto 0);
        hex1         : out   std_logic_vector(6 downto 0);
        hex2         : out   std_logic_vector(6 downto 0);
        hex3         : out   std_logic_vector(6 downto 0);
        hex4         : out   std_logic_vector(6 downto 0);
        hex5         : out   std_logic_vector(6 downto 0);

        hdmi_tx_clk  : out   std_logic;
        hdmi_tx_d    : out   std_logic_vector(23 downto 0);
        hdmi_tx_hs   : out   std_logic;
        hdmi_tx_vs   : out   std_logic;
        hdmi_tx_de   : out   std_logic;
        hdmi_tx_int  : in    std_logic;                      -- active low

        hdmi_i2c_scl : out   std_logic;
        hdmi_i2c_sda : inout std_logic
    );
end entity terrain_gen_system;


architecture structural of terrain_gen_system is

    constant VIDEO_FREQUENCY : natural := 100_000_000;
    constant PIX_DIV         : natural := 4;          -- 100 MHz / 4 = 25 MHz

    ----------------------------------------------------------------------
    -- PLL: Quartus IP (syn/TERRAIN_PLL.ip), 50 MHz in.
    ----------------------------------------------------------------------
    component TERRAIN_PLL is
        port (
            refclk   : in  std_logic;
            locked   : out std_logic;
            rst      : in  std_logic;
            outclk_0 : out std_logic;     -- 50 MHz, terrain engine
            outclk_1 : out std_logic      -- 100 MHz, video
        );
    end component;

    component hdmi is
        generic (
            CLK_FREQUENCY : natural := 100_000_000;
            PIX_DIV  : natural := 4;
            H_ACTIVE : natural := 640;
            V_ACTIVE : natural := 480
        );
        port (
            clock       : in    std_logic;
            reset       : in    std_logic;
            frame_sync  : out   std_logic;
            pixel_req   : out   std_logic;
            pixel       : in    std_logic_vector(23 downto 0);
            hdmi_tx_clk : out   std_logic;
            hdmi_tx_d   : out   std_logic_vector(23 downto 0);
            hdmi_tx_hs  : out   std_logic;
            hdmi_tx_vs  : out   std_logic;
            hdmi_tx_de  : out   std_logic;
            hdmi_tx_int : in    std_logic;
            i2c_scl     : out   std_logic;
            i2c_sda     : inout std_logic
        );
    end component;

    signal clk_engine, clk_video : std_logic;
    signal pll_locked            : std_logic;
    signal reset_async           : std_logic;
    signal reset_engine          : std_logic;
    signal reset_video           : std_logic;

    signal frame_sync : std_logic;
    signal pixel_req  : std_logic;
    signal pixel      : std_logic_vector(23 downto 0);

begin

    ----------------------------------------------------------------------
    -- Clocks and resets
    ----------------------------------------------------------------------
    u_pll : TERRAIN_PLL
        port map (
            refclk   => clk_50,
            locked   => pll_locked,
            rst      => '0',
            outclk_0 => clk_engine,
            outclk_1 => clk_video
        );

    reset_async <= (not reset_n) or (not pll_locked);

    u_reset_engine : entity work.reset_sync
        port map (clock => clk_engine, reset_in => reset_async,
                  reset_out => reset_engine);

    u_reset_video : entity work.reset_sync
        port map (clock => clk_video, reset_in => reset_async,
                  reset_out => reset_video);

    ----------------------------------------------------------------------
    -- Terrain generator core
    ----------------------------------------------------------------------
    u_terrain : entity work.terrain_gen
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
            engine_busy  => open,

            clk_video    => clk_video,
            reset_video  => reset_video,
            frame_sync   => frame_sync,
            pixel_req    => pixel_req,
            pixel        => pixel
        );

    ----------------------------------------------------------------------
    -- HDMI controller (provided)
    ----------------------------------------------------------------------
    u_hdmi : hdmi
        generic map (
            CLK_FREQUENCY => VIDEO_FREQUENCY,
            PIX_DIV       => PIX_DIV,
            H_ACTIVE      => IMG_W,
            V_ACTIVE      => IMG_H
        )
        port map (
            clock       => clk_video,
            reset       => reset_video,
            frame_sync  => frame_sync,
            pixel_req   => pixel_req,
            pixel       => pixel,
            hdmi_tx_clk => hdmi_tx_clk,
            hdmi_tx_d   => hdmi_tx_d,
            hdmi_tx_hs  => hdmi_tx_hs,
            hdmi_tx_vs  => hdmi_tx_vs,
            hdmi_tx_de  => hdmi_tx_de,
            hdmi_tx_int => hdmi_tx_int,
            i2c_scl     => hdmi_i2c_scl,
            i2c_sda     => hdmi_i2c_sda
        );

end architecture structural;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

-- This module ties the terrain engine to the video renderer
-- One side builds the heightmap while the other side reads it, smooths it, and turns it into pixels
-- It also shows the current seed on the six seven-segment displays

entity terrain_gen is
    port (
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
-- This architecture connects the engine-side generator to the video-side renderer


    engine_busy <= busy;
    -- The busy signal is also exposed to the video mapper so it knows when a new heightmap is ready

    u_input : entity work.input_controller
        -- The input controller is the only block that decides when a new seed is accepted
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

    u_heightmap : entity work.heightmap_bram
        -- The heightmap is written by the 50 MHz engine and read by four video-side bank ports

        port map (
            wr_clock => clk_engine,
            wr_en    => hm_wr_en,
            wr_addr  => hm_wr_addr,
            wr_data  => hm_wr_data,
            rd_clock => clk_video,
            rd_addr  => bank_addr,
            rd_data  => bank_data
        );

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
        -- The FIFO decouples the renderer's pipeline from HDMI's pixel request timing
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

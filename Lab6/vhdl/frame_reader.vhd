library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- Frame reader -- the block RAM's display side.
--
--   bram => frame_reader => hdmi
--
-- hdmi asks for one pixel per active clock and expects an answer every
-- time.  This module turns those requests into read addresses and hands
-- the words back.
--
-- WHY THERE IS A BUFFER AT ALL
--
-- hdmi runs a real 640x480 @ 60 Hz raster, so it needs a pixel every
-- 40 ns, forever, with no exceptions.  The renderer upstream cannot do
-- that: every pixel walks through rot_matrix, ray_gen, mat_vec_mult,
-- vector_to_angles and image_reader, each a multi-state machine, and the
-- last of those waits on SDRAM.  Fifteen or more clocks per pixel, and
-- not a constant number.
--
-- The RAM decouples them.  image_reader writes whenever it has something,
-- this module reads whenever the display needs something, and neither
-- ever waits for the other.
--
-- The visible consequence is tearing: catch the renderer mid-frame and
-- the screen shows part of the old one and part of the new.  That is what
-- one buffer buys you.  Two would fix it and cost twice the memory.
--
-- ADDRESSING
--
-- hdmi asks in raster order from the top left, so the address is simply a
-- count of how many pixels it has asked for this frame.  No multiply:
-- row*640 + col is the same number arrived at the hard way.  frame_sync holds
-- the count at zero between frames, which is what keeps this counter and
-- hdmi's own raster counter from drifting apart.
--
-- TIMING
--
-- pixel_valid follows pixel_req by ONE clock.  The counter here and the RAM's
-- own address register are not in series: the RAM latches the value the
-- counter held BEFORE pixel_req advanced it, on that same edge.  So the
-- word is out one clock later, which is comfortably inside the pixel
-- period hdmi allows even at the lowest PIX_DIV.
--------------------------------------------------------------------------
entity frame_reader is
    generic (
        IMG_W       : natural := 640;
        IMG_H       : natural := 480;
        PIXEL_WIDTH : natural := 24;
        ADDR_WIDTH  : natural := 19     -- 640*480 = 307_200 fits in 19 bits
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;

        -- ---- block ram read port ----
        rd_addr   : out std_logic_vector(ADDR_WIDTH - 1 downto 0);
        rd_data   : in  std_logic_vector(PIXEL_WIDTH - 1 downto 0);

        -- ---- hdmi ----
        frame_sync    : in  std_logic;                  -- holds the address at 0
        pixel_req   : in  std_logic;                  -- next active pixel
        pixel     : out std_logic_vector(PIXEL_WIDTH - 1 downto 0);
        pixel_valid : out std_logic
    );
end entity frame_reader;


architecture rtl of frame_reader is

    ----------------------------------------------------------
    -- Constant Declarations
    ----------------------------------------------------------
    constant N_PIXELS : natural := IMG_W * IMG_H;
    
    ----------------------------------------------------------
    -- Signal Declarations
    ----------------------------------------------------------
    signal addr, addr_c   : unsigned(ADDR_WIDTH - 1 downto 0);
    signal valid, valid_c : std_logic;

begin

    -- The counter IS the RAM's read address.  The bram registers it on
    -- the same edge that pixel_req advances the counter, so the RAM sees
    -- the value from BEFORE the increment and its word comes out on dout
    -- one clock later -- exactly when valid is high.
    rd_addr     <= std_logic_vector(addr);
    pixel       <= rd_data;
    pixel_valid <= valid;

    ----------------------------------------------------------------------
    -- Clocked process: the address counter and the delayed request.
    ----------------------------------------------------------------------
    clocked_process : process (clk, reset) is
    begin
        if ( reset = '1' ) then
            addr  <= (others => '0');
            valid <= '0';
        elsif rising_edge(clk) then
            addr  <= addr_c;
            valid <= valid_c;
        end if;
    end process clocked_process;

    ----------------------------------------------------------------------
    -- Combinational process.
    --
    --   frame_sync   park the address at 0 (vertical blanking)
    --   pixel_req    advance, wrapping after the last pixel
    --   valid        pixel_req delayed one clock, when rd_data is ready
    ----------------------------------------------------------------------
    next_process : process (all) is
    begin
        addr_c  <= addr;
        valid_c <= '0';

        if ( frame_sync = '1' ) then
            addr_c <= (others => '0');
        elsif ( pixel_req = '1' ) then
            valid_c <= '1';
            if ( addr = to_unsigned(N_PIXELS - 1, ADDR_WIDTH) ) then
                addr_c <= (others => '0');
            else
                addr_c <= addr + 1;
            end if;
        end if;
    end process next_process;

end architecture rtl;

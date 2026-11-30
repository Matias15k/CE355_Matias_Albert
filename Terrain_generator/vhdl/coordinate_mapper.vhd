library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Coordinate mapper.  Video clock domain (100 MHz).
--
-- Tracks the screen position the HDMI controller will ask for next, and
-- turns it into a heightmap address:
--
--     hx = floor(x * 64 / 640) = (x * 205)  >> 11     (10 pixels per cell)
--     hy = floor(y * 64 / 480) = (y * 8739) >> 16     (7.5 lines per cell)
--
-- Constant multiplies and a shift, no divider.  Both are exact over the
-- whole screen (see terrain_pkg).
--
-- HANDSHAKE (see hdmi.vhd)
--
--   frame_sync  high through vertical blanking: hold the position at 0,0
--   pixel_req   one clock, on the same edge hdmi latches `pixel`
--
-- pixel_req is when the CURRENT pixel is consumed, so x/y advance to the
-- next one right then.  The pipeline behind this block then has until the
-- next pixel_req -- PIX_DIV = 4 clocks -- to have that pixel ready:
--
--     edge t     pixel_req: x/y advance
--     edge t+1   rd_addr registered here
--     edge t+2   heightmap BRAM output registered
--     edge t+3   colour ROM output registered
--     edge t+4   next pixel_req: hdmi latches it          3 stages, 4 clocks
--------------------------------------------------------------------------
entity coordinate_mapper is
    port (
        clock      : in  std_logic;
        reset      : in  std_logic;
        frame_sync : in  std_logic;
        pixel_req  : in  std_logic;
        rd_addr    : out std_logic_vector(HM_ADDR_BITS - 1 downto 0)
    );
end entity coordinate_mapper;


architecture rtl of coordinate_mapper is
    signal x : unsigned(9 downto 0);
    signal y : unsigned(9 downto 0);
begin

    counters : process (clock, reset) is
    begin
        if ( reset = '1' ) then
            x <= (others => '0');
            y <= (others => '0');
        elsif rising_edge(clock) then
            if ( frame_sync = '1' ) then
                x <= (others => '0');
                y <= (others => '0');
            elsif ( pixel_req = '1' ) then
                if ( x = IMG_W - 1 ) then
                    x <= (others => '0');
                    y <= y + 1;
                else
                    x <= x + 1;
                end if;
            end if;
        end if;
    end process counters;


    map_address : process (clock, reset) is
        variable px : unsigned(19 downto 0);     -- x * 205  < 2^18
        variable py : unsigned(23 downto 0);     -- y * 8739 < 2^23
    begin
        if ( reset = '1' ) then
            rd_addr <= (others => '0');
        elsif rising_edge(clock) then
            px := resize(x * to_unsigned(CM_X_MUL, 10), 20);
            py := resize(y * to_unsigned(CM_Y_MUL, 14), 24);
            rd_addr <= std_logic_vector(
                           py(CM_Y_SHIFT + HM_BITS - 1 downto CM_Y_SHIFT) &
                           px(CM_X_SHIFT + HM_BITS - 1 downto CM_X_SHIFT));
        end if;
    end process map_address;

end architecture rtl;

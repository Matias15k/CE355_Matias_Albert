library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pixel_pkg.all;

--------------------------------------------------------------------------
-- Filter: cartoonify.
--
-- A cartoon is large areas of flat colour with dark outlines, so this is
-- two filters in one:
--
-- 1. OUTLINES.  The same edge test as filter_edge, including remembering
--    the previous pixel's brightness, and for the same reason only
--    updating that memory when valid_in = '1'.  An edge is drawn
--    PIXEL_BLACK.
--
-- 2. FLAT COLOUR (posterize).  Away from an edge, each channel is
--    rounded to the nearest of L = 2**POSTER_BITS evenly spaced levels,
--    then scaled back to 0..255:
--
--        n  = (v * (L - 1) + 127) / 255     which level is closest
--        v' = (n * 255) / (L - 1)           back to the 0..255 range
--
--    With the default POSTER_BITS = 2 that is four levels, 0, 85, 170
--    and 255.  The +127 is half of 255, which turns the truncating
--    divide into round-to-nearest.  Every divisor is a constant, so the
--    dividers are divide-by-constant circuits.
--------------------------------------------------------------------------
entity filter_cartoonify is
    generic (
        EDGE_LEVEL  : natural := 24;
        POSTER_BITS : natural := 2
    );
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;                       -- async, active high

        data_in   : in  std_logic_vector(19 downto 0);   -- RGB686
        valid_in  : in  std_logic;

        data_out  : out std_logic_vector(23 downto 0);   -- 8:8:8
        valid_out : out std_logic
    );
end entity filter_cartoonify;


architecture rtl of filter_cartoonify is

    constant LEVELS : natural := 2 ** POSTER_BITS;

    -- The previous pixel's brightness.
    signal prev_gray : unsigned(7 downto 0);

    ----------------------------------------------------------------------
    -- Round one channel to the nearest of LEVELS levels and scale it back
    -- up to 0..255.
    ----------------------------------------------------------------------
    function posterize (v : byte_t) return byte_t is
        variable vi : natural range 0 to 255;
        variable n  : natural range 0 to LEVELS - 1;
        variable vo : natural range 0 to 255;
    begin
        vi := to_integer(unsigned(v));
        n  := (vi * (LEVELS - 1) + 127) / 255;
        vo := (n * 255) / (LEVELS - 1);
        return std_logic_vector(to_unsigned(vo, 8));
    end function posterize;

begin

    clocked_process: process (reset, clock) is
        variable p    : pixel_t;
        variable sum  : unsigned(9 downto 0);
        variable gray : unsigned(9 downto 0);
        variable diff : unsigned(7 downto 0);
        variable q    : pixel_t;
    begin
        if ( reset = '1' ) then
            data_out  <= (others => '0');
            valid_out <= '0';
            prev_gray <= (others => '0');
        elsif rising_edge(clock) then
            valid_out <= valid_in;

            if ( valid_in = '1' ) then
                p := unpack686(data_in);

                -- Brightness and edge test, exactly as filter_edge.
                sum  := resize(unsigned(p.r), 10)
                      + resize(unsigned(p.g), 10)
                      + resize(unsigned(p.b), 10);
                gray := sum / 3;

                if gray(7 downto 0) >= prev_gray then
                    diff := gray(7 downto 0) - prev_gray;
                else
                    diff := prev_gray - gray(7 downto 0);
                end if;

                if diff > EDGE_LEVEL then
                    data_out <= pack888(PIXEL_BLACK);
                else
                    q.r := posterize(p.r);
                    q.g := posterize(p.g);
                    q.b := posterize(p.b);
                    data_out <= pack888(q);
                end if;

                prev_gray <= gray(7 downto 0);
            end if;
        end if;
    end process clocked_process;

end architecture rtl;

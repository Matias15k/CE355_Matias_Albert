library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pixel_pkg.all;

--------------------------------------------------------------------------
-- Filter: edge detection.
--
-- The first filter that REMEMBERS something: the previous pixel's
-- brightness.  Along a row the brightness barely changes on a flat
-- surface and jumps at an edge, so
--
--     change = | gray(this pixel) - gray(previous pixel) |
--
-- and a change above EDGE_LEVEL is an edge, drawn PIXEL_BLACK.  Anything
-- else is PIXEL_WHITE, so the result reads like a pen sketch.  Comparing
-- only along the row finds vertical edges, not horizontal ones.
--
-- WHY THE MEMORY ONLY UPDATES ON valid_in.  The system clock runs four
-- times faster than the pixel rate, so for three clocks out of four
-- data_in is still the SAME pixel.  If prev_gray loaded on every clock it
-- would hold this pixel's own brightness by the time the next one
-- arrived, the difference would always be zero, and no edge would ever
-- be found.  Loading it only when valid_in = '1' makes "previous" mean
-- the previous pixel, not the previous clock.
--
-- The first pixel of a row is compared with the last pixel of the row
-- above, because that is the pixel that came before it.  At most that
-- marks one pixel at the left border.
--------------------------------------------------------------------------
entity filter_edge is
    generic (
        EDGE_LEVEL : natural := 24
    );
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;                       -- async, active high

        data_in   : in  std_logic_vector(19 downto 0);   -- RGB686
        valid_in  : in  std_logic;

        data_out  : out std_logic_vector(23 downto 0);   -- 8:8:8
        valid_out : out std_logic
    );
end entity filter_edge;


architecture rtl of filter_edge is

    -- The previous pixel's brightness.
    signal prev_gray : unsigned(7 downto 0);

begin

    clocked_process: process (reset, clock) is
        variable p    : pixel_t;
        variable sum  : unsigned(9 downto 0);
        variable gray : unsigned(9 downto 0);
        variable diff : unsigned(7 downto 0);
    begin
        if ( reset = '1' ) then
            data_out  <= (others => '0');
            valid_out <= '0';
            prev_gray <= (others => '0');
        elsif rising_edge(clock) then
            valid_out <= valid_in;

            if ( valid_in = '1' ) then
                p := unpack686(data_in);

                sum  := resize(unsigned(p.r), 10)
                      + resize(unsigned(p.g), 10)
                      + resize(unsigned(p.b), 10);
                gray := sum / 3;

                -- Absolute difference, subtracting the smaller from the
                -- larger so it never goes negative.
                if gray(7 downto 0) >= prev_gray then
                    diff := gray(7 downto 0) - prev_gray;
                else
                    diff := prev_gray - gray(7 downto 0);
                end if;

                if diff > EDGE_LEVEL then
                    data_out <= pack888(PIXEL_BLACK);
                else
                    data_out <= pack888(PIXEL_WHITE);
                end if;

                prev_gray <= gray(7 downto 0);
            end if;
        end if;
    end process clocked_process;

end architecture rtl;

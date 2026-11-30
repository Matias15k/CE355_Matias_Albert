library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pixel_pkg.all;

--------------------------------------------------------------------------
-- Filter: grayscale.
--
-- A gray pixel has equal red, green and blue, so every channel is
-- replaced with the pixel's brightness, the plain average of the three:
--
--     gray = (R + G + B) / 3
--
-- The sum reaches 3 x 255 = 765, which needs 10 bits, so each channel is
-- widened to 10 bits BEFORE the add.  Adding at 8 bits would wrap every
-- bright pixel round to a dark one.
--
-- The divide by 3 is a real divider circuit (3 is not a power of two).
-- It is a divide by a constant, so it is cheap next to a general one,
-- but it is the most expensive thing in this file -- see the resource
-- report.  The quotient is at most 255, so it always fits back in 8 bits.
--
-- Same six ports, same one clock of latency as every other filter.
--------------------------------------------------------------------------
entity filter_gray is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;                       -- async, active high

        data_in   : in  std_logic_vector(19 downto 0);   -- RGB686
        valid_in  : in  std_logic;

        data_out  : out std_logic_vector(23 downto 0);   -- 8:8:8
        valid_out : out std_logic
    );
end entity filter_gray;


architecture rtl of filter_gray is
begin

    clocked_process: process (reset, clock) is
        variable p    : pixel_t;
        variable sum  : unsigned(9 downto 0);
        variable gray : unsigned(9 downto 0);
        variable q    : pixel_t;
    begin
        if ( reset = '1' ) then
            data_out  <= (others => '0');
            valid_out <= '0';
        elsif rising_edge(clock) then
            valid_out <= valid_in;

            if ( valid_in = '1' ) then
                p := unpack686(data_in);

                sum  := resize(unsigned(p.r), 10)
                      + resize(unsigned(p.g), 10)
                      + resize(unsigned(p.b), 10);
                gray := sum / 3;

                q.r := std_logic_vector(gray(7 downto 0));
                q.g := std_logic_vector(gray(7 downto 0));
                q.b := std_logic_vector(gray(7 downto 0));

                data_out <= pack888(q);
            end if;
        end if;
    end process clocked_process;

end architecture rtl;

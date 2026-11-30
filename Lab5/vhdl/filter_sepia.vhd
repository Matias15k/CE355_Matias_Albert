library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pixel_pkg.all;

--------------------------------------------------------------------------
-- Filter: sepia.
--
-- Each output channel is a weighted mix of all three inputs:
--
--     R' = 0.393 R + 0.769 G + 0.189 B
--     G' = 0.349 R + 0.686 G + 0.168 B
--     B' = 0.272 R + 0.534 G + 0.131 B
--
-- FIXED POINT.  There is no floating point in hardware, so every
-- coefficient is scaled by 256 and rounded to an integer, the products
-- are summed, and the sum is shifted right 8 bits to undo the scaling:
--
--     R' = (100 R + 197 G + 48 B) / 256
--     G' = ( 89 R + 176 G + 43 B) / 256
--     B' = ( 70 R + 137 G + 34 B) / 256
--
-- WIDTHS.  An 8-bit channel times an 8-bit coefficient is a 16-bit
-- product; three of them summed reach 345 x 255 = 87_975, which needs
-- 17 bits.  Every product is resized to 18 bits before the add, so the
-- sum cannot overflow.
--
-- SATURATION.  The red row's coefficients add up to 345 / 256 = 1.35,
-- so a bright pixel produces a result above 255.  Truncating that to 8
-- bits would wrap a white highlight round to a dark one, so anything
-- above 255 is clamped to 255 instead.  The green row sums to 308 / 256
-- and can overflow too; only blue (241 / 256) never does, but all three
-- are saturated the same way so the code does not depend on it.
--------------------------------------------------------------------------
entity filter_sepia is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;                       -- async, active high

        data_in   : in  std_logic_vector(19 downto 0);   -- RGB686
        valid_in  : in  std_logic;

        data_out  : out std_logic_vector(23 downto 0);   -- 8:8:8
        valid_out : out std_logic
    );
end entity filter_sepia;


architecture rtl of filter_sepia is

    -- Coefficients x 256, rounded.
    constant RR : unsigned(7 downto 0) := to_unsigned(100, 8);
    constant RG : unsigned(7 downto 0) := to_unsigned(197, 8);
    constant RB : unsigned(7 downto 0) := to_unsigned( 48, 8);

    constant GR : unsigned(7 downto 0) := to_unsigned( 89, 8);
    constant GG : unsigned(7 downto 0) := to_unsigned(176, 8);
    constant GB : unsigned(7 downto 0) := to_unsigned( 43, 8);

    constant BR : unsigned(7 downto 0) := to_unsigned( 70, 8);
    constant BG : unsigned(7 downto 0) := to_unsigned(137, 8);
    constant BB : unsigned(7 downto 0) := to_unsigned( 34, 8);

    ----------------------------------------------------------------------
    -- One output channel: three products, widened to 18 bits, summed,
    -- divided by 256, and saturated to 255.
    ----------------------------------------------------------------------
    function mix (r, g, b    : unsigned(7 downto 0);
                  cr, cg, cb : unsigned(7 downto 0)) return byte_t is
        variable sum    : unsigned(17 downto 0);
        variable scaled : unsigned(9 downto 0);
    begin
        sum := resize(cr * r, 18)
             + resize(cg * g, 18)
             + resize(cb * b, 18);

        -- Divide by 256: drop the low 8 bits.
        scaled := sum(17 downto 8);

        if scaled > 255 then
            return (others => '1');                     -- saturate
        else
            return std_logic_vector(scaled(7 downto 0));
        end if;
    end function mix;

begin

    clocked_process: process (reset, clock) is
        variable p       : pixel_t;
        variable r, g, b : unsigned(7 downto 0);
        variable q       : pixel_t;
    begin
        if ( reset = '1' ) then
            data_out  <= (others => '0');
            valid_out <= '0';
        elsif rising_edge(clock) then
            valid_out <= valid_in;

            if ( valid_in = '1' ) then
                p := unpack686(data_in);
                r := unsigned(p.r);
                g := unsigned(p.g);
                b := unsigned(p.b);

                q.r := mix(r, g, b, RR, RG, RB);
                q.g := mix(r, g, b, GR, GG, GB);
                q.b := mix(r, g, b, BR, BG, BB);

                data_out <= pack888(q);
            end if;
        end if;
    end process clocked_process;

end architecture rtl;

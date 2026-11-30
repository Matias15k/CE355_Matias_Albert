library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pixel_pkg.all;

--------------------------------------------------------------------------
-- Filter: invert.
--
-- Every channel is replaced with its opposite, a photographic negative:
--
--     R' = 255 - R,   G' = 255 - G,   B' = 255 - B
--
-- The channel is treated as unsigned and is between 0 and 255, so the
-- result is always between 0 and 255 too and fits in 8 bits.  (255 - v
-- is the same as inverting every bit, which is what synthesis builds.)
--------------------------------------------------------------------------
entity filter_invert is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;                       -- async, active high

        data_in   : in  std_logic_vector(19 downto 0);   -- RGB686
        valid_in  : in  std_logic;

        data_out  : out std_logic_vector(23 downto 0);   -- 8:8:8
        valid_out : out std_logic
    );
end entity filter_invert;


architecture rtl of filter_invert is

    constant MAX_VAL : unsigned(7 downto 0) := to_unsigned(255, 8);

begin

    clocked_process: process (reset, clock) is
        variable p : pixel_t;
        variable q : pixel_t;
    begin
        if ( reset = '1' ) then
            data_out  <= (others => '0');
            valid_out <= '0';
        elsif rising_edge(clock) then
            valid_out <= valid_in;

            if ( valid_in = '1' ) then
                p := unpack686(data_in);

                q.r := std_logic_vector(MAX_VAL - unsigned(p.r));
                q.g := std_logic_vector(MAX_VAL - unsigned(p.g));
                q.b := std_logic_vector(MAX_VAL - unsigned(p.b));

                data_out <= pack888(q);
            end if;
        end if;
    end process clocked_process;

end architecture rtl;

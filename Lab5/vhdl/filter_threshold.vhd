library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pixel_pkg.all;

--------------------------------------------------------------------------
-- Filter: threshold.
--
-- Pure black and white.  The brightness is computed exactly as in the
-- grayscale filter, (R + G + B) / 3 with a 10-bit sum, and the pixel is
-- PIXEL_WHITE if that is above THRESHOLD and PIXEL_BLACK otherwise.
--
-- THRESHOLD is a generic so the level can be changed from the instance
-- without editing this file.
--------------------------------------------------------------------------
entity filter_threshold is
    generic (
        THRESHOLD : natural := 100
    );
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;                       -- async, active high

        data_in   : in  std_logic_vector(19 downto 0);   -- RGB686
        valid_in  : in  std_logic;

        data_out  : out std_logic_vector(23 downto 0);   -- 8:8:8
        valid_out : out std_logic
    );
end entity filter_threshold;


architecture rtl of filter_threshold is
begin

    clocked_process: process (reset, clock) is
        variable p    : pixel_t;
        variable sum  : unsigned(9 downto 0);
        variable gray : unsigned(9 downto 0);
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

                if gray > THRESHOLD then
                    data_out <= pack888(PIXEL_WHITE);
                else
                    data_out <= pack888(PIXEL_BLACK);
                end if;
            end if;
        end if;
    end process clocked_process;

end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pixel_pkg.all;

--------------------------------------------------------------------------
-- Filter: colour swap.
--
-- Red and blue exchange places; green is unchanged.  A red object turns
-- blue and a blue sky turns orange.
--
-- This is pure wiring -- no logic at all, just a different order of the
-- same bits.  The only hardware in this file is the output register that
-- every filter has, which keeps the one clock of latency uniform.
--------------------------------------------------------------------------
entity filter_swap is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;                       -- async, active high

        data_in   : in  std_logic_vector(19 downto 0);   -- RGB686
        valid_in  : in  std_logic;

        data_out  : out std_logic_vector(23 downto 0);   -- 8:8:8
        valid_out : out std_logic
    );
end entity filter_swap;


architecture rtl of filter_swap is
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
                q := (r => p.b, g => p.g, b => p.r);
                data_out <= pack888(q);
            end if;
        end if;
    end process clocked_process;

end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

-- This module combines the four smoothed terrain layers
-- It applies their weights, stretches the contrast, and writes one final height value

entity octave_combiner is
    port (
        clock    : in  std_logic;
        reset    : in  std_logic;

        o1, o2, o3, o4 : in unsigned(7 downto 0);
        in_addr  : in  unsigned(HM_ADDR_BITS - 1 downto 0);
        in_valid : in  std_logic;

        wr_en    : out std_logic;
        wr_addr  : out std_logic_vector(HM_ADDR_BITS - 1 downto 0);
        wr_data  : out std_logic_vector(7 downto 0)
    );
end entity octave_combiner;


architecture rtl of octave_combiner is
    -- The four octaves describe the same terrain at different scales
    -- The larger grids provide broad shapes while the smaller details add variation
begin
    process (clock, reset) is
    -- The weighted average is stretched around the midpoint to use more of the 8-bit height range
    -- Values outside the legal range are clamped before they are written

        variable acc : unsigned(15 downto 0);
        variable h   : signed(10 downto 0);
        variable s   : signed(13 downto 0);
    begin
        if ( reset = '1' ) then
            wr_en   <= '0';
            wr_addr <= (others => '0');
            wr_data <= (others => '0');
        elsif rising_edge(clock) then
            acc := resize(o1 * to_unsigned(WEIGHT1, 8), 16)
                 + resize(o2 * to_unsigned(WEIGHT2, 8), 16)
                 + resize(o3 * to_unsigned(WEIGHT3, 8), 16)
                 + resize(o4 * to_unsigned(WEIGHT4, 8), 16);

            h := signed(resize(acc(15 downto 8), 11)) - 128;
            s := resize(shift_right(h * to_signed(STRETCH_NUM, 4), 2), 14) + 128;

            if ( s < 0 ) then
                wr_data <= (others => '0');
            elsif ( s > 255 ) then
                wr_data <= (others => '1');
            else
                wr_data <= std_logic_vector(s(7 downto 0));
            end if;

            wr_en   <= in_valid;
            wr_addr <= std_logic_vector(in_addr);
        end if;
    end process;
end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- This module turns an 8-bit terrain height into a 24-bit RGB color
-- A lookup table assigns colors for water, beach, grass, forest, rock, and snow
-- The output is registered for the video pipeline
--------------------------------------------------------------------------
entity color_mapper is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;
        height    : in  std_logic_vector(7 downto 0);
        in_valid  : in  std_logic;
        pixel     : out std_logic_vector(PIXEL_WIDTH - 1 downto 0);
        out_valid : out std_logic
    );
end entity color_mapper;

architecture rtl of color_mapper is
    constant COLOR_ROM : color_rom_t := build_color_rom;
begin
    rom : process (clock) is
    begin
        if rising_edge(clock) then
            pixel <= COLOR_ROM(to_integer(unsigned(height)));
        end if;
    end process rom;

    valid_reg : process (clock, reset) is
    begin
        if ( reset = '1' ) then
            out_valid <= '0';
        elsif rising_edge(clock) then
            out_valid <= in_valid;
        end if;
    end process valid_reg;
end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Colour mapper.  Video clock domain (100 MHz).
--
-- Height (8 bit) in, 24-bit RGB out, through a 256-entry ROM.
--
-- The ROM contents are computed at elaboration time by build_color_rom
-- in terrain_pkg from the biome band table (deep water, shallow water,
-- beach, grassland, forest, rock, snow), lerping within each band.  So
-- retuning the colours means editing the table, not a hex file -- and
-- there is no divide or band compare in the hardware, just one lookup.
--
-- Registered output: one clock of latency.
--------------------------------------------------------------------------
entity color_mapper is
    port (
        clock  : in  std_logic;
        height : in  std_logic_vector(7 downto 0);
        pixel  : out std_logic_vector(PIXEL_WIDTH - 1 downto 0)
    );
end entity color_mapper;

architecture rtl of color_mapper is
    constant COLOR_ROM : color_rom_t := build_color_rom;
begin
    process (clock) is
    begin
        if rising_edge(clock) then
            pixel <= COLOR_ROM(to_integer(unsigned(height)));
        end if;
    end process;
end architecture rtl;

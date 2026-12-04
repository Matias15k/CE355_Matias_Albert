library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

-- This module changes an 8-bit terrain height into an RGB pixel
-- A small lookup table gives different colors to water, land, rock, and snow
-- The result is registered so it fits neatly into the video pipeline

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
    -- The ROM is built once from the color bands in terrain_pkg
    -- That keeps the pixel path to one table lookup instead of several comparisons and arithmetic operations
    constant COLOR_ROM : color_rom_t := build_color_rom;
begin
    rom : process (clock) is
    -- A height of zero selects the first entry and 255 selects the last entry
    -- The registered output gives the rest of the video pipeline a predictable one-clock delay

    begin
        if rising_edge(clock) then
            pixel <= COLOR_ROM(to_integer(unsigned(height)));
        end if;
    end process rom;

    -- The valid flag is delayed with the pixel so they stay together
    valid_reg : process (clock, reset) is

    begin
        if ( reset = '1' ) then
            out_valid <= '0';
        elsif rising_edge(clock) then
            out_valid <= in_valid;
        end if;
    end process valid_reg;
end architecture rtl;

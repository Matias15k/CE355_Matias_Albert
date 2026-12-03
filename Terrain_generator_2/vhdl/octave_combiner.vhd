library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Octave combiner.  Four octaves in, one heightmap write out.
--
--     h  = (o1*144 + o2*64 + o3*32 + o4*16) >> 8      weights sum to 256
--     h' = clamp(128 + ((h - 128) * 7 >> 2), 0, 255)   contrast stretch
--
-- All constant multiplies (144 = 128 + 16; the rest are shifts).  One
-- register stage.
--------------------------------------------------------------------------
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
begin
    process (clock, reset) is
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

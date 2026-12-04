library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

-- This module smooths the heightmap while it is being displayed
-- It blends the four nearby height values based on the pixel's position
-- The result goes to the color mapper

entity display_interp is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;

        bank_data : in  bank_data_t;               -- one clock after rd_addr
        tx, ty    : in  unsigned(7 downto 0);      -- aligned with rd_addr
        p0x, p0y  : in  std_logic;
        in_valid  : in  std_logic;

        height    : out std_logic_vector(7 downto 0);
        out_valid : out std_logic
    );
end entity display_interp;


architecture rtl of display_interp is
    signal d1_tx, d1_ty   : unsigned(7 downto 0);
    signal d1_p0x, d1_p0y : std_logic;
    signal d1_valid       : std_logic;

    signal top, bot  : unsigned(7 downto 0);
    signal i1_ty     : unsigned(7 downto 0);
    signal i1_valid  : std_logic;

    function bank_of (py, px : std_logic) return natural is
    -- The heightmap is stored by row and column parity
    -- This function tells the renderer which bank contains a requested corner
    begin
        if py = '1' then
            if px = '1' then return 3; else return 2; end if;
        else
            if px = '1' then return 1; else return 0; end if;
        end if;
    end function bank_of;
begin

    -- The first stage delays the coordinates while the bank data arrives
    -- The next stages blend the four neighboring heights
    process (clock, reset) is

        variable h00, h10, h01, h11 : unsigned(7 downto 0);
    begin
        if ( reset = '1' ) then
            d1_tx <= (others => '0');  d1_ty <= (others => '0');
            d1_p0x <= '0';  d1_p0y <= '0';  d1_valid <= '0';
            top <= (others => '0');  bot <= (others => '0');
            i1_ty <= (others => '0');  i1_valid <= '0';
            height <= (others => '0');  out_valid <= '0';
        elsif rising_edge(clock) then
            d1_tx    <= tx;
            d1_ty    <= ty;
            d1_p0x   <= p0x;
            d1_p0y   <= p0y;
            d1_valid <= in_valid;

            h00 := unsigned(bank_data(bank_of(d1_p0y,     d1_p0x)));
            h10 := unsigned(bank_data(bank_of(d1_p0y,     not d1_p0x)));
            h01 := unsigned(bank_data(bank_of(not d1_p0y, d1_p0x)));
            h11 := unsigned(bank_data(bank_of(not d1_p0y, not d1_p0x)));
            top      <= lerp8(h00, h10, d1_tx);
            bot      <= lerp8(h01, h11, d1_tx);
            i1_ty    <= d1_ty;
            i1_valid <= d1_valid;

            height    <= std_logic_vector(lerp8(top, bot, i1_ty));
            out_valid <= i1_valid;
        end if;
    end process;

end architecture rtl;

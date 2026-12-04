library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

-- This FIFO holds pixels that were calculated before HDMI needs them
-- It lets the renderer work ahead while still sending pixels out in order

entity pixel_fifo is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;
        flush     : in  std_logic;

        wr_en     : in  std_logic;
        wr_data   : in  std_logic_vector(PIXEL_WIDTH - 1 downto 0);

        pixel_req : in  std_logic;
        pixel     : out std_logic_vector(PIXEL_WIDTH - 1 downto 0)
    );
end entity pixel_fifo;


architecture rtl of pixel_fifo is
    constant DEPTH : natural := 8;
    type mem_t is array (0 to DEPTH - 1) of std_logic_vector(PIXEL_WIDTH - 1 downto 0);
    signal mem    : mem_t;
    signal rd_ptr : unsigned(2 downto 0);
    signal wr_ptr : unsigned(2 downto 0);
    signal count  : natural range 0 to DEPTH;
begin

    -- Pixels are written as soon as they are ready and read when HDMI asks for them
    -- A write advances wr_ptr and a read advances rd_ptr
    -- The count controls full and empty behavior and prevents either side from moving too far ahead
    process (clock, reset) is

        variable do_wr, do_rd : boolean;
    begin
        if ( reset = '1' ) then
            mem    <= (others => (others => '0'));
            rd_ptr <= (others => '0');
            wr_ptr <= (others => '0');
            count  <= 0;
        elsif rising_edge(clock) then
            if ( flush = '1' ) then
                rd_ptr <= (others => '0');
                wr_ptr <= (others => '0');
                count  <= 0;
            else
                do_wr := wr_en = '1' and count < DEPTH;
                do_rd := pixel_req = '1' and count > 0;

                if ( do_wr ) then
                    mem(to_integer(wr_ptr)) <= wr_data;
                    wr_ptr <= wr_ptr + 1;
                end if;
                if ( do_rd ) then
                    rd_ptr <= rd_ptr + 1;
                end if;

                if ( do_wr and not do_rd ) then
                    count <= count + 1;
                elsif ( do_rd and not do_wr ) then
                    count <= count - 1;
                end if;
            end if;
        end if;
    end process;

    pixel <= mem(to_integer(rd_ptr));

end architecture rtl;

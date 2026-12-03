library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Heightmap BRAM: 128 x 128 x 8 bit as FOUR 64 x 64 banks, DUAL CLOCK.
--
--     write port   wr_clock = 50 MHz engine clock   one cell per write
--     read ports   rd_clock = 100 MHz video clock   four cells per clock
--
-- WHY FOUR BANKS
--
-- Smoothing the display needs the four cells around a screen pixel --
-- (hx, hy), (hx+1, hy), (hx, hy+1), (hx+1, hy+1) -- every pixel.  Bank
-- the map by (row parity, column parity):
--
--     bank = 2 * (hy mod 2) + (hx mod 2)      address = (hy / 2, hx / 2)
--
-- Two horizontally adjacent cells always differ in column parity and two
-- vertically adjacent cells in row parity, so the four neighbours are
-- ALWAYS in four different banks: one read port each, all in one clock,
-- no conflicts.  Total storage is the same 16 KB as one big RAM.
--
-- The caller (coordinate_mapper) works out which bank holds which corner
-- and gives each bank its own read address.
--
-- This RAM is the clock domain crossing, as in v1.  The engine only
-- writes during vertical blanking, and the renderer only reads it once
-- the engine has finished, so a cell is never read while being written.
--------------------------------------------------------------------------
entity heightmap_bram is
    port (
        wr_clock : in  std_logic;
        wr_en    : in  std_logic;
        wr_addr  : in  std_logic_vector(HM_ADDR_BITS - 1 downto 0);   -- hy & hx
        wr_data  : in  std_logic_vector(7 downto 0);

        rd_clock : in  std_logic;
        rd_addr  : in  bank_addr_t;                                   -- per bank
        rd_data  : out bank_data_t
    );
end entity heightmap_bram;

architecture rtl of heightmap_bram is

    -- hy = wr_addr(13 downto 7), hx = wr_addr(6 downto 0)
    signal wr_bank      : natural range 0 to 3;
    signal wr_bank_addr : std_logic_vector(HM_BANK_BITS - 1 downto 0);

begin

    wr_bank      <= 2 * to_integer(unsigned(wr_addr(HM_BITS downto HM_BITS)))
                  + to_integer(unsigned(wr_addr(0 downto 0)));
    wr_bank_addr <= wr_addr(HM_ADDR_BITS - 1 downto HM_BITS + 1)       -- hy / 2
                  & wr_addr(HM_BITS - 1 downto 1);                     -- hx / 2

    banks : for b in 0 to 3 generate
        type mem_t is array (0 to 2 ** HM_BANK_BITS - 1) of std_logic_vector(7 downto 0);
        signal mem : mem_t := (others => (others => '0'));
    begin
        write_port : process (wr_clock) is
        begin
            if rising_edge(wr_clock) then
                if ( wr_en = '1' and wr_bank = b ) then
                    mem(to_integer(unsigned(wr_bank_addr))) <= wr_data;
                end if;
            end if;
        end process write_port;

        read_port : process (rd_clock) is
        begin
            if rising_edge(rd_clock) then
                rd_data(b) <= mem(to_integer(unsigned(rd_addr(b))));
            end if;
        end process read_port;
    end generate banks;

end architecture rtl;

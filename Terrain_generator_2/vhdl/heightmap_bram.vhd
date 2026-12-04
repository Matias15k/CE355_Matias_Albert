library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- This module stores the finished 128 by 128 heightmap
-- The map is split into four banks so four neighboring values can be read in parallel
-- The write side uses the 50 MHz engine clock and the read side uses the 100 MHz video clock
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

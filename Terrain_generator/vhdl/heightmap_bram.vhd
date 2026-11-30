library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Heightmap BRAM: 64 x 64 x 8 bit, simple dual port, DUAL CLOCK.
--
-- This RAM is the clock domain crossing between the two engines:
--
--     write port   wr_clock = 50 MHz engine clock   (octave combiner)
--     read port    rd_clock = 100 MHz video clock   (coordinate mapper)
--
-- A block RAM with independent port clocks is the standard, safe way to
-- move a whole array between domains -- no handshake on the data itself.
-- The only rule is not to read an address in the same instant it is being
-- written; that is guaranteed at the system level, because the engine
-- only writes during vertical blanking, when the image is not read.
--
-- Written in Quartus's dual-clock RAM template form so it is inferred as
-- one M20K.  Read latency: one rd_clock.
--------------------------------------------------------------------------
entity heightmap_bram is
    port (
        wr_clock : in  std_logic;
        wr_en    : in  std_logic;
        wr_addr  : in  std_logic_vector(HM_ADDR_BITS - 1 downto 0);
        wr_data  : in  std_logic_vector(7 downto 0);

        rd_clock : in  std_logic;
        rd_addr  : in  std_logic_vector(HM_ADDR_BITS - 1 downto 0);
        rd_data  : out std_logic_vector(7 downto 0)
    );
end entity heightmap_bram;

architecture rtl of heightmap_bram is
    type mem_t is array (0 to 2 ** HM_ADDR_BITS - 1) of std_logic_vector(7 downto 0);
    signal mem : mem_t := (others => (others => '0'));
begin
    write_port : process (wr_clock) is
    begin
        if rising_edge(wr_clock) then
            if ( wr_en = '1' ) then
                mem(to_integer(unsigned(wr_addr))) <= wr_data;
            end if;
        end if;
    end process write_port;

    read_port : process (rd_clock) is
    begin
        if rising_edge(rd_clock) then
            rd_data <= mem(to_integer(unsigned(rd_addr)));
        end if;
    end process read_port;
end architecture rtl;

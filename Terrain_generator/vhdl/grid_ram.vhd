library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- Grid RAM: simple dual port, one clock, registered read.
--
-- Used three times: RAM1 (9 x 9), RAM2 (17 x 17), RAM3 (33 x 33).
-- Written by the grid init FSM, read by one bilinear interpolator.
-- Read latency is one clock: rd_data is mem(rd_addr) from the previous
-- edge.  Written in Quartus's RAM template form so it is inferred as
-- block RAM rather than flip-flops.
--------------------------------------------------------------------------
entity grid_ram is
    generic (
        DEPTH      : positive;
        ADDR_WIDTH : positive
    );
    port (
        clock   : in  std_logic;
        wr_en   : in  std_logic;
        wr_addr : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        wr_data : in  std_logic_vector(7 downto 0);
        rd_addr : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        rd_data : out std_logic_vector(7 downto 0)
    );
end entity grid_ram;

architecture rtl of grid_ram is
    -- Sized to the full address space (DEPTH rounded up to a power of two)
    -- so no bounds check is needed, which would stop RAM inference.
    -- Only the first DEPTH entries are ever written or read.
    type mem_t is array (0 to 2 ** ADDR_WIDTH - 1) of std_logic_vector(7 downto 0);
    signal mem : mem_t := (others => (others => '0'));
begin
    assert DEPTH <= 2 ** ADDR_WIDTH
        report "grid_ram: DEPTH does not fit in ADDR_WIDTH" severity failure;

    process (clock) is
    begin
        if rising_edge(clock) then
            if ( wr_en = '1' ) then
                mem(to_integer(unsigned(wr_addr))) <= wr_data;
            end if;
            rd_data <= mem(to_integer(unsigned(rd_addr)));
        end if;
    end process;
end architecture rtl;

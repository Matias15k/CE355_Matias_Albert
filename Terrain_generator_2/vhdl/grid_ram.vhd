library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- Grid RAM: one write port, TWO read ports, one clock, registered reads.
--
-- Used four times: RAM1 (9 x 9) .. RAM4 (65 x 65).  Written by the grid
-- init FSM, read by one bilinear interpolator.
--
-- WHY TWO READ PORTS
--
-- A bilinear sample needs four grid corners.  With one read port that is
-- four clocks per heightmap cell -- 65,536 clocks for 128 x 128, 1.31 ms
-- at 50 MHz, too close to the 1.44 ms vertical blank.  Two ports read
-- the top and bottom corner of a column together: two clocks per cell,
-- 0.66 ms.
--
-- It is built as two identical copies, both written on every write --
-- a simple dual-port block RAM each, the safest thing to infer.  The
-- grids are small (5.7 KB in all), so the copy costs a few block RAMs.
--------------------------------------------------------------------------
entity grid_ram is
    generic (
        DEPTH      : positive;
        ADDR_WIDTH : positive
    );
    port (
        clock     : in  std_logic;
        wr_en     : in  std_logic;
        wr_addr   : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        wr_data   : in  std_logic_vector(7 downto 0);
        rd_addr_a : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        rd_data_a : out std_logic_vector(7 downto 0);
        rd_addr_b : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        rd_data_b : out std_logic_vector(7 downto 0)
    );
end entity grid_ram;

architecture rtl of grid_ram is
    -- Full address space, so no bounds check (which would stop inference).
    type mem_t is array (0 to 2 ** ADDR_WIDTH - 1) of std_logic_vector(7 downto 0);
    signal mem_a : mem_t := (others => (others => '0'));
    signal mem_b : mem_t := (others => (others => '0'));
begin
    assert DEPTH <= 2 ** ADDR_WIDTH
        report "grid_ram: DEPTH does not fit in ADDR_WIDTH" severity failure;

    copy_a : process (clock) is
    begin
        if rising_edge(clock) then
            if ( wr_en = '1' ) then
                mem_a(to_integer(unsigned(wr_addr))) <= wr_data;
            end if;
            rd_data_a <= mem_a(to_integer(unsigned(rd_addr_a)));
        end if;
    end process copy_a;

    copy_b : process (clock) is
    begin
        if rising_edge(clock) then
            if ( wr_en = '1' ) then
                mem_b(to_integer(unsigned(wr_addr))) <= wr_data;
            end if;
            rd_data_b <= mem_b(to_integer(unsigned(rd_addr_b)));
        end if;
    end process copy_b;
end architecture rtl;

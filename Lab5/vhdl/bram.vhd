

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

--------------------------------------------------------------------------
-- Simple dual-port block RAM: one write port, one read port, one clock.
--
-- Read latency: ONE clock.  The read address is registered, and the
-- memory lookup itself is combinational.  Read that number out of this
-- file rather than guessing it -- everything downstream depends on it.
--
-- The array is sized from BRAM_BUFFER_SIZE, not 2**BRAM_ADDR_WIDTH.  At
-- 20 bits wide that is the difference between a 640x480 frame costing
-- 6.14 Mbit and a full 2**19 addresses costing 10.5 Mbit -- and the
-- device only has 7.33 Mbit, so sizing it the lazy way does not fit.
--------------------------------------------------------------------------
entity bram is
generic
(
	constant BRAM_BUFFER_SIZE : integer := 1024;
	constant BRAM_ADDR_WIDTH : integer := 10;
	constant BRAM_DATA_WIDTH : integer := 32
);
port
(
	signal clock : in std_logic;
	signal rd_addr : in std_logic_vector ((BRAM_ADDR_WIDTH - 1) downto 0);
	signal wr_addr : in std_logic_vector ((BRAM_ADDR_WIDTH - 1) downto 0);
	signal wr_en : in std_logic;
	signal dout : out std_logic_vector ((BRAM_DATA_WIDTH - 1) downto 0);
	signal din : in std_logic_vector ((BRAM_DATA_WIDTH - 1) downto 0)
);
end entity bram;


architecture behavior of bram is 
    ------------------------------------------------------------------------
    -- Type and signal declarations
    ------------------------------------------------------------------------
    type ram_t is array (0 to BRAM_BUFFER_SIZE - 1)
        of std_logic_vector((BRAM_DATA_WIDTH - 1) downto 0);

    signal ram : ram_t;

    -- The registered read address.  This register IS the one clock of
    -- read latency, and it is what lets Quartus map the array onto M20K
    -- blocks: an M20K has its address register built in, so a memory
    -- read through a registered address fits it exactly.
    signal rd_addr_reg : std_logic_vector((BRAM_ADDR_WIDTH - 1) downto 0)
        := (others => '0');

begin

    ------------------------------------------------------------------------
    -- Clocked read and write process.
    --
    -- NO RESET.  A reset on the array (or on the read path) cannot be
    -- built from M20K blocks, so Quartus would fall back to building
    -- 6 Mbit of memory out of logic, which does not fit.
    --
    -- Writes outside the buffer are dropped rather than wrapped: the
    -- address bus reaches 2**19 but the array stops at 307_199, and a
    -- camera that sent a few extra pixels must not land in some other
    -- row of the picture.
    ------------------------------------------------------------------------
    ram_process : process (clock) is
    begin
        if rising_edge(clock) then
            if (wr_en = '1') and
               (to_integer(unsigned(wr_addr)) < BRAM_BUFFER_SIZE) then
                ram(to_integer(unsigned(wr_addr))) <= din;
            end if;

            rd_addr_reg <= rd_addr;
        end if;
    end process ram_process;

    -- The lookup itself is combinational on the registered address, so
    -- dout holds the word for the address presented one clock earlier.
    dout <= ram(to_integer(unsigned(rd_addr_reg)));

end architecture behavior;

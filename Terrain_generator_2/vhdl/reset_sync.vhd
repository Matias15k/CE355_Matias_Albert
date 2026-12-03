library ieee;
use ieee.std_logic_1164.all;

--------------------------------------------------------------------------
-- Reset synchronizer: asynchronous assert, synchronous release.
--
-- There are two clock domains, and each needs its reset to let go on one
-- of ITS edges -- otherwise half the flops in a domain can leave reset a
-- cycle before the other half.  One of these per domain.
--------------------------------------------------------------------------
entity reset_sync is
    port (
        clock     : in  std_logic;
        reset_in  : in  std_logic;     -- async, active high
        reset_out : out std_logic      -- async assert, sync release
    );
end entity reset_sync;

architecture rtl of reset_sync is
    signal r1, r2 : std_logic;
    attribute preserve : boolean;
    attribute preserve of r1, r2 : signal is true;
begin
    process (clock, reset_in) is
    begin
        if ( reset_in = '1' ) then
            r1 <= '1';
            r2 <= '1';
        elsif rising_edge(clock) then
            r1 <= '0';
            r2 <= r1;
        end if;
    end process;

    reset_out <= r2;
end architecture rtl;

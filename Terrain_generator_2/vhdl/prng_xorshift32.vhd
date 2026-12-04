library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

-- This module produces repeatable pseudo-random values from a seed
-- It uses a small 32-bit xorshift circuit and exposes one random byte at a time

entity prng_xorshift32 is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;
        load      : in  std_logic;
        seed      : in  std_logic_vector(SEED_BITS - 1 downto 0);
        step      : in  std_logic;
        rand_byte : out std_logic_vector(7 downto 0)
    );
end entity prng_xorshift32;

architecture rtl of prng_xorshift32 is
    signal state : unsigned(31 downto 0);
    signal nxt   : unsigned(31 downto 0);
begin
    nxt <= xorshift32(state);
    -- nxt is calculated continuously so the byte produced by the next step is already available

    -- load mixes the user seed into a nonzero state
    -- step commits the next xorshift value and lets the grid initializer consume its top byte
    process (clock, reset) is

    begin
        if ( reset = '1' ) then
            state <= PRNG_SEED_MIX;
        elsif rising_edge(clock) then
            if ( load = '1' ) then
                state <= resize(unsigned(seed), 32) xor PRNG_SEED_MIX;
            elsif ( step = '1' ) then
                state <= nxt;
            end if;
        end if;
    end process;

    rand_byte <= std_logic_vector(nxt(31 downto 24));
end architecture rtl;

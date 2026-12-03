library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- PRNG: 32-bit xorshift (Marsaglia, shifts 13 / 17 / 5).
--
-- Period 2^32 - 1, three XOR-shift levels of logic, no multipliers.
--
--   load   state <= seed xor PRNG_SEED_MIX   (24-bit seed: top byte is
--          always 0x9E, so the state can never be zero)
--   step   state <= xorshift32(state)
--
-- rand_byte is the top byte of the state AFTER the next step, available
-- combinationally.  So in the cycle that steps, rand_byte is already the
-- value that step produces, and the grid FSM can write it to RAM in the
-- same cycle: one random byte per clock.
--------------------------------------------------------------------------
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

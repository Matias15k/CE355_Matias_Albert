library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Input controller.  Engine clock domain (50 MHz).
--
-- Decides WHEN a new terrain is generated and WITH WHAT SEED.
--
--   * A 24-bit counter runs freely on the 50 MHz clock, wrapping every
--     0.34 s.  It is the entropy source: nobody can time a key press to
--     20 ns, so the value it holds when KEY0 goes down is random.
--   * KEY0 pressed: the switches and the counter are captured.  Every
--     press arms a generation -- even with the switches unchanged, the
--     counter makes it a new seed.
--   * After reset: a generation is armed with counter = 0, so the seed
--     depends on the switches alone.  Power-up is reproducible: the same
--     switches always come up on the same map.
--   * An armed generation starts on the next RISING edge of frame_sync,
--     i.e. the start of vertical blanking, and only then is the mix
--     computed and the seed register (and display) updated.  Generation
--     takes ~360 us and blanking lasts 1.44 ms, so the heightmap is
--     rewritten entirely while nothing is drawn -- no tearing.
--
--     seed = seed_mix(sw, counter)        see terrain_pkg:
--            xor -> rotate -> negate -> xorshift, all bijections
--
-- WHY THERE IS NO DEBOUNCER
--
-- A bouncing key produces several falling edges within a few
-- milliseconds.  Each one re-captures the switches and the counter; the
-- generation itself only happens at the next frame boundary, so the last
-- bounce before it simply wins.  The bounce even adds a little entropy.
--
-- CLOCK DOMAIN CROSSINGS
--
-- sw and key0_n come from the board and frame_sync from the 100 MHz video
-- domain.  All three go through two flip-flops before they are used.
-- The switches are 10 independent bits, which is safe here because they
-- are human-speed: they are only ever captured on a key press, long after
-- they stopped moving.
--------------------------------------------------------------------------
entity input_controller is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;                     -- async, active high

        sw          : in  std_logic_vector(SW_BITS - 1 downto 0);
        key0_n      : in  std_logic;                     -- active low
        frame_sync  : in  std_logic;                     -- from video domain
        engine_busy : in  std_logic;

        seed        : out std_logic_vector(SEED_BITS - 1 downto 0);
        start       : out std_logic                      -- one clock wide
    );
end entity input_controller;


architecture rtl of input_controller is

    signal sw_meta,  sw_sync  : std_logic_vector(SW_BITS - 1 downto 0);
    signal key_meta, key_sync, key_prev : std_logic;
    signal fs_meta,  fs_sync,  fs_prev  : std_logic;

    signal entropy   : unsigned(SEED_BITS - 1 downto 0);   -- free running

    signal cap_sw    : std_logic_vector(SW_BITS - 1 downto 0);
    signal cap_ctr   : unsigned(SEED_BITS - 1 downto 0);
    signal seed_reg  : unsigned(SEED_BITS - 1 downto 0);
    signal pending   : std_logic;     -- a generation is armed
    signal reset_gen : std_logic;     -- the armed one is the power-up load

    -- Keep the synchronizer pairs as plain registers: no retiming or
    -- shift-register extraction through them.
    attribute preserve : boolean;
    attribute preserve of sw_meta, sw_sync, key_meta, key_sync,
                          fs_meta, fs_sync : signal is true;

begin

    synchronize : process (clock, reset) is
    begin
        if ( reset = '1' ) then
            sw_meta  <= (others => '0');
            sw_sync  <= (others => '0');
            key_meta <= '1';
            key_sync <= '1';
            fs_meta  <= '0';
            fs_sync  <= '0';
        elsif rising_edge(clock) then
            sw_meta  <= sw;
            sw_sync  <= sw_meta;
            key_meta <= key0_n;
            key_sync <= key_meta;
            fs_meta  <= frame_sync;
            fs_sync  <= fs_meta;
        end if;
    end process synchronize;


    entropy_counter : process (clock, reset) is
    begin
        if ( reset = '1' ) then
            entropy <= (others => '0');
        elsif rising_edge(clock) then
            entropy <= entropy + 1;
        end if;
    end process entropy_counter;


    control : process (clock, reset) is
        variable key_pressed  : boolean;
        variable vblank_start : boolean;
    begin
        if ( reset = '1' ) then
            key_prev  <= '1';
            fs_prev   <= '0';
            cap_sw    <= (others => '0');
            cap_ctr   <= (others => '0');
            seed_reg  <= (others => '0');
            pending   <= '1';              -- generate once after reset
            reset_gen <= '1';
            start     <= '0';
        elsif rising_edge(clock) then
            key_prev <= key_sync;
            fs_prev  <= fs_sync;
            start    <= '0';

            key_pressed  := key_prev = '1' and key_sync = '0';
            vblank_start := fs_prev = '0' and fs_sync = '1';

            if ( vblank_start and pending = '1' and engine_busy = '0' ) then
                if ( reset_gen = '1' ) then
                    -- power-up: the switches alone, counter taken as 0
                    seed_reg <= seed_mix(sw_sync, (others => '0'));
                else
                    seed_reg <= seed_mix(cap_sw, cap_ctr);
                end if;
                pending   <= '0';
                reset_gen <= '0';
                start     <= '1';
            end if;

            -- After the launch above, so a press on that very same clock
            -- re-arms (last assignment wins) and runs next frame.
            if ( key_pressed and reset_gen = '0' ) then
                cap_sw  <= sw_sync;
                cap_ctr <= entropy;
                pending <= '1';
            end if;
        end if;
    end process control;

    seed <= std_logic_vector(seed_reg);

end architecture rtl;

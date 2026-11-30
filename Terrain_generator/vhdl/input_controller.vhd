library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Input controller.  Engine clock domain (50 MHz).
--
-- Decides WHEN a new terrain is generated and WITH WHAT SEED.
--
--   * After reset: the switches are loaded at the first vertical blank,
--     so the board comes up showing whatever seed the switches say.
--   * KEY0 pressed: the switches are captured.  If they differ from the
--     seed on screen, a generation is armed; if not, nothing happens.
--   * An armed generation starts on the next RISING edge of frame_sync,
--     i.e. the start of vertical blanking.  Generation takes ~360 us and
--     blanking lasts 1.44 ms, so the heightmap is rewritten entirely
--     while nothing is being drawn -- no tearing, no double buffer.
--
-- WHY THERE IS NO DEBOUNCER
--
-- A bouncing key produces several falling edges in a few milliseconds.
-- Each one just re-captures the same switch value; the generation itself
-- only happens at the next frame boundary.  Bounce is therefore invisible
-- by construction.  The last press before the frame boundary wins.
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

        sw          : in  std_logic_vector(SEED_BITS - 1 downto 0);
        key0_n      : in  std_logic;                     -- active low
        frame_sync  : in  std_logic;                     -- from video domain
        engine_busy : in  std_logic;

        seed        : out std_logic_vector(SEED_BITS - 1 downto 0);
        start       : out std_logic                      -- one clock wide
    );
end entity input_controller;


architecture rtl of input_controller is

    signal sw_meta,  sw_sync  : std_logic_vector(SEED_BITS - 1 downto 0);
    signal key_meta, key_sync, key_prev : std_logic;
    signal fs_meta,  fs_sync,  fs_prev  : std_logic;

    signal seed_reg   : std_logic_vector(SEED_BITS - 1 downto 0);
    signal next_seed  : std_logic_vector(SEED_BITS - 1 downto 0);
    signal pending    : std_logic;     -- a generation is armed
    signal from_reset : std_logic;     -- the armed one is the power-up load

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


    control : process (clock, reset) is
        variable key_pressed  : boolean;
        variable vblank_start : boolean;
    begin
        if ( reset = '1' ) then
            key_prev   <= '1';
            fs_prev    <= '0';
            seed_reg   <= (others => '0');
            next_seed  <= (others => '0');
            pending    <= '1';             -- generate once after reset
            from_reset <= '1';
            start      <= '0';
        elsif rising_edge(clock) then
            key_prev <= key_sync;
            fs_prev  <= fs_sync;
            start    <= '0';

            key_pressed  := key_prev = '1' and key_sync = '0';
            vblank_start := fs_prev = '0' and fs_sync = '1';

            if ( key_pressed and from_reset = '0' ) then
                next_seed <= sw_sync;
                if ( sw_sync /= seed_reg ) then
                    pending <= '1';
                else
                    pending <= '0';        -- switched back: cancel
                end if;
            end if;

            if ( vblank_start and pending = '1' and engine_busy = '0' ) then
                if ( from_reset = '1' ) then
                    seed_reg <= sw_sync;
                else
                    seed_reg <= next_seed;
                end if;
                pending    <= '0';
                from_reset <= '0';
                start      <= '1';
            end if;
        end if;
    end process control;

    seed <= seed_reg;

end architecture rtl;

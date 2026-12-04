library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- This module handles the switches, KEY0, and terrain-generation requests
-- It synchronizes the inputs, captures the switch seed when KEY0 is pressed, and waits for a safe frame boundary before starting generation
-- It also keeps track of the current seed and engine status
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
    -- shift-register extraction through them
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
            -- re-arms (last assignment wins) and runs next frame
            if ( key_pressed and reset_gen = '0' ) then
                cap_sw  <= sw_sync;
                cap_ctr <= entropy;
                pending <= '1';
            end if;
        end if;
    end process control;

    seed <= std_logic_vector(seed_reg);

end architecture rtl;

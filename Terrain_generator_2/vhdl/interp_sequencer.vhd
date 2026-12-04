library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

-- This module visits every cell in the heightmap
-- It supplies coordinates and read phases to the interpolators in the right order
-- It waits a few extra clocks at the end so the pipeline can drain

entity interp_sequencer is
    port (
        clock : in  std_logic;
        reset : in  std_logic;
        start : in  std_logic;

        hx    : out unsigned(HM_BITS - 1 downto 0);
        hy    : out unsigned(HM_BITS - 1 downto 0);
        phase : out std_logic;
        valid : out std_logic;

        busy  : out std_logic
    );
end entity interp_sequencer;


architecture rtl of interp_sequencer is
    constant DRAIN : natural := 8;

    type state_t is (IDLE, SWEEP, FLUSH);
    signal state : state_t;
    signal count : unsigned(2 * HM_BITS downto 0);
    signal drain_count : natural range 0 to DRAIN;
    -- The interpolators and combiner have a few clocks of latency
    -- FLUSH keeps busy high until their final values have reached the heightmap write port
begin

    -- The counter packs the cell coordinates and the read phase into one sequence
    process (clock, reset) is
    -- During SWEEP, the counter visits every cell and cycles through its two read phases
    -- FLUSH is intentionally separate from IDLE so the last pipeline results are not lost
    begin
        if ( reset = '1' ) then
            state       <= IDLE;
            count       <= (others => '0');
            drain_count <= 0;
        elsif rising_edge(clock) then
            case state is
                when IDLE =>
                    count <= (others => '0');
                    if ( start = '1' ) then
                        state <= SWEEP;
                    end if;

                when SWEEP =>
                    if ( count = 2 ** count'length - 1 ) then
                        drain_count <= 0;
                        state       <= FLUSH;
                    end if;
                    count <= count + 1;

                when FLUSH =>
                    if ( drain_count = DRAIN ) then
                        state <= IDLE;
                    else
                        drain_count <= drain_count + 1;
                    end if;
            end case;
        end if;
    end process;

    phase <= count(0);
    hx    <= count(HM_BITS downto 1);
    hy    <= count(2 * HM_BITS downto HM_BITS + 1);
    valid <= '1' when state = SWEEP else '0';
    busy  <= '0' when state = IDLE else '1';

end architecture rtl;

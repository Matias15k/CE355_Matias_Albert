library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Interpolation sequencer.  Drives all three bilinear interpolators in
-- lock step across the 64 x 64 heightmap.
--
-- One 14-bit counter, read as   hy(5:0) & hx(5:0) & phase(1:0)
--
-- Each heightmap cell takes four clocks, one per grid corner:
--     phase 0 -> (gx,   gy  )     phase 1 -> (gx+1, gy  )
--     phase 2 -> (gx,   gy+1)     phase 3 -> (gx+1, gy+1)
-- because each grid RAM has one read port.  4,096 x 4 = 16,384 clocks,
-- 328 us at 50 MHz -- comfortably inside the 1.44 ms vertical blank,
-- which is all that matters, so the simplest schedule wins.
--
-- After the last cell, DRAIN extra clocks let the interpolator and
-- combiner pipelines finish their last heightmap write before busy
-- drops.
--------------------------------------------------------------------------
entity interp_sequencer is
    port (
        clock : in  std_logic;
        reset : in  std_logic;
        start : in  std_logic;

        hx    : out unsigned(HM_BITS - 1 downto 0);
        hy    : out unsigned(HM_BITS - 1 downto 0);
        phase : out unsigned(1 downto 0);
        valid : out std_logic;

        busy  : out std_logic
    );
end entity interp_sequencer;


architecture rtl of interp_sequencer is
    constant DRAIN : natural := 8;      -- > interpolator + combiner latency

    type state_t is (IDLE, SWEEP, FLUSH);
    signal state : state_t;
    signal count : unsigned(2 * HM_BITS + 1 downto 0);
    signal drain_count : natural range 0 to DRAIN;
begin

    process (clock, reset) is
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

    phase <= count(1 downto 0);
    hx    <= count(HM_BITS + 1 downto 2);
    hy    <= count(2 * HM_BITS + 1 downto HM_BITS + 2);
    valid <= '1' when state = SWEEP else '0';
    busy  <= '0' when state = IDLE else '1';

end architecture rtl;

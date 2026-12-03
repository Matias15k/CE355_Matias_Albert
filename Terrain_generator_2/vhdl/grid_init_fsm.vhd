library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Grid Init FSM.  Fills RAM1, RAM2, RAM3 with random bytes.
--
--   IDLE --start--> LOAD --> WARM (WARMUP steps) --> FILL1 (81)
--        --> FILL2 (289) --> FILL3 (1,089) --> FILL4 (4,225) --> DONE --> IDLE
--
-- One byte per clock, row major, RAM1 .. RAM4: the same order the Python
-- model draws them, so the grids match byte for byte.
-- 1 + 32 + 5,684 + 1 = 5,718 clocks, 114 us at 50 MHz.
--
-- grids_ready pulses in DONE; the interpolation sequencer starts on it.
--------------------------------------------------------------------------
entity grid_init_fsm is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        start       : in  std_logic;

        -- ---- PRNG ----
        prng_load   : out std_logic;
        prng_step   : out std_logic;
        rand_byte   : in  std_logic_vector(7 downto 0);

        -- ---- grid RAM write ports (address and data shared) ----
        wr_addr     : out std_logic_vector(log2ceil(GRID4_N * GRID4_N) - 1 downto 0);
        wr_data     : out std_logic_vector(7 downto 0);
        wr_en1      : out std_logic;
        wr_en2      : out std_logic;
        wr_en3      : out std_logic;
        wr_en4      : out std_logic;

        busy        : out std_logic;
        grids_ready : out std_logic
    );
end entity grid_init_fsm;


architecture rtl of grid_init_fsm is

    type state_t is (IDLE, LOAD, WARM, FILL1, FILL2, FILL3, FILL4, DONE);
    signal state : state_t;
    signal count : unsigned(wr_addr'range);

    constant LAST1 : natural := GRID1_N * GRID1_N - 1;
    constant LAST2 : natural := GRID2_N * GRID2_N - 1;
    constant LAST3 : natural := GRID3_N * GRID3_N - 1;
    constant LAST4 : natural := GRID4_N * GRID4_N - 1;

begin

    process (clock, reset) is
    begin
        if ( reset = '1' ) then
            state <= IDLE;
            count <= (others => '0');
        elsif rising_edge(clock) then
            case state is
                when IDLE =>
                    if ( start = '1' ) then
                        state <= LOAD;
                    end if;

                when LOAD =>
                    count <= (others => '0');
                    state <= WARM;

                when WARM =>
                    if ( count = WARMUP - 1 ) then
                        count <= (others => '0');
                        state <= FILL1;
                    else
                        count <= count + 1;
                    end if;

                when FILL1 =>
                    if ( count = LAST1 ) then
                        count <= (others => '0');
                        state <= FILL2;
                    else
                        count <= count + 1;
                    end if;

                when FILL2 =>
                    if ( count = LAST2 ) then
                        count <= (others => '0');
                        state <= FILL3;
                    else
                        count <= count + 1;
                    end if;

                when FILL3 =>
                    if ( count = LAST3 ) then
                        count <= (others => '0');
                        state <= FILL4;
                    else
                        count <= count + 1;
                    end if;

                when FILL4 =>
                    if ( count = LAST4 ) then
                        count <= (others => '0');
                        state <= DONE;
                    else
                        count <= count + 1;
                    end if;

                when DONE =>
                    state <= IDLE;
            end case;
        end if;
    end process;

    prng_load   <= '1' when state = LOAD else '0';
    prng_step   <= '1' when state = WARM or state = FILL1 or
                            state = FILL2 or state = FILL3 or
                            state = FILL4 else '0';

    wr_addr     <= std_logic_vector(count);
    wr_data     <= rand_byte;
    wr_en1      <= '1' when state = FILL1 else '0';
    wr_en2      <= '1' when state = FILL2 else '0';
    wr_en3      <= '1' when state = FILL3 else '0';
    wr_en4      <= '1' when state = FILL4 else '0';

    busy        <= '0' when state = IDLE else '1';
    grids_ready <= '1' when state = DONE else '0';

end architecture rtl;

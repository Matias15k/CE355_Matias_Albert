library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- Filter bank.
--
--   block ram --- rd_data ---+--> filter_pass      --+
--                            +--> filter_a.        --+
--                            +--> filter_b         --+--> mux --> pixel
--                            +--> filter_c         --+     ^      pixel_valid
--                            +--> ...              --+     |
--                                                          |
--   KEY[1:0] --> up/down --> filter_sel -------------------+
--                                |
--                                +--> filter_num  (the number, as bits)
--
--   pixel_req --> counter --> rd_addr --> block ram
--
-- Every filter runs on every pixel and the multiplexer picks one result,
-- so all of them share a single register stage and therefore a single
-- latency.  Switching filters cannot shift the picture sideways.
--
-- TWO KEYS, NOT ONE PER FILTER.  keys_n(0) steps forward and keys_n(1)
-- steps back, both wrapping.  The board has four keys, so a key per
-- filter ran out at four; stepping reaches as many as are built.
--
-- N_FILTERS IS THE TOTAL, PASSTHROUGH INCLUDED, so the list runs 0 to
-- N_FILTERS - 1 and filter 0 is the passthrough.
--
-- Adding a filter: write the entity with the same six ports, add a branch
-- to the generate below, and raise N_FILTERS.
--------------------------------------------------------------------------
entity filters is
    generic (
        IMG_W           : natural := 640;
        IMG_H           : natural := 480;
        ADDR_W          : natural := 19;
        N_FILTERS       : natural := 8;
        DEBOUNCE_TICKS  : natural := 2**20
    );
    port (
        clock   : in  std_logic;
        reset   : in  std_logic;                      -- active high

        -- ---- buttons ----
        -- Two keys, ACTIVE LOW, and they step rather than select:
        --
        --     keys_n(0)   next filter
        --     keys_n(1)   previous filter
        --
        -- Both wrap, so holding one direction walks the whole list and
        -- comes back round.  Two buttons reach any number of filters,
        -- where one-per-filter ran out at the four keys the board has.
        keys_n  : in  std_logic_vector(1 downto 0);

        -- Which filter is showing, as a plain binary number.  What
        -- displays it is somebody else's problem -- this module knows
        -- which filter is selected, not what the board has to show it
        -- on.  Eight bits so the two nibbles fall out as two digits.
        filter_num : out std_logic_vector(7 downto 0);

        -- ---- block ram read port ----
        rd_addr : out std_logic_vector(ADDR_W - 1 downto 0);
        rd_data : in  std_logic_vector(19 downto 0);  -- RGB686

        -- ---- hdmi ----
        frame_sync  : in  std_logic;                      -- holds address at 0
        pixel_req : in  std_logic;                      -- next active pixel

        pixel       : out std_logic_vector(23 downto 0);  -- 8:8:8
        pixel_valid : out std_logic                       -- pixel is this one
    );
end entity filters;


architecture rtl of filters is

    --------------------------------------------------------------------
    -- Filter modules.  Same six ports on every one.
    --
    -- Index -> filter is set by the generate below; N_FILTERS above
    -- defaults to all eight.
    --------------------------------------------------------------------
    component filter_pass is
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            data_in   : in  std_logic_vector(19 downto 0);
            valid_in  : in  std_logic;
            data_out  : out std_logic_vector(23 downto 0);
            valid_out : out std_logic
        );
    end component;

    component filter_gray is
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            data_in   : in  std_logic_vector(19 downto 0);
            valid_in  : in  std_logic;
            data_out  : out std_logic_vector(23 downto 0);
            valid_out : out std_logic
        );
    end component;

    component filter_sepia is
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            data_in   : in  std_logic_vector(19 downto 0);
            valid_in  : in  std_logic;
            data_out  : out std_logic_vector(23 downto 0);
            valid_out : out std_logic
        );
    end component;

    component filter_swap is
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            data_in   : in  std_logic_vector(19 downto 0);
            valid_in  : in  std_logic;
            data_out  : out std_logic_vector(23 downto 0);
            valid_out : out std_logic
        );
    end component;

    component filter_invert is
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            data_in   : in  std_logic_vector(19 downto 0);
            valid_in  : in  std_logic;
            data_out  : out std_logic_vector(23 downto 0);
            valid_out : out std_logic
        );
    end component;

    component filter_threshold is
        generic (
            THRESHOLD : natural := 100
        );
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            data_in   : in  std_logic_vector(19 downto 0);
            valid_in  : in  std_logic;
            data_out  : out std_logic_vector(23 downto 0);
            valid_out : out std_logic
        );
    end component;

    component filter_cartoonify is
        generic (
            EDGE_LEVEL  : natural := 24;
            POSTER_BITS : natural := 2
        );
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            data_in   : in  std_logic_vector(19 downto 0);
            valid_in  : in  std_logic;
            data_out  : out std_logic_vector(23 downto 0);
            valid_out : out std_logic
        );
    end component;

    component filter_edge is
        generic (
            EDGE_LEVEL : natural := 24
        );
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            data_in   : in  std_logic_vector(19 downto 0);
            valid_in  : in  std_logic;
            data_out  : out std_logic_vector(23 downto 0);
            valid_out : out std_logic
        );
    end component;


    --------------------------------------------------------------------
    -- Constants
    --------------------------------------------------------------------
    constant N_PIXELS : natural := IMG_W * IMG_H;

    --------------------------------------------------------------------
    -- Signals
    --------------------------------------------------------------------
    type slv_array is array (natural range <>) of std_logic_vector(23 downto 0);

    signal pixels : slv_array(0 to N_FILTERS - 1);
    signal valids : std_logic_vector(0 to N_FILTERS - 1);

    signal valid_in   : std_logic;

    -- Read address as a raster count, 0 to N_PIXELS - 1.
    signal rd_cnt     : natural range 0 to N_PIXELS - 1;

    -- Which filter is showing.  0 is the passthrough.
    signal filter_sel : natural range 0 to N_FILTERS - 1;
    signal key_cnt    : natural range 0 to DEBOUNCE_TICKS;

    -- The keys after a two-flop synchronizer.  They are asynchronous
    -- human inputs, so nothing looks at them before they have been
    -- through two registers on the system clock.
    signal keys_meta  : std_logic_vector(1 downto 0);
    signal keys_sync  : std_logic_vector(1 downto 0);

begin

    ----------------------------------------------------------------------
    -- Block RAM read address.
    --
    -- A raster counter, 0 to N_PIXELS - 1, stepping once per pixel_req
    -- and parked at 0 while frame_sync is high (between frames).
    --
    -- ALIGNMENT WITH THE RAM.  The counter drives rd_addr directly and
    -- only moves AFTER a request, so on the clock pixel_req is high the
    -- RAM is already being shown the address of the pixel being asked
    -- for.  On that same edge the RAM registers the address and the
    -- counter moves on; one clock later rd_data holds the pixel.
    -- valid_in is pixel_req delayed by exactly that one clock, so it is
    -- high on the one cycle rd_data is the new pixel:
    --
    --     clock k     pixel_req = 1     rd_addr = n
    --     clock k+1   valid_in  = 1     rd_data = pixel n,  rd_addr = n+1
    --
    -- Because the counter starts at 0 after frame_sync, the first
    -- request of a frame returns pixel 0, not pixel 1.
    ----------------------------------------------------------------------
    read_process : process (reset, clock) is
    begin
        if ( reset = '1' ) then
            rd_cnt   <= 0;
            valid_in <= '0';
        elsif rising_edge(clock) then
            valid_in <= '0';

            if ( frame_sync = '1' ) then
                rd_cnt <= 0;
            elsif ( pixel_req = '1' ) then
                valid_in <= '1';
                if ( rd_cnt = N_PIXELS - 1 ) then
                    rd_cnt <= 0;
                else
                    rd_cnt <= rd_cnt + 1;
                end if;
            end if;
        end if;
    end process read_process;

    rd_addr <= std_logic_vector(to_unsigned(rd_cnt, ADDR_W));

    ----------------------------------------------------------------------
    -- The filters: a for-generate over every index, with an if-generate
    -- per index choosing which filter is built there.
    --
    -- Index 0 is the passthrough default and is always built.
    -- The rest are effects rather than diagnostics and follow behind.
    --     0 pass        the camera as it is
    --     1 gray        grayscale image
    --     2 sepia       colour replaced with a known tint
    --     3 swap        red and blue exchanged
    --     4 invert      255 - c on every channel.
    --     5 threshold   White above the level, black below.
    --     6 cartoonify  exaggerates the edges and flattens the colours.
    --     7 edge        shows the edges only, black lines on white.
    --
    -- Lowering N_FILTERS simply stops building the ones past the end.
    -- Raising it past 8 fills the extra slots with passthroughs, so
    -- every entry in pixels / valids always has a driver.
    ----------------------------------------------------------------------
    gen_filters : for i in 0 to N_FILTERS - 1 generate

        gen_pass : if i = 0 generate
            u_filter_pass : filter_pass
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_pass;

        gen_gray : if i = 1 generate
            u_filter_gray : filter_gray
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_gray;

        gen_sepia : if i = 2 generate
            u_filter_sepia : filter_sepia
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_sepia;

        gen_swap : if i = 3 generate
            u_filter_swap : filter_swap
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_swap;

        gen_invert : if i = 4 generate
            u_filter_invert : filter_invert
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_invert;

        gen_threshold : if i = 5 generate
            u_filter_threshold : filter_threshold
                generic map ( THRESHOLD => 100 )
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_threshold;

        gen_cartoonify : if i = 6 generate
            u_filter_cartoonify : filter_cartoonify
                generic map ( EDGE_LEVEL  => 24,
                              POSTER_BITS => 2 )
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_cartoonify;

        gen_edge : if i = 7 generate
            u_filter_edge : filter_edge
                generic map ( EDGE_LEVEL => 24 )
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_edge;

        gen_spare : if i > 7 generate
            u_filter_spare : filter_pass
                port map ( clock     => clock,
                           reset     => reset,
                           data_in   => rd_data,
                           valid_in  => valid_in,
                           data_out  => pixels(i),
                           valid_out => valids(i) );
        end generate gen_spare;

    end generate gen_filters;

    ----------------------------------------------------------------------
    -- Key synchronizer: two flops, reset to "released".
    ----------------------------------------------------------------------
    key_sync_process : process (reset, clock) is
    begin
        if ( reset = '1' ) then
            keys_meta <= (others => '1');
            keys_sync <= (others => '1');
        elsif rising_edge(clock) then
            keys_meta <= keys_n;
            keys_sync <= keys_meta;
        end if;
    end process key_sync_process;

    ----------------------------------------------------------------------
    -- Button select: step the filter index up or down.
    --
    --     keys_n(0)   up       wraps N_FILTERS - 1 -> 0
    --     keys_n(1)   down     wraps 0 -> N_FILTERS - 1
    --
    -- THE COUNTER IS ALSO THE MEMORY OF HAVING FIRED.  It counts while a
    -- key is down and STOPS at DEBOUNCE_TICKS, so the step happens on
    -- the one clock it passes DEBOUNCE_TICKS - 1 and never again while
    -- the finger stays there.  Letting go puts it back to zero, which
    -- arms the next press and is also the debounce: a contact that
    -- chatters back to released restarts the count, so only an UNBROKEN
    -- DEBOUNCE_TICKS of "pressed" ever reaches the step.
    --
    -- Counting is decided for the whole vector, not per key -- a test
    -- per key would let the key that is UP zero the counter while the
    -- one actually held never accumulates.
    --
    -- Both keys down does nothing, which is the honest answer to being
    -- asked to go two ways at once.
    ----------------------------------------------------------------------
    key_process : process (reset, clock) is
    begin
        if ( reset = '1' ) then
            filter_sel <= 0;
            key_cnt    <= 0;
        elsif rising_edge(clock) then
            if ( keys_sync = "11" ) then
                -- Both released: re-arm.
                key_cnt <= 0;
            elsif ( key_cnt < DEBOUNCE_TICKS ) then
                key_cnt <= key_cnt + 1;

                -- The one clock the count passes DEBOUNCE_TICKS - 1.
                if ( key_cnt = DEBOUNCE_TICKS - 1 ) then
                    if ( keys_sync = "10" ) then
                        -- keys_n(0) down: next.
                        if ( filter_sel = N_FILTERS - 1 ) then
                            filter_sel <= 0;
                        else
                            filter_sel <= filter_sel + 1;
                        end if;
                    elsif ( keys_sync = "01" ) then
                        -- keys_n(1) down: previous.
                        if ( filter_sel = 0 ) then
                            filter_sel <= N_FILTERS - 1;
                        else
                            filter_sel <= filter_sel - 1;
                        end if;
                    end if;
                    -- "00": both down, no step.
                end if;
            end if;
            -- key_cnt = DEBOUNCE_TICKS: held, already fired, wait for release.
        end if;
    end process key_process;

    ----------------------------------------------------------------------
    -- Multiplexer to select one of the N_FILTERS pixels.
    --
    -- filter_sel indexes the array directly now -- no priority encoder,
    -- because there is no longer a set of independent keys that could
    -- disagree.  Out of reset it is 0, the passthrough.
    --
    -- pixel and pixel_valid leave the SAME register, so whoever is
    -- reading them can sample both on one edge and always get a matched
    -- pair -- however many stages the read path grows.
    ----------------------------------------------------------------------
    mux_process : process (reset, clock) is
    begin
        if ( reset = '1' ) then
            pixel       <= (others => '0');
            pixel_valid <= '0';
        elsif rising_edge(clock) then
            pixel       <= pixels(filter_sel);
            pixel_valid <= valids(filter_sel);
        end if;
    end process mux_process;

    ----------------------------------------------------------------------
    -- Which filter is selected, on the way out as bits.
    ----------------------------------------------------------------------
    filter_num <= std_logic_vector(to_unsigned(filter_sel, filter_num'length));

end architecture rtl;

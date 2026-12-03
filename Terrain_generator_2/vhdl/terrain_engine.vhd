library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Terrain Generation Engine.  50 MHz.  STRUCTURAL ONLY.
--
--               seed, start
--                    |
--    +------+   +----v----------+  wr_*   +------+ rd x2 +---------------+
--    | PRNG |<->| grid_init_fsm |-------->| RAM1 |------>| bilinear N=9  |--+ o1
--    +------+   +-------+-------+    |    +------+       +---------------+  |
--                       |            +--->| RAM2 |------>| bilinear N=17 |--+ o2
--                       | grids_     |    +------+       +---------------+  |
--                       | ready      +--->| RAM3 |------>| bilinear N=33 |--+ o3
--                       |            |    +------+       +---------------+  |
--                       |            +--->| RAM4 |------>| bilinear N=65 |--+ o4
--                       v                 +------+       +-------^-------+  |
--               +------------------+   hx, hy, phase, valid      |          v
--               | interp_sequencer |-----------------------------+  +----------------+
--               +------------------+                                | octave_combiner|
--                                                                   +-------+--------+
--                                                       hm_wr_en/addr/data  |
--                                                                           v
--                                                       (heightmap banks, in terrain_gen)
--
-- Timeline after start, at 50 MHz:
--     grid fill     5,718 clocks    114 us
--     interpolate  32,768 clocks    655 us   (2 clocks per cell)
--     drain             9 clocks
--     total        ~38,500 clocks   770 us   (vertical blank is 1,440 us)
--------------------------------------------------------------------------
entity terrain_engine is
    port (
        clock      : in  std_logic;
        reset      : in  std_logic;

        seed       : in  std_logic_vector(SEED_BITS - 1 downto 0);
        start      : in  std_logic;
        busy       : out std_logic;

        hm_wr_en   : out std_logic;
        hm_wr_addr : out std_logic_vector(HM_ADDR_BITS - 1 downto 0);
        hm_wr_data : out std_logic_vector(7 downto 0)
    );
end entity terrain_engine;


architecture structural of terrain_engine is

    constant A1 : natural := log2ceil(GRID1_N * GRID1_N);   -- 7
    constant A2 : natural := log2ceil(GRID2_N * GRID2_N);   -- 9
    constant A3 : natural := log2ceil(GRID3_N * GRID3_N);   -- 11
    constant A4 : natural := log2ceil(GRID4_N * GRID4_N);   -- 13

    signal prng_load, prng_step : std_logic;
    signal rand_byte : std_logic_vector(7 downto 0);

    signal g_wr_addr : std_logic_vector(A4 - 1 downto 0);
    signal g_wr_data : std_logic_vector(7 downto 0);
    signal g_wr_en1, g_wr_en2, g_wr_en3, g_wr_en4 : std_logic;

    signal fsm_busy, seq_busy, grids_ready : std_logic;

    signal sq_hx, sq_hy : unsigned(HM_BITS - 1 downto 0);
    signal sq_phase     : std_logic;
    signal sq_valid     : std_logic;

    signal ra1, rb1 : std_logic_vector(A1 - 1 downto 0);
    signal ra2, rb2 : std_logic_vector(A2 - 1 downto 0);
    signal ra3, rb3 : std_logic_vector(A3 - 1 downto 0);
    signal ra4, rb4 : std_logic_vector(A4 - 1 downto 0);
    signal da1, db1, da2, db2, da3, db3, da4, db4 : std_logic_vector(7 downto 0);

    signal o1, o2, o3, o4 : unsigned(7 downto 0);
    signal oct_addr       : unsigned(HM_ADDR_BITS - 1 downto 0);
    signal oct_valid      : std_logic;

begin

    busy <= fsm_busy or seq_busy;

    u_prng : entity work.prng_xorshift32
        port map (
            clock     => clock,
            reset     => reset,
            load      => prng_load,
            seed      => seed,
            step      => prng_step,
            rand_byte => rand_byte
        );

    u_grid_init : entity work.grid_init_fsm
        port map (
            clock       => clock,
            reset       => reset,
            start       => start,
            prng_load   => prng_load,
            prng_step   => prng_step,
            rand_byte   => rand_byte,
            wr_addr     => g_wr_addr,
            wr_data     => g_wr_data,
            wr_en1      => g_wr_en1,
            wr_en2      => g_wr_en2,
            wr_en3      => g_wr_en3,
            wr_en4      => g_wr_en4,
            busy        => fsm_busy,
            grids_ready => grids_ready
        );

    ----------------------------------------------------------------------
    -- Grid RAMs (two read ports each)
    ----------------------------------------------------------------------
    u_ram1 : entity work.grid_ram
        generic map (DEPTH => GRID1_N * GRID1_N, ADDR_WIDTH => A1)
        port map (clock => clock, wr_en => g_wr_en1,
                  wr_addr => g_wr_addr(A1 - 1 downto 0), wr_data => g_wr_data,
                  rd_addr_a => ra1, rd_data_a => da1,
                  rd_addr_b => rb1, rd_data_b => db1);

    u_ram2 : entity work.grid_ram
        generic map (DEPTH => GRID2_N * GRID2_N, ADDR_WIDTH => A2)
        port map (clock => clock, wr_en => g_wr_en2,
                  wr_addr => g_wr_addr(A2 - 1 downto 0), wr_data => g_wr_data,
                  rd_addr_a => ra2, rd_data_a => da2,
                  rd_addr_b => rb2, rd_data_b => db2);

    u_ram3 : entity work.grid_ram
        generic map (DEPTH => GRID3_N * GRID3_N, ADDR_WIDTH => A3)
        port map (clock => clock, wr_en => g_wr_en3,
                  wr_addr => g_wr_addr(A3 - 1 downto 0), wr_data => g_wr_data,
                  rd_addr_a => ra3, rd_data_a => da3,
                  rd_addr_b => rb3, rd_data_b => db3);

    u_ram4 : entity work.grid_ram
        generic map (DEPTH => GRID4_N * GRID4_N, ADDR_WIDTH => A4)
        port map (clock => clock, wr_en => g_wr_en4,
                  wr_addr => g_wr_addr, wr_data => g_wr_data,
                  rd_addr_a => ra4, rd_data_a => da4,
                  rd_addr_b => rb4, rd_data_b => db4);

    ----------------------------------------------------------------------
    -- Interpolation
    ----------------------------------------------------------------------
    u_sequencer : entity work.interp_sequencer
        port map (
            clock => clock,
            reset => reset,
            start => grids_ready,
            hx    => sq_hx,
            hy    => sq_hy,
            phase => sq_phase,
            valid => sq_valid,
            busy  => seq_busy
        );

    -- All four pipelines are identical, so interp1's address and valid
    -- speak for all of them; the others' copies are trimmed by synthesis.
    u_interp1 : entity work.bilinear_interp
        generic map (N => GRID1_N)
        port map (clock => clock, reset => reset,
                  hx => sq_hx, hy => sq_hy, phase => sq_phase, in_valid => sq_valid,
                  rd_addr_a => ra1, rd_data_a => da1, rd_addr_b => rb1, rd_data_b => db1,
                  value => o1, out_addr => oct_addr, out_valid => oct_valid);

    u_interp2 : entity work.bilinear_interp
        generic map (N => GRID2_N)
        port map (clock => clock, reset => reset,
                  hx => sq_hx, hy => sq_hy, phase => sq_phase, in_valid => sq_valid,
                  rd_addr_a => ra2, rd_data_a => da2, rd_addr_b => rb2, rd_data_b => db2,
                  value => o2, out_addr => open, out_valid => open);

    u_interp3 : entity work.bilinear_interp
        generic map (N => GRID3_N)
        port map (clock => clock, reset => reset,
                  hx => sq_hx, hy => sq_hy, phase => sq_phase, in_valid => sq_valid,
                  rd_addr_a => ra3, rd_data_a => da3, rd_addr_b => rb3, rd_data_b => db3,
                  value => o3, out_addr => open, out_valid => open);

    u_interp4 : entity work.bilinear_interp
        generic map (N => GRID4_N)
        port map (clock => clock, reset => reset,
                  hx => sq_hx, hy => sq_hy, phase => sq_phase, in_valid => sq_valid,
                  rd_addr_a => ra4, rd_data_a => da4, rd_addr_b => rb4, rd_data_b => db4,
                  value => o4, out_addr => open, out_valid => open);

    u_combiner : entity work.octave_combiner
        port map (
            clock    => clock,
            reset    => reset,
            o1       => o1,
            o2       => o2,
            o3       => o3,
            o4       => o4,
            in_addr  => oct_addr,
            in_valid => oct_valid,
            wr_en    => hm_wr_en,
            wr_addr  => hm_wr_addr,
            wr_data  => hm_wr_data
        );

end architecture structural;

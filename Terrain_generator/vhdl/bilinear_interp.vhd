library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- Bilinear interpolator: one octave.  Instantiated three times, once per
-- grid RAM, with N = 9, 17, 33.
--
-- The grid is stretched over the 64 x 64 heightmap.  Grid spacing is
-- 64 / (N - 1) = 2^SB cells, so for heightmap cell (hx, hy):
--
--     gx = hx >> SB              tx = (hx mod 2^SB) << (8 - SB)
--     gy = hy >> SB              ty = (hy mod 2^SB) << (8 - SB)
--
--     top   = lerp(v00, v10, tx)
--     bot   = lerp(v01, v11, tx)
--     value = lerp(top, bot, ty)
--
-- Shifts and masks only -- the power-of-two spacing is what makes it so.
-- The multiply by N in the RAM address is a constant (2^k + 1), i.e. one
-- shift and one add.
--
-- PIPELINE (all three instances identical, so their outputs line up):
--
--   S0  rd_addr from (hx, hy, phase)       -> RAM registers its read
--   S1  RAM data for that phase arrives    -> captured into v00..v11
--   S2  after phase 3: top, bot            (two lerps in parallel)
--   S3  value = lerp(top, bot)             -> out_valid
--
-- v00..v01 for the next cell are overwritten one clock after S2 has used
-- them, so the next cell's corners can stream in back to back.
--------------------------------------------------------------------------
entity bilinear_interp is
    generic (
        N : positive                        -- grid is N x N
    );
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;

        -- ---- from the sequencer ----
        hx        : in  unsigned(HM_BITS - 1 downto 0);
        hy        : in  unsigned(HM_BITS - 1 downto 0);
        phase     : in  unsigned(1 downto 0);
        in_valid  : in  std_logic;

        -- ---- grid RAM read port (1 clock latency) ----
        rd_addr   : out std_logic_vector(log2ceil(N * N) - 1 downto 0);
        rd_data   : in  std_logic_vector(7 downto 0);

        -- ---- to the octave combiner ----
        value     : out unsigned(7 downto 0);
        out_addr  : out unsigned(HM_ADDR_BITS - 1 downto 0);   -- hy & hx
        out_valid : out std_logic
    );
end entity bilinear_interp;


architecture rtl of bilinear_interp is

    constant SB : natural := grid_step_bits(N);   -- 3, 2, 1

    -- 8-bit fraction of a heightmap coordinate within its grid cell.
    function frac8 (h : unsigned(HM_BITS - 1 downto 0)) return unsigned is
        variable f : unsigned(7 downto 0) := (others => '0');
    begin
        f(7 downto 8 - SB) := h(SB - 1 downto 0);
        return f;
    end function frac8;

    -- S1
    signal s1_valid : std_logic;
    signal s1_phase : unsigned(1 downto 0);
    signal s1_hx, s1_hy : unsigned(HM_BITS - 1 downto 0);

    -- corner registers
    signal v00, v10, v01, v11 : unsigned(7 downto 0);

    -- S2
    signal s2_valid : std_logic;
    signal s2_hx, s2_hy : unsigned(HM_BITS - 1 downto 0);

    -- S3
    signal top, bot : unsigned(7 downto 0);
    signal s3_valid : std_logic;
    signal s3_hx, s3_hy : unsigned(HM_BITS - 1 downto 0);

begin

    ----------------------------------------------------------------------
    -- S0: corner address.  (gy + dy) * N + (gx + dx)
    ----------------------------------------------------------------------
    address : process (hx, hy, phase) is
        variable gx, gy : natural;
    begin
        gx := to_integer(hx(HM_BITS - 1 downto SB)) + to_integer(phase(0 downto 0));
        gy := to_integer(hy(HM_BITS - 1 downto SB)) + to_integer(phase(1 downto 1));
        rd_addr <= std_logic_vector(to_unsigned(gy * N + gx, rd_addr'length));
    end process address;


    pipeline : process (clock, reset) is
    begin
        if ( reset = '1' ) then
            s1_valid  <= '0';
            s1_phase  <= (others => '0');
            s1_hx     <= (others => '0');
            s1_hy     <= (others => '0');
            v00 <= (others => '0');
            v10 <= (others => '0');
            v01 <= (others => '0');
            v11 <= (others => '0');
            s2_valid  <= '0';
            s2_hx     <= (others => '0');
            s2_hy     <= (others => '0');
            top <= (others => '0');
            bot <= (others => '0');
            s3_valid  <= '0';
            s3_hx     <= (others => '0');
            s3_hy     <= (others => '0');
            value     <= (others => '0');
            out_addr  <= (others => '0');
            out_valid <= '0';
        elsif rising_edge(clock) then
            -- S0 -> S1 (the RAM is registering its read at this same edge)
            s1_valid <= in_valid;
            s1_phase <= phase;
            s1_hx    <= hx;
            s1_hy    <= hy;

            -- S1: capture the corner that just came out of the RAM
            s2_valid <= '0';
            if ( s1_valid = '1' ) then
                case s1_phase is
                    when "00"   => v00 <= unsigned(rd_data);
                    when "01"   => v10 <= unsigned(rd_data);
                    when "10"   => v01 <= unsigned(rd_data);
                    when others => v11 <= unsigned(rd_data);
                                   s2_valid <= '1';
                end case;
            end if;
            s2_hx <= s1_hx;
            s2_hy <= s1_hy;

            -- S2: interpolate along x
            top      <= lerp8(v00, v10, frac8(s2_hx));
            bot      <= lerp8(v01, v11, frac8(s2_hx));
            s3_valid <= s2_valid;
            s3_hx    <= s2_hx;
            s3_hy    <= s2_hy;

            -- S3: interpolate along y
            value     <= lerp8(top, bot, frac8(s3_hy));
            out_addr  <= s3_hy & s3_hx;
            out_valid <= s3_valid;
        end if;
    end process pipeline;

end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

-- This module blends nearby grid values to estimate the height at one point
-- It reads the four surrounding corners and passes the result through a short pipeline
-- Multiple copies run at the same time for different levels of terrain detail

entity bilinear_interp is
    generic (
        N : positive                        -- grid is N x N
    );
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;

        hx        : in  unsigned(HM_BITS - 1 downto 0);
        hy        : in  unsigned(HM_BITS - 1 downto 0);
        phase     : in  std_logic;
        in_valid  : in  std_logic;

        rd_addr_a : out std_logic_vector(log2ceil(N * N) - 1 downto 0);   -- top row
        rd_data_a : in  std_logic_vector(7 downto 0);
        rd_addr_b : out std_logic_vector(log2ceil(N * N) - 1 downto 0);   -- bottom row
        rd_data_b : in  std_logic_vector(7 downto 0);

        value     : out unsigned(7 downto 0);
        out_addr  : out unsigned(HM_ADDR_BITS - 1 downto 0);   -- hy & hx
        out_valid : out std_logic
    );
end entity bilinear_interp;


architecture rtl of bilinear_interp is

    constant SB : natural := grid_step_bits(N);   -- 4, 3, 2, 1
    -- SB tells us how far apart neighboring points are in this grid
    -- Because the spacing is a power of two, the cell index and interpolation fraction can be found with shifts

    function frac8 (h : unsigned(HM_BITS - 1 downto 0)) return unsigned is
        variable f : unsigned(7 downto 0) := (others => '0');
    begin
        f(7 downto 8 - SB) := h(SB - 1 downto 0);
        return f;
    end function frac8;

    signal s1_valid : std_logic;
    signal s1_phase : std_logic;
    signal s1_hx, s1_hy : unsigned(HM_BITS - 1 downto 0);

    signal v00, v10, v01, v11 : unsigned(7 downto 0);

    signal s2_valid : std_logic;
    signal s2_hx, s2_hy : unsigned(HM_BITS - 1 downto 0);

    signal top, bot : unsigned(7 downto 0);
    signal s3_valid : std_logic;
    signal s3_hx, s3_hy : unsigned(HM_BITS - 1 downto 0);

begin

    -- The address logic picks the two grid rows needed for the current phase
    address : process (hx, hy, phase) is

        variable gx, gy : natural;
    begin
        gx := to_integer(hx(HM_BITS - 1 downto SB));
        if ( phase = '1' ) then
            gx := gx + 1;
        end if;
        gy := to_integer(hy(HM_BITS - 1 downto SB));
        rd_addr_a <= std_logic_vector(to_unsigned(gy * N + gx,       rd_addr_a'length));
        rd_addr_b <= std_logic_vector(to_unsigned((gy + 1) * N + gx, rd_addr_b'length));
    end process address;


    pipeline : process (clock, reset) is
    -- The pipeline first remembers the requested cell, then collects both corners
    -- Once all four values are present, it interpolates across the cell in two directions

    begin
        if ( reset = '1' ) then
            s1_valid  <= '0';
            s1_phase  <= '0';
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
            s1_valid <= in_valid;
            s1_phase <= phase;
            s1_hx    <= hx;
            s1_hy    <= hy;

            s2_valid <= '0';
            if ( s1_valid = '1' ) then
                if ( s1_phase = '0' ) then
                    v00 <= unsigned(rd_data_a);
                    v01 <= unsigned(rd_data_b);
                else
                    v10 <= unsigned(rd_data_a);
                    v11 <= unsigned(rd_data_b);
                    s2_valid <= '1';
                end if;
            end if;
            s2_hx <= s1_hx;
            s2_hy <= s1_hy;

            top      <= lerp8(v00, v10, frac8(s2_hx));
            bot      <= lerp8(v01, v11, frac8(s2_hx));
            s3_valid <= s2_valid;
            s3_hx    <= s2_hx;
            s3_hy    <= s2_hy;

            value     <= lerp8(top, bot, frac8(s3_hy));
            out_addr  <= s3_hy & s3_hx;
            out_valid <= s3_valid;
        end if;
    end process pipeline;

end architecture rtl;

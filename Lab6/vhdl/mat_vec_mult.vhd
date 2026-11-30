library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.trig_pkg.all;


--------------------------------------------------------------------------------
-- Matrix-vector multiplier
--
-- This module rotates each ray by multiplying it by the 3x3 rotation matrix R:
-- o = R * v.  The matrix inputs m00..m22 come from rot_matrix and stay fixed
-- for the whole frame.  The ray inputs v0..v2 come from ray_gen and change for
-- every pixel.  The rotated ray o0..o2 goes to vector_to_angles.
--
-- The matrix elements are Q1.15 fixed point (between -1 and +1).  The ray
-- components are signed integers, in pixels.  mult_fixed(m, v) returns
-- (m * v) / 2^15, rounded, which cancels the matrix's scale factor, so each
-- product, and each output component, is an integer like the ray.
--
-- Each output component is the dot product of one row of R with the ray:
--
--          R (Q1.15)              v (int)       o (int)
--    +-----------------+        +-----+       +-----+
--    | m00   m01   m02 |        | v0  |       | o0  |   o0 = m00*v0 + m01*v1 + m02*v2
--    | m10   m11   m12 |   x    | v1  |   =   | o1  |   o1 = m10*v0 + m11*v1 + m12*v2
--    | m20   m21   m22 |        | v2  |       | o2  |   o2 = m20*v0 + m21*v1 + m22*v2
--    +-----------------+        +-----+       +-----+
--
-- Column j of R is always multiplied by ray component vj.  The work breaks
-- down into the following tasks:
--
--    1. Accept a ray: raise ready_in, and take v0..v2 when valid_in is high.
--       Register row_in and col_in at the same time, so row_out and col_out
--       stay with the ray they belong to.
--
--    2. Multiply: nine products, one per matrix element.  They are
--       independent, so they can all be computed at once (one DSP block each).
--
--          v0          v1          v2
--          |           |           |
--     m00--(x)    m01--(x)    m02--(x)   ->  p00   p01   p02
--     m10--(x)    m11--(x)    m12--(x)   ->  p10   p11   p12
--     m20--(x)    m21--(x)    m22--(x)   ->  p20   p21   p22
--
--    3. Add: sum the three products in each row to get one output component.
--
--     p00 + p01 + p02  ->  o0
--     p10 + p11 + p12  ->  o1
--     p20 + p21 + p22  ->  o2
--
--    4. Send the result: raise valid_out and hold o0..o2 until ready_out is
--       high, then return to accepting the next ray.
--
-- Register the products before adding them, so that no clock cycle contains
-- both a multiply and an add.
--------------------------------------------------------------------------------

entity mat_vec_mult is
    generic (
        TRIG_WIDTH : natural := 16;
        ROW_WIDTH : natural := 10;
        COL_WIDTH : natural := 10
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        valid_in  : in  std_logic;
        ready_in  : out std_logic;

        row_in    : in  std_logic_vector(ROW_WIDTH - 1 downto 0);
        col_in    : in  std_logic_vector(COL_WIDTH - 1 downto 0);
        row_out   : out std_logic_vector(ROW_WIDTH - 1 downto 0);
        col_out   : out std_logic_vector(COL_WIDTH - 1 downto 0);

        m00       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        m01       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        m02       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        m10       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        m11       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        m12       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        m20       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        m21       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        m22       : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);

        v0        : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        v1        : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);
        v2        : in  std_logic_vector(TRIG_WIDTH - 1 downto 0);

        o0        : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        o1        : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        o2        : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        valid_out : out std_logic;
        ready_out : in std_logic
    );
end entity mat_vec_mult;


architecture rtl of mat_vec_mult is

    ----------------------------------------------------------------------
    -- Constant Declarations
    ----------------------------------------------------------------------

    ----------------------------------------------------------------------
    -- Signal Declarations
    --
    --   S_IDLE  ready_in high; capture v0..v2 and row/col on valid_in
    --   S_MULT  the nine products, one DSP each, into p00..p22
    --   S_ADD   three 3-input sums of the REGISTERED products
    --   S_SEND  valid_out high, hold o0..o2 until ready_out
    --
    -- Splitting MULT from ADD means no clock cycle contains both a
    -- multiply and an add chain, which is what keeps this at 50 MHz.
    ----------------------------------------------------------------------
    type state_t is (S_IDLE, S_MULT, S_ADD, S_SEND);
    signal state, next_state : state_t;

    subtype word_t is std_logic_vector(TRIG_WIDTH - 1 downto 0);

    -- Captured ray, so the inputs are free to change after the handshake.
    signal v0_r, v0_c, v1_r, v1_c, v2_r, v2_c : word_t;

    -- The nine products.
    signal p00, p00_c, p01, p01_c, p02, p02_c : word_t;
    signal p10, p10_c, p11, p11_c, p12, p12_c : word_t;
    signal p20, p20_c, p21, p21_c, p22, p22_c : word_t;

    -- The rotated ray.
    signal q0, q0_c, q1, q1_c, q2, q2_c : word_t;

    -- Screen position, carried with the ray.
    signal row_r, row_c : std_logic_vector(ROW_WIDTH - 1 downto 0);
    signal col_r, col_c : std_logic_vector(COL_WIDTH - 1 downto 0);

    -- Sum of three products.  Each product is an integer no bigger than
    -- the ray component it came from, so the sum of a rotated row can't
    -- exceed the ray's length -- well inside TRIG_WIDTH bits.
    function add3(a, b, c : word_t) return word_t is
    begin
        return std_logic_vector(signed(a) + signed(b) + signed(c));
    end function;

begin

    o0      <= q0;
    o1      <= q1;
    o2      <= q2;
    row_out <= row_r;
    col_out <= col_r;

    ----------------------------------------------------------------------
    -- Clocked process
    ----------------------------------------------------------------------
    clocked_process : process (clk, reset) is
    begin
        if ( reset = '1' ) then
            state <= S_IDLE;
            v0_r  <= (others => '0');
            v1_r  <= (others => '0');
            v2_r  <= (others => '0');
            p00   <= (others => '0');
            p01   <= (others => '0');
            p02   <= (others => '0');
            p10   <= (others => '0');
            p11   <= (others => '0');
            p12   <= (others => '0');
            p20   <= (others => '0');
            p21   <= (others => '0');
            p22   <= (others => '0');
            q0    <= (others => '0');
            q1    <= (others => '0');
            q2    <= (others => '0');
            row_r <= (others => '0');
            col_r <= (others => '0');
        elsif rising_edge(clk) then
            state <= next_state;
            v0_r  <= v0_c;
            v1_r  <= v1_c;
            v2_r  <= v2_c;
            p00   <= p00_c;
            p01   <= p01_c;
            p02   <= p02_c;
            p10   <= p10_c;
            p11   <= p11_c;
            p12   <= p12_c;
            p20   <= p20_c;
            p21   <= p21_c;
            p22   <= p22_c;
            q0    <= q0_c;
            q1    <= q1_c;
            q2    <= q2_c;
            row_r <= row_c;
            col_r <= col_c;
        end if;
    end process clocked_process;

    ----------------------------------------------------------------------
    -- Combinational FSM: o = M * v
    ----------------------------------------------------------------------
    fsm_process : process (all) is
    begin
        next_state <= state;
        v0_c  <= v0_r;
        v1_c  <= v1_r;
        v2_c  <= v2_r;
        p00_c <= p00;
        p01_c <= p01;
        p02_c <= p02;
        p10_c <= p10;
        p11_c <= p11;
        p12_c <= p12;
        p20_c <= p20;
        p21_c <= p21;
        p22_c <= p22;
        q0_c  <= q0;
        q1_c  <= q1;
        q2_c  <= q2;
        row_c <= row_r;
        col_c <= col_r;
        ready_in  <= '0';
        valid_out <= '0';

        case state is

            --------------------------------------------------------------
            -- 1. Accept a ray, and the screen position that goes with it.
            --------------------------------------------------------------
            when S_IDLE =>
                ready_in <= '1';
                if ( valid_in = '1' ) then
                    v0_c  <= v0;
                    v1_c  <= v1;
                    v2_c  <= v2;
                    row_c <= row_in;
                    col_c <= col_in;
                    next_state <= S_MULT;
                end if;

            --------------------------------------------------------------
            -- 2. Nine independent products.  Column j of M always meets
            --    ray component j.  mult_fixed removes the Q1.15 scale,
            --    so each product is an integer like the ray.
            --------------------------------------------------------------
            when S_MULT =>
                p00_c <= mult_fixed(m00, v0_r);
                p01_c <= mult_fixed(m01, v1_r);
                p02_c <= mult_fixed(m02, v2_r);
                p10_c <= mult_fixed(m10, v0_r);
                p11_c <= mult_fixed(m11, v1_r);
                p12_c <= mult_fixed(m12, v2_r);
                p20_c <= mult_fixed(m20, v0_r);
                p21_c <= mult_fixed(m21, v1_r);
                p22_c <= mult_fixed(m22, v2_r);
                next_state <= S_ADD;

            --------------------------------------------------------------
            -- 3. One dot product per output component.
            --------------------------------------------------------------
            when S_ADD =>
                q0_c <= add3(p00, p01, p02);
                q1_c <= add3(p10, p11, p12);
                q2_c <= add3(p20, p21, p22);
                next_state <= S_SEND;

            --------------------------------------------------------------
            -- 4. Offer the rotated ray until vector_to_angles takes it.
            --------------------------------------------------------------
            when S_SEND =>
                valid_out <= '1';
                if ( ready_out = '1' ) then
                    next_state <= S_IDLE;
                end if;

        end case;
    end process fsm_process;

end architecture rtl;
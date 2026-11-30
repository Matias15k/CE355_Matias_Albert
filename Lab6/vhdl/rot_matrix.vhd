library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.trig_pkg.all;

--------------------------------------------------------------------------------
-- Rotation matrix generator
--
-- This module generates a 3x3 rotation matrix from three input angles: Rx, Ry, Rz.
-- The angles are specified in fixed-point format, with the binary point between 
-- bits ANGLE_WIDTH-1 and ANGLE_WIDTH-2.  The output rotation matrix is also in 
-- fixed-point format, with  binary point between bits TRIG_WIDTH-1 and TRIG_WIDTH-2.  
-- The rotation matrix is generated using the following formula: R = Rz * Ry * Rx
--------------------------------------------------------------------------------

entity rot_matrix is
    generic (
        ANGLE_WIDTH : natural := 16;
        TRIG_WIDTH  : natural := 16
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;

        rx        : in  std_logic_vector(ANGLE_WIDTH - 1 downto 0);
        ry        : in  std_logic_vector(ANGLE_WIDTH - 1 downto 0);
        rz        : in  std_logic_vector(ANGLE_WIDTH - 1 downto 0);
        valid_in  : in  std_logic;
        ready_in : out std_logic;

        r00       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        r01       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        r02       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        r10       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        r11       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        r12       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        r20       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        r21       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        r22       : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        valid_out : out std_logic;
        ready_out : in std_logic
    );
end entity rot_matrix;


architecture rtl of rot_matrix is

    --------------------------------------------------------------------------------
    -- Constant Declarations
    --------------------------------------------------------------------------------
    constant TRIG_MAX : integer := 2**(TRIG_WIDTH - 1) - 1;    --  32767 ~ +1.0
    constant TRIG_MIN : integer := -TRIG_MAX;                 -- -32767 ~ -1.0

    --------------------------------------------------------------------------------
    -- Signal Declarations
    --
    --   S_IDLE      ready_in high; capture rx, ry, rz on valid_in
    --   S_TRIG      the six sine/cosine lookups (ROMs)
    --   S_PROD2     every two-term product          (one multiply deep)
    --   S_PROD3     the four three-term products    (one multiply deep)
    --   S_ASSEMBLE  the nine elements: adds, subtracts and a negate only
    --   S_SEND      valid_out high, hold R until ray_gen takes it
    --
    -- Each state does at most ONE level of multiplication or ONE level of
    -- addition, with a register in between, so no path has to fit a
    -- ROM + multiply + multiply + add into 20 ns.
    --------------------------------------------------------------------------------
    type state_t is (S_IDLE, S_TRIG, S_PROD2, S_PROD3, S_ASSEMBLE, S_SEND);
    signal state, next_state : state_t;

    subtype angle_t is std_logic_vector(ANGLE_WIDTH - 1 downto 0);
    subtype trig_t  is std_logic_vector(TRIG_WIDTH - 1 downto 0);

    -- Captured angles.
    signal ax, ax_c, ay, ay_c, az, az_c : angle_t;

    -- Sines and cosines.
    signal sx, sx_c, cx, cx_c : trig_t;
    signal sy, sy_c, cy, cy_c : trig_t;
    signal sz, sz_c, cz, cz_c : trig_t;

    -- Two-term products.
    signal cycz, cycz_c, cysz, cysz_c : trig_t;     -- r00, r10
    signal cysx, cysx_c, cycx, cycx_c : trig_t;     -- r21, r22
    signal szcx, szcx_c, szsx, szsx_c : trig_t;     -- second terms of r01, r02
    signal czcx, czcx_c, czsx, czsx_c : trig_t;     -- second terms of r11, r12
    signal czsy, czsy_c, szsy, szsy_c : trig_t;     -- feed the three-term products

    -- Three-term products.
    signal czsysx, czsysx_c, czsycx, czsycx_c : trig_t;   -- first terms of r01, r02
    signal szsysx, szsysx_c, szsycx, szsycx_c : trig_t;   -- first terms of r11, r12

    -- The matrix, as presented on the outputs.
    signal m00, m00_c, m01, m01_c, m02, m02_c : trig_t;
    signal m10, m10_c, m11, m11_c, m12, m12_c : trig_t;
    signal m20, m20_c, m21, m21_c, m22, m22_c : trig_t;

    --------------------------------------------------------------------------------
    -- a + b and a - b, saturated to +/-1.0.  A true rotation-matrix element
    -- never leaves [-1, 1], but LUT rounding can push a sum one LSB past
    -- full scale, and a 16-bit wrap there would flip its sign.
    --------------------------------------------------------------------------------
    function sat(v : integer) return trig_t is
    begin
        if v > TRIG_MAX then
            return std_logic_vector(to_signed(TRIG_MAX, TRIG_WIDTH));
        elsif v < TRIG_MIN then
            return std_logic_vector(to_signed(TRIG_MIN, TRIG_WIDTH));
        else
            return std_logic_vector(to_signed(v, TRIG_WIDTH));
        end if;
    end function;

    function add_sat(a, b : trig_t) return trig_t is
    begin
        return sat(to_integer(signed(a)) + to_integer(signed(b)));
    end function;

    function sub_sat(a, b : trig_t) return trig_t is
    begin
        return sat(to_integer(signed(a)) - to_integer(signed(b)));
    end function;

begin

    r00 <= m00;
    r01 <= m01;
    r02 <= m02;
    r10 <= m10;
    r11 <= m11;
    r12 <= m12;
    r20 <= m20;
    r21 <= m21;
    r22 <= m22;

    --------------------------------------------------------------------------------
    -- Clocked process
    --
    -- Reset loads the identity matrix, so anything that reads R before the
    -- first orientation arrives sees "no rotation" rather than zeros.
    --------------------------------------------------------------------------------
    clocked_process : process (clk, reset) is
    begin
        if ( reset = '1' ) then
            state  <= S_IDLE;
            ax     <= (others => '0');
            ay     <= (others => '0');
            az     <= (others => '0');
            sx     <= (others => '0');
            cx     <= (others => '0');
            sy     <= (others => '0');
            cy     <= (others => '0');
            sz     <= (others => '0');
            cz     <= (others => '0');
            cycz   <= (others => '0');
            cysz   <= (others => '0');
            cysx   <= (others => '0');
            cycx   <= (others => '0');
            szcx   <= (others => '0');
            szsx   <= (others => '0');
            czcx   <= (others => '0');
            czsx   <= (others => '0');
            czsy   <= (others => '0');
            szsy   <= (others => '0');
            czsysx <= (others => '0');
            czsycx <= (others => '0');
            szsysx <= (others => '0');
            szsycx <= (others => '0');
            m00    <= std_logic_vector(to_signed(TRIG_MAX, TRIG_WIDTH));
            m01    <= (others => '0');
            m02    <= (others => '0');
            m10    <= (others => '0');
            m11    <= std_logic_vector(to_signed(TRIG_MAX, TRIG_WIDTH));
            m12    <= (others => '0');
            m20    <= (others => '0');
            m21    <= (others => '0');
            m22    <= std_logic_vector(to_signed(TRIG_MAX, TRIG_WIDTH));
        elsif rising_edge(clk) then
            state  <= next_state;
            ax     <= ax_c;
            ay     <= ay_c;
            az     <= az_c;
            sx     <= sx_c;
            cx     <= cx_c;
            sy     <= sy_c;
            cy     <= cy_c;
            sz     <= sz_c;
            cz     <= cz_c;
            cycz   <= cycz_c;
            cysz   <= cysz_c;
            cysx   <= cysx_c;
            cycx   <= cycx_c;
            szcx   <= szcx_c;
            szsx   <= szsx_c;
            czcx   <= czcx_c;
            czsx   <= czsx_c;
            czsy   <= czsy_c;
            szsy   <= szsy_c;
            czsysx <= czsysx_c;
            czsycx <= czsycx_c;
            szsysx <= szsysx_c;
            szsycx <= szsycx_c;
            m00    <= m00_c;
            m01    <= m01_c;
            m02    <= m02_c;
            m10    <= m10_c;
            m11    <= m11_c;
            m12    <= m12_c;
            m20    <= m20_c;
            m21    <= m21_c;
            m22    <= m22_c;
        end if;
    end process clocked_process;


    --------------------------------------------------------------------------------
    -- Combinational process
    --
    -- Implements the combinational FSM process that
    -- implements the rotation matrix algorithm using sine and
    -- cosine values to generate the following output rotation
    -- matrix signals:
    --      r00, r01, r02, r10, r11, r12, r20, r21, r22: the 3x3 rotation matrix
    --      valid_out: high when the rotation matrix is valid
    --      ready_in: high when ready to receive a new set of angles
    --
    -- The algorithm should be split across several states to ensure that timing
    -- requirements are met. The matrix operations are implemented as follows.
    --
    -- Shorthand:  
    --      sx = sin(rx), cx = cos(rx)
    --      sy = sin(ry), cy = cos(ry)
    --      sz = sin(rz), cz = cos(rz)
    --
    -- One rotation about each axis:
    --
    --          | 1   0    0  |        |  cy  0  sy |        | cz  -sz  0 |
    --     Rx = | 0   cx  -sx |   Ry = |  0   1  0  |   Rz = | sz   cz  0 |
    --          | 0   sx   cx |        | -sy  0  cy |        | 0    0   1 |
    --
    -- The full rotation applies Rx first, then Ry, then Rz:
    --
    --     R = Rz * Ry * Rx
    --
    --       | r00 r01 r02 |   | cy*cz   cz*sy*sx - sz*cx   cz*sy*cx + sz*sx |
    --     = | r10 r11 r12 | = | cy*sz   sz*sy*sx + cz*cx   sz*sy*cx - cz*sx |
    --       | r20 r21 r22 |   | -sy     cy*sx              cy*cx            |
    --
    -- For sin and cos, use the provided sin_lut() and cos_lut() functions.
    -- For multiplication, use the provided mult_fixed() function.  It already
    -- rounds and shifts the Q2.30 product back to Q1.15, so its result is
    -- used as-is and NOT shifted again.
    --------------------------------------------------------------------------------
    fsm_process : process (all) is
    begin
        -- Every register keeps its value unless a state says otherwise.
        next_state <= state;
        ax_c <= ax;  ay_c <= ay;  az_c <= az;
        sx_c <= sx;  cx_c <= cx;
        sy_c <= sy;  cy_c <= cy;
        sz_c <= sz;  cz_c <= cz;
        cycz_c <= cycz;  cysz_c <= cysz;
        cysx_c <= cysx;  cycx_c <= cycx;
        szcx_c <= szcx;  szsx_c <= szsx;
        czcx_c <= czcx;  czsx_c <= czsx;
        czsy_c <= czsy;  szsy_c <= szsy;
        czsysx_c <= czsysx;  czsycx_c <= czsycx;
        szsysx_c <= szsysx;  szsycx_c <= szsycx;
        m00_c <= m00;  m01_c <= m01;  m02_c <= m02;
        m10_c <= m10;  m11_c <= m11;  m12_c <= m12;
        m20_c <= m20;  m21_c <= m21;  m22_c <= m22;
        ready_in  <= '0';
        valid_out <= '0';

        case state is

            ------------------------------------------------------------------
            -- Wait for a new orientation.
            ------------------------------------------------------------------
            when S_IDLE =>
                ready_in <= '1';
                if ( valid_in = '1' ) then
                    ax_c <= rx;
                    ay_c <= ry;
                    az_c <= rz;
                    next_state <= S_TRIG;
                end if;

            ------------------------------------------------------------------
            -- Six table lookups.
            ------------------------------------------------------------------
            when S_TRIG =>
                sx_c <= sin_lut(ax);
                cx_c <= cos_lut(ax);
                sy_c <= sin_lut(ay);
                cy_c <= cos_lut(ay);
                sz_c <= sin_lut(az);
                cz_c <= cos_lut(az);
                next_state <= S_PROD2;

            ------------------------------------------------------------------
            -- Two-term products, all independent.
            ------------------------------------------------------------------
            when S_PROD2 =>
                cycz_c <= mult_fixed(cy, cz);
                cysz_c <= mult_fixed(cy, sz);
                cysx_c <= mult_fixed(cy, sx);
                cycx_c <= mult_fixed(cy, cx);
                szcx_c <= mult_fixed(sz, cx);
                szsx_c <= mult_fixed(sz, sx);
                czcx_c <= mult_fixed(cz, cx);
                czsx_c <= mult_fixed(cz, sx);
                czsy_c <= mult_fixed(cz, sy);
                szsy_c <= mult_fixed(sz, sy);
                next_state <= S_PROD3;

            ------------------------------------------------------------------
            -- Three-term products, from the registered (cz*sy) and (sz*sy).
            ------------------------------------------------------------------
            when S_PROD3 =>
                czsysx_c <= mult_fixed(czsy, sx);
                czsycx_c <= mult_fixed(czsy, cx);
                szsysx_c <= mult_fixed(szsy, sx);
                szsycx_c <= mult_fixed(szsy, cx);
                next_state <= S_ASSEMBLE;

            ------------------------------------------------------------------
            -- Assemble R = Rz * Ry * Rx.  No multiplies here.
            --
            --   | cy*cz   cz*sy*sx - sz*cx   cz*sy*cx + sz*sx |
            --   | cy*sz   sz*sy*sx + cz*cx   sz*sy*cx - cz*sx |
            --   | -sy     cy*sx              cy*cx            |
            ------------------------------------------------------------------
            when S_ASSEMBLE =>
                m00_c <= cycz;
                m01_c <= sub_sat(czsysx, szcx);
                m02_c <= add_sat(czsycx, szsx);
                m10_c <= cysz;
                m11_c <= add_sat(szsysx, czcx);
                m12_c <= sub_sat(szsycx, czsx);
                m20_c <= sub_sat((others => '0'), sy);
                m21_c <= cysx;
                m22_c <= cycx;
                next_state <= S_SEND;

            ------------------------------------------------------------------
            -- Offer R.  ray_gen only takes it between frames, so this can
            -- wait a whole frame; R is held steady on r00..r22 meanwhile.
            ------------------------------------------------------------------
            when S_SEND =>
                valid_out <= '1';
                if ( ready_out = '1' ) then
                    next_state <= S_IDLE;
                end if;

        end case;
    end process fsm_process;

end architecture rtl;
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.trig_pkg.all;


--------------------------------------------------------------------------------
-- Ray generator
--
-- This module generates rays in a raster scan order, starting from the top-left
-- corner of the image and proceeding to the bottom-right corner. The rays are
-- generated in a fixed-point format.
--
--   x = col - W/2        (right is positive)
--   y = H/2 - row        (up is positive; rows count downward)
--   z = FOCAL_LENGTH     (straight ahead)
--
-- States:
--   S_IDLE  ready_in high, waiting for rot_matrix to hand over a new frame
--           (its valid_out).  On the handshake, both counters go to zero.
--   S_SEND  valid_out high with the ray for (row, col).  When ready_out is
--           also high the ray has been taken: step the column, and at the
--           end of a line step the row.  After the last pixel, go back to
--           S_IDLE for the next frame.
--------------------------------------------------------------------------------

entity ray_gen is
    generic (
        FOCAL_LENGTH : natural := 320;
        TRIG_WIDTH   : natural := 16;
        OUT_WIDTH    : natural := 1024;
        OUT_HEIGHT   : natural := 512;
        COL_WIDTH    : natural := log2(OUT_WIDTH);
        ROW_WIDTH    : natural := log2(OUT_HEIGHT)
    );
    port (
        clk       : in  std_logic;
        reset     : in  std_logic;
        valid_in  : in  std_logic;
        ready_in : out std_logic;

        o0        : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        o1        : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        o2        : out std_logic_vector(TRIG_WIDTH - 1 downto 0);
        row       : out std_logic_vector(ROW_WIDTH - 1 downto 0);
        col       : out std_logic_vector(COL_WIDTH - 1 downto 0);
        valid_out : out std_logic;
        ready_out : in std_logic
    );
end entity ray_gen;


architecture rtl of ray_gen is

    -----------------------------------------------------------
    -- Constant Declarations
    -----------------------------------------------------------
    constant CENTER_X     : natural := OUT_WIDTH / 2;
    constant CENTER_Y     : natural := OUT_HEIGHT / 2;

    constant LAST_COL     : unsigned(COL_WIDTH - 1 downto 0) := to_unsigned(OUT_WIDTH - 1, COL_WIDTH);
    constant LAST_ROW     : unsigned(ROW_WIDTH - 1 downto 0) := to_unsigned(OUT_HEIGHT - 1, ROW_WIDTH);

    -----------------------------------------------------------
    -- Signal Declarations
    -----------------------------------------------------------
    type state_t is (S_IDLE, S_SEND);
    signal state, next_state : state_t;

    signal x_count, x_count_c : unsigned(COL_WIDTH - 1 downto 0);
    signal y_count, y_count_c : unsigned(ROW_WIDTH - 1 downto 0);

begin

    -----------------------------------------------------------
    -- Outputs.  The ray is a function of the two counters only,
    -- so it is stable for as long as S_SEND holds them.  One
    -- small subtract each; mat_vec_mult registers the ray as it
    -- takes it, so no long path crosses the module boundary.
    -----------------------------------------------------------
    o0  <= std_logic_vector(to_signed(to_integer(x_count) - CENTER_X, TRIG_WIDTH));
    o1  <= std_logic_vector(to_signed(CENTER_Y - to_integer(y_count), TRIG_WIDTH));
    o2  <= std_logic_vector(to_signed(FOCAL_LENGTH, TRIG_WIDTH));
    row <= std_logic_vector(y_count);
    col <= std_logic_vector(x_count);

    -----------------------------------------------------------
    -- Clocked process
    -----------------------------------------------------------
    clocked_process : process (clk, reset) is
    begin
        if ( reset = '1' ) then
            state   <= S_IDLE;
            x_count <= (others => '0');
            y_count <= (others => '0');
        elsif rising_edge(clk) then
            state   <= next_state;
            x_count <= x_count_c;
            y_count <= y_count_c;
        end if;
    end process clocked_process;

    -----------------------------------------------------------
    -- Combinational process
    -----------------------------------------------------------
    fsm_process : process (all) is
    begin
        next_state <= state;
        x_count_c  <= x_count;
        y_count_c  <= y_count;
        ready_in   <= '0';
        valid_out  <= '0';

        case state is

            -------------------------------------------------------
            -- Wait for a new frame (a fresh rotation matrix).
            -------------------------------------------------------
            when S_IDLE =>
                ready_in <= '1';
                if ( valid_in = '1' ) then
                    x_count_c  <= (others => '0');
                    y_count_c  <= (others => '0');
                    next_state <= S_SEND;
                end if;

            -------------------------------------------------------
            -- Offer the ray for (y_count, x_count); advance on take.
            -------------------------------------------------------
            when S_SEND =>
                valid_out <= '1';
                if ( ready_out = '1' ) then
                    if ( x_count = LAST_COL ) then
                        x_count_c <= (others => '0');
                        if ( y_count = LAST_ROW ) then
                            y_count_c  <= (others => '0');
                            next_state <= S_IDLE;     -- frame done
                        else
                            y_count_c <= y_count + 1;
                        end if;
                    else
                        x_count_c <= x_count + 1;
                    end if;
                end if;

        end case;
    end process fsm_process;

end architecture rtl;

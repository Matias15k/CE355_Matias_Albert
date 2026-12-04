library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.terrain_pkg.all;

--------------------------------------------------------------------------
-- This module decides which terrain pixels should be calculated next
-- It converts screen coordinates into heightmap addresses and keeps the rendering pipeline ahead of HDMI
-- It also tracks when the engine is busy and flushes the pixel FIFO at frame boundaries
--------------------------------------------------------------------------
entity coordinate_mapper is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        frame_sync  : in  std_logic;
        pixel_req   : in  std_logic;
        engine_busy : in  std_logic;                  -- engine domain, async

        -- ---- to the heightmap banks ----
        rd_addr     : out bank_addr_t;

        -- ---- to display_interp, aligned with rd_addr ----
        tx, ty      : out unsigned(7 downto 0);
        p0x, p0y    : out std_logic;                  -- parity of (hx, hy)
        valid       : out std_logic;

        -- ---- to pixel_fifo ----
        flush       : out std_logic
    );
end entity coordinate_mapper;


architecture rtl of coordinate_mapper is

    -- run-ahead control
    signal ix          : unsigned(9 downto 0);        -- next pixel to issue
    signal iy          : unsigned(9 downto 0);
    signal outstanding : natural range 0 to RENDER_DEPTH;
    signal fs_prev     : std_logic;
    signal guard       : natural range 0 to RENDER_GUARD;
    signal issue_en    : std_logic;
    signal busy_meta, busy_sync : std_logic;

    attribute preserve : boolean;
    attribute preserve of busy_meta, busy_sync : signal is true;

    -- C1
    signal c1_valid : std_logic;
    signal c1_u     : unsigned(14 downto 0);
    signal c1_v     : unsigned(14 downto 0);

begin

    flush <= frame_sync and not issue_en;

    control : process (clock, reset) is
        variable fs_rise : boolean;
        variable issue   : boolean;
        variable pop     : boolean;
        variable px      : unsigned(25 downto 0);
        variable py      : unsigned(26 downto 0);
    begin
        if ( reset = '1' ) then
            ix          <= (others => '0');
            iy          <= (others => '0');
            outstanding <= 0;
            fs_prev     <= '0';
            guard       <= 0;
            issue_en    <= '0';
            busy_meta   <= '0';
            busy_sync   <= '0';
            c1_valid    <= '0';
            c1_u        <= (others => '0');
            c1_v        <= (others => '0');
        elsif rising_edge(clock) then
            busy_meta <= engine_busy;
            busy_sync <= busy_meta;
            fs_prev   <= frame_sync;
            fs_rise   := frame_sync = '1' and fs_prev = '0';

            if ( fs_rise ) then
                -- start of vertical blank: forget everything
                ix          <= (others => '0');
                iy          <= (others => '0');
                outstanding <= 0;
                guard       <= 0;
                issue_en    <= '0';
                c1_valid    <= '0';
            else
                -- priming gate
                if ( frame_sync = '1' and issue_en = '0' ) then
                    if ( guard /= RENDER_GUARD ) then
                        guard <= guard + 1;
                    elsif ( busy_sync = '0' ) then
                        issue_en <= '1';
                    end if;
                end if;

                pop   := pixel_req = '1' and outstanding > 0;
                issue := (issue_en = '1' or frame_sync = '0')
                         and iy < IMG_H and outstanding < RENDER_DEPTH;

                if ( issue and not pop ) then
                    outstanding <= outstanding + 1;
                elsif ( pop and not issue ) then
                    outstanding <= outstanding - 1;
                end if;

                c1_valid <= '0';
                if ( issue ) then
                    px := ix * to_unsigned(CM_X_MUL, 16);
                    py := iy * to_unsigned(CM_Y_MUL, 17);
                    c1_u     <= px(CM_SHIFT + 14 downto CM_SHIFT);
                    c1_v     <= py(CM_SHIFT + 14 downto CM_SHIFT);
                    c1_valid <= '1';
                    if ( ix = IMG_W - 1 ) then
                        ix <= (others => '0');
                        iy <= iy + 1;
                    else
                        ix <= ix + 1;
                    end if;
                end if;
            end if;
        end if;
    end process control;


    -- C2: cell, weights, and one address per bank
    banks : process (clock, reset) is
        variable hx, hy, x1, y1, xs, ys : unsigned(HM_BITS - 1 downto 0);
    begin
        if ( reset = '1' ) then
            rd_addr <= (others => (others => '0'));
            tx      <= (others => '0');
            ty      <= (others => '0');
            p0x     <= '0';
            p0y     <= '0';
            valid   <= '0';
        elsif rising_edge(clock) then
            hx := c1_u(14 downto 8);
            hy := c1_v(14 downto 8);
            x1 := hx + 1;                 -- wraps at 127; weight is 0 there
            y1 := hy + 1;

            for b in 0 to 3 loop
                -- bank b holds column parity (b mod 2), row parity (b / 2)
                if ( (hx(0) = '1') = (b mod 2 = 1) ) then xs := hx; else xs := x1; end if;
                if ( (hy(0) = '1') = (b / 2 = 1) )   then ys := hy; else ys := y1; end if;
                rd_addr(b) <= std_logic_vector(ys(HM_BITS - 1 downto 1) & xs(HM_BITS - 1 downto 1));
            end loop;

            if ( hx = HM_SIZE - 1 ) then tx <= (others => '0'); else tx <= c1_u(7 downto 0); end if;
            if ( hy = HM_SIZE - 1 ) then ty <= (others => '0'); else ty <= c1_v(7 downto 0); end if;
            p0x   <= hx(0);
            p0y   <= hy(0);
            valid <= c1_valid and not (frame_sync and not issue_en);
        end if;
    end process banks;

end architecture rtl;

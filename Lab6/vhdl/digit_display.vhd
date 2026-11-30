library ieee;
use ieee.std_logic_1164.all;

--------------------------------------------------------------------------
-- One seven-segment digit.
--
-- A nibble in, seven ACTIVE LOW segments out, decoding 0-F.  dout is
-- "gfedcba": bit 0 is segment a, bit 6 is segment g, and a '0' lights
-- the segment.
--
-- Two-process style: the combinational process decodes the nibble into
-- the next segment pattern, the clocked process registers it.
--
-- Reset blanks the digit rather than showing a zero (all ones is dark),
-- so "held in reset" looks different from "running, displaying 0".
--------------------------------------------------------------------------
entity digit_display is
    port(
        clk  : in std_logic;
        rst  : in std_logic;
        din  : in std_logic_vector(3 downto 0);
        dout : out std_logic_vector(6 downto 0)
    );
end entity digit_display;

architecture data_flow of digit_display is

    signal seg, seg_c : std_logic_vector(6 downto 0);

begin

    dout <= seg;

    ----------------------------------------------------------
    -- Clocked process: register the segment pattern.
    ----------------------------------------------------------
    clocked_process : process (clk, rst) is
    begin
        if ( rst = '1' ) then
            seg <= (others => '1');                -- blank
        elsif rising_edge(clk) then
            seg <= seg_c;
        end if;
    end process clocked_process;

    ----------------------------------------------------------
    -- Combinational process: hex -> active-low segments.
    ----------------------------------------------------------
    decode_process : process (all) is
    begin
        case din is
            when "0000" => seg_c <= "1000000";  -- 0
            when "0001" => seg_c <= "1111001";  -- 1
            when "0010" => seg_c <= "0100100";  -- 2
            when "0011" => seg_c <= "0110000";  -- 3
            when "0100" => seg_c <= "0011001";  -- 4
            when "0101" => seg_c <= "0010010";  -- 5
            when "0110" => seg_c <= "0000010";  -- 6
            when "0111" => seg_c <= "1111000";  -- 7
            when "1000" => seg_c <= "0000000";  -- 8
            when "1001" => seg_c <= "0010000";  -- 9
            when "1010" => seg_c <= "0001000";  -- A
            when "1011" => seg_c <= "0000011";  -- b
            when "1100" => seg_c <= "1000110";  -- C
            when "1101" => seg_c <= "0100001";  -- d
            when "1110" => seg_c <= "0000110";  -- E
            when "1111" => seg_c <= "0001110";  -- F
            when others => seg_c <= (others => '1');  -- X/U: blank
        end case;
    end process decode_process;

end architecture data_flow;

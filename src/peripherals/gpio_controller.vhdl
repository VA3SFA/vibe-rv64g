-- GPIO controller for the RV64G core.
--
-- MMIO map (region 0x40002000):
--   +0x00  LED_OUT  (write)  — b[3:0] = mono LEDs, b[31:20] = RGB (led3_r/g/b @ b[31:29],
--                                                          led2 @ b[28:26], led1 @ b[25:23],
--                                                          led0 @ b[22:20])
--   +0x04  SW_IN    (read)   — b[3:0] = switches
--   +0x08  BTN_IN   (read)   — b[3:0] = buttons
--   +0x0C  reserved
--
-- Bus protocol: same as UART controller.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gpio_controller is
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        addr      : in  std_logic_vector(31 downto 0);
        re        : in  std_logic;
        we        : in  std_logic;
        wdata     : in  std_logic_vector(63 downto 0);
        rdata     : out std_logic_vector(63 downto 0);
        ready     : out std_logic;
        sw_in     : in  std_logic_vector(3 downto 0);
        btn_in    : in  std_logic_vector(3 downto 0);
        led_mono  : out std_logic_vector(3 downto 0);
        led_rgb   : out std_logic_vector(11 downto 0)   -- led3_r/g/b, led2_r/g/b, led1_r/g/b, led0_r/g/b
    );
end entity gpio_controller;

architecture rtl of gpio_controller is

    signal led_out : std_logic_vector(31 downto 0) := (others => '0');

    signal led_sel : std_logic;
    signal sw_sel  : std_logic;
    signal btn_sel : std_logic;

begin

    -- Address decode
    led_sel <= '1' when (addr(7 downto 0) = x"00") else '0';
    sw_sel  <= '1' when (addr(7 downto 0) = x"04") else '0';
    btn_sel <= '1' when (addr(7 downto 0) = x"08") else '0';

    -- write port: LED_OUT register
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                led_out <= (others => '0');
            else
                if we = '1' and led_sel = '1' then
                    led_out <= wdata(31 downto 0);
                end if;
            end if;
        end if;
    end process;

    -- drive outputs
    led_mono <= led_out(3 downto 0);
    led_rgb  <= led_out(31 downto 20);   -- 12 bits: {led3_rgb, led2_rgb, led1_rgb, led0_rgb}

    -- read port: 1-cycle registered read
    process(clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                ready <= '0';
                rdata <= (others => '0');
            else
                ready <= '0';
                if we = '1' then
                    ready <= '1';  -- write consumed this cycle
                elsif re = '1' then
                    ready <= '1';
                    if sw_sel = '1' then
                        rdata <= std_logic_vector(to_unsigned(to_integer(unsigned(sw_in)), 64));
                    elsif btn_sel = '1' then
                        rdata <= std_logic_vector(to_unsigned(to_integer(unsigned(btn_in)), 64));
                    else
                        rdata <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;

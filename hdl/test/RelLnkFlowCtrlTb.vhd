--LB-MIT
--
-- MIT License
--
-- Copyright (c) 2026 Till Straumann
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.
--
--LE-MIT

library ieee;
use     ieee.std_logic_1164.all;
use     ieee.numeric_std.all;
use     ieee.std_logic_textio.all;
use     std.textio.all;

use     work.CrcPkg.all;
use     work.RelLnkPkg.all;

entity RelLnkFlowCtrlTb is
end entity RelLnkFlowCtrlTb;

architecture rtl of RelLnkFlowCtrlTb is

   signal clk                : std_logic := '0';
   signal rst                : std_logic := '0';

   type EPType is record
      dat                    : std_logic_vector(7 downto 0);
      vld                    : std_logic;
      lst                    : std_logic;
   end record EPType;

   constant EP_INIT_C : EPType := (
      dat                    => (others => '0'),
      vld                    => '0',
      lst                    => '0'
   );

   signal stats              : RelLnkStatsType;

   signal epInp              : EPType    := EP_INIT_C;
   signal rdyInp             : std_logic := '0';

   signal epOut              : EPType    := EP_INIT_C;
   signal rdyOut             : std_logic := '0';
   signal abtOut             : std_logic := '0';

   signal datLpbk            : std_logic_vector(7 downto 0);
   signal vldLpbkIn          : std_logic;
   signal vldLpbkOu          : std_logic;
   signal rdyLpbkIn          : std_logic;
   signal rdyLpbkOu          : std_logic;
   signal lstLpbk            : std_logic;
   signal dropRequest        : std_logic := '0';

   type Slv8Array  is array (natural range <>) of std_logic_vector(7 downto 0);

   signal don                : boolean   := false;

   constant P1 : Slv8Array := (
      x"00",
      x"01",
      x"02"
   );

   function to_str(constant slv : std_logic_vector) return string is
      variable l : line;
   begin
      hwrite(l, slv);
      return l.all;
   end function to_str;

   procedure tic is
   begin
      wait until rising_edge(clk);
   end procedure tic;

   procedure send(signal e : out EPType; signal r : in std_logic; constant m : Slv8Array) is
      variable i : natural;
   begin
      i := m'low;
      while ( i <= m'high ) loop
         e.dat <= m(i);
	 e.vld <= '1';
	 e.lst <= '0';
	 if ( i = m'high ) then
	    e.lst <= '1';
	 end if;
	 tic;
	 while ( r = '0' ) loop
	   tic;
	 end loop;
	 i := i + 1;
      end loop;
      e.vld <= '0';
      tic;
   end procedure send;

   procedure check(signal e : in EPType; signal r : out std_logic; constant m : Slv8Array) is
      variable i : natural;
   begin
      i := m'low;
      r <= '1';
      while ( i <= m'high ) loop
         tic;
	 while ( e.vld = '0' ) loop
	   tic;
	 end loop;
         assert e.dat = m(i)                 severity failure;
         assert (e.lst = '1') = (i = m'high) severity failure;
	 i := i + 1;
      end loop;
      r <= '0';
      tic;
   end procedure check;

   procedure drop(signal e : in EPType; signal a : out std_logic) is
   begin
      a <= '1';
      tic;
      while ( (e.vld and e.lst) = '0' ) loop
         tic;
      end loop;
      a <= '0';
      tic;
   end procedure drop;

begin

   P_CLK : process is
   begin
      wait for 1 us;
      clk <= not clk;
      if ( don ) then
         wait;
      end if;
   end process P_CLK;

   P_FEED : process is
   begin
      send(epInp, rdyInp, P1);
      wait;
   end process P_FEED;

   P_CHECK: process is
   begin
      drop(epOut, abtOut);
      check(epOut, rdyOut, P1);
      assert (stats.txDat = 1) severity failure;
      assert (stats.txRex = 1) severity failure;
      assert (stats.rxDat = 1) severity failure;
      assert (stats.rxAbt = 1) severity failure;
      don <= true;
      report "Test PASSED";
      wait;
   end process P_CHECK;

   B_DROP : block is
      signal pktActive    : std_logic := '0';
      signal pktActiveReg : std_logic := '0';
      signal dropSwitch   : std_logic := '0';
   begin

   P_DROP : process (clk, vldLpbkIn, rdyLpbkIn, lstLpbk, pktActive, pktActiveReg) is
      variable rdy : std_logic;
   begin
      rdy       := rdyLpbkIn;
      if ( dropSwitch = '1' ) then
         vldLpbkOu <= '0';
         rdyLpbkOu <= '1';
      else
         vldLpbkOu <= vldLpbkIn;
         rdyLpbkOu <= rdy;
      end if;
      pktActive <= (vldLpbkIn or pktActiveReg);
      if ( rising_edge(clk) ) then
         if ( pktActive = '0' ) then
            dropSwitch <= dropRequest;
         end if;
         if ( vldLpbkIn = '1' ) then
            pktActiveReg <= '1';
         end if;
         if ( (vldLpbkIn and rdy) = '1' ) then
            if ( lstLpbk = '1' ) then
               pktActiveReg <= '0';
               dropSwitch   <= dropRequest;
            end if;
         end if;
      end if;
   end process P_DROP;

   end block B_DROP;

   U_DUT : entity work.RelLnk
      generic map (
         LD_FIFO_DEPTH_G => 4,
         REX_TIMEOUT_G   => to_unsigned(50, RelLnkTimeoutType'length),
         FAST_ACK_G      => false
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInpTx        => epInp.dat,
         vldInpTx        => epInp.vld,
         lstInpTx        => epInp.lst,
         rdyInpTx        => rdyInp,
         datOutRx        => epOut.dat,
         vldOutRx        => epOut.vld,
         lstOutRx        => epOut.lst,
         rdyOutRx        => rdyOut,
         abtOutRx        => abtOut,

         datOutTx        => datLpbk,
         vldOutTx        => vldLpbkIn,
         lstOutTx        => lstLpbk,
         rdyOutTx        => rdyLpbkOu,
         datInpRx        => datLpbk,
         vldInpRx        => vldLpbkOu,
         lstInpRx        => lstLpbk,
         rdyInpRx        => rdyLpbkIn,
         statistics      => stats
      );

end architecture rtl;



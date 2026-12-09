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

   constant LD_FIFO_DEPTH_C  : natural   := 4;
   constant WINSZ_C          : RelLnkSeqNoType := to_unsigned(3, RelLnkSeqNoType'length);
   constant REX_TIMEOUT_C    : RelLnkTimeoutType := to_unsigned(50, RelLnkTimeoutType'length);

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

   signal statsA, statsB     : RelLnkStatsType;

   signal epInp              : EPType    := EP_INIT_C;
   signal rdyInp             : std_logic := '0';

   signal epOut              : EPType    := EP_INIT_C;
   signal rdyOut             : std_logic := '0';
   signal abtOut             : std_logic := '0';
   signal spcOut             : RelLnkSeqNoType := WINSZ_C;
   signal winOut             : integer   := to_integer(WINSZ_C);

   signal epA2C              : EPType    := EP_INIT_C;
   signal rdyA2C             : std_logic := '0';
   signal epC2B              : EPType    := EP_INIT_C;
   signal rdyC2B             : std_logic := '0';
   signal epB2A              : EPType    := EP_INIT_C;
   signal rdyB2A             : std_logic := '0';

   signal dropped            : std_logic;
   signal droppedLst         : std_logic := '0';
   signal numDropped         : integer   := 0;
   signal numA2BFrames       : integer   := 0;

   signal phas               : integer   := 0;

   signal bufFrameCnt        : unsigned(1 downto 0);

   type Slv8Array  is array (natural range <>) of std_logic_vector(7 downto 0);

   signal don                : boolean   := false;

   constant P1 : Slv8Array := (
      x"00",
      x"01",
      x"02"
   );

   constant P2 : Slv8Array := (
      x"03",
      x"04",
      x"05",
      x"06"
   );

   signal PV : Slv8Array(0 to 3) := (
      x"00",
      x"00",
      x"00",
      x"00"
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

   function toSlv8Array(constant i : in integer) return Slv8Array is
      variable v : Slv8Array(0 to 3);
      variable x : unsigned(31 downto 0);
   begin
      x := to_unsigned(i, x'length);
      for j in v'range loop
         v(j) := std_logic_vector(x(7 downto 0));
         x    := shift_right(x, 8);
      end loop;
      return v;
   end function toSlv8Array;

   procedure send(signal e : out EPType; signal r : in std_logic; constant i : integer) is
   begin
      send(e, r, toSlv8Array(i));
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

   procedure check(signal e : in EPType; signal r : out std_logic; constant i : integer) is
      variable v : Slv8Array(0 to 3);
   begin
      check(e, r, toSlv8Array(i));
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

   procedure waitphas(constant p : integer) is
   begin
      while ( phas /= p ) loop
         tic;
      end loop;
   end procedure waitphas;

   procedure delay(constant p : integer) is
   begin
      for i in 1 to p loop
         tic;
      end loop;
   end procedure delay;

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
      waitphas(1);
      send(epInp, rdyInp, P2);
      waitphas(2);
      send(epInp, rdyInp, 1234);
      waitphas(3);
      for i in 10000 to 10100 loop
         send(epInp, rdyInp, i);
      end loop;
      wait;
   end process P_FEED;

   P_CHECK: process is
      variable rexCnt : integer;
      variable datCnt : integer;
   begin
      drop(epOut, abtOut);
      check(epOut, rdyOut, P1);
      assert (statsA.txDat = 1) severity failure;
      assert (statsA.txRex = 1) severity failure;
      assert (statsB.rxDat = 1) severity failure;
      assert (statsB.rxAbt = 1) severity failure;
      phas <= 1;
      while ( numDropped = 0 ) loop
         tic;
      end loop;
      check(epOut, rdyOut, P2);
      rexCnt := to_integer(statsA.txRex);
      winOut <= 0;
      phas   <= 2;
      delay(2*to_integer(REX_TIMEOUT_C));
      assert statsA.txRex = rexCnt report "Retransmissions while rxSpc = 0" severity failure;
      winOut <= 1;
      check(epOut, rdyOut, 1234);
      assert statsA.txRex = rexCnt report "Retransmissions count after pause wrong" severity failure;
      assert bufFrameCnt = 0 report "Expected 0 buffered frames" severity failure;
      winOut <= -1;
      phas   <= 3;
      for i in 10000 to 10100 loop
         delay(to_integer(REX_TIMEOUT_C) + (i mod 33));
         check(epOut, rdyOut, i);
      end loop;
      assert statsA.txRex = rexCnt report "Retransmissions count after 100 flow-controlled msgs wrong" severity failure;
      assert statsA.txDat = statsB.rxDat severity failure;
      assert statsB.txDat = statsA.rxDat severity failure;
      assert statsA.txDat = numA2BFrames severity failure;
      don    <= true;
      report "Test PASSED";
      wait;
   end process P_CHECK;

   P_SEQ : process ( clk ) is
   begin
      if ( rising_edge( clk ) ) then
         if ( (epInp.vld and epInp.lst and rdyInp) = '1' ) then
            numA2BFrames <= numA2BFrames + 1;
         end if;
         droppedLst <= dropped;
         if ( (dropped and not droppedLst) = '1' ) then
            numDropped <= numDropped + 1;
         end if;
      end if;
   end process P_SEQ;

   P_WIN : process (winOut, bufFrameCnt) is
   begin
      if ( winOut >= 0 ) then
         spcOut <= to_unsigned(winOut, spcOut'length);
      else
         spcOut <= to_unsigned(-winOut, spcOut'length) - bufFrameCnt;
      end if;
   end process P_WIN;

   U_A : entity work.RelLnk
      generic map (
         REL_LNK_WINSZ_G => to_integer(WINSZ_C),
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
         REX_TIMEOUT_G   => REX_TIMEOUT_C,
         FAST_ACK_G      => false
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInpTx        => epInp.dat,
         vldInpTx        => epInp.vld,
         lstInpTx        => epInp.lst,
         rdyInpTx        => rdyInp,
         datOutRx        => open,
         vldOutRx        => open,
         lstOutRx        => open,
         rdyOutRx        => open,
         abtOutRx        => open,

         datOutTx        => epA2C.dat,
         vldOutTx        => epA2C.vld,
         lstOutTx        => epA2C.lst,
         rdyOutTx        => rdyA2C,
         datInpRx        => epB2A.dat,
         vldInpRx        => epB2A.vld,
         lstInpRx        => epB2A.lst,
         rdyInpRx        => rdyB2A,
         statistics      => statsA
      );

   U_C : entity work.StrmBufOrDrop
      generic map (
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
         LD_FRAME_CNT_G  => bufFrameCnt'length
      )
      port map (
         clk             => clk,
         rst             => rst,
         datInp          => epA2C.dat,
         vldInp          => epA2C.vld,
         lstInp          => epA2C.lst,
         rdyInp          => rdyA2C,
         datOut          => epC2B.dat,
         vldOut          => epC2B.vld,
         lstOut          => epC2B.lst,
         rdyOut          => rdyC2B,
         dropped         => dropped,
         frameCnt        => bufFrameCnt
      );

   U_B : entity work.RelLnk
      generic map (
         REL_LNK_WINSZ_G => to_integer(WINSZ_C),
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
         REX_TIMEOUT_G   => REX_TIMEOUT_C,
         FAST_ACK_G      => false
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInpTx        => open,
         vldInpTx        => open,
         lstInpTx        => open,
         rdyInpTx        => open,
         datOutRx        => epOut.dat,
         vldOutRx        => epOut.vld,
         lstOutRx        => epOut.lst,
         rdyOutRx        => rdyOut,
         abtOutRx        => abtOut,
         spcOutRx        => spcOut,

         datOutTx        => epB2A.dat,
         vldOutTx        => epB2A.vld,
         lstOutTx        => epB2A.lst,
         rdyOutTx        => rdyB2A,
         datInpRx        => epC2B.dat,
         vldInpRx        => epC2B.vld,
         lstInpRx        => epC2B.lst,
         rdyInpRx        => rdyC2B,
         statistics      => statsB
      );


end architecture rtl;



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
use     ieee.math_real.all;

use     work.RndPkg.all;
use     work.RelLnkPkg.all;
use     work.PktUtilTestPkg.all;

entity RelLnkRndTb is
   generic (
      LD_PLD_SIZE_G    : natural  := 3;
      DROP_ENA_G       : natural  := 1;
      FIXED_STALL_G    : integer  := -10;
      N_PKTS_G         : natural  := 20000;
      FLOW_CTL_G       : integer  := 0;
      PRESCALER_G      : positive := 1
   );
end entity RelLnkRndTb;

architecture rtl of RelLnkRndTb is

   constant LD_PLD_SIZE_C    : natural   := LD_PLD_SIZE_G;
   constant LD_FIFO_DEPTH_C  : natural   := LD_PLD_SIZE_C + 3; -- (pld + hdr)*winsz

   function ite(constant c : boolean; constant t,f : integer) return integer is
   begin
      if ( c ) then return t; else return f; end if;
   end function ite;

   function toSl(constant c : boolean) return std_logic is
   begin
      if (c) then return '1'; else return '0'; end if;
   end function toSl;

   constant FIXED_STALL_C    : integer   := FIXED_STALL_G;
   constant FIXED_STALL_B2A_C: integer   := 8*FIXED_STALL_C;
   constant TIMEOUT_C        : natural   := 2**LD_PLD_SIZE_C * 5 * ite(FIXED_STALL_C > 0, FIXED_STALL_C, 1);
   constant ALV_TIMEOUT_C    : unsigned  := to_unsigned(TIMEOUT_C/2, integer(ceil(log2(real(TIMEOUT_C)))) + 1);
   constant WINSZ_C          : positive  := 3;
   constant LD_PAUSE_C       : natural   := 16;

   constant PKT_SEED_1_C     : positive  := 237;
   constant PKT_SEED_2_C     : positive  := 7239;

   constant N_PKTS_C         : positive  := N_PKTS_G;

   constant LD_DROP_C        : positive  := 4;
   constant DROP_ENA_C       : std_logic := toSl(DROP_ENA_G /= 0);

   type   EPArray           is array(natural range <>) of EPType;
   type   SeqNoArray        is array(natural range <>) of RelLnkSeqNoType;

   signal epChnlInp          : EPArray(0 to 1);
   signal rdyChnlInp         : std_logic_vector(epChnlInp'range);

   signal epChnlOut          : EPArray(0 to 1);
   signal rdyChnlOut         : std_logic_vector(epChnlOut'range);

   signal spcOutRx           : RelLnkSeqNoType;

   signal epFifo             : EPType;
   signal rdyFifo            : std_logic;

   constant DROP_SEED_1_C    : IntArray  := ( 19863, 31798 );
   constant DROP_SEED_2_C    : IntArray  := ( 886541, 999231);
   constant PAUSE_SEED_1_C   : IntArray  := (  87, 99 );
   constant PAUSE_SEED_2_C   : IntArray  := ( 777777, 888777 );

   signal epInpO             : EPType    := EP_INIT_C;
   signal rdyInpO            : std_logic := '1';
   signal epInpI             : EPType    := EP_INIT_C;
   signal rdyInpI            : std_logic := '1';

   signal epOutO             : EPType    := EP_INIT_C;
   signal rdyOutO            : std_logic := '1';

   signal epOutI             : EPType    := EP_INIT_C;
   signal rdyOutI            : std_logic := '1';

   signal idx                : natural   := 0;
   signal got                : natural   := 0;
   signal phase              : natural   := 0;

   signal statsPing          : RelLnkStatsType;
   signal statsPong          : RelLnkStatsType;

   constant END_PHASE_C : integer := 4;

begin

   P_CLK : process is
   begin
      clockGenerator(clk);
   end process P_CLK;

   P_FEED : process ( clk ) is
      variable s1      : positive := PKT_SEED_1_C;
      variable s2      : positive := PKT_SEED_2_C;
      variable s1Chk   : positive := PKT_SEED_1_C;
      variable s2Chk   : positive := PKT_SEED_2_C;
      variable u       : unsigned(LD_PLD_SIZE_C - 1 downto 0);
      variable lst     : signed(LD_PLD_SIZE_C downto 0) := (others => '0');
      variable lstChk  : signed(LD_PLD_SIZE_C downto 0) := (others => '0');
      variable d       : std_logic_vector(7 downto 0)   := (others => '0');
      variable dChk    : std_logic_vector(7 downto 0)   := (others => '0');
      variable pkts    : integer  := N_PKTS_C;
   begin
      if ( rising_edge( clk ) ) then

         if ( ((epInpI.vld = '0') and (pkts > 0))) then
            -- init
            epInpI.vld <= '1';
         end if;

         if ( (epInpI.vld and rdyInpI) = '1' ) then
            if ( lst < 0 ) then
               rnd(s1,s2,u);
               lst     := signed(resize(u, lst'length));
               if ( pkts = 0 ) then
                  epInpI.vld <= '0';
               else
                  pkts := pkts - 1;
               end if;
            else
               lst     := lst - 1;
            end if;
            rnd(s1,s2,d);
         end if;

         if ( (epOutO.vld and rdyOutO) = '1' ) then
            assert ( epOutO.lst = lstChk(lstChk'left) ) severity failure;
            assert ( epOutO.dat = dChk                ) severity failure;
            if ( epOutO.lst = '1' ) then
               got <= got + 1;
               if ( got mod 100 = 0 ) then
                 report "received " & integer'image(got) & "/" & integer'image(N_PKTS_C) & " frames";
               end if;
               rnd(s1Chk, s2Chk, u);
               lstChk  := signed(resize(u, lstChk'length));
            else
               lstChk  := lstChk - 1;
            end if;
            rnd(s1Chk, s2Chk, dChk);
         end if;
         if ( got = N_PKTS_C ) then
            if ( FLOW_CTL_G /= 0 and DROP_ENA_G = 0 ) then
               assert statsPing.txRex = 0 report "Retransmission count of zero expected" severity failure;
               assert statsPing.txAbt = 0 report "Retransmission abort count of zero expected" severity failure;
            end if;
            report "PING/Sending Station Statistics:";
            reportStats(statsPing);
            report "PONG/Receiving Station Statistics:";
            reportStats(statsPong);
            report "TEST PASSED";
            don <= true;
         end if;

         epInpI.lst <= lst(lst'left);
         epInpI.dat <= d;

      end if;
   end process P_FEED;

   U_PING : entity work.RelLnk
      generic map (
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
         PRESCALER_G     => PRESCALER_G,
         REX_TIMEOUT_G   => to_unsigned(TIMEOUT_C, RelLnkTimeoutType'length),
         ALV_TIMEOUT_G   => ALV_TIMEOUT_C,
         FAST_ACK_G      => false,
         REL_LNK_WINSZ_G => WINSZ_C
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInpTx        => epInpO.dat,
         vldInpTx        => epInpO.vld,
         lstInpTx        => epInpO.lst,
         rdyInpTx        => rdyInpO,
         datOutRx        => open,
         vldOutRx        => open,
         lstOutRx        => open,
         rdyOutRx        => '1',

         datOutTx        => epChnlInp(0).dat,
         vldOutTx        => epChnlInp(0).vld,
         lstOutTx        => epChnlInp(0).lst,
         rdyOutTx        => rdyChnlInp(0),
         datInpRx        => epChnlOut(1).dat,
         vldInpRx        => epChnlOut(1).vld,
         lstInpRx        => epChnlOut(1).lst,
         rdyInpRx        => rdyChnlOut(1),

         statistics      => statsPing
      );

   G_CHNL : for chnl in epChnlInp'range generate
      signal epDropO       : EPType;
      signal rdyDropO      : std_logic;
   begin

   U_DROP : entity work.PktDropRnd
      generic map (
         LD_RND_G        => LD_DROP_C,
         SEED_1_G        => DROP_SEED_1_C(chnl),
         SEED_2_G        => DROP_SEED_2_C(chnl)
      )
      port map (
         clk             => clk,
         rst             => rst,

         ena             => DROP_ENA_C,
         ack             => open,

         datInp          => epChnlInp(chnl).dat,
         vldInp          => epChnlInp(chnl).vld,
         lstInp          => epChnlInp(chnl).lst,
         rdyInp          => rdyChnlInp(chnl),

         datOut          => epDropO.dat,
         vldOut          => epDropO.vld,
         lstOut          => epDropO.lst,
         rdyOut          => rdyDropO
      );

   G_NO_FLOW_CTL : if ( FLOW_CTL_G = 0 ) generate
   begin

      U_PAUSE : entity work.StrmPauseRnd
         generic map (
            LD_PAUSE_G      => LD_PAUSE_C,
            SEED_1_G        => PAUSE_SEED_1_C(chnl),
            SEED_2_G        => PAUSE_SEED_2_C(chnl),
            FIXED_STALL_G   => FIXED_STALL_C
         )
         port map (
            clk             => clk,
            rst             => rst,

            datInp          => epDropO.dat,
            vldInp          => epDropO.vld,
            lstInp          => epDropO.lst,
            rdyInp          => rdyDropO,

            datOut          => epChnlOut(chnl).dat,
            vldOut          => epChnlOut(chnl).vld,
            lstOut          => epChnlOut(chnl).lst,
            rdyOut          => rdyChnlOut(chnl)
         );

   end generate G_NO_FLOW_CTL;

   G_FLOW_CTL : if ( FLOW_CTL_G /= 0 ) generate
      signal overflow    : std_logic;
   begin

      epChnlOut(chnl) <= epDropO;
      rdyDropO        <= rdyChnlOut(chnl);

   end generate G_FLOW_CTL;

   end generate G_CHNL;

   U_PONG : entity work.RelLnk
      generic map (
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
         PRESCALER_G     => PRESCALER_G,
         REX_TIMEOUT_G   => to_unsigned(TIMEOUT_C, RelLnkTimeoutType'length),
         ALV_TIMEOUT_G   => ALV_TIMEOUT_C,
         FAST_ACK_G      => false,
         REL_LNK_WINSZ_G => WINSZ_C
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInpTx        => x"00",
         vldInpTx        => '0',
         lstInpTx        => '0',
         rdyInpTx        => open,

         datOutRx        => epFifo.dat,
         vldOutRx        => epFifo.vld,
         lstOutRx        => epFifo.lst,
         rdyOutRx        => rdyFifo,
         spcOutRx        => spcOutRx,

         datOutTx        => epChnlInp(1).dat,
         vldOutTx        => epChnlInp(1).vld,
         lstOutTx        => epChnlInp(1).lst,
         rdyOutTx        => rdyChnlInp(1),
         datInpRx        => epChnlOut(0).dat,
         vldInpRx        => epChnlOut(0).vld,
         lstInpRx        => epChnlOut(0).lst,
         rdyInpRx        => rdyChnlOut(0),

              statistics      => statsPong
   );

   G_NO_FIFO : if ( FLOW_CTL_G = 0 ) generate
   begin
      spcOutRx   <= to_unsigned(WINSZ_C, spcOutRx'length);
      epOutI     <= epFifo;
      rdyFifo    <= rdyOutI;
   end generate G_NO_FIFO;


   G_FIFO : if ( FLOW_CTL_G /= 0 ) generate
      signal fifoWrEna      : std_logic;
      signal fifoRdEna      : std_logic;
      signal fifoFull       : std_logic;
      signal fifoEmpty      : std_logic;
      signal fifoDatOut     : std_logic_vector(8 downto 0);
      signal fifoDatInp     : std_logic_vector(8 downto 0);
      signal fifoFrames     : integer := 0;
   begin

      P_CHECK : process ( clk ) is
         variable v : integer;
      begin
         if ( rising_edge( clk ) ) then
            v := fifoFrames;
            assert DROP_ENA_G = 1 or statsPing.txAbt = 0 severity failure;
            if ( (fifoWrEna and fifoDatInp(8)) = '1' ) then
               v := v + 1;
            end if;
            if ( (fifoRdEna and fifoDatOut(8)) = '1' ) then
               v := v - 1;
            end if;
            fifoFrames <= v;
            if ( fifoFull = '1' ) then
               report "FULL with " & integer'image(v) & " frames";
            end if;
            assert ( fifoFull = '0' ) severity failure;
         end if;
      end process P_CHECK;

      rdyFifo      <= not fifoFull;
      fifoWrEna    <= rdyFifo and epFifo.vld;
      fifoDatInp   <= epFifo.lst & epFifo.dat;

      U_FIFO : entity work.PktUtilFifo
         generic map (
            LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
            WR_UNDO_G       => false,
            RD_UNDO_G       => false,
            DATA_WIDTH_G    => 9
         )
         port map (
            clk             => clk,
            rst             => rst,

            datInp          => fifoDatInp,
            wrEna           => fifoWrEna,
            full            => fifoFull,
            datOut          => fifoDatOut,
            rdEna           => fifoRdEna,
            empty           => fifoEmpty
         );

      spcOutRx         <= to_unsigned(0, spcOutRx'length) when fifoFrames > WINSZ_C else to_unsigned(WINSZ_C, spcOutRx'length) - fifoFrames;

      epOutI.lst       <= fifoDatOut(8);
      epOutI.dat       <= fifoDatOut(7 downto 0);
      epOutI.vld       <= not fifoEmpty;

      fifoRdEna        <= epOutI.vld and rdyOutI;

   end generate G_FIFO;

   U_PAUSE_INP : entity work.StrmPauseRnd
      generic map (
         LD_PAUSE_G      => LD_PAUSE_C,
         SEED_1_G        => 7869,
         SEED_2_G        => 555555,
         FIXED_STALL_G   => ite(FIXED_STALL_C >= 0, 0, -1)
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInp          => epInpI.dat,
         vldInp          => epInpI.vld,
         lstInp          => epInpI.lst,
         rdyInp          => rdyInpI,

         datOut          => epInpO.dat,
         vldOut          => epInpO.vld,
         lstOut          => epInpO.lst,
         rdyOut          => rdyInpO
      );

   U_PAUSE_OUT : entity work.StrmPauseRnd
      generic map (
         LD_PAUSE_G      => LD_PAUSE_C,
         SEED_1_G        => 4109,
         SEED_2_G        => 111986,
         FIXED_STALL_G   => ite(FIXED_STALL_C >= 0, 0, -1)
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInp          => epOutI.dat,
         vldInp          => epOutI.vld,
         lstInp          => epOutI.lst,
         rdyInp          => rdyOutI,

         datOut          => epOutO.dat,
         vldOut          => epOutO.vld,
         lstOut          => epOutO.lst,
         rdyOut          => rdyOutO
      );

end architecture rtl;



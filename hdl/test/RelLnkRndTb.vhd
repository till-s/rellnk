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
      LD_PLD_SIZE_G    : natural := 3;
      DROP_ENA_G       : natural := 1;
      FIXED_STALL_G    : integer := -10;
      N_PKTS_G         : natural := 20000;
      FLOW_CTL_G       : integer := 0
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

   type   EPArray           is array(0 to 1) of EPType;
   type   SeqNoArray        is array(0 to 1) of RelLnkSeqNoType;

   signal epChnlInp          : EPArray;
   signal rdyChnlInp         : std_logic_vector(epChnlInp'range);

   signal epChnlOut          : EPArray;
   signal rdyChnlOut         : std_logic_vector(epChnlOut'range);

   signal spcOutRx           : SeqNoArray;

   constant DROP_SEED_1_C    : IntArray := ( 19863, 31798 );
   constant DROP_SEED_2_C    : IntArray := ( 886541, 999231);
   constant PAUSE_SEED_1_C   : IntArray := (  87, 99 );
   constant PAUSE_SEED_2_C   : IntArray := ( 777777, 888777 );

   signal datInpO            : std_logic_vector(7 downto 0);
   signal vldInpO            : std_logic := '0';
   signal rdyInpO            : std_logic;
   signal lstInpO            : std_logic;
   signal datInpI            : std_logic_vector(7 downto 0);
   signal vldInpI            : std_logic := '0';
   signal rdyInpI            : std_logic;
   signal lstInpI            : std_logic;

   signal datOutO            : std_logic_vector(7 downto 0);
   signal vldOutO            : std_logic;
   signal rdyOutO            : std_logic := '1';
   signal lstOutO            : std_logic;
   signal datOutI            : std_logic_vector(7 downto 0);
   signal vldOutI            : std_logic;
   signal rdyOutI            : std_logic := '1';
   signal lstOutI            : std_logic;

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

         if ( ((vldInpI = '0') and (pkts > 0))) then
            -- init
            vldInpI <= '1';
         end if;

         if ( (vldInpI and rdyInpO) = '1' ) then
            if ( lst < 0 ) then
               rnd(s1,s2,u);
               lst     := signed(resize(u, lst'length));
               if ( pkts = 0 ) then
                  vldInpI <= '0';
               else
                  pkts := pkts - 1;
               end if;
            else
               lst     := lst - 1;
            end if;
            rnd(s1,s2,d);
         end if;
            
         if ( (vldOutO and rdyOutI) = '1' ) then
            assert ( lstOutO = lstChk(lstChk'left) ) severity failure;
            assert ( datOutO = dChk                ) severity failure;
            if ( lstOutO = '1' ) then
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
	    report "PING/Sending Station Statistics:";
	    reportStats(statsPing);
	    report "PONG/Receiving Station Statistics:";
	    reportStats(statsPong);
            report "TEST PASSED";
            don <= true;
         end if;

         lstInpI <= lst(lst'left);
         datInpI <= d;

      end if;
   end process P_FEED;

   U_PING : entity work.RelLnk
      generic map (
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
         REX_TIMEOUT_G   => to_unsigned(TIMEOUT_C, RelLnkTimeoutType'length),
         ALV_TIMEOUT_G   => ALV_TIMEOUT_C,
         FAST_ACK_G      => false,
         REL_LNK_WINSZ_G => WINSZ_C
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInpTx        => datInpO,
         vldInpTx        => vldInpO,
         lstInpTx        => lstInpO,
         rdyInpTx        => rdyInpI,
         datOutRx        => open,
         vldOutRx        => open,
         lstOutRx        => open,
         rdyOutRx        => '1',
         spcOutRx        => spcOutRx(1),
 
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
      signal epdrop2fifo   : EPType;
      signal rdydrop2fifo  : std_logic;
      signal epfifo2pause  : EPType;
      signal rdyfifo2pause : std_logic;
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

         datOut          => epdrop2fifo.dat,
         vldOut          => epdrop2fifo.vld,
         lstOut          => epdrop2fifo.lst,
         rdyOut          => rdydrop2fifo
      );

   G_NO_FLOW_CTL : if ( FLOW_CTL_G = 0 ) generate
   begin

      epfifo2pause   <= epdrop2fifo;
      rdydrop2fifo   <= rdyfifo2pause;
      spcOutRx(chnl) <= to_unsigned(WINSZ_C, spcOutRx(0)'length);

   end generate G_NO_FLOW_CTL;

   G_FLOW_CTL : if ( FLOW_CTL_G /= 0 ) generate
      signal overflow    : std_logic;
      signal frameCnt    : RelLnkSeqNoType;
   begin

      P_SPC : process ( frameCnt ) is
      begin
         spcOutRx(chnl) <= to_unsigned(WINSZ_C, spcOutRx(0)'length);
      end process P_SPC;

      P_CHECK : process ( clk ) is
      begin
         if ( rising_edge( clk ) ) then
            assert ( overflow = '0' ) severity failure;
         end if;
      end process P_CHECK;

      U_BUF : entity work.StrmBufOrDrop
         generic map (
            LD_FIFO_DEPTH_G => LD_PLD_SIZE_C + 1,
            LD_FRAME_CNT_G  => frameCnt'length
         )
         port map (
            clk             => clk,
            rst             => rst,

            datInp          => epdrop2fifo.dat,
            vldInp          => epdrop2fifo.vld,
            lstInp          => epdrop2fifo.lst,
            rdyInp          => rdydrop2fifo,

            datOut          => epfifo2pause.dat,
            vldOut          => epfifo2pause.vld,
            lstOut          => epfifo2pause.lst,
            rdyOut          => rdyfifo2pause,
            overflow        => overflow,
            frameCnt        => frameCnt
         );
   end generate G_FLOW_CTL;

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

         datInp          => epfifo2pause.dat,
         vldInp          => epfifo2pause.vld,
         lstInp          => epfifo2pause.lst,
         rdyInp          => rdyfifo2pause,

         datOut          => epChnlOut(chnl).dat,
         vldOut          => epChnlOut(chnl).vld,
         lstOut          => epChnlOut(chnl).lst,
         rdyOut          => rdyChnlOut(chnl)
      );

   end generate G_CHNL;

   U_PONG : entity work.RelLnk
      generic map (
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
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
         datOutRx        => datOutI,
         vldOutRx        => vldOutI,
         lstOutRx        => lstOutI,
         rdyOutRx        => rdyOutO,
         spcOutRx        => spcOutRx(0),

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

--   G_FLOW_CTL : if ( FLOW_CTL_G /= 0 ) generate
--      signal fifoWrEna      : std_logic;
--      signal fifoRdEna      : std_logic;
--      signal fifoFull       : std_logic;
--      signal fifoEmpty      : std_logic;
--      signal fifoDatOut     : std_logic_vector(8 downto 0);
--      signal fifoDatInp     : std_logic_vector(8 downto 0);
--      signal fifoFrames     : integer := 0;
--   begin
--
--      P_CHECK : process ( clk ) is
--         variable v : integer;
--      begin
--         if ( rising_edge( clk ) ) then
--            v := fifoFrames;
--            if ( (fifoWrEna and fifoDatInp(8)) = '1' ) then
--               v := v + 1;
--            end if;
--            if ( (fifoRdEna and fifoDatOut(8)) = '1' ) then
--               v := v - 1;
--            end if;
--            fifoFrames <= v;
--            if ( fifoFull = '1' ) then
--               report "FULL with " & integer'image(v) & " frames";
--            end if;
--            assert ( fifoFull = '0' ) severity failure;
--         end if;
--      end process P_CHECK;
--
--      rdydrop2fifo <= not fifoFull;
--      fifoWrEna    <= rdyDrop2fifo and epdrop2fifo.vld;
--      fifoDatInp   <= epdrop2fifo.lst & epdrop2fifo.dat;
--
--      U_FIFO : entity work.PktUtilFifo
--         generic map (
--            LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_C,
--            WR_UNDO_G       => false,
--            RD_UNDO_G       => false,
--            DATA_WIDTH_G    => 9
--         )
--         port map (
--            clk             => clk,
--            rst             => rst,
--
--            datInp          => fifoDatInp,
--            wrEna           => fifoWrEna,
--            full            => fifoFull,
--            datOut          => fifoDatOut,
--            rdEna           => fifoRdEna,
--            empty           => fifoEmpty
--         );
--
--         spcOutRx(chnl)   <= to_unsigned(0, spcOutRx(0)'length) when fifoFrames > 2 else to_unsigned(WINSZ_C, spcOutRx(0)'length) - fifoFrames;
--
--         epfifo2pause.lst <= fifoDatOut(8);
--         epfifo2pause.dat <= fifoDatOut(7 downto 0);
--
--         epfifo2pause.vld <= not fifoEmpty;
--         fifoRdEna        <= epfifo2pause.vld and rdyfifo2pause;
--
--   end generate G_FLOW_CTL;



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

         datInp          => datInpI,
         vldInp          => vldInpI,
         lstInp          => lstInpI,
         rdyInp          => rdyInpO,

         datOut          => datInpO,
         vldOut          => vldInpO,
         lstOut          => lstInpO,
         rdyOut          => rdyInpI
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

         datInp          => datOutI,
         vldInp          => vldOutI,
         lstInp          => lstOutI,
         rdyInp          => rdyOutO,

         datOut          => datOutO,
         vldOut          => vldOutO,
         lstOut          => lstOutO,
         rdyOut          => rdyOutI
      );

end architecture rtl;



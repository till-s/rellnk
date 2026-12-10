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

use     work.CrcPkg.all;
use     work.RelLnkPkg.all;

entity RelLnk is
   generic (
      -- *must* be able to hold REL_LNK_WINSZ_G frames
      -- including their header (2 bytes).
      LD_FIFO_DEPTH_G : natural;
      -- timing prescaler; for retransmission and keep-alive
      -- timers.
      PRESCALER_G     : positive := 1;
      -- retransmission timeout; pick so that this is
      -- longer than the worst-case round trip time!
      REX_TIMEOUT_G   : RelLnkTimeoutType;
      -- keep-alive timeout; if nothing has been
      -- send within this timespan an ACK is forced.
      ALV_TIMEOUT_G   : unsigned := "";
      -- enable sending ACK immediately after receiving the
      -- header; this may abort retransmissions (before the
      -- packet has been received!) but is more responsive
      -- if there are store-and forward elements upstream
      -- (e.g., CRC checking).
      -- Use only if the peer is guaranteed to have sent
      -- a full frame before it gets to see an immediate
      -- ACK.
      FAST_ACK_G      : boolean;
      -- max number of unacked frames that may be sent
      REL_LNK_WINSZ_G : positive range 1 to (2**RelLnkSeqNoType'length - 1) := 3;
      -- support OOB in TX path
      HAVE_OOB_TX_G   : boolean := true;
      -- support OOB in RX path
      HAVE_OOB_RX_G   : boolean := true;
      -- support fast-abort of retransmissions; if an ACK to a retransmission
      -- is received then transmission of the ACKed packet is aborted immediately
      -- (since it would be discarded by the peer). However, this requires
      -- the downstream CRC and/or encoder to support 'jamming' a packet, i.e.,
      -- mark it in a way so that the receiver rejects it.
      FAST_REX_ABRT_G : boolean := false;
      SYN_MASTER_G    : boolean := false
   );
   port (
      clk             : in  std_logic;
      rst             : in  std_logic;

      -- 'reliable' interface

      -- accept data for transmission
      datInpTx        : in  std_logic_vector(7 downto 0) := (others => '0');
      vldInpTx        : in  std_logic                    := '0';
      lstInpTx        : in  std_logic                    := '0';
      rdyInpTx        : out std_logic;

      oobInpTx        : in  std_logic_vector(7 downto 0) := (others => '0');

      -- deliver received data
      datOutRx        : out std_logic_vector(7 downto 0);
      vldOutRx        : out std_logic;
      lstOutRx        : out std_logic;
      rdyOutRx        : in  std_logic                    := '1';
      -- abort current RX. Packet not ACKed to peer and
      -- the rest of the current packet is dropped
      -- Note that this feature is disabled if
      -- FAST_ACK is enabled.
      -- Note: vldOutRx, lstOutRx and datOutRx are
      --       still streaming the packet but
      --       'rdyOutRx' is asserted for the remainder
      --       of the packet internally.
      abtOutRx        : in  std_logic := '0';
      -- number of packets that can currently be accepted;
      -- can be used to throttle traffic.
      spcOutRx        : in  RelLnkSeqNoType := to_unsigned(REL_LNK_WINSZ_G, RelLnkSeqNoType'length);

      oobOutRx        : out std_logic_vector(7 downto 0);

      -- syn request (only if SYN_MASTER_G = true )
      synReq          : in  std_logic := '0';
      -- SYN is being handled; asserted while in progress
      -- (can be used to reset upstream components)
      synAck          : out std_logic;

      -- 'unreliable' interface

      -- send to unreliable channel
      datOutTx        : out std_logic_vector(7 downto 0);
      vldOutTx        : out std_logic;
      lstOutTx        : out std_logic;
      rdyOutTx        : in  std_logic;

      -- a retransmission was aborted; used by
      -- encoder/CRC to mark a packet as invalid (since
      -- it is incomplete)
      abtOutTx        : out std_logic;

      -- receive from unreliable channel
      datInpRx        : in  std_logic_vector(7 downto 0);
      vldInpRx        : in  std_logic;
      lstInpRx        : in  std_logic;
      rdyInpRx        : out std_logic;

      -- statistics (hopefully optimized away when unused)
      rstStatistics   : in  std_logic := '0';
      statistics      : out RelLnkStatsType
   );
end entity RelLnk;

architecture rtl of RelLnk is

   function nbits(constant x : in integer) return natural is
      variable n : natural;
   begin
      -- reserve at least one bit (for x = 0 or 1)
      -- signed(nbits downto 0) would work well for n=0
      -- but ghdl simulation warns about to_signed(-1, 1)
      -- truncating a bit-vector (even though 1 bit can
      -- perfectly represent -1, 0).
      n := 1;
      while ( x > 2**n - 1 ) loop
         n := n + 1;
      end loop;
      return n;
   end function nbits;

   -- flow-control / busy note:
   -- the REX queue must periodically traversed resetting expired
   -- timeouts to the current time - otherwise there might be a roll-over
   -- at some point!

   subtype  AliveTimeoutType   is signed(ALV_TIMEOUT_G'length downto 0);
   subtype  FifoPtrType        is signed(LD_FIFO_DEPTH_G downto 0);

   constant LD_REX_FIFO_DEPTH_C : natural          := RelLnkSeqNoType'length;
   constant KEEPALV_TIMEOUT_C   : AliveTimeoutType := AliveTimeoutType(resize(ALV_TIMEOUT_G, AliveTimeoutType'length));
   constant REX_FIFO_WIDTH_C    : natural          := RelLnkSeqNoExtType'length + FifoPtrType'length + RelLnkTimeoutType'length;
   constant REL_LNK_WINSZ_C     : RelLnkSeqNoType  := to_unsigned(REL_LNK_WINSZ_G, RelLnkSeqNoType'length);

   -- convert from 1 based to -1 based count.
   constant PRESCALER_C         : integer          := PRESCALER_G - 2;

   subtype  PrescalerType      is signed(nbits(PRESCALER_C) downto 0);

   constant PRESC_INIT_C        : PrescalerType    := to_signed(PRESCALER_C, PrescalerType'length);

   signal   fifoFull     : std_logic;
   signal   fifoEmpty    : std_logic;
   signal   fifoWrEna    : std_logic;
   signal   fifoWrDat    : std_logic_vector(7 downto 0);
   signal   fifoRdEna    : std_logic;
   signal   fifoRdDat    : std_logic_vector(7 downto 0);
   signal   fifoWrUndo   : std_logic;
   signal   fifoRdUndo   : std_logic;
   signal   fifoWrPtr    : FifoPtrType;
   signal   fifoRdPtr    : FifoPtrType;

   signal   fifoRst      : std_logic;

   signal   rexFifoWrEna : std_logic;
   signal   rexFifoWrUndo: std_logic;
   signal   rexFifoWrDat : std_logic_vector(REX_FIFO_WIDTH_C - 1 downto 0);
   signal   rexFifoRdDat : std_logic_vector(REX_FIFO_WIDTH_C - 1 downto 0);
   signal   rexFifoRdEna : std_logic;
   signal   rexFifoEmpty : std_logic;
   signal   rexFifoWrPtr : signed(LD_REX_FIFO_DEPTH_C downto 0);
   signal   rexFifoRdPtr : signed(LD_REX_FIFO_DEPTH_C downto 0);
   signal   rexFifoCmPtr : signed(LD_REX_FIFO_DEPTH_C downto 0);


   type     TxStateType is (IDLE, TX_ACK, TX_HDR, TX_OOB, TX_PLD, REX_HDR, REX_OOB, REX_PLD, REX_CLEAN, REX_RST_RPTR, REX_ABORT, COMMIT, TX_SYN);
   type     RxStateType is (IDLE, DROP, STRIP_HDR, COPY_OOB, COPY_PLD, RX_SYN);

   type     Slv9Array   is array (natural range <>) of std_logic_vector(8 downto 0);
   type     Uns8Array   is array (natural range <>) of unsigned(7 downto 0);

   type     RegType   is record
      txState           : TxStateType;
      txOobOnly         : std_logic;
      rxState           : RxStateType;
      rxOobOnly         : std_logic;
      txReq             : RelLnkSeqNoExtType;
      txAck             : RelLnkSeqNoExtType;
      txAckDly          : RelLnkSeqNoExtType;
      txOob             : std_logic_vector(7 downto 0);
      txWin             : RelLnkSeqNoType;
      rxReq             : RelLnkSeqNoExtType;
      rxAck             : RelLnkSeqNoExtType;
      rxOob             : std_logic_vector(7 downto 0);
      rxSpc             : RelLnkSeqNoType;
      rxSpcLst          : RelLnkSeqNoType;
      rexReq            : RelLnkSeqNoExtType;
      rexAck            : RelLnkSeqNoExtType;
      presc             : PrescalerType;
      curTime           : RelLnkTimeoutType;
      sendAck           : signed(KEEPALV_TIMEOUT_C'range);
      rexCmPtr          : signed(LD_REX_FIFO_DEPTH_C downto 0);
      rexRdPtr          : FifoPtrType;
      rexLstPtr         : FifoPtrType;
      fifoHoldPtr       : FifoPtrType;
      rxAbort           : std_logic;
      syn               : std_logic;
      synSent           : std_logic;
      stats             : RelLnkStatsType;
   end record RegType;

   constant REG_INIT_C : RegType := (
      txState           => IDLE,
      txOobOnly         => '0',
      rxState           => IDLE,
      rxOobOnly         => '0',
      txReq             => to_unsigned(0, RelLnkSeqNoExtType'length),
      txAck             => to_unsigned(0, RelLnkSeqNoExtType'length),
      txAckDly          => to_unsigned(0, RelLnkSeqNoExtType'length),
      txOob             => (others => '0'),
      txWin             => REL_LNK_WINSZ_C,
      rxReq             => to_unsigned(0, RelLnkSeqNoExtType'length),
      rxAck             => to_unsigned(0, RelLnkSeqNoExtType'length),
      rxOob             => (others => '0'),
      rxSpc             => REL_LNK_WINSZ_C,
      rxSpcLst          => REL_LNK_WINSZ_C,
      rexReq            => to_unsigned(0, RelLnkSeqNoExtType'length),
      rexAck            => to_unsigned(0, RelLnkSeqNoExtType'length),
      -- initialize so it rolls-over immediately; also correct
      -- for PRESCALER_G = 1
      presc             => PRESC_INIT_C,
      curTime           => (others => '0'),
      sendAck           => KEEPALV_TIMEOUT_C,
      rexCmPtr          => (others => '0'),
      rexRdPtr          => (others => '0'),
      rexLstPtr         => (others => '0'),
      fifoHoldPtr       => (others => '0'),
      rxAbort           => '0',
      syn               => '0',
      synSent           => '0',
      stats             => REL_LNK_STATS_INIT_C
   );

   function timeDiff(constant l,r: unsigned) return signed is
   begin
      return signed(l - r);
   end function timeDiff;

   function getTimeout(constant x : std_logic_vector) return RelLnkTimeoutType is
      constant r : natural := 0;
      constant l : natural := r + RelLnkTimeoutType'length - 1;
   begin
      return RelLnkTimeoutType(x(l downto r));
   end function getTimeout;

   function setTimeout(constant x : std_logic_vector; constant t : RelLnkTimeoutType) return std_logic_vector is
      constant r : natural := 0;
      constant l : natural := r + RelLnkTimeoutType'length - 1;
      variable v : std_logic_vector(x'range);
   begin
      v := x;
      v(l downto r) := std_logic_vector(t);
      return v;
   end function setTimeout;

   function getLstPtr(constant x : std_logic_vector) return signed is
      constant r : natural := RelLnkTimeoutType'length;
      constant l : natural := r + FifoPtrType'length - 1;
   begin
      -- don't resize right-shifted 'signed' since that would preserve a sign bit
      -- shifted from a field to the left!
      return signed(x(l downto r));
   end function getLstPtr;

   function getReqNo(constant x : std_logic_vector) return RelLnkSeqNoExtType is
      constant r : natural := RelLnkTimeoutType'length + FifoPtrType'length;
      constant l : natural := r + RelLnkSeqNoExtType'length - 1;
   begin
      return RelLnkSeqNoExtType(x(l downto r));
   end function getReqNo;

   function rexExpired(constant state : in RegType; constant req: in RelLnkSeqNoExtType)
   return boolean is
   begin
      -- NOTE: the simple algorithm:
      --
      --        return state.txAck - req < REL_LNK_WINSZ_C;
      --
      -- can be used when cleaning the queue (as the software implementation does)
      -- because walking the queue is terminated when txAck - req == -1 (mod. WINSZ)
      -- However, when we walk the REX queue for actual retransmission and want
      -- to check if a particular entry has expired then we might have passed
      -- the (-1) difference which serves as a sentinel when cleaning:
      -- E.g., if txACK = 0 and the REX queue contains rexREQs = 1, 2, 3 then
      -- reaching rexREQ = 2 would find txACK - rexREQ = -2  which would result
      -- in the REQ being deemed expired - even though it is not.
      --
      -- Even with the flawed expiration test the entity still worked; the false-positive
      -- would prematurely go through REX_ABORT, then do a clean (where the test works
      -- fine) and eventually a new retransmission. I.e., retransmissions were never
      -- chained.
      --
      -- The difference (modulo winsize + 1) of 'txAck - rexAck' can run from 0..winsize
      -- and 'req - rexAck' runs from 1..winsize. All entries where the 'relative ACK'
      -- is bigger or equal to the 'relative REQ' are expired
      return (state.txAck - state.rexAck) >= (req - state.rexAck);
   end function rexExpired;

   signal   r           : RegType := REG_INIT_C;
   signal   rin         : RegType;

begin

   P_COMB : process (
      r,
      datInpTx, vldInpTx, lstInpTx,
      rdyOutTx,
      oobInpTx,
      datInpRx, vldInpRx, lstInpRx,
      rdyOutRx, abtOutRx, spcOutRx,
      fifoFull, fifoWrPtr, fifoEmpty, fifoRdPtr, fifoRdDat,
      rexFifoEmpty, rexFifoRdDat, rexFifoWrPtr,
      rst, synReq,
      rstStatistics
   ) is
      variable v         : RegType;
      variable txDat     : std_logic_vector(7 downto 0);
      variable abortTx   : std_logic;
   begin
      v             :=  r;
      fifoWrUndo    <= '0';
      fifoRdUndo    <= '0';
      fifoWrEna     <= '0';
      fifoRdEna     <= '0';
      fifoRst       <= rst;
      rexFifoWrEna  <= '0';
      rexFifoRdEna  <= '0';
      rdyInpTx      <= '0';
      vldOutTx      <= '0';
      lstOutTx      <= '0';
      rdyInpRx      <= '0';
      vldOutRx      <= '0';
      lstOutRx      <= '0';
      txDat         := datInpTx;
      rexFifoWrDat  <= std_logic_vector(r.txReq) & std_logic_vector(fifoWrPtr) & std_logic_vector(r.curTime + REX_TIMEOUT_G);
      rexFifoWrUndo <= '0';
      datOutRx      <= datInpRx;
      lstOutRx      <= lstInpRx;
      abortTx       := '0';

      -- verify and register spcOutRx
      if ( spcOutRx > REL_LNK_WINSZ_C ) then
         v.rxSpc       := REL_LNK_WINSZ_C;
      else
         v.rxSpc       := spcOutRx;
      end if;

      if ( r.presc < 0 ) then
         v.presc   := PRESC_INIT_C;
         v.curTime := r.curTime + 1;
         if ( KEEPALV_TIMEOUT_C'length > 1 ) then
            if ( r.sendAck >= 0 ) then
               v.sendAck := r.sendAck - 1;
            end if;
         end if;
      else
         v.presc := r.presc - 1;
      end if;

      if ( SYN_MASTER_G and (synReq = '1') ) then
         v.syn      := '1';
      end if;

      case ( r.rxState ) is
         when IDLE      =>
            if    ( SYN_MASTER_G and ((r.syn and not r.synSent) = '1') ) then
               v.rxState := RX_SYN;
            elsif ( vldInpRx = '1' ) then
               -- ACK processing
               if ( hdrGetAckExtend(datInpRx, r.txAck) - r.txAck <= r.txReq - r.txAck ) then
                  -- normal case; ack is in the retransmission queue
                  v.txAckDly := hdrGetAckExtend(datInpRx, r.txAck);
                  v.txAck    := v.txAckDly;
               else
                  -- a redundant ack; ignore
               end if;
               v.txWin     := hdrGetWin(datInpRx);

               v.rxState   := STRIP_HDR;
               v.rxOobOnly := '1'; -- drop any payload by default; receive OOB only

               -- REQ processing
               if    ( hdrGetMsgType(datInpRx) = REL_LNK_MSG_ACK_C ) then
                  -- ignore req number of ACKONLY message
                  v.stats.rxAck := r.stats.rxAck + 1;
               elsif ( hdrGetMsgType(datInpRx) = REL_LNK_MSG_SYN_C ) then
                  -- ignore req and ack numbers of SYN message
                  v.txAckDly    := r.txAckDly;
                  v.txAck       := r.txAck;
                  v.stats.rxSyn := r.stats.rxSyn + 1;
                  if ( SYN_MASTER_G ) then
                     v.syn      := '0';
                     v.synSent  := '0';
                  else
                     v.syn      := '1';
                  end if;
               else
                  if ( hdrGetReqExtend(datInpRx, r.rxReq) = r.rxReq + 1 ) then
                     -- new in-order request;
                     if ( FAST_ACK_G ) then
                        v.rxReq   := r.rxReq + 1;
                     else
                        -- reset and use delayed version
                        v.txAck   := r.txAck;
                     end if;
                     if ( SYN_MASTER_G and ( r.syn = '1' ) ) then
                        -- while waiting for SYN discard but ACK
                        -- packets.
                        v.stats.rxDrp := r.stats.rxDrp + 1;
                     else
                        v.rxOobOnly   := '0';
                        -- count rxDat when packet ends in case it is aborted
                     end if;
                  else
                     -- they might not have not seen rxReq; ensure we send an ACK
                     -- NOTE: do not set rxAck back to rxReq - 1; it may be picked
                     --       up by the TX and send out of order!
                     v.sendAck(v.sendAck'left) := '1';
                     v.stats.rxDrp             := r.stats.rxDrp + 1;
                  end if;
               end if;
            end if;

         when DROP      =>
            rdyInpRx <= '1';
            if ( (vldInpRx and lstInpRx) = '1' ) then
               if ( SYN_MASTER_G ) then
                  v.rxState := IDLE;
               else
                  if ( r.syn = '0' ) then
                     v.rxState := IDLE;
                  else
                     v.rxState := RX_SYN;
                  end if;
               end if;
            end if;

         when STRIP_HDR =>
            rdyInpRx <= '1';
            if ( vldInpRx = '1' ) then
               if ( lstInpRx = '1' ) then
                  if ( not FAST_ACK_G and (r.rxOobOnly = '0') ) then
                     -- update ACK only if we are not dropping (rxOobOnly)
                     v.txAck    := r.txAckDly;
                  end if;
                  v.rxState := IDLE;
               else
                  if ( HAVE_OOB_RX_G ) then
                     v.rxState := COPY_OOB;
                  else
                     if ( r.rxOobOnly = '1' ) then
                        v.rxState := DROP;
                     else
                        v.rxState := COPY_PLD;
                     end if;
                  end if;
               end if;
            end if;

         when COPY_OOB  =>
            rdyInpRx <= '1';
            if ( vldInpRx = '1' ) then
               v.rxOob := datInpRx;
               if ( lstInpRx = '1' ) then
                  if ( SYN_MASTER_G or (r.syn = '0') ) then
                     v.rxState := IDLE;
                  else
                     v.rxState := RX_SYN;
                  end if;
               else
                  if ( r.rxOobOnly = '1' ) then
                     v.rxState := DROP;
                  else
                     v.rxState := COPY_PLD;
                  end if;
               end if;
            end if;

         when COPY_PLD  =>
            if ( not FAST_ACK_G and (abtOutRx = '1') ) then
               v.rxAbort := '1';
            end if;
            rdyInpRx <= rdyOutRx or v.rxAbort;
            vldOutRx <= vldInpRx;
            if ( (vldInpRx and lstInpRx and (rdyOutRx or v.rxAbort)) = '1' ) then
               if ( not FAST_ACK_G and (v.rxAbort = '0') ) then
                  v.txAck    := r.txAckDly;
                  v.rxReq    := r.rxReq + 1;
               end if;
               if ( v.rxAbort = '1' ) then
                  v.stats.rxAbt := r.stats.rxAbt + 1;
               else
                  v.stats.rxDat := r.stats.rxDat + 1;
               end if;
               v.rxAbort := '0';
               v.rxState := IDLE;
            end if;

         when RX_SYN    =>
            -- wait until TX is ready to send ack or syn
      end case;

      case ( r.txState ) is
         when IDLE     =>
            if    ( SYN_MASTER_G and (r.syn = '1') ) then
               -- do nothing while SYN is in progress
            elsif ( (rexFifoEmpty = '0') and ( (r.txAck - getReqNo(rexFifoRdDat)) < REL_LNK_WINSZ_C ) ) then
               -- cleanup the retransmission queue; up to REL_LNK_WINSZ_C packets can be in the
               -- retransmission queue with the oldest at the head, the difference (modulo winsize + 1)
               -- runs from 0, 1, (winsize - 1). Any txAck - firstRexReq >= 0 means that some of the
               -- initial rex entries have already been ACKed. Only txAck - firstRexReq < 0 which
               -- means (modulo winsize + 1): txAck - firstRexReq >= REL_LNK_WINSZ indicates that the
               -- entire retransmission is still valid.
               v.txState     := REX_CLEAN;
               v.rexAck      := getReqNo(rexFifoRdDat) - 1;
            elsif ( (rexFifoEmpty = '0' ) and (timeDiff(r.curTime, getTimeout(rexFifoRdDat)) >= 0) ) then
               -- retransmissions?
               if ( r.txWin > 0 ) then
                  v.txState     := REX_HDR;
                  v.rexRdPtr    := r.fifoHoldPtr;
                  v.rexReq      := getReqNo(rexFifoRdDat);
                  v.rexAck      := r.txAck;
                  v.rexLstPtr   := getLstPtr(rexFifoRdDat);
                  rexFifoRdEna  <= '1';
               else
                  -- tx window closed; refresh timouts to avoid roll-overs
                  v.txState     := REX_ABORT;
               end if;
            elsif ( ((r.txReq - r.txAck) < r.txWin) and (vldInpTx = '1') ) then
               -- step sequence number
               v.txReq       := r.txReq + 1;
               v.rxAck       := r.rxReq;
               v.txState     := TX_HDR;
               v.stats.txDat := r.stats.txDat + 1;
            elsif ( r.rxReq /= r.rxAck or (r.sendAck < 0) or (HAVE_OOB_TX_G and (oobInpTx /= r.txOob)) or (r.rxSpc /= r.rxSpcLst ) ) then
               v.rxAck       := r.rxReq;
               v.txState     := TX_ACK;
               v.stats.txAck := r.stats.txAck + 1;
            end if;


         when REX_CLEAN =>
            if ( rexFifoEmpty = '0' ) then
               -- rexAck was the last ACK received when we decided to clean the REX queue
               --  (rexReq - rexAck) runs from 1, 2... up to max. winsize
               --  (txAck  - rexAck) can be  0, 1, 2, up to max. winsize [if all packets are already ACKED]
               -- Thus, we can clean all packets where txAck - rexAck >= rexReq - rexAck
               if ( rexExpired(r, getReqNo(rexFifoRdDat)) ) then
                  v.fifoHoldPtr := getLstPtr(rexFifoRdDat) + 1;
                  rexFifoRdEna  <= '1';
                  v.txState     := REX_RST_RPTR;
               else
                  v.txState     := IDLE;
               end if;
            else
               v.txState     := IDLE;
            end if;

         when REX_RST_RPTR =>
            -- restore read pointer to hold pointer
            fifoRdUndo <= '1';
            v.txState  := REX_CLEAN;
            -- next cycle will have spurious fifoEmpty because
            -- the fifo's read pipeline must be reloaded;
            -- no problem in REX_CLEAN state (listens to *rex*FifoEmpty)

         when TX_ACK | TX_SYN =>
            vldOutTx   <= '1';
            -- pure ACK messages are not retransmitted
            if ( r.txState = TX_ACK ) then
               txDat     := mkHdr1(r.txReq, r.rxAck, REL_LNK_MSG_ACK_C, r.rxSpc);
            else
               txDat     := mkHdr1(r.txReq, r.rxAck, REL_LNK_MSG_SYN_C, r.rxSpc);
               -- reset the timeout; start timing once the messag
               -- has been sent
               v.curTime := (others => '0');
               v.sendAck := KEEPALV_TIMEOUT_C;
               v.presc   := PRESC_INIT_C;
            end if;
            -- rxSpc must not change after we set vldOutTx (while waiting
            -- for rdyOutTx).
            v.rxSpc    := r.rxSpc;
            v.rxSpcLst := r.rxSpc;
            v.sendAck  := KEEPALV_TIMEOUT_C;
            if ( not HAVE_OOB_TX_G ) then
               lstOutTx  <= '1';
            end if;
            if ( rdyOutTx = '1' ) then
               if ( not HAVE_OOB_TX_G ) then
                  v.txState    := IDLE;
               else
                  v.txState    := TX_OOB;
                  v.txOobOnly  := '1';
               end if;
            end if;

         when TX_HDR =>
            txDat      := mkHdr1(r.txReq, r.rxAck, REL_LNK_MSG_DAT_C, r.rxSpc);
            -- rxSpc must not change after we set vldOutTx (while waiting
            -- for rdyOutTx).
            v.rxSpc    := r.rxSpc;
            v.rxSpcLst := r.rxSpc;
            v.sendAck  := KEEPALV_TIMEOUT_C;
            vldOutTx   <= '1';
            if ( rdyOutTx = '1' ) then
               fifoWrEna    <= '1';
               if ( HAVE_OOB_TX_G ) then
                  v.txState    := TX_OOB;
                  v.txOobOnly  := '0';
               else
                  -- vldInpTx must be asserted (see IDLE)
                  v.txState    := TX_PLD;
               end if;
            end if;

         when TX_OOB =>
            txDat     := oobInpTx;
            v.txOob   := oobInpTx;
            vldOutTx  <= '1';
            if ( rdyOutTx = '1' ) then
               if ( (not r.txOobOnly and vldInpTx) = '1' ) then
                  v.txState    := TX_PLD;
               else
                  lstOutTx     <= '1';
                  v.txState    := IDLE;
               end if;
            end if;

         when TX_PLD =>
            -- copy payload
            vldOutTx  <= vldInpTx;
            lstOutTx  <= lstInpTx;
            rdyInpTx  <= rdyOutTx;
            if ( (vldInpTx and rdyOutTx) = '1' ) then
               fifoWrEna <= '1';
               if ( lstInpTx = '1' ) then
                  v.txState    := COMMIT;
                  -- record write pointer of last byte
                  rexFifoWrEna <= '1';
                  v.rexCmPtr   := rexFifoWrPtr + 1;
               end if;
            end if;

         when REX_HDR =>
            if ( rexExpired(r, r.rexReq) or ((r.rexReq - r.rexAck) > r.txWin) ) then
               -- already ACKED - or TX win exhausted; abort. Once Idle the queue will be cleaned and restarted.
               v.txState     := REX_ABORT;
               v.stats.txAbt := r.stats.txAbt + 1;
               -- must restore rexFifo entry - this will be cleaned, so just use the current time!
               rexFifoWrDat <= std_logic_vector(r.rexReq) & std_logic_vector(r.rexLstPtr) & std_logic_vector(r.curTime);
               rexFifoWrEna <= '1';
            else
               -- update ACK field; may have changed since
               -- we sent the original
               v.rxAck    := r.rxReq;
               txDat      := mkHdr1(r.rexReq, v.rxAck, hdrGetMsgType(fifoRdDat), r.rxSpc);
               -- rxSpc must not change after we set vldOutTx (while waiting
               -- for rdyOutTx).
               v.rxSpc    := r.rxSpc;
               v.rxSpcLst := r.rxSpc;
               v.sendAck  := KEEPALV_TIMEOUT_C;
               vldOutTx   <= not fifoEmpty; -- empty may temporarily assert
               if ( (not fifoEmpty and rdyOutTx) = '1' ) then
                  fifoRdEna     <= '1';
                  v.rexRdPtr    := r.rexRdPtr + 1;
                  if ( HAVE_OOB_TX_G ) then
                     v.txState  := REX_OOB;
                  else
                     v.txState  := REX_PLD;
                  end if;
               end if;
            end if;

         when REX_OOB =>
            txDat     := oobInpTx;
            v.txOob   := oobInpTx;
            vldOutTx  <= '1';
            if ( rdyOutTx = '1' ) then
               v.txState  := REX_PLD;
            end if;

         when REX_PLD =>
            txDat     := fifoRdDat;
            vldOutTx  <= not fifoEmpty; -- empty may temporarily assert
            if ( (not fifoEmpty and rdyOutTx) = '1' ) then
               fifoRdEna  <= '1';
               v.rexRdPtr := r.rexRdPtr + 1;
               if ( (r.rexLstPtr = r.rexRdPtr) or (FAST_REX_ABRT_G and rexExpired(r, r.rexReq)) ) then
                  lstOutTx     <= '1';
                  if ( FAST_REX_ABRT_G and (r.rexLstPtr /= r.rexRdPtr) ) then
                     -- rexExpired must have triggered
                     abortTx := '1';
                  end if;

                  -- count when packet is transmitted (otherwise it may have counted towards a
                  -- frame that was eventually aborted).
                  v.stats.txRex := r.stats.txRex + 1;

                  -- successfully transmitted; store new timeout in REX fifo but don't commit in case
                  -- the retransmisions are aborted
                  rexFifoWrDat <= std_logic_vector(r.rexReq) & std_logic_vector(r.rexLstPtr) & std_logic_vector(r.curTime + REX_TIMEOUT_G);
                  rexFifoWrEna <= '1';
                  if ( ( abortTx = '1' ) or (r.rxState = RX_SYN) ) then
                     v.stats.txRex := r.stats.txRex + 1;
                     -- reset txDat counter (undo increment above)
                     v.stats.txRex := r.stats.txRex;
                     -- abort; also if the RX has received a SYN don't keep retransmitting
--                   report "REX ABORT";
                     v.txState     := REX_ABORT;
                  elsif ( rexFifoEmpty = '0' ) then
                     -- no point in checking the timeout; we have to retransmit everything anyways
                     -- and since we leave the retransmission data FIFO unchanged we must recreate the
                     -- pointer FIFO to mirror the former's ordering.
                     -- next packet
                     rexFifoRdEna <= '1';
                     v.txState    := REX_HDR;
                     v.rexLstPtr  := getLstPtr(rexFifoRdDat);
                     v.rexReq     := getReqNo(rexFifoRdDat);
                  else
                     -- nothing else to retransmit; commit
                     v.rexCmPtr   := rexFifoWrPtr + 1;
                     v.txState    := COMMIT;
                     -- reset read pointer
                     fifoRdUndo   <= '1';
                  end if;
               end if;
            end if;

         -- The REX_ABORT state serves the purpose to restore the rexFifo state
         -- so it can be cleaned of already ACKed messages.
         -- This state may also be used to 'wipe' the timeouts. If flow-control
         -- is active then already expired timeouts in the REX queue must
         -- periodically be updated so that roll-over issues are avoided.
         when REX_ABORT =>
            -- reset the read pointer
            fifoRdUndo <= '1';
            -- must restore the original order of the REX fifo so that it matches
            -- what's in the data fifo.
            if ( rexFifoEmpty = '0' ) then
               -- copy read data to the back
               -- after this operation the expiration times will no longer
               -- be monotonic; the retransmissions already sent are at
               -- the head with a post-poned timeout, whereas the retransmissions
               -- that still need to be done will have their original
               -- expiration time. However, since we enter this state because
               -- new ACKs have been received we will go through REX_CLEAN and
               -- remove the postponed entries.
               rexFifoWrDat                  <= rexFifoRdDat;
               if ( timeDiff(r.curTime, getTimeout(rexFifoRdDat)) > 0 ) then
                  -- timeout has expired; drag along to avoid roll-over issues
                  rexFifoWrDat <= setTimeout(rexFifoRdDat, r.curTime);
               end if;
               rexFifoWrEna                  <= '1';
               rexFifoRdEna                  <= '1';
            else
               -- commit the written data
               v.rexCmPtr   := rexFifoWrPtr;
               -- proceed to REX_CLEAN via COMMIT -> IDLE
               -- this ensures the fifo empty markers are updated
               v.txState    := COMMIT;
            end if;

         when COMMIT  =>
            -- one cycle for the new rexCmPtr to propagate to the rexFifoEmpty
            v.txState := IDLE;

      end case;

      -- SYN handling

      -- time out; curTime is reset when v is reset
      if ( SYN_MASTER_G ) then
         if ( (r.curTime > REX_TIMEOUT_G) and ((r.syn and r.synSent) = '1') ) then
            v.synSent := '0'; -- this will send the RX into RX_SYN
         end if;
      end if;

      if ( r.rxState = RX_SYN ) then
         case ( r.txState ) is
            when TX_ACK | TX_SYN | TX_HDR | TX_OOB | TX_PLD | REX_HDR | REX_OOB | REX_PLD =>
               -- don't interrupt ongoing transmission
            when IDLE | REX_CLEAN | REX_RST_RPTR | REX_ABORT | COMMIT =>
               -- reset hard
               v             := REG_INIT_C;
               -- retain statistics
               v.stats       := r.stats;
               fifoRst       <= '1';
               v.txState     := TX_SYN;
               v.stats.txSyn := r.stats.txSyn + 1;
               if ( SYN_MASTER_G ) then
                  v.syn     := '1';
                  v.synSent := '1';
               end if;
         end case;
      end if;

      if ( rstStatistics = '1' ) then
         v.stats := REL_LNK_STATS_INIT_C;
      end if;

      fifoWrDat    <= txDat;
      datOutTx     <= txDat;
      rexFifoCmPtr <= r.rexCmPtr;
      oobOutRx     <= r.rxOob;
      synAck       <= r.syn;
      abtOutTx     <= abortTx;
      statistics   <= r.stats;

      rin          <=  v;
   end process P_COMB;


   P_SEQ  : process ( clk ) is
   begin
      if ( rising_edge( clk ) ) then
         if ( rst = '1' ) then
            r <= REG_INIT_C;
         else
            r <= rin;
         end if;
      end if;
   end process P_SEQ;

   U_REX_FIFO : entity work.PktUtilFifo
      generic map (
         LD_FIFO_DEPTH_G => LD_REX_FIFO_DEPTH_C,
         DATA_WIDTH_G    => rexFifoWrDat'length
      )
      port map (
         clk             => clk,
         rst             => fifoRst,

         datInp          => rexFifoWrDat,
         wrEna           => rexFifoWrEna,
         -- reset write pointer to commit; if wrUndo is asserted concurrently
         -- with 'wrEna' then the written item is discarded.
         wrUndo          => rexFifoWrUndo,
         full            => open,
         wrPtr           => rexFifoWrPtr,
         -- 'commit' pointer read possible up to here
         cmPtr           => rexFifoCmPtr,

         datOut          => rexFifoRdDat,
         rdEna           => rexFifoRdEna,
         rdPtr           => rexFifoRdPtr,
         hlPtr           => rexFifoRdPtr,
         empty           => rexFifoEmpty
      );

   U_DAT_FIFO : entity work.PktUtilFifo
      generic map (
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_G,
         DATA_WIDTH_G    => 8
      )
      port map (
         clk             => clk,
         rst             => fifoRst,

         datInp          => fifoWrDat,
         wrEna           => fifoWrEna,
         -- reset write pointer to commit; if wrUndo is asserted concurrently
         -- with 'wrEna' then the written item is discarded.
         wrUndo          => fifoWrUndo,
         full            => fifoFull,
         wrPtr           => fifoWrPtr,
         -- 'commit' pointer read possible up to here
         cmPtr           => fifoWrPtr,

         datOut          => fifoRdDat,
         rdEna           => fifoRdEna,
         rdPtr           => fifoRdPtr,
         hlPtr           => r.fifoHoldPtr,
         rdUndo          => fifoRdUndo,
         empty           => fifoEmpty
      );

end architecture rtl;


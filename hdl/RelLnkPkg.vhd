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

package RelLnkPkg is
   -- packet structure: 
   --  1.  header  (1 byte); contains SEQ and ACK numbers, 1 bit flag
   --      and user bits. Seq/Ack may be 2 or 3 bits; leaving 3 or
   --      on user bit, respectively.
   --      The flag bit indicates whether the packet carries payload
   --      or protocol data,
   --  2.  payload (or protocol data) bytes

   subtype RelLnkSeqNoType     is unsigned(1 downto 0);
   -- extended sequence number
   subtype RelLnkSeqNoExtType  is unsigned(RelLnkSeqNoType'high + 0 downto 0);
   subtype RelLnkMsgType       is unsigned(1 downto 0);

   subtype RelLnkTimeoutType   is unsigned(15 downto 0);

   subtype RelLnkStatCountType is unsigned(15 downto 0);

   constant REL_LNK_MSG_DAT_C : RelLnkMsgType := to_unsigned(0, RelLnkMsgType'length);
   constant REL_LNK_MSG_ACK_C : RelLnkMsgType := to_unsigned(1, RelLnkMsgType'length);
   constant REL_LNK_MSG_SYN_C : RelLnkMsgType := to_unsigned(2, RelLnkMsgType'length);

   function mkHdr1(
      constant req : RelLnkSeqNoExtType;
      constant ack : RelLnkSeqNoExtType;
      constant typ : RelLnkMsgType;
      constant win : RelLnkSeqNoType)
   return std_logic_vector;

   subtype AckType is RelLnkSeqNoType;
   subtype ReqType is RelLnkSeqNoType;
   subtype WinType is RelLnkSeqNoType;

   function hdrGetReq(constant x : std_logic_vector(7 downto 0))
   return ReqType;

   function hdrGetAck(constant x : std_logic_vector(7 downto 0))
   return AckType;

   function hdrGetWin(constant x : std_logic_vector(7 downto 0))
   return WinType;

   function hdrGetAckExtend(constant x : std_logic_vector(7 downto 0); constant ref : RelLnkSeqNoExtType)
   return RelLnkSeqNoExtType;

   function hdrGetReqExtend(constant x : std_logic_vector(7 downto 0); constant ref : RelLnkSeqNoExtType)
   return RelLnkSeqNoExtType;

   function hdrGetMsgType(constant x : std_logic_vector(7 downto 0))
   return RelLnkMsgType;

   type RelLnkStatsType is record
      -- data messages sent
      txDat         : RelLnkStatCountType;
      -- retransmitted data messages sent
      txRex         : RelLnkStatCountType;
      -- aborted retransmissions
      txAbt         : RelLnkStatCountType;
      -- ACKONLY messages sent
      txAck         : RelLnkStatCountType;
      -- SYN messages sent
      txSyn         : RelLnkStatCountType;
      -- data messages received
      rxDat         : RelLnkStatCountType;
      -- data messages dropped by RX
      rxDrp         : RelLnkStatCountType;
      -- data messages dropped (aborted by consumer)
      rxAbt         : RelLnkStatCountType;
      -- ACKONLY messages received
      rxAck         : RelLnkStatCountType;
      -- SYN messages received
      rxSyn         : RelLnkStatCountType;
   end record RelLnkStatsType;

   constant REL_LNK_STATS_INIT_C : RelLnkStatsType := (
      txDat         => (others => '0'),
      txRex         => (others => '0'),
      txAbt         => (others => '0'),
      txAck         => (others => '0'),
      txSyn         => (others => '0'),
      rxDat         => (others => '0'),
      rxDrp         => (others => '0'),
      rxAbt         => (others => '0'),
      rxAck         => (others => '0'),
      rxSyn         => (others => '0')
   );

   procedure reportStats(constant x: in RelLnkStatsType);

end package RelLnkPkg;

package body RelLnkPkg is

   function mkHdr1(
      constant req : RelLnkSeqNoExtType;
      constant ack : RelLnkSeqNoExtType;
      constant typ : RelLnkMsgType;
      constant win : RelLnkSeqNoType)
   return std_logic_vector is
   begin
      return std_logic_vector(resize(win & resize(req, ReqType'length) & resize(ack, AckType'length) & typ, 8));
   end function mkHdr1;

   function hdrGetWin(constant x : std_logic_vector(7 downto 0))
   return WinType is
      variable v : unsigned(x'range);
   begin
      v := shift_right(unsigned(x),  ReqType'length + AckType'length + RelLnkMsgType'length);
      return WinType(resize(v, WinType'length));
   end function hdrGetWin;

   function hdrGetReq(constant x : std_logic_vector(7 downto 0))
   return ReqType is
      variable v : unsigned(x'range);
   begin
      v := shift_right(unsigned(x),  AckType'length + RelLnkMsgType'length);
      return ReqType(resize(v, ReqType'length));
   end function hdrGetReq;

   function hdrGetAck(constant x : std_logic_vector(7 downto 0))
   return AckType is
      variable v : unsigned(x'range);
   begin
      v := shift_right(unsigned(x),  RelLnkMsgType'length);
      return AckType(resize(v, AckType'length));
   end function hdrGetAck;

   function extend(constant x : unsigned; constant ref : RelLnkSeqNoExtType)
   return RelLnkSeqNoExtType is
      variable v : RelLnkSeqNoExtType;
      variable d : RelLnkSeqNoExtType;
   begin
      if ( x'length = RelLnkSeqNoExtType'length ) then
         return x;
      end if;
      v := resize(x, v'length);
      d := x - ref;
      v(v'left) := d(d'left);
      return v;
   end function extend;

   function hdrGetAckExtend(constant x : std_logic_vector(7 downto 0); constant ref : RelLnkSeqNoExtType)
   return RelLnkSeqNoExtType is
      variable v : RelLnkSeqNoExtType;
   begin
      v := extend(hdrGetAck(x), ref);
      return v;
   end function hdrGetAckExtend;

   function hdrGetReqExtend(constant x : std_logic_vector(7 downto 0); constant ref : RelLnkSeqNoExtType)
   return RelLnkSeqNoExtType is
      variable v : RelLnkSeqNoExtType;
   begin
      v := extend(hdrGetReq(x), ref);
      return v;
   end function hdrGetReqExtend;

   function hdrGetMsgType(constant x : std_logic_vector(7 downto 0))
   return RelLnkMsgType is
      variable v : unsigned(x'range);
   begin
      v := shift_right(unsigned(x),  0);
      return RelLnkMsgType(resize(v, RelLnkMsgType'length));
   end function hdrGetMsgType;

   procedure reportStats(constant x: in RelLnkStatsType) is
   begin
      report "TX DATA frames:              " & integer'image(to_integer(x.txDat));
      report "TX retransmissions:          " & integer'image(to_integer(x.txRex));
      report "TX aborted retransmissions   " & integer'image(to_integer(x.txAbt));
      report "TX ACKONLY frames:           " & integer'image(to_integer(x.txAck));
      report "TX SYN frames:               " & integer'image(to_integer(x.txSyn));
      report "RX DATA frames:              " & integer'image(to_integer(x.rxDat));
      report "RX dropped DATA frames:      " & integer'image(to_integer(x.rxDrp));
      report "RX aborted DATA frames:      " & integer'image(to_integer(x.rxAbt));
      report "RX ACKONLY frames:           " & integer'image(to_integer(x.rxAck));
      report "RX SYN frames:               " & integer'image(to_integer(x.rxSyn));
   end procedure reportStats;

end package body RelLnkPkg;

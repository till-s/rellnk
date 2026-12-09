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

-- accept a stream without blocking the sender:
--   - drop entire frame if at SOF there is not enough
--     buffer space to absorb the frame.
--   - otherwise: forward to receiver if the latter is ready
--     and buffer when necessary.
--
-- Two strategies would be possible:
--  1) allow multiple frames in fifo if they fit; store last flag in fifo
--  2) support a single frame only.
-- This implementation (targeting COBS and RelLnk) uses the 2nd strategy
-- because this block is what exerts back pressure on the reliable link:
-- dropping received frames when they cannot be accepted delays the
-- peer (by forcing it to retransmit or applying backpressure).
-- Also note that a COBS decode upstream of this block cannot produce
-- back-to-back frames; there is 1 idle cycle after 'lst' is asserted
-- (EOFTag pipeline needs to be refilled).

entity StrmBufOrDrop is
   generic (
      LD_FIFO_DEPTH_G : natural;
      LD_FRAME_CNT_G  : natural := 0
   );
   port (
      clk             : in  std_logic;
      rst             : in  std_logic;

      datInp          : in  std_logic_vector(7 downto 0);
      vldInp          : in  std_logic;
      lstInp          : in  std_logic;
      rdyInp          : out std_logic;

      -- asserted while a frame is being dropped
      dropped         : out std_logic;
      overflow        : out std_logic;

      datOut          : out std_logic_vector(7 downto 0);
      vldOut          : out std_logic;
      lstOut          : out std_logic;
      rdyOut          : in  std_logic;

      occupied        : out unsigned(LD_FIFO_DEPTH_G downto 0);
      frameCnt        : out unsigned(LD_FRAME_CNT_G - 1 downto 0)
   );
end entity StrmBufOrDrop;

architecture rtl of StrmBufOrDrop is

   type   StateType         is (IDLE, DROP, FWD, WAI);

   type   RegType           is record
      state                 : StateType;
      occupied              : unsigned(LD_FIFO_DEPTH_G downto 0);
      frameCnt              : unsigned(LD_FRAME_CNT_G - 1 downto 0);
      lstSeen               : std_logic;
   end record RegType;

   constant REG_INIT_C : RegType := (
      state                 => IDLE,
      occupied              => (others => '0'),
      lstSeen               => '0',
      frameCnt              => (others => '0')
   );

   signal fifoRdEna         : std_logic := '0';
   signal fifoWrEna         : std_logic := '0';
   signal fifoEmpty         : std_logic;
   signal fifoFull          : std_logic;

   signal r                 : RegType   := REG_INIT_C;
   signal rin               : RegType;

begin

   P_COMB : process ( r, vldInp, lstInp, rdyOut, fifoEmpty, fifoFull ) is
      variable v         : RegType;
      variable wen       : std_logic;
      variable ren       : std_logic;
      variable lst       : std_logic;
      variable frmInp    : std_logic;
      variable frmOut    : std_logic;
      variable rdyInpLoc : std_logic;
   begin
      v         := r;
      wen       := '0';
      ren       := (not fifoEmpty and rdyOut);
      rdyInpLoc := '0';
      lst       := '0';
      dropped   <= '0';

      -- note that 'r.occupied /= 0' does not imply 'not fifoEmpty': because
      -- of pipeline stages in the fifo!
      if ( ((not fifoEmpty and r.lstSeen) = '1') and (r.occupied = 1) ) then
         lst := '1';
      end if;

      if ( (lst and rdyOut) = '1' ) then
         v.lstSeen := '0';
      end if;

      case ( r.state ) is
         when WAI  =>
            -- delay one cycle with rdyInp deasserted
            v.state := IDLE;

         when IDLE =>
            rdyInpLoc := '1';
            if ( vldInp = '1' ) then
               if ( ( not r.lstSeen or (lst and rdyOut) ) = '1' ) then
                  wen       := '1';
                  v.lstSeen := lstInp;
                  if ( lstInp = '0' ) then
                     v.state   := FWD;
                  else
                     v.state   := WAI;
                  end if;
               else
                  dropped <= '1';
                  if ( lstInp = '0' ) then
                     v.state := DROP;
                  end if;
               end if;
            end if;

         when DROP =>
            rdyInpLoc := '1';
            dropped   <= '1';
            if ( (vldInp and lstInp) = '1' ) then
               v.state := WAI;
            end if;

         when FWD  =>
            rdyInpLoc := '1';
            -- if fifo overflows then this is a usage error;
            -- upstream CRC checker should be configured to
            -- prevent this;  will just not continue
            -- to write
            if ( vldInp = '1' ) then
               wen       := '1';
               v.lstSeen := lstInp;
               if ( lstInp = '1' ) then
                  v.state := WAI;
               end if;
            end if;
      end case;

      if ( wen /= ren ) then
         if ( wen = '1' ) then
            v.occupied := r.occupied + 1;
         else
            v.occupied := r.occupied - 1;
         end if;
      end if;

      frmInp   := (lstInp and wen and not fifoFull);
      frmOut   := (lst    and not fifoEmpty and rdyOut);
      if ( frmInp /= frmOut ) then
         if ( frmInp = '1' ) then
            v.frameCnt := r.frameCnt + 1;
	 else
            v.frameCnt := r.frameCnt - 1;
         end if;
      end if;


      fifoWrEna <= wen;
      fifoRdEna <= ren;
      lstOut    <= lst;
      rdyInp    <= rdyInpLoc;

      rin       <= v;
   end process P_COMB;

   P_SEQ : process ( clk ) is
   begin
      if ( rising_edge( clk ) ) then
         if ( rst = '1' ) then
            r <= REG_INIT_C;
         else
            r <= rin;
         end if;
      end if;
   end process P_SEQ;

   U_FIFO : entity work.PktUtilFifo
      generic map (
         LD_FIFO_DEPTH_G => LD_FIFO_DEPTH_G,
         WR_UNDO_G       => false,
         RD_UNDO_G       => false,
         DATA_WIDTH_G    => datInp'length
      )
      port map (
         clk             => clk,
         rst             => rst,

         datInp          => datInp,
         wrEna           => fifoWrEna,
         -- reset write pointer to commit; if wrUndo is asserted concurrently
         -- with 'wrEna' then the written item is discarded.
         wrUndo          => open,
         full            => fifoFull,
         wrPtr           => open,
         -- 'commit' pointer read possible up to here
         cmPtr           => open,

         -- reset read pointer to hold pointer; if 'rdUndo' is asserted
         -- concurrently with 'rdEna' the data at the previous read
         -- pointer (before reset to hlPtr) is read.
         rdUndo          => open,
         -- 'hold' pointer; write possible up to here
         hlPtr           => open,
         
         datOut          => datOut,
         rdEna           => fifoRdEna,
         rdPtr           => open,
         empty           => fifoEmpty
      );

   fifoRdEna <= (not fifoEmpty and rdyOut);
   vldOut    <= not fifoEmpty;
   occupied  <= r.occupied;
   frameCnt  <= r.frameCnt;
   overflow  <= fifoFull;

end architecture rtl;

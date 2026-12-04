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

entity StrmBufOrDropTb is
end entity StrmBufOrDropTb;

architecture sim of StrmBufOrDropTb is
   subtype Slv8Type  is std_logic_vector(7 downto 0);
   subtype Slv9Type  is std_logic_vector(8 downto 0);
   type    Slv8Array is array(natural range <>) of Slv8Type;
   type    Slv9Array is array(natural range <>) of Slv9Type;
   type    IntArray  is array(natural range <>) of integer;

   constant FEED_C : Slv9Array := (
      "0" & x"0a",
      "1" & x"0b",
      "0" & x"0c",
      "0" & x"0d",
      "1" & x"0e",
      "1" & x"0f",
      "1" & x"10",
      "0" & x"11",
      "0" & x"12",
      "1" & x"13"
   );

   signal clk     : std_logic := '0';
   signal don     : boolean   := false;
   signal oVld    : std_logic;
   signal iVld    : std_logic := '0';
   signal oRdy    : std_logic := '0';
   signal iRdy    : std_logic;
   signal oLst    : std_logic;
   signal iLst    : std_logic;
   signal iLstLst : std_logic := '1';
   signal iDat    : Slv8Type;
   signal oDat    : Slv8Type;
   signal dropped : std_logic;
   signal iPhas   : integer   := 0;
   signal oPhas   : integer   := 0;
   signal nOk     : integer   := 0;
   signal nDrop   : integer   := 0;
   signal iIdx    : integer   := 0;
   signal oIdx    : integer   := 0;

   constant IWAI_C: IntArray  := (0, 2);
   constant OWAI_C: IntArray  := (0, 0, 3, 3, -1);

   signal frmDrop : std_logic_vector(0 to FEED_C'length * OWAI_C'length * 2) := (others => 'X');
   signal drpiIdx : integer   := 0;
   signal drpoIdx : integer   := 0;

   procedure tic is
   begin
      wait until rising_edge(clk);
   end procedure tic;

begin

   P_CLK : process is
   begin
      wait for 10 us;
      clk <= not clk;
      if don then
         wait;
      end if;
   end process P_CLK;

   P_FEED : process ( clk ) is
      variable w : integer := 0;
   begin
      if ( rising_edge( clk ) ) then
         if ( (iVld and iRdy) = '1' ) then
            iLstLst <= iLst;
            if ( iLstLst = '1' ) then
               -- capture drop state at start of next frame
               frmDrop(drpiIdx) <= dropped;
               drpiIdx          <= drpiIdx + 1;
            end if;
            iIdx <= iIdx + 1;
            if ( iIdx = FEED_C'high ) then
               iIdx <= 0;
               if ( iPhas < IWAI_C'high ) then
                  iPhas <= iPhas + 1;
               else
                  iPhas <= 0;
               end if;
               iVld <= '0';
            end if;
            if ( IWAI_C(iPhas) /= 0 ) then
               iVld <= '0';
            end if;
         end if;
         if ( iVld = '0' and IWAI_C(iPhas) >= 0 ) then
            w := w + 1;
            if ( w >= IWAI_C(iPhas) ) then
               iVld <= '1';
               w  := 0;
            end if;
         end if;
      end if;
   end process P_FEED;

   P_CHECK : process ( clk ) is
      variable w : integer := 0;
      variable i : integer;
      variable k : integer;
      variable d : integer;

      function nxt(constant x : integer) return integer is
         variable v : integer;
      begin
         v := x + 1;
         if ( v > FEED_C'high ) then return 0; else return v; end if;
      end function nxt;

   begin
      if ( rising_edge( clk ) ) then
         k := drpoIdx; 
         i := oIdx;
         d := nDrop;
         while ( frmDrop(k) = '1' ) loop
            while ( FEED_C(i)(8) = '0' ) loop
               i := nxt(i);
               d := d + 1;
            end loop;
            i := nxt(i);
            d := d + 1;
            k := k + 1;
         end loop;
         drpoIdx <= k;
         if ( (oRdy and oVld) = '1' ) then
            if ( oLst = '1' ) then
               drpoIdx <= k + 1;
            end if;
            assert (oLst & oDat) = FEED_C(i) report "data mismatch @ " & integer'image(i) severity failure;
            nOk   <= nOk + 1;
            i     := i + 1;
            if ( i > FEED_C'high ) then
               i     :=  0;
               oRdy  <= '0';
               oPhas <= oPhas + 1;
            end if;
            if ( OWAI_C(oPhas) /= 0 ) then
               oRdy <= '0';
            end if;
         end if;
         if ( oRdy = '0' and OWAI_C(oPhas) >= 0 ) then
            w := w + 1;
            if ( w >= OWAI_C(oPhas) ) then
               oRdy <= '1';
               w    := 0;
            end if;
         end if;
         nDrop <= d;
         oidx  <= i;
      end if;
   end process P_CHECK;


   P_CTL : process is
   begin
      while (oPhas < OWAI_C'high) loop
         tic;
      end loop;
      assert nOk = FEED_C'length * (OWAI_C'length - 1)
         report "Missing test (OK: " & integer'image(nOk) &")"
         severity failure;
      assert nDrop > 0
         report "DROPS: " & integer'image(nDrop) & ")"
         severity failure;
      report "Test PASSED";
      don <= true;
      wait;
   end process P_CTL;

   iDat <= FEED_C(iIdx)(7 downto 0);
   iLst <= FEED_C(iIdx)(8);


   U_DUT : entity work.StrmBufOrDrop
      generic map (
         LD_FIFO_DEPTH_G => 2
      )
      port map (
         clk        => clk,
         rst        => '0',
         datInp     => iDat,
         vldInp     => iVld,
         lstInp     => iLst,
         rdyInp     => iRdy,

         dropped    => dropped,

         datOut     => oDat,
         vldOut     => oVld,
         rdyOut     => oRdy,
         lstOut     => oLst
      );

end architecture sim;


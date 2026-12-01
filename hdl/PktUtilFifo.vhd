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

entity PktUtilFifo is
   generic (
      -- note that due to the registered output the
      -- fifo's capacity is actually 2**LD_FIFO_DEPTH_G + 1
      LD_FIFO_DEPTH_G : natural;
      -- WR_UNDO_G:
      --  - TRUE:  support wrUndo and cmPtr
      --  - FALSE: cmPtr internally looped to wrPtr
      -- wrPtr support is unaffected by the generic
      WR_UNDO_G       : boolean := true;
      -- RD_UNDO_G:
      --  - TRUE:  support rdUndo and hlPtr
      --  - FALSE: hlPtr internally looped to rdPtr
      -- rdPtr support is unaffected by the generic
      RD_UNDO_G       : boolean := true;
      DATA_WIDTH_G    : natural := 8
   );
   port (
      clk             : in  std_logic;
      rst             : in  std_logic;

      datInp          : in  std_logic_vector(DATA_WIDTH_G - 1 downto 0);
      wrEna           : in  std_logic;
      -- reset write pointer to commit; if wrUndo is asserted concurrently
      -- with 'wrEna' then the written item is discarded.
      wrUndo          : in  std_logic := '0';
      full            : out std_logic;
      wrPtr           : out signed(LD_FIFO_DEPTH_G downto 0);
      -- 'commit' pointer read possible up to here
      cmPtr           : in  signed(LD_FIFO_DEPTH_G downto 0) := (others => '0');

      -- reset read pointer to hold pointer; if 'rdUndo' is asserted
      -- concurrently with 'rdEna' the data at the previous read
      -- pointer (before reset to hlPtr) is read.
      rdUndo          : in  std_logic := '0';
      -- 'hold' pointer; write possible up to here
      hlPtr           : in  signed(LD_FIFO_DEPTH_G downto 0) := (others => '0');
      
      datOut          : out std_logic_vector(DATA_WIDTH_G - 1 downto 0);
      rdEna           : in  std_logic;
      rdPtr           : out signed(LD_FIFO_DEPTH_G downto 0);
      empty           : out std_logic
   );
end entity PktUtilFifo;

architecture rtl of PktUtilFifo is

   subtype SlvType  is std_logic_vector(DATA_WIDTH_G - 1 downto 0);
   type    SlvArray is array (natural range <>) of SlvType;

   signal wptr              : signed(LD_FIFO_DEPTH_G downto 0) := (others => '0');
   signal rptr              : signed(LD_FIFO_DEPTH_G downto 0) := (others => '0');

   shared variable memory   : SlvArray(0 to 2**LD_FIFO_DEPTH_G - 1);

   signal memoryRen         : std_logic;
   signal memoryWen         : std_logic;

   signal readDataVld       : std_logic := '0';
   signal fullLoc           : std_logic := '0';

   signal hlPtrLoc          : signed(hlPtr'range);
   signal cmPtrLoc          : signed(cmPtr'range);

begin

   P_MEM_RD : process ( clk ) is
   begin
      if ( rising_edge( clk ) ) then
         if ( memoryRen = '1' ) then
            datOut <= memory( to_integer(unsigned(rptr(LD_FIFO_DEPTH_G - 1 downto 0))) );
         end if;
      end if;
   end process P_MEM_RD;

   P_MEM_WR : process ( clk ) is
   begin
      if ( rising_edge( clk ) ) then
         if ( memoryWen = '1' ) then
            memory( to_integer(unsigned(wptr(LD_FIFO_DEPTH_G - 1 downto 0))) ) := datInp;
         end if;
      end if;
   end process P_MEM_WR;

   empty     <= not readDataVld;
   full      <= fullLoc;

   memoryRen <= not readDataVld or rdEna;
   memoryWen <= wrEna and not fullLoc;

   -- since wptr and rptr are signed and 1-bit longer than LD_FIFO_DEPTH_G
   -- the wptr-rptr difference flips negative when the fifo is full
   P_FULL : process ( wptr, hlPtrLoc ) is
   begin
      fullLoc <= '0';
      if ( (wptr - hlPtrLoc) < 0 ) then
         fullLoc <= '1';
      end if;
   end process P_FULL;

   G_RD_UNDO : if ( RD_UNDO_G ) generate
   begin
      hlPtrLoc <= hlPtr;
   end generate G_RD_UNDO;

   G_NO_RD_UNDO : if ( not RD_UNDO_G ) generate
   begin
      hlPtrLoc <= rptr;
   end generate G_NO_RD_UNDO;

   G_WR_UNDO : if ( WR_UNDO_G ) generate
   begin
      cmPtrLoc <= cmPtr;
   end generate G_WR_UNDO;

   G_NO_WR_UNDO : if ( not WR_UNDO_G ) generate
   begin
      cmPtrLoc <= wptr;
   end generate G_NO_WR_UNDO;

   P_FIFO_RD : process ( clk ) is
   begin
      if ( rising_edge( clk ) ) then
         if ( rst = '1' ) then
            rptr        <= (others => '0');
            wptr        <= (others => '0');
            readDataVld <= '0';
         else
            if ( memoryRen = '1' ) then
               if ( cmPtrLoc /= rptr ) then
                  readDataVld  <= '1';
                  rptr         <= rptr + 1;
               else
                  readDataVld  <= '0';
               end if;
            end if;
            if ( memoryWen = '1' ) then
               wptr <= wptr + 1;
            end if;
            if ( WR_UNDO_G and (wrUndo = '1') ) then
               wptr <= cmPtr;
            end if;
            if ( RD_UNDO_G and (rdUndo = '1') ) then
               rptr        <= hlPtr;
               readDataVld <= '0';
            end if;
         end if;
      end if;
   end process P_FIFO_RD;

   wrPtr <= wptr;
   rdPtr <= rptr;

end architecture rtl;

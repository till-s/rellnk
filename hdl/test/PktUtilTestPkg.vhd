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

package PktUtilTestPkg is

   subtype Slv8Type    is std_logic_vector(7 downto 0);
   subtype Slv9Type    is std_logic_vector(8 downto 0);
   subtype Slv10Type   is std_logic_vector(9 downto 0);

   type    Slv8Array   is array(natural range <>) of Slv8Type;
   type    Slv9Array   is array(natural range <>) of Slv9Type;
   type    Slv10Array  is array(natural range <>) of Slv10Type;
   type    IntArray    is array(natural range <>) of integer;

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

   signal    clk             : std_logic := '0';
   signal    rst             : std_logic := '0';
   signal    don             : boolean   := false;
   signal    phas            : integer   := 0;

   procedure tic;

   procedure clockGenerator(signal c : inout std_logic);

   function toSlv8Array(constant i : in integer) return Slv8Array;

   procedure waitphas(constant p : integer);
   procedure delay(constant p : integer);

   procedure drop(signal e : in EPType; signal a : out std_logic);

   procedure check(signal e : in EPType; signal r : out std_logic; constant m : Slv8Array);
   procedure check(signal e : in EPType; signal r : out std_logic; constant i : integer);

   procedure send(signal e : out EPType; signal r : in std_logic; constant m : Slv8Array);
   procedure send(signal e : out EPType; signal r : in std_logic; constant i : integer);

end package PktUtilTestPkg;

package body PktUtilTestPkg is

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

   procedure clockGenerator(signal c : inout std_logic) is
   begin
      wait for 10 us;
      c <= not c;
      if don then
         wait;
      end if;
   end procedure clockGenerator;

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

   procedure check(signal e : in EPType; signal r : out std_logic; constant i : integer) is
      variable v : Slv8Array(0 to 3);
   begin
      check(e, r, toSlv8Array(i));
   end procedure check;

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

end package body PktUtilTestPkg;

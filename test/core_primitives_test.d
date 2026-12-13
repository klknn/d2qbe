long add_long(long a, long b) {
  return a + b;
}

ulong udiv_ulong(ulong a, ulong b) {
  return a / b;
}

byte neg_byte(byte x) {
  return cast(byte)(-x);
}

short add_short(short a, short b) {
  return cast(short)(a + b);
}

long g_long = 100;
short g_short = -12;
byte g_byte = -5;

extern (C) int main() {
  // sizeof & alignof
  static assert(byte.sizeof == 1);
  static assert(short.sizeof == 2);
  static assert(long.sizeof == 8);
  static assert(ulong.sizeof == 8);
  static assert(wchar.sizeof == 2);
  static assert(dchar.sizeof == 4);
  static assert(byte.alignof == 1);
  static assert(short.alignof == 2);
  static assert(long.alignof == 8);
  static assert(ulong.alignof == 8);

  // Signed byte sign-extension
  byte b = -10;
  int bi = b;
  assert(bi == -10);
  byte b2 = cast(byte) 200;
  assert(b2 == -56);
  assert(neg_byte(15) == -15);
  assert(g_byte == -5);

  // Signed short sign-extension
  short s = -1000;
  int si = s;
  assert(si == -1000);
  assert(add_short(-300, 100) == -200);
  assert(g_short == -12);

  // 64-bit long arithmetic (beyond 32-bit int range)
  long big1 = 1000000;
  long big2 = big1 * big1; // 10^12
  assert(big2 / 1000000 == 1000000);
  long big3 = add_long(big2, 42);
  assert(big3 - big2 == 42);
  assert(g_long == 100);
  g_long = big2;
  assert(g_long / 1000000 == 1000000);

  // Unsigned uint comparison & division
  uint u1 = cast(uint) (-1); // 0xFFFFFFFF
  uint u2 = 1;
  assert(u1 > u2);
  assert(u2 < u1);
  assert(u1 / 2 == 2147483647);
  assert((u1 >> 1) == 2147483647);

  // Unsigned ulong comparison & division
  ulong ul1 = cast(ulong) (-1);
  ulong ul2 = 1;
  assert(ul1 > ul2);
  assert(ul2 < ul1);
  assert(udiv_ulong(ul1, 2) > 0);

  // ptrdiff_t, wchar, dchar
  ptrdiff_t pd = -42;
  assert(pd == -42);
  wchar wc = 1000;
  assert(wc == 1000);
  dchar dc = 70000;
  assert(dc == 70000);

  return 0;
}

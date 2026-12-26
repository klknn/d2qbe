/**
 * Minimal `-betterC` `std.random`-compatible library for d2qbe:
 *   - Trait: `isUniformRNG!R`
 *   - `struct`-based infinite Input/ForwardRange engines:
 *     `LinearCongruentialEngine` (`MinstdRand0`, `MinstdRand`),
 *     `Xorshift32`, `Xorshift64`, `Xorshift128`, `Mt19937`
 *   - Distributions & range algorithms: `uniform`, `uniform01`, `randomShuffle`, `choice`
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.random;

import d2std.algorithm;
import d2std.range;

// --- Uniform RNG trait ---

template isUniformRNG(R) {
  static if (isInputRange!R && isInfinite!R &&
             __traits(compiles, { enum bool _u = R.isUniformRandom; })) {
    enum bool isUniformRNG = R.isUniformRandom;
  } else {
    enum bool isUniformRNG = false;
  }
}

// --- LinearCongruentialEngine (MinstdRand0 / MinstdRand) ---

struct LinearCongruentialEngine(UIntType, uint a, uint c, uint m) {
  enum bool isUniformRandom = true;
  enum bool empty = false;
  enum UIntType min = c == 0 ? 1 : 0;
  enum UIntType max = cast(UIntType)(m - 1);

  UIntType _x = 1;

  @nogc nothrow this(UIntType x0) {
    this.seed(x0);
  }

  @nogc nothrow void seed(UIntType x0 = 1) {
    static if (c == 0) {
      _x = (x0 % m == 0) ? 1 : cast(UIntType)(x0 % m);
    } else {
      _x = cast(UIntType)(x0 % m);
    }
    this.popFront();
  }

  @nogc nothrow UIntType front() const {
    return _x;
  }

  @nogc nothrow void popFront() {
    ulong next = (cast(ulong) a * cast(ulong) _x + cast(ulong) c) % cast(ulong) m;
    _x = cast(UIntType) next;
  }

  @nogc nothrow LinearCongruentialEngine!(UIntType, a, c, m) save() const {
    return this;
  }
}

alias MinstdRand0 = LinearCongruentialEngine!(uint, 16807, 0, 2147483647);
alias MinstdRand = LinearCongruentialEngine!(uint, 48271, 0, 2147483647);

// Phobos std.random: MinstdRand0 & MinstdRand official C++11/Phobos 10000th-value test vectors
@nogc nothrow unittest {
  static assert(isInputRange!MinstdRand0);
  static assert(isForwardRange!MinstdRand0);
  static assert(isInfinite!MinstdRand0);
  static assert(isUniformRNG!MinstdRand0);
  static assert(!isUniformRNG!(int[]));

  // 10000th generated value from seed 1 (1st is at front after seed)
  auto r0 = MinstdRand0(1);
  assert(r0.drop(9999).front() == 1043618065);

  auto r1 = MinstdRand(1);
  assert(r1.drop(9999).front() == 399268537);
}

// --- Xorshift32 / Xorshift64 / Xorshift128 ---

struct Xorshift32 {
  enum bool isUniformRandom = true;
  enum bool empty = false;
  enum uint min = 1;
  enum uint max = 0xffffffff;

  uint _y = 2463534242;

  @nogc nothrow this(uint x0) {
    this.seed(x0);
  }

  @nogc nothrow void seed(uint x0 = 2463534242) {
    _y = x0 != 0 ? x0 : 2463534242;
    this.popFront();
  }

  @nogc nothrow uint front() const { return _y; }

  @nogc nothrow void popFront() {
    uint y = _y;
    y = y ^ (y << 13);
    y = y ^ (y >> 17);
    y = y ^ (y << 5);
    _y = y;
  }

  @nogc nothrow Xorshift32 save() const { return this; }
}

struct Xorshift64 {
  enum bool isUniformRandom = true;
  enum bool empty = false;
  enum ulong min = 1;
  enum ulong max = 0xffffffffffffffff;

  ulong _y = 88172645463325252;

  @nogc nothrow this(ulong x0) {
    this.seed(x0);
  }

  @nogc nothrow void seed(ulong x0 = 88172645463325252) {
    _y = x0 != 0 ? x0 : 88172645463325252;
    this.popFront();
  }

  @nogc nothrow ulong front() const { return _y; }

  @nogc nothrow void popFront() {
    ulong y = _y;
    y = y ^ (y << 13);
    y = y ^ (y >> 7);
    y = y ^ (y << 17);
    _y = y;
  }

  @nogc nothrow Xorshift64 save() const { return this; }
}

struct Xorshift128 {
  enum bool isUniformRandom = true;
  enum bool empty = false;
  enum uint min = 0;
  enum uint max = 0xffffffff;

  uint[4] _s;

  @nogc nothrow this(uint x0) {
    this.seed(x0);
  }

  @nogc nothrow void seed(uint x0 = 2463534242) {
    _s[0] = 123456789;
    _s[1] = 362436069;
    _s[2] = 521288629;
    _s[3] = x0 != 0 ? x0 : 88675123;
    this.popFront();
  }

  @nogc nothrow uint front() const { return _s[3]; }

  @nogc nothrow void popFront() {
    uint t = _s[0] ^ (_s[0] << 11);
    _s[0] = _s[1];
    _s[1] = _s[2];
    _s[2] = _s[3];
    _s[3] = (_s[3] ^ (_s[3] >> 19)) ^ (t ^ (t >> 8));
  }

  @nogc nothrow Xorshift128 save() const { return this; }
}

// Phobos std.random: Xorshift32, Xorshift64, Xorshift128 + range composition
@nogc nothrow unittest {
  static assert(isUniformRNG!Xorshift32);
  static assert(isUniformRNG!Xorshift64);
  static assert(isUniformRNG!Xorshift128);

  auto g1 = Xorshift32(42);
  auto g2 = g1.save();
  assert(g1.front() == g2.front());
  g1.popFront();
  assert(g1.front() != g2.front());
  g2.popFront();
  assert(g1.front() == g2.front());

  // Compose with d2std.range.take
  size_t cnt = 0;
  foreach (v; Xorshift32(12345).take(8)) {
    assert(v != 0);
    cnt = cnt + 1;
  }
  assert(cnt == 8);

  auto g64 = Xorshift64(99);
  ulong v1 = g64.front();
  g64.popFront();
  assert(g64.front() != v1);

  auto g128 = Xorshift128(77);
  uint w1 = g128.front();
  g128.popFront();
  assert(g128.front() != w1);
}

// --- Mt19937 (Mersenne Twister, 32-bit, Matsumoto & Nishimura 1998) ---

struct Mt19937 {
  enum bool isUniformRandom = true;
  enum bool empty = false;
  enum uint min = 0;
  enum uint max = 0xffffffff;

  uint[624] _mt;
  size_t _mti = 625;
  uint _cur = 0;

  @nogc nothrow this(uint value) {
    this.seed(value);
  }

  @nogc nothrow void seed(uint value = 5489) {
    _mt[0] = value;
    foreach (i; 1 .. 624) {
      uint prev = _mt[i - 1];
      _mt[i] = 1812433253u * (prev ^ (prev >> 30)) + cast(uint) i;
    }
    _mti = 624;
    this.popFront();
  }

  @nogc nothrow void _twist() {
    foreach (i; 0 .. 624) {
      size_t nextIdx = (i + 1) % 624;
      size_t midIdx = (i + 397) % 624;
      uint y = (_mt[i] & 0x80000000u) | (_mt[nextIdx] & 0x7fffffffu);
      uint mag = (y & 1u) != 0 ? 0x9908b0dfu : 0u;
      _mt[i] = _mt[midIdx] ^ (y >> 1) ^ mag;
    }
    _mti = 0;
  }

  @nogc nothrow uint front() const { return _cur; }

  @nogc nothrow void popFront() {
    if (_mti >= 624) this._twist();
    uint y = _mt[_mti];
    _mti = _mti + 1;
    y = y ^ (y >> 11);
    y = y ^ ((y << 7) & 0x9d2c5680u);
    y = y ^ ((y << 15) & 0xefc60000u);
    y = y ^ (y >> 18);
    _cur = y;
  }

  @nogc nothrow Mt19937 save() const { return this; }
}

// Phobos std.random.Mt19937: official C++11 / Phobos 10000th-value test vector (seed 5489 -> 4123659995)
@nogc nothrow unittest {
  static assert(isUniformRNG!Mt19937);
  auto mt = Mt19937(5489);
  foreach (_; 0 .. 9999) {
    mt.popFront();
  }
  assert(mt.front() == 4123659995u);
}

// --- Distributions & sampling: uniform01, uniform, randomShuffle, choice ---

double uniform01(UniformRNG)(ref UniformRNG urng) if (isUniformRNG!UniformRNG) {
  ulong raw = cast(ulong) urng.front();
  urng.popFront();
  static if (is(ElementType!UniformRNG == ulong)) {
    double denom = 18446744073709551616.0;
    return cast(double) raw / denom;
  } else {
    ulong umin = cast(ulong) cast(uint) UniformRNG.min;
    ulong umax = cast(ulong) cast(uint) UniformRNG.max;
    double denom = cast(double)(umax - umin) + 1.0;
    return cast(double)(raw - umin) / denom;
  }
}

T uniform(T, UniformRNG)(T a, T b, ref UniformRNG urng) if (isUniformRNG!UniformRNG) {
  assert(a < b);
  static if (is(T == double) || is(T == float)) {
    return cast(T)(cast(double) a + uniform01(urng) * cast(double)(b - a));
  } else {
    ulong range = cast(ulong)(cast(long) b - cast(long) a);
    ulong raw = cast(ulong) urng.front() - cast(ulong) UniformRNG.min;
    urng.popFront();
    return cast(T)(cast(long) a + cast(long)(raw % range));
  }
}

void randomShuffle(Range, UniformRNG)(Range r, ref UniformRNG urng)
    if (isRandomAccessRange!Range && hasSwappableElements!Range && hasLength!Range && isUniformRNG!UniformRNG) {
  size_t n = r.length;
  if (n < 2) return;
  size_t i = n - 1;
  while (i > 0) {
    size_t j = uniform!size_t(0, i + 1, urng);
    swap(r[i], r[j]);
    i = i - 1;
  }
}

auto choice(Range, UniformRNG)(Range r, ref UniformRNG urng)
    if (isRandomAccessRange!Range && hasLength!Range && isUniformRNG!UniformRNG) {
  assert(r.length > 0);
  size_t idx = uniform!size_t(0, r.length, urng);
  return r[idx];
}

// Phobos std.random: uniform, uniform01, randomShuffle, choice
@nogc nothrow unittest {
  auto rng = Xorshift32(2026);
  foreach (_; 0 .. 32) {
    int v = uniform!int(10, 20, rng);
    assert(v >= 10 && v < 20);
    double u = uniform01(rng);
    assert(u >= 0.0 && u < 1.0);
    double d = uniform!double(-5.0, 5.0, rng);
    assert(d >= -5.0 && d < 5.0);
  }

  int[8] arr;
  foreach (i; 0 .. 8) arr[i] = cast(int) i;
  randomShuffle(arr[], rng);
  // Sum and sorted contents must be preserved (valid permutation)
  int total = 0;
  foreach (v; arr[]) total = total + v;
  assert(total == 28);
  sort(arr[]);
  foreach (i; 0 .. 8) assert(arr[i] == cast(int) i);

  int picked = choice(arr[], rng);
  assert(picked >= 0 && picked < 8);
}

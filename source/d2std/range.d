/**
 * Minimal `-betterC` `std.range`-compatible library for d2qbe:
 *   - Reuses Phobos slice primitives & range traits from `d2std.algorithm`:
 *     `empty`, `front`, `popFront`, `back`, `popBack`, `save`,
 *     `isInputRange`, `isForwardRange`, `isBidirectionalRange`, `isRandomAccessRange`,
 *     `isInfinite`, `hasLength`, `hasSlicing`, `hasSwappableElements`,
 *     `hasAssignableElements`, `hasLvalueElements`, `ElementType`
 *   - Lazy zero-allocation ranges with template constraints & capability propagation:
 *     `iota`, `repeat`, `take`, `drop`, `retro`, `stride`, `chain`, `zip`, `enumerate`
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.range;

import d2std.typecons;
import d2std.algorithm;

// Phobos std.range.primitives: slice range operations
@nogc nothrow unittest {
  int[4] buf;
  buf[0] = 10; buf[1] = 20; buf[2] = 30; buf[3] = 40;
  int[] s = buf[];
  assert(!s.empty);
  assert(s.front() == 10 && s.back() == 40);
  int[] saved = s.save();
  s.popFront();
  assert(s.front() == 20 && s.length == 3);
  assert(saved.front() == 10 && saved.length == 4);
  s.popBack();
  assert(s.back() == 30 && s.length == 2);
  s.popFront();
  s.popFront();
  assert(s.empty);
}

// --- iota ---

struct IotaResult(T) {
  T _cur;
  T _end;
  T _step;

  this(T begin, T end, T step) {
    _cur = begin;
    _end = end;
    _step = step;
  }

  bool empty() const {
    return _step > 0 ? (_cur >= _end) : (_cur <= _end);
  }

  T front() const {
    assert(!this.empty());
    return _cur;
  }

  void popFront() {
    assert(!this.empty());
    _cur = _cur + _step;
  }

  T back() const {
    assert(!this.empty());
    size_t n = this.length();
    return _cur + cast(T)(n - 1) * _step;
  }

  void popBack() {
    assert(!this.empty());
    size_t n = this.length();
    _end = _cur + cast(T)(n - 1) * _step;
  }

  IotaResult!T save() const {
    return this;
  }

  size_t length() const {
    if (this.empty()) return 0;
    if (_step > 0) {
      return cast(size_t)((_end - _cur + _step - 1) / _step);
    }
    T negStep = -_step;
    return cast(size_t)((_cur - _end + negStep - 1) / negStep);
  }

  T opIndex(size_t i) const {
    assert(i < this.length());
    return _cur + cast(T) i * _step;
  }

  size_t opDollar() const {
    return this.length();
  }

  IotaResult!T opSlice(size_t a, size_t b) const {
    assert(a <= b && b <= this.length());
    T newBegin = _cur + cast(T) a * _step;
    T newEnd = _cur + cast(T) b * _step;
    return IotaResult!T(newBegin, newEnd, _step);
  }
}

IotaResult!T iota(T)(T end) {
  return IotaResult!T(cast(T) 0, end, cast(T) 1);
}

IotaResult!T iota(T)(T begin, T end) {
  return IotaResult!T(begin, end, cast(T) 1);
}

IotaResult!T iota(T)(T begin, T end, T step) {
  assert(step != 0);
  return IotaResult!T(begin, end, step);
}

// Phobos std.range.iota: 1-, 2-, 3-arg forms, slicing, foreach, full range traits
@nogc nothrow unittest {
  static assert(isInputRange!(IotaResult!int));
  static assert(isForwardRange!(IotaResult!int));
  static assert(isBidirectionalRange!(IotaResult!int));
  static assert(isRandomAccessRange!(IotaResult!int));
  static assert(!isInfinite!(IotaResult!int));
  static assert(hasLength!(IotaResult!int));
  static assert(hasSlicing!(IotaResult!int));
  static assert(!hasSwappableElements!(IotaResult!int));
  static assert(is(ElementType!(IotaResult!int) == int));

  int sum1 = 0;
  foreach (x; iota(5)) sum1 = sum1 + x;
  assert(sum1 == 10);

  auto r = iota(2, 10, 3);
  assert(r.length == 3);
  assert(r[0] == 2 && r[1] == 5 && r[$ - 1] == 8);
  assert(r.front() == 2 && r.back() == 8);

  auto sub = iota(10)[3 .. 7];
  assert(sub.length == 4 && sub.front() == 3 && sub.back() == 6);

  int sumRev = 0;
  foreach_reverse (x; iota(1, 5)) sumRev = sumRev * 10 + x;
  assert(sumRev == 4321);
}

// --- repeat & take & drop ---

struct RepeatResult(T) {
  T _val;

  this(T val) { _val = val; }

  enum bool empty = false;
  T front() const { return _val; }
  void popFront() {}
  RepeatResult!T save() const { return this; }
  T opIndex(size_t i) const { return _val; }
}

RepeatResult!T repeat(T)(T val) {
  return RepeatResult!T(val);
}

struct TakeResult(R) {
  R _src;
  size_t _rem;

  this(R src, size_t n) {
    _src = src;
    _rem = n;
  }

  bool empty() const {
    return _rem == 0 || _src.empty;
  }

  auto front() {
    assert(!this.empty());
    return _src.front();
  }

  void popFront() {
    assert(!this.empty());
    _src.popFront();
    _rem = _rem - 1;
  }

  static if (isForwardRange!R) {
    TakeResult!R save() {
      return TakeResult!R(_src.save(), _rem);
    }
  }

  static if (hasLength!R) {
    size_t length() const {
      size_t sl = _src.length;
      return _rem < sl ? _rem : sl;
    }
  } else static if (isInfinite!R) {
    size_t length() const {
      return _rem;
    }
  }

  static if (isRandomAccessRange!R) {
    auto opIndex(size_t i) {
      assert(i < _rem);
      return _src[i];
    }
  }
}

TakeResult!R take(R)(R r, size_t n) if (isInputRange!R) {
  return TakeResult!R(r, n);
}

R drop(R)(R r, size_t n) if (isInputRange!R) {
  foreach (_; 0 .. n) {
    if (r.empty) break;
    r.popFront();
  }
  return r;
}

// Phobos std.range: repeat (infinite), take, drop, capability propagation
@nogc nothrow unittest {
  static assert(isInfinite!(RepeatResult!int));
  static assert(isRandomAccessRange!(RepeatResult!int));
  static assert(!hasLength!(RepeatResult!int));
  static assert(hasLength!(TakeResult!(RepeatResult!int)));
  static assert(hasLength!(TakeResult!(IotaResult!int)));
  static assert(isForwardRange!(TakeResult!(IotaResult!int)));

  auto rep4 = repeat(7).take(4);
  assert(rep4.length == 4 && rep4[2] == 7);
  int total = 0;
  foreach (x; rep4) total = total + x;
  assert(total == 28);

  auto mid = iota(10).drop(3).take(4);
  assert(mid.length == 4);
  int sum2 = 0;
  foreach (x; mid) sum2 = sum2 + x;
  assert(sum2 == 3 + 4 + 5 + 6);
}

// --- retro ---

struct RetroResult(R) {
  R _src;

  this(R src) { _src = src; }

  bool empty() const { return _src.empty; }
  auto front() { return _src.back(); }
  void popFront() { _src.popBack(); }
  auto back() { return _src.front(); }
  void popBack() { _src.popFront(); }

  static if (isForwardRange!R) {
    RetroResult!R save() { return RetroResult!R(_src.save()); }
  }
  static if (hasLength!R) {
    size_t length() const { return _src.length; }
  }
  static if (isRandomAccessRange!R && hasLength!R) {
    auto opIndex(size_t i) { return _src[_src.length - 1 - i]; }
  }
}

RetroResult!R retro(R)(R r) if (isBidirectionalRange!R) {
  return RetroResult!R(r);
}

// Phobos std.range.retro: bidirectional, random-access propagation, constraint check
@nogc nothrow unittest {
  static assert(isBidirectionalRange!(RetroResult!(IotaResult!int)));
  static assert(isRandomAccessRange!(RetroResult!(IotaResult!int)));
  static assert(hasLength!(RetroResult!(IotaResult!int)));
  static assert(!__traits(compiles, { auto bad = repeat(1).retro(); }));

  auto r = iota(1, 5).retro();
  assert(r.length == 4 && r[0] == 4 && r[3] == 1);
  int acc = 0;
  foreach (x; r) {
    acc = acc * 10 + x;
  }
  assert(acc == 4321);
}

// --- stride ---

struct StrideResult(R) {
  R _src;
  size_t _step;

  this(R src, size_t step) {
    assert(step > 0);
    _src = src;
    _step = step;
  }

  bool empty() const { return _src.empty; }
  auto front() { return _src.front(); }

  void popFront() {
    foreach (_; 0 .. _step) {
      if (_src.empty) break;
      _src.popFront();
    }
  }

  static if (isForwardRange!R) {
    StrideResult!R save() { return StrideResult!R(_src.save(), _step); }
  }
}

StrideResult!R stride(R)(R r, size_t n) if (isInputRange!R) {
  return StrideResult!R(r, n);
}

// Phobos std.range.stride
@nogc nothrow unittest {
  static assert(isForwardRange!(StrideResult!(IotaResult!int)));
  int s = 0;
  foreach (x; iota(10).stride(3)) {
    s = s + x;
  }
  assert(s == 0 + 3 + 6 + 9);
}

// --- chain ---

struct ChainResult(R1, R2) {
  R1 _r1;
  R2 _r2;

  this(R1 r1, R2 r2) {
    _r1 = r1;
    _r2 = r2;
  }

  bool empty() const {
    return _r1.empty && _r2.empty;
  }

  auto front() {
    if (!_r1.empty) return _r1.front();
    return _r2.front();
  }

  void popFront() {
    if (!_r1.empty) _r1.popFront();
    else _r2.popFront();
  }

  static if (isForwardRange!R1 && isForwardRange!R2) {
    ChainResult!(R1, R2) save() {
      return ChainResult!(R1, R2)(_r1.save(), _r2.save());
    }
  }

  static if (isBidirectionalRange!R1 && isBidirectionalRange!R2) {
    auto back() {
      if (!_r2.empty) return _r2.back();
      return _r1.back();
    }
    void popBack() {
      if (!_r2.empty) _r2.popBack();
      else _r1.popBack();
    }
  }

  static if (hasLength!R1 && hasLength!R2) {
    size_t length() const {
      return _r1.length + _r2.length;
    }
  }
}

ChainResult!(R1, R2) chain(R1, R2)(R1 a, R2 b) if (isInputRange!R1 && isInputRange!R2) {
  return ChainResult!(R1, R2)(a, b);
}

// Phobos std.range.chain (forward + bidirectional + length propagation)
@nogc nothrow unittest {
  alias Ch = ChainResult!(IotaResult!int, IotaResult!int);
  static assert(isBidirectionalRange!Ch);
  static assert(hasLength!Ch);

  auto c = chain(iota(1, 4), iota(7, 9));
  assert(c.length == 5 && c.front() == 1 && c.back() == 8);
  int acc = 0;
  foreach (x; c) {
    acc = acc * 10 + x;
  }
  assert(acc == 12378);

  int revAcc = 0;
  foreach (x; chain(iota(1, 4), iota(7, 9)).retro()) {
    revAcc = revAcc * 10 + x;
  }
  assert(revAcc == 87321);
}

// --- zip & enumerate ---

struct ZipResult(R1, R2) {
  R1 _r1;
  R2 _r2;

  this(R1 r1, R2 r2) {
    _r1 = r1;
    _r2 = r2;
  }

  bool empty() const {
    return _r1.empty || _r2.empty;
  }

  auto front() {
    return tuple(_r1.front(), _r2.front());
  }

  void popFront() {
    _r1.popFront();
    _r2.popFront();
  }

  static if (isForwardRange!R1 && isForwardRange!R2) {
    ZipResult!(R1, R2) save() {
      return ZipResult!(R1, R2)(_r1.save(), _r2.save());
    }
  }

  static if (hasLength!R1 && hasLength!R2) {
    size_t length() const {
      size_t l1 = _r1.length;
      size_t l2 = _r2.length;
      return l1 < l2 ? l1 : l2;
    }
  }
}

ZipResult!(R1, R2) zip(R1, R2)(R1 a, R2 b) if (isInputRange!R1 && isInputRange!R2) {
  return ZipResult!(R1, R2)(a, b);
}

struct EnumerateResult(R) {
  R _src;
  size_t _idx;

  this(R src, size_t start) {
    _src = src;
    _idx = start;
  }

  bool empty() const { return _src.empty; }

  auto front() {
    return tuple(_idx, _src.front());
  }

  void popFront() {
    _src.popFront();
    _idx = _idx + 1;
  }

  static if (isForwardRange!R) {
    EnumerateResult!R save() {
      return EnumerateResult!R(_src.save(), _idx);
    }
  }

  static if (hasLength!R) {
    size_t length() const { return _src.length; }
  }
}

EnumerateResult!R enumerate(R)(R r, size_t start = 0) if (isInputRange!R) {
  return EnumerateResult!R(r, start);
}

// Phobos std.range: zip and enumerate
@nogc nothrow unittest {
  int dot = 0;
  auto z = zip(iota(1, 4), iota(10, 15));
  assert(z.length == 3);
  foreach (p; z) {
    dot = dot + p[0] * p[1];
  }
  assert(dot == 1 * 10 + 2 * 11 + 3 * 12);

  size_t idxSum = 0;
  int valSum = 0;
  auto en = iota(10, 14).enumerate(1);
  assert(en.length == 4);
  foreach (e; en) {
    idxSum = idxSum + e[0];
    valSum = valSum + e[1];
  }
  assert(idxSum == 1 + 2 + 3 + 4);
  assert(valSum == 10 + 11 + 12 + 13);
}

// Phobos cross-module integration: generic d2std.algorithm over d2std.range lazy pipelines
@nogc nothrow unittest {
  // 2^2 + 4^2 + 6^2 = 4 + 16 + 36 = 56
  auto ans = iota(1, 11)
    .filter!((int x) => (x % 2) == 0)
    .map!((int x) => x * x)
    .take(3)
    .sum();
  assert(ans == 56);

  // fold product: 1 * 2 * 3 * 4 * 5 = 120
  auto fact5 = iota(1, 6).fold!((int a, int b) => a * b)(1);
  assert(fact5 == 120);

  // Generic equal / startsWith / endsWith / find / any / all / count on lazy ranges!
  int[4] expRev;
  expRev[0] = 4; expRev[1] = 3; expRev[2] = 2; expRev[3] = 1;
  assert(equal(iota(1, 5).retro(), expRev[]));
  assert(startsWith(iota(10), iota(4)));
  assert(endsWith(iota(10), iota(7, 10)));
  assert(canFind(iota(1, 10).map!((int x) => x * x), 49));
  assert(countUntil(iota(1, 10).map!((int x) => x * x), 49) == 6);
  auto fromSix = find(iota(10), 6);
  assert(fromSix.front() == 6 && fromSix.length == 4);
  assert(iota(1, 10).any!((int x) => x == 7));
  assert(iota(1, 10).all!((int x) => x > 0));
  assert(iota(1, 11).count!((int x) => (x % 2) == 0) == 5);

  // MapResult bidirectional + random-access propagation
  auto sq = iota(1, 5).map!((int x) => x * x);
  assert(sq.length == 4 && sq[2] == 9 && sq.back() == 16);

  // Lazy pipeline over a plain slice via range primitives
  int[5] raw;
  raw[0] = 1; raw[1] = 2; raw[2] = 3; raw[3] = 4; raw[4] = 5;
  int oddDoubled = raw[]
    .filter!((int x) => (x % 2) == 1)
    .map!((int x) => x * 2)
    .sum();
  assert(oddDoubled == (1 + 3 + 5) * 2);
}

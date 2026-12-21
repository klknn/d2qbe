/**
 * Minimal `-betterC` `std.range`-compatible library for d2qbe:
 *   - Slice range primitives: `empty`, `front`, `popFront`, `back`, `popBack`
 *   - Range traits: `isInputRange`, `isBidirectionalRange`, `hasLength`, `ElementType`
 *   - Lazy zero-allocation ranges: `iota`, `repeat`, `take`, `drop`, `retro`,
 *     `stride`, `chain`, `zip`, `enumerate`
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.range;

import d2std.typecons;
import d2std.algorithm;

// Phobos std.range.primitives: slice range operations (re-exported via d2std.algorithm)
unittest {
  int[4] buf;
  buf[0] = 10; buf[1] = 20; buf[2] = 30; buf[3] = 40;
  int[] s = buf[];
  assert(!s.empty());
  assert(s.front() == 10 && s.back() == 40);
  s.popFront();
  assert(s.front() == 20 && s.length == 3);
  s.popBack();
  assert(s.back() == 30 && s.length == 2);
  s.popFront();
  s.popFront();
  assert(s.empty());
}

// --- Range trait templates ---

enum bool isInputRange(R) = __traits(compiles, {
  R r;
  bool e = r.empty();
  auto f = r.front();
  r.popFront();
});

enum bool isBidirectionalRange(R) = isInputRange!R && __traits(compiles, {
  R r;
  auto b = r.back();
  r.popBack();
});

enum bool hasLength(R) = __traits(compiles, {
  R r;
  size_t n = r.length();
});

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

// Phobos std.range.iota: 1-, 2-, 3-arg forms, foreach, indexing, traits
unittest {
  static assert(isInputRange!(IotaResult!int));
  static assert(isBidirectionalRange!(IotaResult!int));
  static assert(hasLength!(IotaResult!int));

  int sum1 = 0;
  foreach (x; iota(5)) sum1 = sum1 + x;
  assert(sum1 == 10);

  auto r = iota(2, 10, 3);
  assert(r.length() == 3);
  assert(r[0] == 2 && r[1] == 5 && r[$ - 1] == 8);
  assert(r.front() == 2 && r.back() == 8);

  int sumRev = 0;
  foreach_reverse (x; iota(1, 5)) sumRev = sumRev * 10 + x;
  assert(sumRev == 4321);
}

// --- repeat & take & drop ---

struct RepeatResult(T) {
  T _val;

  this(T val) { _val = val; }

  bool empty() const { return false; }
  T front() const { return _val; }
  void popFront() {}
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
    return _rem == 0 || _src.empty();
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
}

TakeResult!R take(R)(R r, size_t n) {
  return TakeResult!R(r, n);
}

R drop(R)(R r, size_t n) {
  foreach (_; 0 .. n) {
    if (r.empty()) break;
    r.popFront();
  }
  return r;
}

// Phobos std.range: repeat, take, drop
unittest {
  int total = 0;
  foreach (x; repeat(7).take(4)) total = total + x;
  assert(total == 28);

  int sum2 = 0;
  foreach (x; iota(10).drop(3).take(4)) sum2 = sum2 + x;
  assert(sum2 == 3 + 4 + 5 + 6);
}

// --- retro ---

struct RetroResult(R) {
  R _src;

  this(R src) { _src = src; }

  bool empty() const { return _src.empty(); }
  auto front() { return _src.back(); }
  void popFront() { _src.popBack(); }
  auto back() { return _src.front(); }
  void popBack() { _src.popFront(); }
}

RetroResult!R retro(R)(R r) {
  return RetroResult!R(r);
}

// Phobos std.range.retro
unittest {
  int acc = 0;
  foreach (x; iota(1, 5).retro()) {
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

  bool empty() const { return _src.empty(); }
  auto front() { return _src.front(); }

  void popFront() {
    foreach (_; 0 .. _step) {
      if (_src.empty()) break;
      _src.popFront();
    }
  }
}

StrideResult!R stride(R)(R r, size_t n) {
  return StrideResult!R(r, n);
}

// Phobos std.range.stride
unittest {
  int sum = 0;
  foreach (x; iota(10).stride(3)) {
    sum = sum + x;
  }
  assert(sum == 0 + 3 + 6 + 9);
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
    return _r1.empty() && _r2.empty();
  }

  auto front() {
    if (!_r1.empty()) return _r1.front();
    return _r2.front();
  }

  void popFront() {
    if (!_r1.empty()) _r1.popFront();
    else _r2.popFront();
  }
}

ChainResult!(R1, R2) chain(R1, R2)(R1 a, R2 b) {
  return ChainResult!(R1, R2)(a, b);
}

// Phobos std.range.chain
unittest {
  int acc = 0;
  foreach (x; chain(iota(1, 4), iota(7, 9))) {
    acc = acc * 10 + x;
  }
  assert(acc == 12378);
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
    return _r1.empty() || _r2.empty();
  }

  auto front() {
    return tuple(_r1.front(), _r2.front());
  }

  void popFront() {
    _r1.popFront();
    _r2.popFront();
  }
}

ZipResult!(R1, R2) zip(R1, R2)(R1 a, R2 b) {
  return ZipResult!(R1, R2)(a, b);
}

struct EnumerateResult(R) {
  R _src;
  size_t _idx;

  this(R src, size_t start) {
    _src = src;
    _idx = start;
  }

  bool empty() const { return _src.empty(); }

  auto front() {
    return tuple(_idx, _src.front());
  }

  void popFront() {
    _src.popFront();
    _idx = _idx + 1;
  }
}

EnumerateResult!R enumerate(R)(R r, size_t start = 0) {
  return EnumerateResult!R(r, start);
}

// Phobos std.range: zip and enumerate
unittest {
  int dot = 0;
  foreach (p; zip(iota(1, 4), iota(10, 13))) {
    dot = dot + p[0] * p[1];
  }
  assert(dot == 1 * 10 + 2 * 11 + 3 * 12);

  size_t idxSum = 0;
  int valSum = 0;
  foreach (e; iota(10, 14).enumerate(1)) {
    idxSum = idxSum + e[0];
    valSum = valSum + e[1];
  }
  assert(idxSum == 1 + 2 + 3 + 4);
  assert(valSum == 10 + 11 + 12 + 13);
}

// Phobos lazy pipeline: iota -> filter -> map -> take -> sum / fold
unittest {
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

  // Lazy pipeline over a plain slice via range primitives
  int[5] raw;
  raw[0] = 1; raw[1] = 2; raw[2] = 3; raw[3] = 4; raw[4] = 5;
  int oddDoubled = raw[]
    .filter!((int x) => (x % 2) == 1)
    .map!((int x) => x * 2)
    .sum();
  assert(oddDoubled == (1 + 3 + 5) * 2);
}

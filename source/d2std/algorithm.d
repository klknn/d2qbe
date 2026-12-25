/**
 * Minimal `-betterC` `std.algorithm`- and `std.range.primitives`-compatible library for d2qbe:
 *   - Core utilities: `min`, `max`, `clamp`, `swap`
 *   - Slice range primitives: `empty`, `front`, `popFront`, `back`, `popBack`, `save`
 *   - Phobos range traits: `isInputRange`, `isForwardRange`, `isBidirectionalRange`,
 *     `isRandomAccessRange`, `isInfinite`, `hasLength`, `hasSlicing`,
 *     `hasSwappableElements`, `hasAssignableElements`, `hasLvalueElements`, `ElementType`
 *   - Comparison: `equal` (generic `isInputRange` + predicate form `equal!pred`)
 *   - Searching: `startsWith`, `endsWith`, `countUntil`, `canFind`, `find`,
 *     `any!pred`, `all!pred`, `count!pred` (all generic over ranges)
 *   - Mutation & sorting: `reverse` (`isBidirectionalRange && hasSwappableElements`),
 *     `sort` / `sort!less` (Introsort over `isRandomAccessRange && hasSwappableElements && hasLength && hasSlicing`)
 *   - Lazy iteration: `map!fun`, `filter!pred`, `fold!fun`, `sum`
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.algorithm;

// --- Core comparison & swap ---

T min(T)(T a, T b) {
  return a < b ? a : b;
}

T max(T)(T a, T b) {
  return a > b ? a : b;
}

T clamp(T)(T val, T lower, T upper) {
  if (val < lower) return lower;
  if (val > upper) return upper;
  return val;
}

// Phobos std.algorithm.comparison: min, max, clamp
@nogc nothrow unittest {
  assert(min(3, 7) == 3);
  assert(min(7, 3) == 3);
  assert(max(3, 7) == 7);
  assert(max(-5, -2) == -2);
  assert(clamp(2, 1, 3) == 2);
  assert(clamp(0, 1, 3) == 1);
  assert(clamp(4, 1, 3) == 3);
  assert(clamp(1.5, 0.0, 1.0) == 1.0);
}

void swap(T)(ref T a, ref T b) {
  T tmp = a;
  a = b;
  b = tmp;
}

// Phobos std.algorithm.mutation: swap
@nogc nothrow unittest {
  int a = 1;
  int b = 2;
  swap(a, b);
  assert(a == 2 && b == 1);
  double x = 1.5;
  double y = 3.5;
  swap(x, y);
  assert(x == 3.5 && y == 1.5);
}

// --- Slice range primitives (std.range.primitives) ---

bool empty(T)(const(T)[] a) {
  return a.length == 0;
}

ref inout(T) front(T)(inout(T)[] a) {
  assert(a.length > 0);
  return a[0];
}

void popFront(T)(ref T[] a) {
  assert(a.length > 0);
  a = a[1 .. $];
}

ref inout(T) back(T)(inout(T)[] a) {
  assert(a.length > 0);
  return a[$ - 1];
}

void popBack(T)(ref T[] a) {
  assert(a.length > 0);
  a = a[0 .. $ - 1];
}

inout(T)[] save(T)(inout(T)[] a) {
  return a;
}

// --- Range trait templates (std.range.primitives) ---

enum bool isInputRange(R) = __traits(compiles, {
  R r;
  bool e = r.empty;
  auto f = r.front();
  r.popFront();
});

enum bool isForwardRange(R) = isInputRange!R && __traits(compiles, {
  R r;
  R r2 = r.save();
});

enum bool isBidirectionalRange(R) = isForwardRange!R && __traits(compiles, {
  R r;
  auto b = r.back();
  r.popBack();
});

template isInfinite(R) {
  static if (isInputRange!R && __traits(compiles, { enum bool _e = R.empty; })) {
    enum bool isInfinite = !R.empty;
  } else {
    enum bool isInfinite = false;
  }
}

enum bool isRandomAccessRange(R) = isForwardRange!R &&
  (isBidirectionalRange!R || isInfinite!R) &&
  __traits(compiles, {
    R r;
    auto x = r[0];
  });

enum bool hasLength(R) = __traits(compiles, {
  R r;
  size_t n = r.length;
});

enum bool hasSlicing(R) = isForwardRange!R && __traits(compiles, {
  R r;
  R s = r[0 .. 1];
});

enum bool hasSwappableElements(R) = isInputRange!R && __traits(compiles, {
  R r;
  swap(r.front(), r.front());
});

enum bool hasAssignableElements(R) = isInputRange!R && __traits(compiles, {
  R r;
  r.front() = r.front();
});

enum bool hasLvalueElements(R) = isInputRange!R && __traits(compiles, {
  R r;
  auto p = &r.front();
});

template ElementType(R) {
  static if (isInputRange!R) {
    alias ElementType = typeof(() { R r; return r.front(); }());
  } else {
    alias ElementType = void;
  }
}

version (unittest) {
  struct _AlgBiRange {
    int* ptr;
    size_t len;

    @nogc nothrow bool empty() const { return len == 0; }
    @nogc nothrow ref int front() { return ptr[0]; }
    @nogc nothrow void popFront() { ptr = ptr + 1; len = len - 1; }
    @nogc nothrow ref int back() { return ptr[len - 1]; }
    @nogc nothrow void popBack() { len = len - 1; }
    @nogc nothrow _AlgBiRange save() { return this; }
  }

  struct _AlgRARange {
    int* ptr;
    size_t len;

    @nogc nothrow bool empty() const { return len == 0; }
    @nogc nothrow ref int front() { return ptr[0]; }
    @nogc nothrow void popFront() { ptr = ptr + 1; len = len - 1; }
    @nogc nothrow ref int back() { return ptr[len - 1]; }
    @nogc nothrow void popBack() { len = len - 1; }
    @nogc nothrow _AlgRARange save() { return this; }
    @nogc nothrow size_t length() const { return len; }
    @nogc nothrow ref int opIndex(size_t i) { return ptr[i]; }
    @nogc nothrow size_t opDollar() const { return len; }
    @nogc nothrow _AlgRARange opSlice(size_t a, size_t b) {
      _AlgRARange res;
      res.ptr = ptr + a;
      res.len = b - a;
      return res;
    }
  }

  struct _AlgReadOnlyRange {
    int cur;
    int end;

    @nogc nothrow bool empty() const { return cur >= end; }
    @nogc nothrow int front() const { return cur; }
    @nogc nothrow void popFront() { cur = cur + 1; }
    @nogc nothrow int back() const { return end - 1; }
    @nogc nothrow void popBack() { end = end - 1; }
    @nogc nothrow _AlgReadOnlyRange save() const { return this; }
  }

  struct _AlgInfRange {
    int val;
    enum bool empty = false;
    @nogc nothrow int front() const { return val; }
    @nogc nothrow void popFront() {}
    @nogc nothrow _AlgInfRange save() const { return this; }
    @nogc nothrow int opIndex(size_t i) const { return val; }
  }
}

// Phobos std.range.primitives: range traits verification
@nogc nothrow unittest {
  static assert(isInputRange!(int[]));
  static assert(isForwardRange!(int[]));
  static assert(isBidirectionalRange!(int[]));
  static assert(isRandomAccessRange!(int[]));
  static assert(!isInfinite!(int[]));
  static assert(hasLength!(int[]));
  static assert(hasSlicing!(int[]));
  static assert(hasSwappableElements!(int[]));
  static assert(hasAssignableElements!(int[]));
  static assert(hasLvalueElements!(int[]));
  static assert(is(ElementType!(int[]) == int));

  static assert(isInputRange!(const(int)[]));
  static assert(!hasSwappableElements!(const(int)[]));

  static assert(isBidirectionalRange!_AlgBiRange);
  static assert(!isRandomAccessRange!_AlgBiRange);
  static assert(!hasLength!_AlgBiRange);
  static assert(hasSwappableElements!_AlgBiRange);
  static assert(is(ElementType!_AlgBiRange == int));

  static assert(isRandomAccessRange!_AlgRARange);
  static assert(hasLength!_AlgRARange);
  static assert(hasSlicing!_AlgRARange);
  static assert(hasSwappableElements!_AlgRARange);

  static assert(isBidirectionalRange!_AlgReadOnlyRange);
  static assert(!hasSwappableElements!_AlgReadOnlyRange);
  static assert(!hasAssignableElements!_AlgReadOnlyRange);
  static assert(!hasLvalueElements!_AlgReadOnlyRange);

  static assert(isInfinite!_AlgInfRange);
  static assert(isRandomAccessRange!_AlgInfRange);
  static assert(!hasLength!_AlgInfRange);

  static assert(!isInputRange!int);
  static assert(is(ElementType!int == void));
}

// --- Comparison: equal ---

bool equal(R1, R2)(R1 r1, R2 r2) if (isInputRange!R1 && isInputRange!R2) {
  static if (hasLength!R1 && hasLength!R2) {
    if (r1.length != r2.length) return false;
  }
  while (!r1.empty() && !r2.empty()) {
    if (r1.front() != r2.front()) return false;
    r1.popFront();
    r2.popFront();
  }
  return r1.empty() && r2.empty();
}

template equal(alias pred) {
  bool equal(R1, R2)(R1 r1, R2 r2) if (isInputRange!R1 && isInputRange!R2) {
    static if (hasLength!R1 && hasLength!R2) {
      if (r1.length != r2.length) return false;
    }
    while (!r1.empty() && !r2.empty()) {
      if (!pred(r1.front(), r2.front())) return false;
      r1.popFront();
      r2.popFront();
    }
    return r1.empty() && r2.empty();
  }
}

// Phobos std.algorithm.comparison: equal (slices, custom ranges, custom predicate)
@nogc nothrow unittest {
  int[3] a;
  a[0] = 1; a[1] = 2; a[2] = 3;
  int[3] b;
  b[0] = 1; b[1] = 2; b[2] = 3;
  int[3] c;
  c[0] = 1; c[1] = 2; c[2] = 4;
  assert(equal(a[], b[]));
  assert(!equal(a[], c[]));
  assert(!equal(a[], a[0 .. 2]));
  assert(equal("abc", "abc"));
  assert(!equal("abc", "abd"));

  _AlgReadOnlyRange ro;
  ro.cur = 1; ro.end = 4;
  assert(equal(ro, a[]));
  assert(equal!((int x, int y) => x * 2 == y * 2)(ro, a[]));
}

// --- Searching: startsWith, endsWith, countUntil, canFind, find, any, all, count ---

bool startsWith(R1, R2)(R1 haystack, R2 needle) if (isInputRange!R1 && isInputRange!R2) {
  static if (hasLength!R1 && hasLength!R2) {
    if (needle.length > haystack.length) return false;
  }
  while (!needle.empty()) {
    if (haystack.empty() || haystack.front() != needle.front()) return false;
    haystack.popFront();
    needle.popFront();
  }
  return true;
}

bool endsWith(R1, R2)(R1 haystack, R2 needle) if (isBidirectionalRange!R1 && isBidirectionalRange!R2) {
  static if (hasLength!R1 && hasLength!R2) {
    if (needle.length > haystack.length) return false;
  }
  while (!needle.empty()) {
    if (haystack.empty() || haystack.back() != needle.back()) return false;
    haystack.popBack();
    needle.popBack();
  }
  return true;
}

// Phobos std.algorithm.searching: startsWith, endsWith (slices + generic ranges)
@nogc nothrow unittest {
  assert(startsWith("hello world", "hello"));
  assert(!startsWith("hello", "hello world"));
  assert(startsWith("abc", ""));
  assert(endsWith("hello.d", ".d"));
  assert(!endsWith("hello.c", ".d"));
  assert(endsWith("abc", ""));
  int[4] arr;
  arr[0] = 10; arr[1] = 20; arr[2] = 30; arr[3] = 40;
  int[2] head;
  head[0] = 10; head[1] = 20;
  int[2] tail;
  tail[0] = 30; tail[1] = 40;
  assert(startsWith(arr[], head[]));
  assert(endsWith(arr[], tail[]));

  _AlgBiRange bi;
  bi.ptr = &arr[0]; bi.len = 4;
  assert(startsWith(bi, head[]));
  assert(endsWith(bi, tail[]));
}

long countUntil(R, E)(R haystack, E needle) if (isInputRange!R) {
  long idx = 0;
  while (!haystack.empty()) {
    if (haystack.front() == needle) return idx;
    haystack.popFront();
    idx = idx + 1;
  }
  return -1;
}

bool canFind(R, E)(R haystack, E needle) if (isInputRange!R) {
  return countUntil(haystack, needle) >= 0;
}

R find(R, E)(R haystack, E needle) if (isInputRange!R) {
  while (!haystack.empty()) {
    if (haystack.front() == needle) return haystack;
    haystack.popFront();
  }
  return haystack;
}

// Phobos std.algorithm.searching: countUntil, canFind, find (slices + generic ranges)
@nogc nothrow unittest {
  int[5] arr;
  arr[0] = 1; arr[1] = 2; arr[2] = 3; arr[3] = 4; arr[4] = 5;
  assert(countUntil(arr[], 3) == 2);
  assert(countUntil(arr[], 9) == -1);
  assert(canFind(arr[], 4));
  assert(!canFind(arr[], 99));

  int[] rem = find(arr[], 3);
  assert(rem.length == 3);
  assert(rem[0] == 3 && rem[1] == 4 && rem[2] == 5);
  int[] emp = find(arr[], 99);
  assert(emp.length == 0);

  _AlgReadOnlyRange ro;
  ro.cur = 10; ro.end = 15;
  assert(countUntil(ro, 13) == 3);
  assert(canFind(ro, 14));
  auto foundRo = find(ro, 12);
  assert(!foundRo.empty() && foundRo.front() == 12);
}

template any(alias pred) {
  bool any(R)(R r) if (isInputRange!R) {
    while (!r.empty()) {
      if (pred(r.front())) return true;
      r.popFront();
    }
    return false;
  }
}

template all(alias pred) {
  bool all(R)(R r) if (isInputRange!R) {
    while (!r.empty()) {
      if (!pred(r.front())) return false;
      r.popFront();
    }
    return true;
  }
}

template count(alias pred) {
  size_t count(R)(R r) if (isInputRange!R) {
    size_t n = 0;
    while (!r.empty()) {
      if (pred(r.front())) n = n + 1;
      r.popFront();
    }
    return n;
  }
}

// Phobos std.algorithm.searching: any, all, count (slices + generic ranges)
@nogc nothrow unittest {
  int[5] arr;
  arr[0] = 1; arr[1] = 2; arr[2] = 3; arr[3] = 4; arr[4] = 5;
  assert(any!((int x) => x > 4)(arr[]));
  assert(!any!((int x) => x > 10)(arr[]));
  assert(all!((int x) => x > 0)(arr[]));
  assert(!all!((int x) => x < 5)(arr[]));
  assert(count!((int x) => (x % 2) == 0)(arr[]) == 2);
  assert(arr[].any!((int x) => x == 3));
  assert(arr[].all!((int x) => x <= 5));
  assert(arr[].count!((int x) => x >= 3) == 3);

  _AlgReadOnlyRange ro;
  ro.cur = 1; ro.end = 6;
  assert(ro.any!((int x) => x == 5));
  assert(ro.all!((int x) => x > 0));
  assert(ro.count!((int x) => (x % 2) == 1) == 3);
}

// --- Mutation: reverse (isBidirectionalRange && hasSwappableElements) ---

void reverse(Range)(Range r) if (isBidirectionalRange!Range && hasSwappableElements!Range) {
  static if (isRandomAccessRange!Range && hasLength!Range) {
    size_t i = 0;
    size_t j = r.length;
    while (i + 1 < j) {
      j = j - 1;
      swap(r[i], r[j]);
      i = i + 1;
    }
  } else {
    while (!r.empty()) {
      swap(r.front(), r.back());
      r.popFront();
      if (r.empty()) break;
      r.popBack();
    }
  }
}

// Phobos std.algorithm.mutation: reverse (slices, non-RA bidirectional ranges, constraint rejection)
@nogc nothrow unittest {
  int[5] arr;
  arr[0] = 1; arr[1] = 2; arr[2] = 3; arr[3] = 4; arr[4] = 5;
  reverse(arr[]);
  int[5] expected;
  expected[0] = 5; expected[1] = 4; expected[2] = 3; expected[3] = 2; expected[4] = 1;
  assert(equal(arr[], expected[]));

  // Non-random-access bidirectional range (exercises front/back/popFront/popBack path)
  int[4] even;
  even[0] = 10; even[1] = 20; even[2] = 30; even[3] = 40;
  _AlgBiRange bi;
  bi.ptr = &even[0]; bi.len = 4;
  reverse(bi);
  int[4] expectedEven;
  expectedEven[0] = 40; expectedEven[1] = 30; expectedEven[2] = 20; expectedEven[3] = 10;
  assert(equal(even[], expectedEven[]));

  // Odd-length bidirectional range
  int[3] odd;
  odd[0] = 7; odd[1] = 8; odd[2] = 9;
  _AlgBiRange biOdd;
  biOdd.ptr = &odd[0]; biOdd.len = 3;
  reverse(biOdd);
  assert(odd[0] == 9 && odd[1] == 8 && odd[2] == 7);

  // Non-swappable ranges must be rejected by the template constraint
  static assert(!__traits(compiles, { const(int)[] cs; reverse(cs); }));
  static assert(!__traits(compiles, { _AlgReadOnlyRange ro; reverse(ro); }));
}

// --- Sorting: Introsort (isRandomAccessRange && hasSwappableElements && hasLength && hasSlicing) ---

bool _defaultLess(T)(T a, T b) {
  return a < b;
}

void _insertionSort(alias less, Range)(Range r) {
  foreach (i; 1 .. r.length) {
    ElementType!Range key = r[i];
    size_t j = i;
    while (j > 0 && less(key, r[j - 1])) {
      r[j] = r[j - 1];
      j = j - 1;
    }
    r[j] = key;
  }
}

void _siftDown(alias less, Range)(Range r, size_t root, size_t end) {
  for (;;) {
    size_t child = root * 2 + 1;
    if (child >= end) return;
    if (child + 1 < end && less(r[child], r[child + 1])) {
      child = child + 1;
    }
    if (!less(r[root], r[child])) return;
    swap(r[root], r[child]);
    root = child;
  }
}

void _heapSort(alias less, Range)(Range r) {
  if (r.length < 2) return;
  size_t i = r.length / 2;
  while (i > 0) {
    i = i - 1;
    _siftDown!less(r, i, r.length);
  }
  size_t end = r.length;
  while (end > 1) {
    end = end - 1;
    swap(r[0], r[end]);
    _siftDown!less(r, 0, end);
  }
}

void _introSort(alias less, Range)(Range r, size_t maxDepth) {
  while (r.length > 16) {
    if (maxDepth == 0) {
      _heapSort!less(r);
      return;
    }
    maxDepth = maxDepth - 1;

    // Median-of-three pivot selection placed at r[$ - 1]
    size_t mid = r.length / 2;
    size_t last = r.length - 1;
    if (less(r[mid], r[0])) swap(r[0], r[mid]);
    if (less(r[last], r[0])) swap(r[0], r[last]);
    if (less(r[mid], r[last])) swap(r[mid], r[last]);
    ElementType!Range pivot = r[last];

    size_t i = 0;
    size_t j = last;
    for (;;) {
      while (i < last && less(r[i], pivot)) i = i + 1;
      while (j > 0 && less(pivot, r[j - 1])) j = j - 1;
      if (i >= j) break;
      j = j - 1;
      swap(r[i], r[j]);
      i = i + 1;
    }
    swap(r[i], r[last]);

    // Recurse on smaller partition, loop on larger for O(log n) stack depth
    size_t leftLen = i;
    size_t rightStart = i + 1;
    size_t rightLen = r.length - rightStart;
    if (leftLen < rightLen) {
      _introSort!less(r[0 .. leftLen], maxDepth);
      r = r[rightStart .. $];
    } else {
      _introSort!less(r[rightStart .. $], maxDepth);
      r = r[0 .. leftLen];
    }
  }
  _insertionSort!less(r);
}

template sort(alias less) {
  void sort(Range)(Range r)
      if (isRandomAccessRange!Range && hasSwappableElements!Range && hasLength!Range && hasSlicing!Range) {
    if (r.length < 2) return;
    size_t maxDepth = 0;
    size_t n = r.length;
    while (n > 1) {
      n = n >> 1;
      maxDepth = maxDepth + 2;
    }
    _introSort!less(r, maxDepth);
  }
}

void sort(Range)(Range r)
    if (isRandomAccessRange!Range && hasSwappableElements!Range && hasLength!Range && hasSlicing!Range) {
  sort!_defaultLess(r);
}

// Phobos std.algorithm.sorting: sort (slices, custom RA ranges, custom predicate, constraints)
@nogc nothrow unittest {
  int[6] arr;
  arr[0] = 5; arr[1] = 2; arr[2] = 8; arr[3] = 1; arr[4] = 9; arr[5] = 3;
  sort(arr[]);
  int[6] expected;
  expected[0] = 1; expected[1] = 2; expected[2] = 3; expected[3] = 5; expected[4] = 8; expected[5] = 9;
  assert(equal(arr[], expected[]));

  // Custom descending comparator
  sort!((int a, int b) => a > b)(arr[]);
  assert(arr[0] == 9 && arr[1] == 8 && arr[5] == 1);

  // Custom random-access range struct (not a slice!)
  int[6] raBuf;
  raBuf[0] = 40; raBuf[1] = 10; raBuf[2] = 50; raBuf[3] = 20; raBuf[4] = 60; raBuf[5] = 30;
  _AlgRARange ra;
  ra.ptr = &raBuf[0]; ra.len = 6;
  sort(ra);
  assert(raBuf[0] == 10 && raBuf[1] == 20 && raBuf[5] == 60);

  double[4] ds;
  ds[0] = 3.5; ds[1] = -1.0; ds[2] = 2.0; ds[3] = 0.5;
  sort(ds[]);
  assert(ds[0] == -1.0 && ds[1] == 0.5 && ds[2] == 2.0 && ds[3] == 3.5);

  // Larger array (> 16 cutoff) with reverse-sorted + pseudo-random data
  int[64] big;
  foreach (i; 0 .. 64) {
    big[i] = cast(int)((i * 37 + 13) % 64);
  }
  sort(big[]);
  foreach (i; 0 .. 64) {
    assert(big[i] == cast(int) i);
  }

  int[32] rev;
  foreach (i; 0 .. 32) {
    rev[i] = cast(int)(31 - i);
  }
  sort(rev[]);
  foreach (i; 0 .. 32) {
    assert(rev[i] == cast(int) i);
  }

  // Direct heapsort fallback verification
  int[20] hs;
  foreach (i; 0 .. 20) {
    hs[i] = cast(int)(19 - i);
  }
  _heapSort!_defaultLess(hs[]);
  foreach (i; 0 .. 20) {
    assert(hs[i] == cast(int) i);
  }

  // Non-random-access range must be rejected by sort's template constraint
  static assert(!__traits(compiles, { _AlgBiRange bi; sort(bi); }));
}

// --- Lazy range iteration (std.algorithm.iteration) ---

struct MapResult(alias fun, R) {
  R _src;

  this(R src) { _src = src; }

  bool empty() const { return _src.empty(); }
  auto front() { return fun(_src.front()); }
  void popFront() { _src.popFront(); }

  static if (isForwardRange!R) {
    MapResult!(fun, R) save() { return MapResult!(fun, R)(_src.save()); }
  }
  static if (isBidirectionalRange!R) {
    auto back() { return fun(_src.back()); }
    void popBack() { _src.popBack(); }
  }
  static if (hasLength!R) {
    size_t length() const { return _src.length; }
  }
  static if (isRandomAccessRange!R) {
    auto opIndex(size_t i) { return fun(_src[i]); }
  }
}

template map(alias fun) {
  MapResult!(fun, R) map(R)(R r) if (isInputRange!R) {
    return MapResult!(fun, R)(r);
  }
}

struct FilterResult(alias pred, R) {
  R _src;

  this(R src) {
    _src = src;
    while (!_src.empty() && !pred(_src.front())) {
      _src.popFront();
    }
  }

  bool empty() const { return _src.empty(); }
  auto front() { return _src.front(); }

  void popFront() {
    _src.popFront();
    while (!_src.empty() && !pred(_src.front())) {
      _src.popFront();
    }
  }

  static if (isForwardRange!R) {
    FilterResult!(pred, R) save() {
      FilterResult!(pred, R) res;
      res._src = _src.save();
      return res;
    }
  }
}

template filter(alias pred) {
  FilterResult!(pred, R) filter(R)(R r) if (isInputRange!R) {
    return FilterResult!(pred, R)(r);
  }
}

template fold(alias fun) {
  S fold(R, S)(R r, S seed) if (isInputRange!R) {
    S acc = seed;
    while (!r.empty()) {
      acc = fun(acc, r.front());
      r.popFront();
    }
    return acc;
  }
}

auto sum(R)(R r) if (isInputRange!R) {
  ElementType!R acc = 0;
  while (!r.empty()) {
    acc = acc + r.front();
    r.popFront();
  }
  return acc;
}

/**
 * Minimal `-betterC` `std.algorithm`-compatible library for d2qbe:
 *   - Comparison & mutation: `min`, `max`, `clamp`, `swap`, `equal`, `reverse`, `sort`
 *   - Searching: `startsWith`, `endsWith`, `countUntil`, `canFind`, `find`,
 *     `any!pred`, `all!pred`, `count!pred`
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.algorithm;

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
unittest {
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
unittest {
  int a = 1;
  int b = 2;
  swap(a, b);
  assert(a == 2 && b == 1);
  double x = 1.5;
  double y = 3.5;
  swap(x, y);
  assert(x == 3.5 && y == 1.5);
}

bool equal(T)(const(T)[] a, const(T)[] b) {
  if (a.length != b.length) return false;
  foreach (i, v; a) {
    if (v != b[i]) return false;
  }
  return true;
}

// Phobos std.algorithm.comparison: equal
unittest {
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
}

bool startsWith(T)(const(T)[] haystack, const(T)[] needle) {
  if (needle.length > haystack.length) return false;
  foreach (i, v; needle) {
    if (haystack[i] != v) return false;
  }
  return true;
}

bool endsWith(T)(const(T)[] haystack, const(T)[] needle) {
  if (needle.length > haystack.length) return false;
  size_t off = haystack.length - needle.length;
  foreach (i, v; needle) {
    if (haystack[off + i] != v) return false;
  }
  return true;
}

// Phobos std.algorithm.searching: startsWith, endsWith
unittest {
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
}

long countUntil(T)(const(T)[] haystack, T needle) {
  foreach (i, v; haystack) {
    if (v == needle) return cast(long) i;
  }
  return -1;
}

bool canFind(T)(const(T)[] haystack, T needle) {
  return countUntil(haystack, needle) >= 0;
}

T[] find(T)(T[] haystack, T needle) {
  foreach (i, v; haystack) {
    if (v == needle) return haystack[i .. $];
  }
  return haystack[$ .. $];
}

// Phobos std.algorithm.searching: countUntil, canFind, find
unittest {
  int[5] arr;
  arr[0] = 1; arr[1] = 2; arr[2] = 3; arr[3] = 4; arr[4] = 5;
  assert(countUntil(arr[], 3) == 2);
  assert(countUntil(arr[], 9) == -1);
  assert(canFind(arr[], 4));
  assert(!canFind(arr[], 99));

  int[] rem = find(arr[], 3);
  assert(rem.length == 3);
  assert(rem[0] == 3 && rem[1] == 4 && rem[2] == 5);
  int[] empty = find(arr[], 99);
  assert(empty.length == 0);
}

template any(alias pred) {
  bool any(T)(const(T)[] r) {
    foreach (v; r) {
      if (pred(v)) return true;
    }
    return false;
  }
}

template all(alias pred) {
  bool all(T)(const(T)[] r) {
    foreach (v; r) {
      if (!pred(v)) return false;
    }
    return true;
  }
}

template count(alias pred) {
  size_t count(T)(const(T)[] r) {
    size_t n = 0;
    foreach (v; r) {
      if (pred(v)) n = n + 1;
    }
    return n;
  }
}

// Phobos std.algorithm.searching: any, all, count
unittest {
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
}

void reverse(T)(T[] r) {
  size_t i = 0;
  size_t j = r.length;
  while (i + 1 < j) {
    j = j - 1;
    swap(r[i], r[j]);
    i = i + 1;
  }
}

// Phobos std.algorithm.mutation: reverse
unittest {
  int[5] arr;
  arr[0] = 1; arr[1] = 2; arr[2] = 3; arr[3] = 4; arr[4] = 5;
  reverse(arr[]);
  int[5] expected;
  expected[0] = 5; expected[1] = 4; expected[2] = 3; expected[3] = 2; expected[4] = 1;
  assert(equal(arr[], expected[]));
  int[4] even;
  even[0] = 10; even[1] = 20; even[2] = 30; even[3] = 40;
  reverse(even[]);
  int[4] expectedEven;
  expectedEven[0] = 40; expectedEven[1] = 30; expectedEven[2] = 20; expectedEven[3] = 10;
  assert(equal(even[], expectedEven[]));
}

void _insertionSort(T)(T[] r) {
  foreach (i; 1 .. r.length) {
    T key = r[i];
    size_t j = i;
    while (j > 0 && r[j - 1] > key) {
      r[j] = r[j - 1];
      j = j - 1;
    }
    r[j] = key;
  }
}

void _siftDown(T)(T[] r, size_t root, size_t end) {
  for (;;) {
    size_t child = root * 2 + 1;
    if (child >= end) return;
    if (child + 1 < end && r[child] < r[child + 1]) {
      child = child + 1;
    }
    if (!(r[root] < r[child])) return;
    swap(r[root], r[child]);
    root = child;
  }
}

void _heapSort(T)(T[] r) {
  if (r.length < 2) return;
  size_t i = r.length / 2;
  while (i > 0) {
    i = i - 1;
    _siftDown(r, i, r.length);
  }
  size_t end = r.length;
  while (end > 1) {
    end = end - 1;
    swap(r[0], r[end]);
    _siftDown(r, 0, end);
  }
}

void _introSort(T)(T[] r, size_t maxDepth) {
  while (r.length > 16) {
    if (maxDepth == 0) {
      _heapSort(r);
      return;
    }
    maxDepth = maxDepth - 1;

    // Median-of-three pivot selection placed at r[$ - 1]
    size_t mid = r.length / 2;
    size_t last = r.length - 1;
    if (r[mid] < r[0]) swap(r[0], r[mid]);
    if (r[last] < r[0]) swap(r[0], r[last]);
    if (r[mid] < r[last]) swap(r[mid], r[last]);
    T pivot = r[last];

    size_t i = 0;
    size_t j = last;
    for (;;) {
      while (i < last && r[i] < pivot) i = i + 1;
      while (j > 0 && pivot < r[j - 1]) j = j - 1;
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
      _introSort(r[0 .. leftLen], maxDepth);
      r = r[rightStart .. $];
    } else {
      _introSort(r[rightStart .. $], maxDepth);
      r = r[0 .. leftLen];
    }
  }
  _insertionSort(r);
}

void sort(T)(T[] r) {
  if (r.length < 2) return;
  size_t maxDepth = 0;
  size_t n = r.length;
  while (n > 1) {
    n = n >> 1;
    maxDepth = maxDepth + 2;
  }
  _introSort(r, maxDepth);
}

// Phobos std.algorithm.sorting: sort (introsort: median-of-3 quicksort + heapsort + insertion cutoff)
unittest {
  int[6] arr;
  arr[0] = 5; arr[1] = 2; arr[2] = 8; arr[3] = 1; arr[4] = 9; arr[5] = 3;
  sort(arr[]);
  int[6] expected;
  expected[0] = 1; expected[1] = 2; expected[2] = 3; expected[3] = 5; expected[4] = 8; expected[5] = 9;
  assert(equal(arr[], expected[]));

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
  _heapSort(hs[]);
  foreach (i; 0 .. 20) {
    assert(hs[i] == cast(int) i);
  }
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

// --- Lazy range iteration (std.algorithm.iteration) ---

struct MapResult(alias fun, R) {
  R _src;

  this(R src) { _src = src; }

  bool empty() const { return _src.empty(); }
  auto front() { return fun(_src.front()); }
  void popFront() { _src.popFront(); }
}

template map(alias fun) {
  MapResult!(fun, R) map(R)(R r) {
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
}

template filter(alias pred) {
  FilterResult!(pred, R) filter(R)(R r) {
    return FilterResult!(pred, R)(r);
  }
}

template fold(alias fun) {
  S fold(R, S)(R r, S seed) {
    S acc = seed;
    while (!r.empty()) {
      acc = fun(acc, r.front());
      r.popFront();
    }
    return acc;
  }
}

auto sum(R)(R r) {
  typeof(r.front()) acc = 0;
  while (!r.empty()) {
    acc = acc + r.front();
    r.popFront();
  }
  return acc;
}

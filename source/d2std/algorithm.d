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
  for (size_t i = 0; i < a.length; i = i + 1) {
    if (a[i] != b[i]) return false;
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
  for (size_t i = 0; i < needle.length; i = i + 1) {
    if (haystack[i] != needle[i]) return false;
  }
  return true;
}

bool endsWith(T)(const(T)[] haystack, const(T)[] needle) {
  if (needle.length > haystack.length) return false;
  size_t off = haystack.length - needle.length;
  for (size_t i = 0; i < needle.length; i = i + 1) {
    if (haystack[off + i] != needle[i]) return false;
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
  for (size_t i = 0; i < haystack.length; i = i + 1) {
    if (haystack[i] == needle) return cast(long) i;
  }
  return -1;
}

bool canFind(T)(const(T)[] haystack, T needle) {
  return countUntil(haystack, needle) >= 0;
}

T[] find(T)(T[] haystack, T needle) {
  for (size_t i = 0; i < haystack.length; i = i + 1) {
    if (haystack[i] == needle) return haystack[i .. haystack.length];
  }
  return haystack[haystack.length .. haystack.length];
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
    for (size_t i = 0; i < r.length; i = i + 1) {
      if (pred(r[i])) return true;
    }
    return false;
  }
}

template all(alias pred) {
  bool all(T)(const(T)[] r) {
    for (size_t i = 0; i < r.length; i = i + 1) {
      if (!pred(r[i])) return false;
    }
    return true;
  }
}

template count(alias pred) {
  size_t count(T)(const(T)[] r) {
    size_t n = 0;
    for (size_t i = 0; i < r.length; i = i + 1) {
      if (pred(r[i])) n = n + 1;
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

void sort(T)(T[] r) {
  for (size_t i = 1; i < r.length; i = i + 1) {
    T key = r[i];
    size_t j = i;
    while (j > 0 && r[j - 1] > key) {
      r[j] = r[j - 1];
      j = j - 1;
    }
    r[j] = key;
  }
}

// Phobos std.algorithm.sorting: sort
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
}

// Phase 9.5: Range-based foreach and foreach_reverse integration tests (LDC -betterC parity)

struct Counter {
  int cur;
  int end;

  this(int start, int stop) {
    this.cur = start;
    this.end = stop;
  }

  bool empty() {
    return cur >= end;
  }

  int front() {
    return cur;
  }

  void popFront() {
    cur = cur + 1;
  }
}

struct BidirCounter {
  int lo;
  int hi;

  this(int a, int b) {
    this.lo = a;
    this.hi = b;
  }

  bool empty() {
    return lo >= hi;
  }

  int front() {
    return lo;
  }

  void popFront() {
    lo = lo + 1;
  }

  int back() {
    return hi - 1;
  }

  void popBack() {
    hi = hi - 1;
  }
}

struct IntArrayRange {
  int* ptr;
  int len;

  bool empty() {
    return len <= 0;
  }

  ref int front() {
    return ptr[0];
  }

  void popFront() {
    ptr = ptr + 1;
    len = len - 1;
  }

  ref int back() {
    return ptr[len - 1];
  }

  void popBack() {
    len = len - 1;
  }
}

struct Point {
  int x;
  int y;
}

struct PointRange {
  Point* ptr;
  int len;

  bool empty() {
    return len <= 0;
  }

  ref Point front() {
    return ptr[0];
  }

  void popFront() {
    ptr = ptr + 1;
    len = len - 1;
  }
}

ref int get_at(int* p, int idx) {
  return p[idx];
}

int test_input_range() {
  Counter c = Counter(1, 6);
  int sum = 0;
  foreach (x; c) {
    sum = sum + x;
  }
  // 1 + 2 + 3 + 4 + 5 = 15
  assert(sum == 15);
  // Range was copied on entry; original c must be unmodified
  assert(c.cur == 1);
  assert(c.end == 6);

  // Empty range executes 0 iterations
  Counter empty_c = Counter(5, 5);
  int count = 0;
  foreach (e; empty_c) {
    count = count + 1;
  }
  assert(count == 0);

  // Inline constructed range
  int inline_sum = 0;
  foreach (v; Counter(10, 14)) {
    inline_sum = inline_sum + v;
  }
  assert(inline_sum == 46); // 10 + 11 + 12 + 13
  return 0;
}

int test_bidir_range() {
  BidirCounter bc = BidirCounter(1, 5);
  int[4] fwd;
  int fi = 0;
  foreach (x; bc) {
    fwd[fi] = x;
    fi = fi + 1;
  }
  assert(fi == 4);
  assert(fwd[0] == 1 && fwd[1] == 2 && fwd[2] == 3 && fwd[3] == 4);

  int[4] rev;
  int ri = 0;
  foreach_reverse (y; bc) {
    rev[ri] = y;
    ri = ri + 1;
  }
  assert(ri == 4);
  assert(rev[0] == 4 && rev[1] == 3 && rev[2] == 2 && rev[3] == 1);
  // Original bc unchanged
  assert(bc.lo == 1 && bc.hi == 5);
  return 0;
}

int test_ref_front_and_back() {
  int[4] arr;
  arr[0] = 10;
  arr[1] = 20;
  arr[2] = 30;
  arr[3] = 40;

  // Standalone ref return as lvalue
  get_at(&arr[0], 2) = 35;
  assert(arr[2] == 35);
  arr[2] = 30;

  IntArrayRange r;
  r.ptr = &arr[0];
  r.len = 4;

  // By-value foreach does NOT mutate backing array
  int sum = 0;
  foreach (v; r) {
    v = v + 100;
    sum = sum + v;
  }
  assert(sum == 500);
  assert(arr[0] == 10 && arr[1] == 20 && arr[2] == 30 && arr[3] == 40);

  // By-ref foreach DOES mutate backing array
  foreach (ref rx; r) {
    rx = rx * 2;
  }
  assert(arr[0] == 20 && arr[1] == 40 && arr[2] == 60 && arr[3] == 80);

  // foreach_reverse by ref mutates in reverse order
  int step = 1;
  foreach_reverse (ref ry; r) {
    ry = ry + step;
    step = step + 1;
  }
  // arr[3] += 1 -> 81, arr[2] += 2 -> 62, arr[1] += 3 -> 43, arr[0] += 4 -> 24
  assert(arr[3] == 81 && arr[2] == 62 && arr[1] == 43 && arr[0] == 24);
  return 0;
}

int test_ref_with_value_front() {
  Counter c = Counter(1, 4);
  int s = 0;
  foreach (ref x; c) {
    x = x + 10;
    s = s + x;
  }
  // 11 + 12 + 13 = 36
  assert(s == 36);
  assert(c.cur == 1);
  return 0;
}

int test_struct_ref_front() {
  Point[2] pts;
  pts[0].x = 1;
  pts[0].y = 2;
  pts[1].x = 3;
  pts[1].y = 4;

  PointRange pr;
  pr.ptr = &pts[0];
  pr.len = 2;

  // Value copy of struct element
  int sum_x = 0;
  foreach (p; pr) {
    p.x = p.x + 100;
    sum_x = sum_x + p.x;
  }
  assert(sum_x == 204);
  assert(pts[0].x == 1 && pts[1].x == 3);

  // Ref mutation of struct element
  foreach (ref rp; pr) {
    rp.x = rp.x * 10;
    rp.y = rp.y + 5;
  }
  assert(pts[0].x == 10 && pts[0].y == 7);
  assert(pts[1].x == 30 && pts[1].y == 9);
  return 0;
}

int test_break_continue_and_nested() {
  // continue must still invoke popFront(), break exits immediately
  Counter c = Counter(0, 10);
  int sum = 0;
  foreach (x; c) {
    if (x % 2 == 0) {
      continue;
    }
    if (x > 6) {
      break;
    }
    sum = sum + x;
  }
  // 1 + 3 + 5 = 9
  assert(sum == 9);

  // continue and break in foreach_reverse
  BidirCounter bc = BidirCounter(0, 10);
  int rsum = 0;
  foreach_reverse (y; bc) {
    if (y % 2 != 0) {
      continue;
    }
    if (y < 4) {
      break;
    }
    rsum = rsum + y;
  }
  // 8 + 6 + 4 = 18
  assert(rsum == 18);

  // Nested range foreach
  int prod_sum = 0;
  foreach (a; Counter(1, 4)) {
    foreach (b; Counter(10, 13)) {
      prod_sum = prod_sum + a * b;
    }
  }
  // (1 + 2 + 3) * (10 + 11 + 12) = 6 * 33 = 198
  assert(prod_sum == 198);
  return 0;
}

extern (C) int main() {
  test_input_range();
  test_bidir_range();
  test_ref_front_and_back();
  test_ref_with_value_front();
  test_struct_ref_front();
  test_break_continue_and_nested();
  return 0;
}

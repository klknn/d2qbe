extern(C) void* memset(void* s, int c, size_t n);

struct Point {
  int x;
  int y;
}

struct Rect {
  Point p1;
  Point p2;
}

struct Padded {
  byte tag;
  int count;
  double score;
}

struct WithSliceAndArr {
  const(char)[] name;
  int[3] nums;
}

struct CustomEq {
  int id;
  int ignored;
  bool opEquals(const CustomEq rhs) const {
    return id == rhs.id;
  }
}

struct OuterCustom {
  int tag;
  CustomEq inner;
}

Point make_pt(int x, int y) {
  Point p;
  p.x = x;
  p.y = y;
  return p;
}

extern (C) int main() {
  Point p;
  p.x = 10;
  p.y = 20;
  assert(p.x == 10);
  assert(p.y == 20);
  assert(Point.sizeof == 8);

  Point* ptr = &p;
  assert(ptr.x == 10);
  ptr.y = 30;
  assert(p.y == 30);

  Rect r;
  r.p1.x = 100;
  r.p2.y = 200;
  assert(r.p1.x == 100);
  assert(r.p2.y == 200);
  assert(Rect.sizeof == 16);

  Point p2;
  p2 = p;
  assert(p2.x == 10);
  assert(p2.y == 30);

  // Memberwise struct == and != (lvalues & rvalue returns)
  assert(p == p2);
  assert(!(p != p2));
  assert(make_pt(1, 2) == make_pt(1, 2));
  assert(make_pt(1, 2) != make_pt(1, 3));

  // Padding bytes must NOT affect equality, and IEEE 754 float semantics apply
  Padded a;
  Padded b;
  memset(&a, 17, Padded.sizeof);
  memset(&b, 34, Padded.sizeof);
  a.tag = 5; a.count = 42; a.score = 0.0;
  b.tag = 5; b.count = 42; b.score = -0.0;
  assert(a == b);
  double zero = 0.0;
  a.score = zero / zero; // NaN
  b.score = zero / zero; // NaN
  assert(a != b);
  assert(!(a == b));

  // Slice (content equality, different addresses) + static array field equality
  char[3] buf;
  buf[0] = 'a'; buf[1] = 'b'; buf[2] = 'c';
  WithSliceAndArr s1;
  s1.name = "abc";
  s1.nums[0] = 1; s1.nums[1] = 2; s1.nums[2] = 3;
  WithSliceAndArr s2;
  s2.name = buf[0 .. 3];
  s2.nums[0] = 1; s2.nums[1] = 2; s2.nums[2] = 3;
  assert(s1 == s2);
  s2.nums[2] = 99;
  assert(s1 != s2);

  // Nested struct with custom opEquals must invoke custom opEquals
  OuterCustom oc1;
  oc1.tag = 7; oc1.inner.id = 10; oc1.inner.ignored = 1;
  OuterCustom oc2;
  oc2.tag = 7; oc2.inner.id = 10; oc2.inner.ignored = 999;
  assert(oc1 == oc2);
  oc2.inner.id = 11;
  assert(oc1 != oc2);

  return 0;
}

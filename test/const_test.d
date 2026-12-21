struct Counter {
  int val;
  this(int v) { val = v; }
  int get() const { return val; }
  int getImm() immutable { return val; }
  ref inout(int) peek() inout { return val; }
  void inc() { val = val + 1; }
}

inout(int)* id_ptr(inout(int)* p) {
  return p;
}

int read_const_counter(const(Counter)* c) {
  return c.get() + c.peek();
}

int main() {
  // Type-inferred const / const auto / explicit const
  const x = 40;
  const auto y = 2;
  const int z = x + y;
  assert(z == 42);

  // Mutable pointer to const(int): pointer can advance, pointee is immutable
  int[2] nums;
  nums[0] = 10;
  nums[1] = 20;
  const(int)* p = &nums[0];
  assert(*p == 10);
  p = p + 1;
  assert(*p == 20);

  // Mutable slice of const(char): re-slicing is allowed, element write is rejected
  const(char)[] s = "hello";
  s = s[1 .. $];
  assert(s == "ello");

  // const struct, const method, and inout method calls
  Counter c;
  c.val = 7;
  c.inc();
  assert(read_const_counter(&c) == 16);
  c.peek() = 20;
  assert(c.get() == 20);
  int* mp = id_ptr(&nums[0]);
  *mp = 99;
  assert(nums[0] == 99);
  const(int)* cp = id_ptr(p);
  assert(*cp == 20);

  // Compile-time const & inout immutability checks via __traits(compiles, ...)
  static assert(!__traits(compiles, { const int a = 1; a = 2; }));
  static assert(!__traits(compiles, { const int a = 1; a += 1; }));
  static assert(!__traits(compiles, { const int a = 1; a++; }));
  static assert(!__traits(compiles, { const int a = 1; ++a; }));
  static assert(!__traits(compiles, { const(int)* q; *q = 5; }));
  static assert(!__traits(compiles, { const(int)[] sl; sl[0] = 5; }));
  static assert(!__traits(compiles, { const Counter cc; cc.val = 1; }));
  static assert(!__traits(compiles, { const Counter cc; cc.inc(); }));
  static assert(!__traits(compiles, { const Counter cc; cc.peek() = 1; }));
  static assert(!__traits(compiles, { const(int)* q; *id_ptr(q) = 5; }));
  static assert(__traits(compiles, { const Counter cc; int v = cc.get(); }));
  static assert(__traits(compiles, { const Counter cc; int v = cc.peek(); }));
  // immutable declarations, methods, and qualifier conversion rules
  immutable ix = 100;
  immutable auto iy = 23;
  immutable int iz = ix + iy;
  assert(iz == 123);
  immutable(int)* ip = &iz;
  const(int)* cp_from_imm = ip;
  assert(*cp_from_imm == 123);
  immutable(int)* ip2 = id_ptr(ip);
  assert(*ip2 == 123);

  immutable Counter ic = Counter(55);
  assert(ic.get() == 55);
  assert(ic.getImm() == 55);
  assert(ic.peek() == 55);

  static assert(!__traits(compiles, { immutable int a = 1; a = 2; }));
  static assert(!__traits(compiles, { immutable int a = 1; a++; }));
  static assert(!__traits(compiles, { int m = 1; immutable(int)* bad = &m; }));
  static assert(!__traits(compiles, { const(int)* cptr; immutable(int)* bad = cptr; }));
  static assert(!__traits(compiles, { immutable(int)* iptr; int* bad = iptr; }));
  static assert(!__traits(compiles, { Counter mc; int v = mc.getImm(); }));
  static assert(!__traits(compiles, { const Counter cc; int v = cc.getImm(); }));
  static assert(__traits(compiles, { immutable Counter icc; int v = icc.getImm(); }));
  static assert(!__traits(compiles, { immutable Counter icc; icc.peek() = 1; }));
  return 0;
}

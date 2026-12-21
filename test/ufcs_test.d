// Phase 9.4: Uniform Function Call Syntax (UFCS) integration tests

int add(int a, int b) {
  return a + b;
}

int mul(int a, int b) {
  return a * b;
}

int inc(int x) {
  return x + 1;
}

int dbl(int x) {
  return x * 2;
}

void inc_ref(ref int x) {
  x = x + 1;
}

double to_double(int x) {
  return cast(double) x;
}

double add_d(double a, double b) {
  return a + b;
}

float add_f(float a, float b) {
  return a + b;
}

// Overloaded free functions
int over(int x) {
  return x + 10;
}

int over(int x, int y) {
  return x + y + 20;
}

double over(double x) {
  return x + 0.5;
}

// extern(C) free function
extern (C) int c_triple(int x) {
  return x * 3;
}

// Pointer UFCS
int deref_add(int* p, int v) {
  return *p + v;
}

// Struct with member function + free functions
struct Counter {
  int val;

  int get() {
    return val;
  }

  int add_val(int x) {
    return val + x;
  }
}

// Free function with same name as Counter.get (member must take precedence!)
int get(Counter c) {
  return c.val + 999;
}

// Free functions for Counter (no member function with these names -> UFCS)
int bonus(Counter c, int extra) {
  c.val = c.val + extra;
  return c.val;
}

void bump_ref(ref Counter c, int delta) {
  c.val = c.val + delta;
}

int ptr_val(Counter* p, int mult) {
  return p.val * mult;
}

// Slice UFCS
int slice_sum(int[] s) {
  int total = 0;
  int n = cast(int) s.length;
  for (int i = 0; i < n; i++) {
    total = total + s[i];
  }
  return total;
}

int slice_first(int[] s) {
  return s[0];
}

// Single-level multi-param function templates for UFCS + partial IFTI
T cast_to(T, S)(S v) {
  return cast(T) v;
}

T scale_to(T, S)(S v, T factor) {
  return cast(T) v * factor;
}

T id_val(T)(T v) {
  return v;
}

extern (C) int main() {
  // 1. Basic scalar UFCS
  int x = 10;
  assert(x.add(2) == 12);
  assert(5.add(2) == 7);
  assert((x + 3).dbl() == 26);

  // 2. Chained UFCS
  assert(x.inc().dbl() == 22);
  assert(x.add(2).mul(3).add(1) == 37);
  assert(3.inc().dbl().add(4) == 12);

  // 3. Optional-parens UFCS
  assert(x.dbl == 20);
  assert(x.inc.dbl == 22);

  // 4. Floating point UFCS and literals
  double d = 1.5;
  assert(d.add_d(2.5) == 4.0);
  assert(1.5.add_d(2.5) == 4.0);
  float f = 1.5f;
  assert(f.add_f(2.5f) == 4.0f);

  // 5. Type inference (auto) with UFCS
  auto r1 = x.inc().dbl();
  assert(r1 == 22);
  auto d1 = x.to_double().add_d(0.5);
  assert(d1 == 10.5);

  // 6. ref parameter UFCS
  int y = 7;
  y.inc_ref();
  assert(y == 8);

  // 7. Overloaded UFCS functions
  assert(x.over() == 20);
  assert(x.over(5) == 35);
  assert(d.over() == 2.0);

  // 8. extern(C) UFCS
  assert(x.c_triple() == 30);

  // 9. Pointer UFCS
  int* px = &x;
  assert(px.deref_add(5) == 15);
  assert((&x).deref_add(7) == 17);

  // 10. Struct member precedence vs UFCS fallback
  Counter c;
  c.val = 40;
  assert(c.get() == 40);          // Member function MUST win over free get(Counter)
  assert(c.add_val(2) == 42);     // Member function
  assert(c.bonus(5) == 45);       // UFCS by value (does not mutate c)
  assert(c.val == 40);            // Confirm value semantics!
  c.bump_ref(7);                  // UFCS by ref (mutates c)
  assert(c.val == 47);

  Counter* pc = &c;
  assert(pc.get() == 47);         // Member function via pointer still wins!
  assert(pc.ptr_val(2) == 94);    // UFCS on struct pointer

  // 11. Slice UFCS + built-in property precedence (.length, .ptr, .sizeof, .init, .alignof)
  int[5] arr;
  arr[0] = 1;
  arr[1] = 2;
  arr[2] = 3;
  arr[3] = 4;
  arr[4] = 5;
  int[] sl = arr[1 .. 4];
  assert(sl.length == 3);
  assert(*sl.ptr == 2);
  assert(sl.slice_sum() == 9);
  assert(arr[0 .. 5].slice_sum() == 15);
  assert(sl.slice_first() == 2);
  assert(sl.slice_sum().dbl() == 18);

  // Built-in properties still work
  assert(x.sizeof == 4);
  assert(int.sizeof == 4);
  assert(int.init == 0);
  assert(int.alignof == 4);
  assert(Counter.sizeof == 4);

  // 12. Single-level multi-param function template UFCS (paren-less & with args)
  double dv = 3.9;
  assert(dv.cast_to!int == 3);
  assert(3.9.cast_to!int == 3);
  assert(dv.cast_to!int() == 3);
  assert(dv.scale_to!int(10) == 30);
  assert(x.id_val!int == 10);

  return 0;
}

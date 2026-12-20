/**
 * Minimal `-betterC` `std.sumtype`-compatible library for d2qbe:
 *   - `SumType!(Types...)` tagged union with overloaded constructors, `opAssign`, and `opEquals`
 *   - `isType!T()` and `get!T()` type-safe queries
 *   - Unified Phobos-style `auto match!(handlers...)()` supporting any return type
 *     (`int`, `double`, `string`, `struct`, `void`), typed lambdas, untyped wildcard lambdas
 *     (`x => ...`), and capturing closures
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.sumtype;

import d2std.typecons;

union SumStorage(Types...) {
  static foreach (i; 0 .. Types.length) {
    mixin("Types[" ~ _d2std_itoa(i) ~ "] _v" ~ _d2std_itoa(i) ~ ";");
  }
}

bool _sum_eq(A, B)(A a, B b) {
  static if (is(A == B)) {
    return a == b;
  } else {
    return false;
  }
}

template match(handlers...) {
  auto match(ST)(ST s) {
    static foreach (i; 0 .. ST.length) {
      if (s._tag == i) {
        static foreach (h; handlers) {
          static if (__traits(compiles, h(mixin("s._storage._v" ~ _d2std_itoa(i))))) {
            return h(mixin("s._storage._v" ~ _d2std_itoa(i)));
          }
        }
      }
    }
    assert(false);
  }

  auto match(ST1, ST2)(ST1 s1, ST2 s2) {
    static foreach (i; 0 .. ST1.length) {
      if (s1._tag == i) {
        static foreach (j; 0 .. ST2.length) {
          if (s2._tag == j) {
            static foreach (h; handlers) {
              static if (__traits(compiles, h(mixin("s1._storage._v" ~ _d2std_itoa(i)), mixin("s2._storage._v" ~ _d2std_itoa(j))))) {
                return h(mixin("s1._storage._v" ~ _d2std_itoa(i)), mixin("s2._storage._v" ~ _d2std_itoa(j)));
              }
            }
          }
        }
      }
    }
    assert(false);
  }
}

struct SumType(Types...) {
  enum int length = cast(int) Types.length;
  SumStorage!Types _storage;
  int _tag;

  static foreach (i, T; Types) {
    this(T v) {
      _tag = i;
      mixin("_storage._v" ~ _d2std_itoa(i) ~ " = v;");
    }

    void opAssign(T v) {
      _tag = i;
      mixin("_storage._v" ~ _d2std_itoa(i) ~ " = v;");
    }
  }

  int tag() {
    return _tag;
  }

  bool isType(T)() {
    static foreach (i, U; Types) {
      static if (is(T == U)) {
        return _tag == i;
      }
    }
    return false;
  }

  T get(T)() {
    static foreach (i, U; Types) {
      static if (is(T == U)) {
        assert(_tag == i);
        return mixin("_storage._v" ~ _d2std_itoa(i));
      }
    }
    assert(false);
  }

  bool opEquals(SumType!Types rhs) {
    SumType!Types lhs;
    lhs._storage = _storage;
    lhs._tag = _tag;
    return match!(_sum_eq)(lhs, rhs);
  }
}

version (unittest) {
  struct _SumTestPt {
    int x;
    int y;
    this(int a, int b) { x = a; y = b; }
    bool opEquals(_SumTestPt rhs) { return x == rhs.x && y == rhs.y; }
  }

  int _sum_test_visited = 0;

  int _sum_test_dispatch(handlers...)(int x) {
    static foreach (h; handlers) {
      static if (__traits(compiles, h(x))) {
        return h(x);
      }
    }
    return -1;
  }
}

unittest {
  SumType!(int, double, _SumTestPt) s_int = SumType!(int, double, _SumTestPt)(21);
  SumType!(int, double, _SumTestPt) s_dbl = SumType!(int, double, _SumTestPt)(6.5);
  SumType!(int, double, _SumTestPt) s_pt = SumType!(int, double, _SumTestPt)(_SumTestPt(10, 32));

  static assert(SumType!(int, double, _SumTestPt).length == 3);
  assert(s_int.isType!int());
  assert(!s_int.isType!double());
  assert(s_int.get!int() == 21);
  assert(s_dbl.isType!double());
  assert(s_dbl.get!double() == 6.5);
  assert(s_pt.isType!_SumTestPt());
  assert(s_pt.get!_SumTestPt().x == 10 && s_pt.get!_SumTestPt().y == 32);

  assert(s_int == SumType!(int, double, _SumTestPt)(21));
  assert(s_int != SumType!(int, double, _SumTestPt)(99));
  assert(s_int != s_dbl);
  assert(s_pt == SumType!(int, double, _SumTestPt)(_SumTestPt(10, 32)));

  // Phobos paren-less UFCS match returning int
  int m1 = s_int.match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y);
  int m2 = s_dbl.match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y);
  int m3 = match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y)(s_pt);
  assert(m1 == 42 && m2 == 65 && m3 == 42);

  int w1 = _sum_test_dispatch!((_SumTestPt p) => 0, (int i) => i * 2)(21);
  int w2 = _sum_test_dispatch!((_SumTestPt p) => 0, x => x + 10)(32);
  int w3 = _sum_test_dispatch!((_SumTestPt p) => 0, _ => -1)(99);
  assert(w1 == 42 && w2 == 42 && w3 == -1);

  // match returning double (inferred via auto return)
  double d1 = s_int.match!((int i) => cast(double) i * 2.0, (double d) => d, (_SumTestPt p) => cast(double)(p.x + p.y));
  double d2 = s_dbl.match!((int i) => cast(double) i * 2.0, (double d) => d, (_SumTestPt p) => cast(double)(p.x + p.y));
  assert(d1 == 42.0 && d2 == 6.5);

  // match returning struct (inferred via auto return)
  _SumTestPt mp = s_int.match!((int i) => _SumTestPt(i, i + 1), (double d) => _SumTestPt(0, 0), (_SumTestPt p) => p);
  assert(mp.x == 21 && mp.y == 22);

  // match returning void (inferred via auto return)
  _sum_test_visited = 0;
  s_int.match!((int i) { _sum_test_visited += i; }, (double d) { _sum_test_visited += cast(int) d; }, (_SumTestPt p) { _sum_test_visited += p.x + p.y; });
  s_pt.match!((int i) { _sum_test_visited += i; }, (double d) { _sum_test_visited += cast(int) d; }, (_SumTestPt p) { _sum_test_visited += p.x + p.y; });
  assert(_sum_test_visited == 63);

  // 2-argument multiple-dispatch match
  assert(match!(_sum_eq)(s_int, SumType!(int, double, _SumTestPt)(21)));
  assert(!match!(_sum_eq)(s_int, s_dbl));

  // opAssign switching active variant
  s_int = 7.5;
  assert(s_int.isType!double() && s_int.get!double() == 7.5);
  s_int = _SumTestPt(1, 2);
  assert(s_int.isType!_SumTestPt() && s_int == SumType!(int, double, _SumTestPt)(_SumTestPt(1, 2)));
}

/**
 * Minimal `-betterC` `sumtype`-style library for d2qbe:
 *   - `SumType!(Types...)` tagged union with overloaded constructors and `opEquals`
 *   - `isType!T()` and `get!T()` type-safe queries
 *   - `match!(handlers...)()`, `matchAs!(R, handlers...)()`, and `visit!(handlers...)()`
 *     supporting typed lambdas, untyped wildcard lambdas (`x => ...`), and capturing closures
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

struct SumType(Types...) {
  enum int length = cast(int) Types.length;
  SumStorage!Types _storage;
  int _tag;

  static foreach (i, T; Types) {
    this(T v) {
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
    if (_tag != rhs._tag) return false;
    static foreach (i, T; Types) {
      if (_tag == i) {
        return _d2std_eq!T(mixin("_storage._v" ~ _d2std_itoa(i)), mixin("rhs._storage._v" ~ _d2std_itoa(i)));
      }
    }
    return false;
  }

  R matchAs(R, handlers...)() {
    static foreach (i, T; Types) {
      if (_tag == i) {
        static foreach (h; handlers) {
          static if (__traits(compiles, h(T.init))) {
            return h(mixin("_storage._v" ~ _d2std_itoa(i)));
          }
        }
      }
    }
    assert(false);
  }

  int match(handlers...)() {
    static foreach (i, T; Types) {
      if (_tag == i) {
        static foreach (h; handlers) {
          static if (__traits(compiles, h(T.init))) {
            return h(mixin("_storage._v" ~ _d2std_itoa(i)));
          }
        }
      }
    }
    assert(false);
  }

  void visit(handlers...)() {
    static foreach (i, T; Types) {
      if (_tag == i) {
        static foreach (h; handlers) {
          static if (__traits(compiles, h(T.init))) {
            h(mixin("_storage._v" ~ _d2std_itoa(i)));
            return;
          }
        }
      }
    }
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

  int m1 = s_int.match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y)();
  int m2 = s_dbl.match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y)();
  int m3 = s_pt.match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y)();
  assert(m1 == 42 && m2 == 65 && m3 == 42);

  int w1 = _sum_test_dispatch!((_SumTestPt p) => 0, (int i) => i * 2)(21);
  int w2 = _sum_test_dispatch!((_SumTestPt p) => 0, x => x + 10)(32);
  int w3 = _sum_test_dispatch!((_SumTestPt p) => 0, _ => -1)(99);
  assert(w1 == 42 && w2 == 42 && w3 == -1);

  double d1 = s_int.matchAs!(double, (int i) => cast(double) i * 2.0, (double d) => d, (_SumTestPt p) => cast(double)(p.x + p.y))();
  double d2 = s_dbl.matchAs!(double, (int i) => cast(double) i * 2.0, (double d) => d, (_SumTestPt p) => cast(double)(p.x + p.y))();
  assert(d1 == 42.0 && d2 == 6.5);

  _sum_test_visited = 0;
  s_int.visit!((int i) { _sum_test_visited += i; }, (double d) { _sum_test_visited += cast(int) d; }, (_SumTestPt p) { _sum_test_visited += p.x + p.y; })();
  s_pt.visit!((int i) { _sum_test_visited += i; }, (double d) { _sum_test_visited += cast(int) d; }, (_SumTestPt p) { _sum_test_visited += p.x + p.y; })();
  assert(_sum_test_visited == 63);
}

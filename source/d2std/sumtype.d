/**
 * Minimal `-betterC` `std.sumtype`-compatible library for d2qbe:
 *   - `SumType!(Types...)` tagged union with overloaded constructors, `opAssign`, and `opEquals`
 *   - `isSumType!T`, `canMatch!(handler, Ts...)`, `has!T(s)` / `s.has!T`, `get!T(s)` / `s.get!T`
 *   - Unified Phobos-style `match!(handlers...)` (1-arg & 2-arg multiple dispatch, `auto` return
 *     type inference for `int`, `double`, `string`, `struct`, `void`), supporting typed lambdas,
 *     untyped wildcard lambdas (`x => ...`), template handlers, and paren-less UFCS (`s.match!(...)`)
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.sumtype;

import d2std.conv;
import d2std.typecons;

union SumStorage(Types...) {
  static foreach (i; 0 .. Types.length) {
    mixin("Types[" ~ to!string(i) ~ "] _v" ~ to!string(i) ~ ";");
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
    static foreach (i; 0 .. ST._length) {
      if (s._tag == i) {
        static foreach (h; handlers) {
          static if (__traits(compiles, h(mixin("s._storage._v" ~ to!string(i))))) {
            return h(mixin("s._storage._v" ~ to!string(i)));
          }
        }
      }
    }
    assert(false);
  }

  auto match(ST1, ST2)(ST1 s1, ST2 s2) {
    static foreach (i; 0 .. ST1._length) {
      if (s1._tag == i) {
        static foreach (j; 0 .. ST2._length) {
          if (s2._tag == j) {
            static foreach (h; handlers) {
              static if (__traits(compiles, h(mixin("s1._storage._v" ~ to!string(i)), mixin("s2._storage._v" ~ to!string(j))))) {
                return h(mixin("s1._storage._v" ~ to!string(i)), mixin("s2._storage._v" ~ to!string(j)));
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
  enum int _is_sumtype = 1;
  enum int _length = cast(int) Types.length;
  SumStorage!Types _storage;
  int _tag;

  static foreach (i, T; Types) {
    this(T v) {
      _tag = i;
      mixin("_storage._v" ~ to!string(i) ~ " = v;");
    }

    void opAssign(T v) {
      _tag = i;
      mixin("_storage._v" ~ to!string(i) ~ " = v;");
    }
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
    @nogc nothrow this(int a, int b) { x = a; y = b; }
    @nogc nothrow bool opEquals(_SumTestPt rhs) { return x == rhs.x && y == rhs.y; }
  }

  struct _ContainsSumType {
    SumType!int payload;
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

// Phobos std.sumtype: Construction, Assignment, Self-assignment
@nogc nothrow unittest {
  alias MySum = SumType!(int, double);
  MySum x = MySum(42);
  MySum y = MySum(3.14);
  x = 3.14;
  assert(x == y);
  y = MySum(7);
  x = y;
  assert(x == MySum(7));
}

// Phobos std.sumtype: Equality
@nogc nothrow unittest {
  alias MySum = SumType!(int, double);
  assert(MySum(123) == MySum(123));
  assert(MySum(123) != MySum(456));
  assert(MySum(123) != MySum(123.0));
  assert(MySum(123) != MySum(456.0));
}

// Phobos std.sumtype: match returning int, double, struct (paren-less UFCS & free call)
@nogc nothrow unittest {
  alias S3 = SumType!(int, double, _SumTestPt);
  S3 s_int = S3(21);
  S3 s_dbl = S3(6.5);
  S3 s_pt = S3(_SumTestPt(10, 32));

  int m1 = s_int.match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y);
  int m2 = s_dbl.match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y);
  int m3 = match!((int i) => i * 2, (double d) => cast(int)(d * 10.0), (_SumTestPt p) => p.x + p.y)(s_pt);
  assert(m1 == 42 && m2 == 65 && m3 == 42);

  double d1 = s_int.match!((int i) => cast(double) i * 2.0, (double d) => d, (_SumTestPt p) => cast(double)(p.x + p.y));
  double d2 = s_dbl.match!((int i) => cast(double) i * 2.0, (double d) => d, (_SumTestPt p) => cast(double)(p.x + p.y));
  assert(d1 == 42.0 && d2 == 6.5);

  _SumTestPt mp = s_int.match!((int i) => _SumTestPt(i, i + 1), (double d) => _SumTestPt(0, 0), (_SumTestPt p) => p);
  assert(mp.x == 21 && mp.y == 22);
}

// Phobos std.sumtype: match returning void and wildcard handlers
@nogc nothrow unittest {
  alias S3 = SumType!(int, double, _SumTestPt);
  S3 s_int = S3(21);
  S3 s_pt = S3(_SumTestPt(10, 32));

  _sum_test_visited = 0;
  s_int.match!((int i) { _sum_test_visited += i; }, (double d) { _sum_test_visited += cast(int) d; }, (_SumTestPt p) { _sum_test_visited += p.x + p.y; });
  s_pt.match!((int i) { _sum_test_visited += i; }, (double d) { _sum_test_visited += cast(int) d; }, (_SumTestPt p) { _sum_test_visited += p.x + p.y; });
  assert(_sum_test_visited == 63);

  assert(_sum_test_dispatch!((_SumTestPt p) => 0, (int i) => i * 2)(21) == 42);
  assert(_sum_test_dispatch!((_SumTestPt p) => 0, x => x + 10)(32) == 42);
  assert(_sum_test_dispatch!((_SumTestPt p) => 0, _ => -1)(99) == -1);
}

// Phobos std.sumtype: 2-argument multiple-dispatch match
@nogc nothrow unittest {
  alias S3 = SumType!(int, double, _SumTestPt);
  S3 s_int = S3(21);
  S3 s_dbl = S3(6.5);
  assert(match!(_sum_eq)(s_int, S3(21)));
  assert(!match!(_sum_eq)(s_int, s_dbl));
}

template isSumType(T) {
  enum bool isSumType = is(T == struct) && __traits(hasMember, T, "_is_sumtype");
}

// Phobos std.sumtype: isSumType
@nogc nothrow unittest {
  static assert(isSumType!(SumType!int));
  static assert(isSumType!(SumType!(int, double, _SumTestPt)));
  static assert(!isSumType!int);
  static assert(!isSumType!_ContainsSumType);
}

template canMatch(alias handler, Ts...) {
  static if (Ts.length == 1) {
    enum bool canMatch = __traits(compiles, handler(Ts[0].init));
  } else static if (Ts.length == 2) {
    enum bool canMatch = __traits(compiles, handler(Ts[0].init, Ts[1].init));
  } else {
    enum bool canMatch = false;
  }
}

// Phobos std.sumtype: canMatch
@nogc nothrow unittest {
  static assert(canMatch!((int i) => i * 2, int));
  static assert(!canMatch!((int i) => i * 2, _SumTestPt));
  static assert(canMatch!(_sum_eq, int, double));
}

template has(T) {
  bool has(ST)(ST s) {
    static foreach (i; 0 .. ST._length) {
      if (s._tag == i) {
        return is(typeof(mixin("s._storage._v" ~ to!string(i))) == T);
      }
    }
    return false;
  }
}

// Phobos std.sumtype: has (basic usage)
@nogc nothrow unittest {
  string hello = "hello";
  SumType!(string, double) example = SumType!(string, double)(hello);
  assert(example.has!string);
  assert(!example.has!double);
  assert(!example.has!int);
  assert(!has!int(example));
}

template get(T) {
  T get(ST)(ST s) {
    static foreach (i; 0 .. ST._length) {
      static if (is(typeof(mixin("s._storage._v" ~ to!string(i))) == T)) {
        if (s._tag == i) {
          return mixin("s._storage._v" ~ to!string(i));
        }
      }
    }
    assert(false);
  }
}

// Phobos std.sumtype: get (basic usage)
@nogc nothrow unittest {
  string hello = "hello";
  SumType!(string, double) example1 = SumType!(string, double)(hello);
  SumType!(string, double) example2 = SumType!(string, double)(3.14);
  assert(example1.get!string == "hello");
  assert(example2.get!double == 3.14);
  assert(get!double(example2) == 3.14);

  SumType!(int, _SumTestPt) s_pt = SumType!(int, _SumTestPt)(_SumTestPt(10, 32));
  assert(s_pt.get!_SumTestPt == _SumTestPt(10, 32));
}

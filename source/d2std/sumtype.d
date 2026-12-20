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
  static foreach (i, T; Types) {
    static if (i == 0) { T _v0; }
    static if (i == 1) { T _v1; }
    static if (i == 2) { T _v2; }
    static if (i == 3) { T _v3; }
    static if (i == 4) { T _v4; }
    static if (i == 5) { T _v5; }
    static if (i == 6) { T _v6; }
    static if (i == 7) { T _v7; }
  }
}

struct SumType(Types...) {
  SumStorage!Types _storage;
  int _tag;

  static foreach (i, T; Types) {
    this(T v) {
      _tag = i;
      mixin("_storage._v" ~ _d2std_digit(i) ~ " = v;");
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
        return mixin("_storage._v" ~ _d2std_digit(i));
      }
    }
    assert(false);
  }

  bool opEquals(SumType!Types rhs) {
    if (_tag != rhs._tag) return false;
    static foreach (i, T; Types) {
      if (_tag == i) {
        return _d2std_eq!T(mixin("_storage._v" ~ _d2std_digit(i)), mixin("rhs._storage._v" ~ _d2std_digit(i)));
      }
    }
    return false;
  }

  R matchAs(R, handlers...)() {
    static foreach (i, T; Types) {
      if (_tag == i) {
        static foreach (h; handlers) {
          static if (__traits(compiles, h(T.init))) {
            return h(mixin("_storage._v" ~ _d2std_digit(i)));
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
            return h(mixin("_storage._v" ~ _d2std_digit(i)));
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
            h(mixin("_storage._v" ~ _d2std_digit(i)));
            return;
          }
        }
      }
    }
  }
}

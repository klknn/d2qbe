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

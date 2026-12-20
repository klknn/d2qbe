/**
 * Minimal `-betterC` `typecons`-style library for d2qbe:
 *   - `Tuple!(Types...)` with `_0`, `_1`, ... fields, variadic constructor, and `opEquals`
 *   - `tuple(args...)` factory using variadic IFTI
 *   - `Nullable!T` optional value wrapper
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.typecons;

string _d2std_digit(int i) {
  if (i == 0) return "0";
  if (i == 1) return "1";
  if (i == 2) return "2";
  if (i == 3) return "3";
  if (i == 4) return "4";
  if (i == 5) return "5";
  if (i == 6) return "6";
  return "7";
}

bool _d2std_eq(T)(T a, T b) {
  return a == b;
}

struct Tuple(Types...) {
  static foreach (i, T; Types) {
    static if (i == 0) { T _0; }
    static if (i == 1) { T _1; }
    static if (i == 2) { T _2; }
    static if (i == 3) { T _3; }
    static if (i == 4) { T _4; }
    static if (i == 5) { T _5; }
    static if (i == 6) { T _6; }
    static if (i == 7) { T _7; }
  }

  this(Types args) {
    static foreach (i; 0 .. Types.length) {
      mixin("_" ~ _d2std_digit(i) ~ " = args[" ~ _d2std_digit(i) ~ "];");
    }
  }

  int length() {
    return cast(int) Types.length;
  }

  bool opEquals(Tuple!Types rhs) {
    static foreach (i, T; Types) {
      if (!_d2std_eq!T(mixin("_" ~ _d2std_digit(i)), mixin("rhs._" ~ _d2std_digit(i)))) {
        return false;
      }
    }
    return true;
  }
}

Tuple!T tuple(T...)(T args) {
  return Tuple!T(args);
}

struct Nullable(T) {
  T _value;
  bool _isNull = true;

  this(T v) {
    _value = v;
    _isNull = false;
  }

  bool isNull() {
    return _isNull;
  }

  T get() {
    assert(!_isNull);
    return _value;
  }

  T get(T fallback) {
    return _isNull ? fallback : _value;
  }

  void nullify() {
    _isNull = true;
  }

  bool opEquals(Nullable!T rhs) {
    if (_isNull && rhs._isNull) return true;
    if (_isNull != rhs._isNull) return false;
    return _value == rhs._value;
  }
}

/**
 * Minimal `-betterC` `typecons`-style library for d2qbe:
 *   - `Tuple!(Types...)` with `_0`, `_1`, ... fields, variadic constructor, and `opEquals`
 *   - `tuple(args...)` factory using variadic IFTI
 *   - `Nullable!T` optional value wrapper
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.typecons;

string _d2std_itoa(int n) {
  if (n < 10) return "0123456789"[n .. n + 1];
  return _d2std_itoa(n / 10) ~ "0123456789"[n % 10 .. n % 10 + 1];
}

bool _d2std_eq(T)(T a, T b) {
  return a == b;
}

struct Tuple(Types...) {
  enum int length = cast(int) Types.length;

  static foreach (i; 0 .. Types.length) {
    mixin("Types[" ~ _d2std_itoa(i) ~ "] _" ~ _d2std_itoa(i) ~ ";");
  }

  this(Types args) {
    static foreach (i; 0 .. Types.length) {
      mixin("_" ~ _d2std_itoa(i) ~ " = args[" ~ _d2std_itoa(i) ~ "];");
    }
  }

  bool opEquals(Tuple!Types rhs) {
    static foreach (i, T; Types) {
      if (!_d2std_eq!T(mixin("_" ~ _d2std_itoa(i)), mixin("rhs._" ~ _d2std_itoa(i)))) {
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

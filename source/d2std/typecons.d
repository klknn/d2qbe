/**
 * Minimal `-betterC` `std.typecons`-compatible library for d2qbe:
 *   - `Tuple!(Types...)` with `_0`, `_1`, ... fields and variadic constructor
 *   - `tuple(args...)` factory using variadic IFTI
 *   - `Nullable!T` optional value wrapper and `nullable(v)` factory
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.typecons;

string _d2std_itoa(int n) {
  if (n < 10) return "0123456789"[n .. n + 1];
  return _d2std_itoa(n / 10) ~ "0123456789"[n % 10 .. n % 10 + 1];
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
}

Tuple!T tuple(T...)(T args) {
  return Tuple!T(args);
}

version (unittest) {
  struct _TupleTestPt {
    int x;
    int y;
    this(int a, int b) { x = a; y = b; }
    bool opEquals(_TupleTestPt rhs) { return x == rhs.x && y == rhs.y; }
  }
}

unittest {
  Tuple!(int, double) t1 = Tuple!(int, double)(10, 3.5);
  assert(t1._0 == 10);
  assert(t1._1 == 3.5);
  static assert(Tuple!(int, double).length == 2);
  assert(t1.length == 2);

  auto t2 = tuple(10, 3.5);
  assert(t1 == t2);
  auto t3 = tuple(20, 3.5);
  assert(t1 != t3);

  const(char)[] ok_str = "ok";
  auto t4 = tuple(42, _TupleTestPt(3, 4), ok_str);
  assert(t4._0 == 42);
  assert(t4._1.x == 3 && t4._1.y == 4);
  assert(t4._2 == "ok");
  assert(t4.length == 3);

  // 10-element Tuple proving zero hardcoding (_0 .. _9 generated via mixin + CTFE itoa)
  auto t10 = tuple(1, 2, 3, 4, 5, 6, 7, 8, 9, 10);
  assert(t10.length == 10);
  assert(t10._0 == 1 && t10._8 == 9 && t10._9 == 10);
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

  void opAssign(T v) {
    _value = v;
    _isNull = false;
  }

  bool opEquals(Nullable!T rhs) {
    if (_isNull && rhs._isNull) return true;
    if (_isNull != rhs._isNull) return false;
    return _value == rhs._value;
  }
}

Nullable!T nullable(T)(T v) {
  return Nullable!T(v);
}

unittest {
  Nullable!int n_empty;
  assert(n_empty.isNull());
  assert(n_empty.get(99) == 99);

  auto n_val = nullable(42);
  assert(!n_val.isNull());
  assert(n_val.get() == 42);
  assert(n_val.get(99) == 42);
  assert(n_val != n_empty);
  n_val.nullify();
  assert(n_val.isNull());
  assert(n_val == n_empty);
  n_val = 77;
  assert(!n_val.isNull() && n_val.get() == 77);
}

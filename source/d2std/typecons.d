/**
 * Minimal `-betterC` `std.typecons`-compatible library for d2qbe:
 *   - `Tuple!(Types...)` with Phobos `expand` + `alias expand this` (`t[0]`, `t.expand[0]`),
 *     `length`, variadic constructor, lexicographic `opCmp`, and `~` concatenation (`opBinary!"~"`)
 *   - `tuple(args...)` factory using variadic IFTI and `isTuple!T`
 *   - `Nullable!T` optional value wrapper and `nullable(v)` factory
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.typecons;

string _d2std_itoa(int n) {
  if (n < 10) return "0123456789"[n .. n + 1];
  return _d2std_itoa(n / 10) ~ "0123456789"[n % 10 .. n % 10 + 1];
}

template isTuple(T) {
  enum bool isTuple = is(T == struct) && __traits(hasMember, T, "_is_tuple");
}

struct Tuple(T...) {
  enum int _is_tuple = 1;
  alias Types = T;
  enum int length = cast(int) T.length;

  T expand;
  alias expand this;

  this(T args) {
    static foreach (i; 0 .. T.length) {
      expand[i] = args[i];
    }
  }

  int opCmp(R)(R rhs) {
    static foreach (i; 0 .. T.length) {
      if (expand[i] < rhs.expand[i]) return -1;
      if (expand[i] > rhs.expand[i]) return 1;
    }
    return 0;
  }

  auto opBinary(string op, R)(R rhs) if (op == "~" && isTuple!R) {
    Tuple!(T, R.Types) res;
    static foreach (i; 0 .. T.length) {
      res.expand[i] = expand[i];
    }
    static foreach (j; 0 .. R.length) {
      res.expand[T.length + j] = rhs.expand[j];
    }
    return res;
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
  assert(t1[0] == 10);
  assert(t1[1] == 3.5);
  assert(t1.expand[0] == 10 && t1.expand[1] == 3.5);
  static assert(isTuple!(Tuple!(int, double)));
  static assert(!isTuple!int);
  static assert(!isTuple!_TupleTestPt);
  static assert(Tuple!(int, double).length == 2);
  assert(t1.length == 2);

  auto t2 = tuple(10, 3.5);
  assert(t1 == t2);
  auto t3 = tuple(20, 3.5);
  assert(t1 != t3);
  assert(t1 < t3 && t3 > t1 && t1 <= t2 && t1 >= t2);
  assert(tuple(10, 2.5) < t1 && tuple(10, 4.5) > t1);

  // Mutation via Phobos t[i] indexing
  t2[0] = 99;
  assert(t2[0] == 99 && t2 != t1);

  // Phobos tuple concatenation `~`
  auto t_cat = tuple(1, 2.5) ~ tuple(3, 4);
  static assert(t_cat.length == 4);
  assert(t_cat[0] == 1 && t_cat[1] == 2.5 && t_cat[2] == 3 && t_cat[3] == 4);

  const(char)[] ok_str = "ok";
  auto t4 = tuple(42, _TupleTestPt(3, 4), ok_str);
  assert(t4[0] == 42);
  assert(t4[1].x == 3 && t4[1].y == 4);
  assert(t4[2] == "ok");
  assert(t4.length == 3);

  // 10-element Tuple proving zero hardcoding
  auto t10 = tuple(1, 2, 3, 4, 5, 6, 7, 8, 9, 10);
  assert(t10.length == 10);
  assert(t10[0] == 1 && t10[8] == 9 && t10[9] == 10);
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

import core.stdc.stdio;
import core.stdc.string;
import d2std.typecons;
import d2std.sumtype;

struct Point {
  int x;
  int y;
  this(int a, int b) { x = a; y = b; }
  bool opEquals(Point rhs) { return x == rhs.x && y == rhs.y; }
}

int g_visited = 0;

int dispatchHandlers(handlers...)(int x) {
  static foreach (h; handlers) {
    static if (__traits(compiles, h(x))) {
      return h(x);
    }
  }
  return -1;
}

extern (C) int main() {
  // 1. Tuple!(Types...) and tuple(...) with variadic IFTI + static `.length`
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
  auto t4 = tuple(42, Point(3, 4), ok_str);
  assert(t4._0 == 42);
  assert(t4._1.x == 3 && t4._1.y == 4);
  assert(t4._2 == "ok");
  assert(t4.length == 3);

  // 10-element Tuple proving zero hardcoding (fields _0 .. _9 generated via mixin + CTFE itoa)
  auto t10 = tuple(1, 2, 3, 4, 5, 6, 7, 8, 9, 10);
  assert(t10.length == 10);
  assert(t10._0 == 1 && t10._8 == 9 && t10._9 == 10);

  // 2. Nullable!T
  Nullable!int n_empty;
  assert(n_empty.isNull());
  assert(n_empty.get(99) == 99);

  Nullable!int n_val = Nullable!int(42);
  assert(!n_val.isNull());
  assert(n_val.get() == 42);
  assert(n_val.get(99) == 42);
  assert(n_val != n_empty);
  n_val.nullify();
  assert(n_val.isNull());
  assert(n_val == n_empty);

  // 3. SumType!(Types...) with int, double, Point
  SumType!(int, double, Point) s_int = SumType!(int, double, Point)(21);
  SumType!(int, double, Point) s_dbl = SumType!(int, double, Point)(6.5);
  SumType!(int, double, Point) s_pt = SumType!(int, double, Point)(Point(10, 32));

  assert(s_int.isType!int());
  assert(!s_int.isType!double());
  assert(s_int.get!int() == 21);
  assert(s_dbl.isType!double());
  assert(s_dbl.get!double() == 6.5);
  assert(s_pt.isType!Point());
  assert(s_pt.get!Point().x == 10 && s_pt.get!Point().y == 32);

  // SumType opEquals
  assert(s_int == SumType!(int, double, Point)(21));
  assert(s_int != SumType!(int, double, Point)(99));
  assert(s_int != s_dbl);
  assert(s_pt == SumType!(int, double, Point)(Point(10, 32)));

  // 4. SumType.match with typed lambdas
  int m1 = s_int.match!(
    (int i) => i * 2,
    (double d) => cast(int)(d * 10.0),
    (Point p) => p.x + p.y
  )();
  int m2 = s_dbl.match!(
    (int i) => i * 2,
    (double d) => cast(int)(d * 10.0),
    (Point p) => p.x + p.y
  )();
  int m3 = s_pt.match!(
    (int i) => i * 2,
    (double d) => cast(int)(d * 10.0),
    (Point p) => p.x + p.y
  )();
  assert(m1 == 42);
  assert(m2 == 65);
  assert(m3 == 42);

  // 5. Untyped wildcard / generic template lambdas (`_ => ...`, `x => ...`) via variadic alias handlers
  int w1 = dispatchHandlers!((Point p) => 0, (int i) => i * 2)(21);
  int w2 = dispatchHandlers!((Point p) => 0, x => x + 10)(32);
  int w3 = dispatchHandlers!((Point p) => 0, _ => -1)(99);
  assert(w1 == 42 && w2 == 42 && w3 == -1);

  // 6. SumType.matchAs with double return type
  double d1 = s_int.matchAs!(double, (int i) => cast(double) i * 2.0, (double d) => d, (Point p) => cast(double)(p.x + p.y))();
  double d2 = s_dbl.matchAs!(double, (int i) => cast(double) i * 2.0, (double d) => d, (Point p) => cast(double)(p.x + p.y))();
  assert(d1 == 42.0 && d2 == 6.5);

  // 7. SumType.visit with block lambdas
  g_visited = 0;
  s_int.visit!((int i) { g_visited += i; }, (double d) { g_visited += cast(int) d; }, (Point p) { g_visited += p.x + p.y; })();
  s_pt.visit!((int i) { g_visited += i; }, (double d) { g_visited += cast(int) d; }, (Point p) { g_visited += p.x + p.y; })();
  assert(g_visited == 63);

  printf("d2std (typecons + sumtype) tests passed!\n");
  return 0;
}

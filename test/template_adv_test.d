import core.stdc.stdio;
import core.stdc.string;

struct Pair(K, V) {
  K first;
  V second;
}

struct FixedArray(T, int N) {
  T[N] data;
  int len() {
    return N;
  }
}

T clamp(T)(T v, T lo, T hi) {
  if (v < lo) return lo;
  if (v > hi) return hi;
  return v;
}

enum bool isIntegralLike(T) =
  is(T == byte) || is(T == ubyte) ||
  is(T == short) || is(T == ushort) ||
  is(T == int) || is(T == uint) ||
  is(T == long) || is(T == ulong);

int typeTag(T)() if (is(T == int)) {
  return 10;
}

int typeTag(T)() if (is(T == double)) {
  return 20;
}

int addConst(int N)(int x) {
  return x + N;
}

// Template alias parameters (function symbols & lambdas)
int doubleIt(int x) { return x * 2; }

int applyAlias(alias fn)(int x) {
  return fn(x);
}

// Arbitrary value template parameters: double, string, bool, enum, struct
double scaleBy(double K)(double x) {
  return x * K;
}

const(char)* getTag(string S)() {
  return S;
}

int boolPick(bool B)() {
  static if (B) return 11;
  else return 22;
}

enum RunMode {
  Fast = 1,
  Slow = 2,
}

int modeValue(RunMode M)() {
  return cast(int) M;
}

struct CfgPair {
  int a;
  int b;
  this(int x, int y) { a = x; b = y; }
}

int cfgSum(CfgPair C)() {
  CfgPair local_c = C;
  return local_c.a + local_c.b;
}

// Default template arguments
struct DefaultBuf(T, int N = 4) {
  T[N] data;
}

int addOffset(int X, int Off = 10)() {
  return X + Off;
}

int charCode(char C)() {
  return cast(int) C;
}

struct Wrapper(T = int) {
  T val;
}

// Real variadic templates: AliasSeq, Head, Tail, Count, recursive SumSizes, value seqs, variadic functions
template AliasSeq(T...) {
  alias AliasSeq = T;
}

template Head(T, Rest...) {
  alias Head = T;
}

template Tail(T, Rest...) {
  alias Tail = Rest;
}

template Count(T...) {
  enum int Count = T.length;
}

template SumSizes() {
  enum int SumSizes = 0;
}

template SumSizes(T, Rest...) {
  enum int SumSizes = T.sizeof + SumSizes!Rest;
}

int sumAll(T...)(T args) {
  int total = 0;
  static foreach (i; 0 .. T.length) {
    total += cast(int) args[i];
  }
  return total;
}

int sumForeach(T...)(T args) {
  int total = 0;
  static foreach (a; args) {
    total += cast(int) a;
  }
  return total;
}

int forwardSum(T...)(T args) {
  return sumAll!T(args);
}

int addThree(int a, int b, int c) {
  return a * 100 + b * 10 + c;
}

int forwardToFixed(T...)(T args) {
  return addThree(args);
}

// Slice 3: IFTI, partial IFTI, template specialization, non-eponymous member access
T addIfti(T)(T a, T b) {
  return a + b;
}

void swapIfti(T)(T* a, T* b) {
  T tmp = *a;
  *a = *b;
  *b = tmp;
}

Ret castTo(Ret, Arg)(Arg x) {
  return cast(Ret) x;
}

template KindOf(T) { enum int KindOf = 0; }
template KindOf(T : int) { enum int KindOf = 1; }
template KindOf(T : U*, U) { enum int KindOf = 2; }
template KindOf(T : U[], U) { enum int KindOf = 3; }

template StripPtr(T : U*, U) { alias StripPtr = U; }
template StripPtr(T) { alias StripPtr = T; }

template ZeroCheck(int N) { enum int ZeroCheck = N; }
template ZeroCheck(int N : 0) { enum int ZeroCheck = 999; }

template MathNS(T) {
  enum int base = 10;
  T twice(T x) { return x + x; }
  struct Box { T val; }
}

// Slice 4: Member function templates, nested method templates, UFCS template calls, and D template operator overloading
struct CalcBox {
  int base;
  T addAs(T)(T x) {
    return cast(T) base + x;
  }
  T scaled(T, int K = 2)(T x) {
    return (cast(T) base + x) * cast(T) K;
  }
}

struct ScaledBox(T) {
  T val;
  U mulAs(U)(U k) {
    return cast(U) val * k;
  }
}

struct Vec2 {
  int x;
  int y;
  this(int a, int b) { x = a; y = b; }
  Vec2 opBinary(string op)(Vec2 rhs) {
    return mixin("Vec2(x " ~ op ~ " rhs.x, y " ~ op ~ " rhs.y)");
  }
  Vec2 opUnary(string op)() {
    static if (op == "-") return Vec2(-x, -y);
    else return Vec2(x, y);
  }
  void opOpAssign(string op)(Vec2 rhs) {
    mixin("x " ~ op ~ "= rhs.x; y " ~ op ~ "= rhs.y;");
  }
  bool opEquals(Vec2 rhs) {
    return x == rhs.x && y == rhs.y;
  }
  int opCmp(Vec2 rhs) {
    int da = x * x + y * y;
    int db = rhs.x * rhs.x + rhs.y * rhs.y;
    if (da < db) return -1;
    if (da > db) return 1;
    return 0;
  }
  Vec2 opBinaryRight(string op)(int k) {
    static if (op == "*") return Vec2(k * x, k * y);
    else return Vec2(k + x, k + y);
  }
  T opCast(T)() {
    return cast(T)(x + y);
  }
}

// Slice 5: opIndex / opIndexAssign / opIndexOpAssign / opCall / template ctor
struct IntArr4 {
  int[4] buf;
  int opIndex(int i) { return buf[i]; }
  void opIndexAssign(int v, int i) { buf[i] = v; }
  void opIndexOpAssign(string op)(int v, int i) {
    static if (op == "+") buf[i] += v;
    else static if (op == "*") buf[i] *= v;
  }
}

struct Multiplier {
  int k;
  T opCall(T)(T x) { return x * cast(T) k; }
}

struct FlexNum {
  int v;
  this(T)(T x) { v = cast(int) x; }
}

// Phase A ergonomics: default function parameters, struct field defaults, pointer ternaries, string literal ~
int addDefault(int a, int b = 10, int c = 2) {
  return a + b + c;
}

const(char)* pickStr(bool flag, const(char)* fallback = "none") {
  return flag ? "yes" : fallback;
}

const(char)* pickOrNull(bool flag, const(char)* s) {
  return flag ? s : null;
}

const(char)* nullOrPick(bool flag, const(char)* s) {
  return flag ? null : s;
}

struct DefaultCfg {
  int port = 8080;
  bool verbose = false;
  const(char)* host = "local" ~ "host";
}

// Phase C1: __LINE__, __FILE__, __FUNCTION__, final switch, with (enum & struct), alias this
int curLineHelper() {
  return __LINE__;
}

const(char)* curFnName() {
  return __FUNCTION__;
}

enum Color {
  Red = 1,
  Green = 2,
  Blue = 4,
}

int colorScore(Color c) {
  final switch (c) {
    case Color.Red: return 10;
    case Color.Green: return 20;
    case Color.Blue: return 42;
  }
}

struct Meters {
  int val;
  alias val this;
}

int unwrapMeters(Meters m) {
  return m;
}

struct PointBox {
  Vec2 pt;
  alias pt this;
}

int opCodeOf(const(char)[] name) {
  switch (name) {
    case "add": return 1;
    case "sub": return 2;
    case "mul": return 42;
    default: return -1;
  }
}

struct MyTagStruct { int x; }
union MyTagUnion { int a; float b; }

static assert(is(int == int));
static assert(!is(int == double));
static assert(is(int* == int*));
static assert(is(MyTagStruct == struct));
static assert(is(MyTagUnion == union));
static assert(!is(int == struct));
static assert(isIntegralLike!int);
static assert(isIntegralLike!long);
static assert(!isIntegralLike!double);

extern (C) int main() {
  Pair!(int, int) p;
  p.first = 12;
  p.second = 30;
  assert(p.first + p.second == 42);

  FixedArray!(int, 4) fa;
  fa.data[0] = 3;
  fa.data[1] = 4;
  fa.data[2] = 5;
  fa.data[3] = 6;
  assert(fa.len() == 4);
  assert(fa.data[0] + fa.data[1] + fa.data[2] + fa.data[3] == 18);
  assert(FixedArray!(int, 4).sizeof == 16);

  assert(clamp!int(15, 0, 10) == 10);
  assert(clamp!int(-5, 0, 10) == 0);
  assert(clamp!int(7, 0, 10) == 7);

  assert(typeTag!int() == 10);
  assert(typeTag!double() == 20);
  assert(addConst!5(37) == 42);

  assert(isIntegralLike!int == 1);
  assert(isIntegralLike!double == 0);

  // Template alias parameters
  assert(applyAlias!doubleIt(21) == 42);
  assert(applyAlias!(doubleIt)(21) == 42);
  assert(applyAlias!((int x) => x * 3)(7) == 21);

  // Arbitrary value template parameters
  assert(scaleBy!(2.5)(4.0) == 10.0);
  assert(scaleBy!(-1.5)(4.0) == -6.0);
  assert(scaleBy!(1.0 + 1.5)(4.0) == 10.0);
  assert(addConst!(2 + 3)(37) == 42);
  assert(addConst!(-7)(49) == 42);
  assert(strcmp(getTag!"hello"(), "hello") == 0);
  assert(boolPick!true() == 11);
  assert(boolPick!false() == 22);
  assert(charCode!'A'() == 65);
  assert(modeValue!(RunMode.Slow)() == 2);
  assert(cfgSum!(CfgPair(10, 32))() == 42);

  // Default template arguments
  assert(DefaultBuf!int.sizeof == 16);
  assert(DefaultBuf!(int, 8).sizeof == 32);
  assert(Wrapper!().sizeof == 4);
  assert(Wrapper!(long).sizeof == 8);
  assert(addOffset!5() == 15);
  assert(addOffset!(5, 20)() == 25);

  // Real variadic templates
  static assert(Count!() == 0);
  static assert(Count!(int) == 1);
  static assert(Count!(int, double, byte) == 3);
  static assert(is(Head!(double, int, byte) == double));
  static assert(Tail!(double, int, byte).length == 2);
  static assert(is(Tail!(double, int, byte)[0] == int));
  static assert(is(Tail!(double, int, byte)[1] == byte));
  static assert(SumSizes!() == 0);
  static assert(SumSizes!(int, double, byte) == 13);

  // Value / mixed AliasSeq
  alias Nums = AliasSeq!(10, 20, 12);
  static assert(Nums.length == 3);
  assert(Nums[0] == 10 && Nums[1] == 20 && Nums[2] == 12);
  int valSum = 0;
  static foreach (v; Nums) {
    valSum += v;
  }
  assert(valSum == 42);

  // Variadic function templates
  assert(sumAll!()() == 0);
  assert(sumAll!(int, int, int)(10, 20, 12) == 42);
  assert(sumAll!(int, double, byte)(10, 20.0, cast(byte) 12) == 42);
  assert(sumForeach!(int, int, int)(5, 15, 22) == 42);
  assert(forwardSum!(int, int, int)(10, 20, 12) == 42);
  assert(forwardToFixed!(int, int, int)(1, 2, 3) == 123);

  // IFTI (implicit function template instantiation) & partial IFTI
  assert(addIfti(20, 22) == 42);
  assert(addIfti(1.5, 2.5) == 4.0);
  int sx = 11;
  int sy = 31;
  swapIfti(&sx, &sy);
  assert(sx == 31 && sy == 11);
  assert(sumAll(10, 20, 12) == 42);
  assert(sumForeach(5, 15, 22) == 42);
  assert(castTo!int(42.9) == 42);

  // Template specialization
  static assert(KindOf!double == 0);
  static assert(KindOf!int == 1);
  static assert(KindOf!(int*) == 2);
  static assert(KindOf!(int[]) == 3);
  static assert(is(StripPtr!(double*) == double));
  static assert(is(StripPtr!int == int));
  static assert(ZeroCheck!0 == 999);
  static assert(ZeroCheck!5 == 5);

  // Non-eponymous template member access
  static assert(MathNS!int.base == 10);
  assert(MathNS!int.twice(21) == 42);
  assert(MathNS!double.twice(3.5) == 7.0);
  MathNS!int.Box ib;
  ib.val = 42;
  assert(ib.val == 42);
  assert(MathNS!int.Box.sizeof == 4);
  assert(MathNS!double.Box.sizeof == 8);

  // Member function templates (explicit, IFTI, default arg, inside template struct, UFCS)
  CalcBox cb;
  cb.base = 10;
  assert(cb.addAs!int(32) == 42);
  assert(cb.addAs(32) == 42);
  assert(cb.addAs(2.5) == 12.5);
  assert(cb.scaled!int(11) == 42);
  assert(cb.scaled!(int, 3)(4) == 42);

  ScaledBox!int sb;
  sb.val = 12;
  assert(sb.mulAs(3.5) == 42.0);
  assert(15.clamp!int(0, 10) == 10);

  // Template operator overloading (opBinary, opUnary, opOpAssign, opEquals, opCmp)
  Vec2 v1 = Vec2(10, 20);
  Vec2 v2 = Vec2(3, 4);
  Vec2 vsum = v1 + v2;
  assert(vsum.x == 13 && vsum.y == 24);
  Vec2 vdiff = v1 - v2;
  assert(vdiff.x == 7 && vdiff.y == 16);
  Vec2 vprod = v1 * v2;
  assert(vprod.x == 30 && vprod.y == 80);
  Vec2 vneg = -v2;
  assert(vneg.x == -3 && vneg.y == -4);
  Vec2 vacc = Vec2(1, 2);
  vacc += v2;
  assert(vacc.x == 4 && vacc.y == 6);
  vacc -= Vec2(1, 1);
  assert(vacc == Vec2(3, 5));
  assert(vacc != v1);
  assert(v2 < v1);
  assert(v1 > v2);
  assert(v2 <= v2);

  // Slice 5: opBinaryRight, opCast, opIndex/Assign/OpAssign, opCall, template ctor
  Vec2 vscaled = 3 * v2;
  assert(vscaled.x == 9 && vscaled.y == 12);
  assert(cast(int) v2 == 7);
  assert(cast(double) v2 == 7.0);

  IntArr4 ia;
  ia[1] = 10;
  ia[1] += 11;
  ia[1] *= 2;
  assert(ia[1] == 42);

  Multiplier mul;
  mul.k = 6;
  assert(mul(7) == 42);
  assert(mul(2.5) == 15.0);

  FlexNum fn1 = FlexNum(42);
  FlexNum fn2 = FlexNum(19.9);
  assert(fn1.v == 42 && fn2.v == 19);

  // Default function parameters, pointer ternaries, string literal ~, struct field defaults
  assert(addDefault(30) == 42);
  assert(addDefault(30, 10) == 42);
  assert(addDefault(20, 20, 2) == 42);
  assert(strcmp(pickStr(true), "yes") == 0);
  assert(strcmp(pickStr(false), "none") == 0);
  assert(strcmp(pickStr(false, "alt"), "alt") == 0);
  assert(pickOrNull(true, "ok") != null && strcmp(pickOrNull(true, "ok"), "ok") == 0);
  assert(pickOrNull(false, "ok") == null);
  assert(nullOrPick(true, "ok") == null);
  assert(nullOrPick(false, "ok") != null && strcmp(nullOrPick(false, "ok"), "ok") == 0);
  DefaultCfg dcfg;
  assert(dcfg.port == 8080);
  assert(!dcfg.verbose);
  assert(strcmp(dcfg.host, "localhost") == 0);

  // __LINE__, __FILE__, __FUNCTION__, final switch, with, alias this
  assert(curLineHelper() > 200);
  assert(strlen(__FILE__) > 0);
  assert(strlen(curFnName()) > 0);
  assert(colorScore(Color.Blue) == 42);
  with (Color) {
    assert(Red + Green + Blue == 7);
  }
  Vec2 wv = Vec2(1, 2);
  with (wv) {
    x = 20;
    y = 22;
  }
  assert(wv.x + wv.y == 42);

  Meters mt;
  mt.val = 42;
  int mval = mt;
  assert(mval == 42);
  assert(unwrapMeters(mt) == 42);
  PointBox pb;
  pb.pt = Vec2(10, 32);
  assert(pb.x + pb.y == 42);

  // String literal switch
  assert(opCodeOf("add") == 1);
  assert(opCodeOf("sub") == 2);
  assert(opCodeOf("mul") == 42);
  assert(opCodeOf("other") == -1);

  // Runtime slice == / != and non-null-terminated slice switch
  const(char)* raw_src = "static_add_sub";
  const(char)[] s_static = raw_src[0 .. 6];
  const(char)[] s_add = raw_src[7 .. 10];
  const(char)[] s_empty = raw_src[0 .. 0];
  assert(s_static == "static");
  assert("static" == s_static);
  assert(s_static != "struct");
  assert(s_static != "stat");
  assert(s_static != "static_");
  assert(s_static == raw_src[0 .. 6]);
  assert(s_static != s_add);
  assert(s_empty == "");
  assert(s_empty == null);
  assert(s_static != null);
  assert(opCodeOf(s_add) == 1);
  assert(opCodeOf(raw_src[11 .. 14]) == 2);
  assert(opCodeOf(s_static) == -1);

  const(char)[] s_assigned;
  s_assigned = "hello";
  assert(s_assigned == "hello");
  assert(s_assigned != "world");

  int[3] arr_a;
  arr_a[0] = 10; arr_a[1] = 20; arr_a[2] = 30;
  int[3] arr_b;
  arr_b[0] = 10; arr_b[1] = 20; arr_b[2] = 30;
  int[3] arr_c;
  arr_c[0] = 10; arr_c[1] = 20; arr_c[2] = 99;
  assert(arr_a[0 .. 3] == arr_b[0 .. 3]);
  assert(arr_a[0 .. 3] != arr_c[0 .. 3]);
  assert(arr_a[0 .. 2] == arr_c[0 .. 2]);
  assert(arr_a[0 .. 2] != arr_b[0 .. 3]);

  printf("Advanced template tests passed!\n");
  return 0;
}

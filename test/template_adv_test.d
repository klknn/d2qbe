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

  printf("Advanced template tests passed!\n");
  return 0;
}

import core.stdc.stdio;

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

  printf("Advanced template tests passed!\n");
  return 0;
}

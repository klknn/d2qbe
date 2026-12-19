import core.stdc.stdio;

// Core std.traits (-betterC subset) definitions written in standard D
enum bool isBoolean(T) = is(T == bool);

enum bool isIntegral(T) =
  is(T == byte) || is(T == ubyte) ||
  is(T == short) || is(T == ushort) ||
  is(T == int) || is(T == uint) ||
  is(T == long) || is(T == ulong);

enum bool isFloatingPoint(T) = is(T == float) || is(T == double);

enum bool isNumeric(T) = isIntegral!T || isFloatingPoint!T;

enum bool isSigned(T) =
  is(T == byte) || is(T == short) || is(T == int) || is(T == long) ||
  is(T == float) || is(T == double);

enum bool isUnsigned(T) =
  is(T == ubyte) || is(T == ushort) || is(T == uint) || is(T == ulong);

enum bool isSomeChar(T) = is(T == char) || is(T == wchar) || is(T == dchar);

enum bool isPointer(T) = is(T == U*, U);

enum bool isStaticArray(T) = __traits(isStaticArray, T);

enum bool isDynamicArray(T) = is(T == U[], U);

enum bool isArray(T) = isStaticArray!T || isDynamicArray!T;

enum bool isScalarType(T) = __traits(isScalar, T);

enum bool isAggregateType(T) = is(T == struct) || is(T == union);

struct SamplePoint {
  int x;
  int y;
  int sum() { return x + y; }
}

union SampleBits {
  int i;
  float f;
}

// Compile-time static_assert suite matching Phobos std.traits semantics
static assert(isBoolean!bool);
static assert(!isBoolean!int);

static assert(isIntegral!byte);
static assert(isIntegral!ubyte);
static assert(isIntegral!short);
static assert(isIntegral!ushort);
static assert(isIntegral!int);
static assert(isIntegral!uint);
static assert(isIntegral!long);
static assert(isIntegral!ulong);
static assert(!isIntegral!bool);
static assert(!isIntegral!char);
static assert(!isIntegral!float);
static assert(!isIntegral!double);

static assert(isFloatingPoint!float);
static assert(isFloatingPoint!double);
static assert(!isFloatingPoint!int);

static assert(isNumeric!int);
static assert(isNumeric!double);
static assert(!isNumeric!bool);
static assert(!isNumeric!char);

static assert(isSigned!int);
static assert(isSigned!double);
static assert(!isSigned!uint);
static assert(isUnsigned!uint);
static assert(isUnsigned!ulong);
static assert(!isUnsigned!int);

static assert(isSomeChar!char);
static assert(isSomeChar!wchar);
static assert(isSomeChar!dchar);
static assert(!isSomeChar!int);

static assert(isPointer!(int*));
static assert(isPointer!(SamplePoint*));
static assert(!isPointer!int);
static assert(!isPointer!(int[]));

static assert(isStaticArray!(int[4]));
static assert(!isStaticArray!(int[]));
static assert(!isStaticArray!(int*));

static assert(isDynamicArray!(int[]));
static assert(!isDynamicArray!(int[4]));
static assert(!isDynamicArray!int);

static assert(isArray!(int[4]));
static assert(isArray!(int[]));
static assert(!isArray!(int*));

static assert(isScalarType!int);
static assert(isScalarType!double);
static assert(isScalarType!(int*));
static assert(!isScalarType!SamplePoint);

static assert(isAggregateType!SamplePoint);
static assert(isAggregateType!SampleBits);
static assert(!isAggregateType!int);

static assert(__traits(hasMember, SamplePoint, "x"));
static assert(__traits(hasMember, SamplePoint, "sum"));
static assert(!__traits(hasMember, SamplePoint, "missing"));
static assert(__traits(isSame, int*, int*));
static assert(!__traits(isSame, int*, double*));
static assert(__traits(isPOD, SamplePoint));

int classify(T)() if (isIntegral!T) { return 1; }
int classify(T)() if (isFloatingPoint!T) { return 2; }
int classify(T)() if (isPointer!T) { return 3; }

extern (C) int main() {
  assert(classify!int() == 1);
  assert(classify!ulong() == 1);
  assert(classify!double() == 2);
  assert(classify!(int*)() == 3);
  assert(isArray!(int[4]) == 1);
  assert(isDynamicArray!(int[]) == 1);
  printf("std.traits (-betterC) tests passed!\n");
  return 0;
}

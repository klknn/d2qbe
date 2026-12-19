import core.stdc.stdio;
import core.stdc.string;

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

enum bool isEnumType(T) = is(T == enum);

enum bool isMutable(T) = !is(T == const) && !is(T == immutable) && !is(T == inout);

enum bool isDelegate(T) = is(T == delegate);

enum bool isCallable(T) = is(T == return);

enum bool isFunctionPointer(T) = is(T == return) && !is(T == delegate);

template Unqual(T) {
  static if (is(T == const(U), U)) alias Unqual = U;
  else static if (is(T == immutable(U), U)) alias Unqual = U;
  else static if (is(T == shared(U), U)) alias Unqual = U;
  else static if (is(T == inout(U), U)) alias Unqual = U;
  else alias Unqual = T;
}

template PointerTarget(T) {
  static if (is(T == U*, U)) alias PointerTarget = U;
  else alias PointerTarget = void;
}

template ElementType(T) {
  static if (is(T == U[], U)) alias ElementType = U;
  else static if (is(T == U[N], U, size_t N)) alias ElementType = U;
  else alias ElementType = void;
}

template ReturnType(T) {
  static if (is(T R == return)) alias ReturnType = R;
  else alias ReturnType = void;
}

template OriginalType(T) {
  static if (is(T Base == enum)) alias OriginalType = Base;
  else alias OriginalType = T;
}

template StaticArrayLen(T) {
  static if (is(T == U[N], U, size_t N)) enum int StaticArrayLen = N;
  else enum int StaticArrayLen = -1;
}

template CommonType(T, U) {
  alias CommonType = typeof(true ? T.init : U.init);
}

template Unsigned(T) {
  static if (is(T == byte)) alias Unsigned = ubyte;
  else static if (is(T == short)) alias Unsigned = ushort;
  else static if (is(T == int)) alias Unsigned = uint;
  else static if (is(T == long)) alias Unsigned = ulong;
  else alias Unsigned = T;
}

template Signed(T) {
  static if (is(T == ubyte)) alias Signed = byte;
  else static if (is(T == ushort)) alias Signed = short;
  else static if (is(T == uint)) alias Signed = int;
  else static if (is(T == ulong)) alias Signed = long;
  else alias Signed = T;
}

template Largest(T, U) {
  static if (T.sizeof >= U.sizeof) alias Largest = T;
  else alias Largest = U;
}

enum bool isNarrowString(T) =
  is(Unqual!(ElementType!T) == char) || is(Unqual!(ElementType!T) == wchar);

enum bool isSomeString(T) =
  isNarrowString!T || is(Unqual!(ElementType!T) == dchar);

enum bool isAssignable(Lhs, Rhs) = __traits(compiles, {
  Lhs l;
  Rhs r;
  l = r;
});

enum bool isInputRange(R) = __traits(compiles, {
  R r;
  bool e = r.empty;
  r.popFront();
  auto f = r.front;
});

enum bool isCopyable(T) = __traits(compiles, {
  T a;
  T b = a;
});

template CopyTypeQualifiers(From, To) {
  static if (is(From == const)) alias CopyTypeQualifiers = const(To);
  else static if (is(From == immutable)) alias CopyTypeQualifiers = immutable(To);
  else static if (is(From == shared)) alias CopyTypeQualifiers = shared(To);
  else static if (is(From == inout)) alias CopyTypeQualifiers = inout(To);
  else alias CopyTypeQualifiers = To;
}

enum size_t FieldCount(T) = T.tupleof.length;

enum size_t MemberCount(T) = __traits(allMembers, T).length;

enum bool hasIndirections(T) =
  isPointer!T || isDynamicArray!T || isDelegate!T;

template AliasSeq(TList...) {
  alias AliasSeq = TList;
}

template Parameters(T) {
  static if (is(T P == function)) alias Parameters = P;
  else static if (is(T P == delegate)) alias Parameters = Parameters!P;
  else static if (is(T == U*, U)) alias Parameters = Parameters!U;
  else alias Parameters = AliasSeq!();
}

enum size_t arity(T) = Parameters!T.length;

@("serializable") @("v1")
struct TaggedRecord {
  int id;
  double score;
}

extern (C) int c_helper_fn(int x) nothrow @nogc { return x + 1; }
int d_helper_fn(int x) pure nothrow { return x + 2; }

alias ConstOf(T) = const(T);

enum Color {
  Red = 1,
  Green = 2,
  Blue = 3,
}

enum ByteFlag : ubyte {
  None = 0,
  Read = 1,
  Write = 2,
}

struct CounterRange {
  int cur;
  int end;
  bool empty() { return cur >= end; }
  int front() { return cur; }
  void popFront() { cur = cur + 1; }
}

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
static assert(isScalarType!Color);
static assert(!isScalarType!SamplePoint);

static assert(isAggregateType!SamplePoint);
static assert(isAggregateType!SampleBits);
static assert(!isAggregateType!int);

static assert(isEnumType!Color);
static assert(!isEnumType!int);
static assert(!isEnumType!SamplePoint);

static assert(isMutable!int);
static assert(isMutable!(const(int)*));
static assert(!isMutable!(const int));
static assert(!isMutable!(immutable int));
static assert(!isMutable!(inout int));
static assert(is(const int == const));
static assert(is(immutable double == immutable));
static assert(is(shared int == shared));
static assert(!is(int == const));

static assert(is(Unqual!(const int) == int));
static assert(is(Unqual!(immutable double) == double));
static assert(is(Unqual!(shared long) == long));
static assert(is(Unqual!int == int));
static assert(is(ConstOf!int == const(int)));

static assert(is(PointerTarget!(int*) == int));
static assert(is(PointerTarget!(double**) == double*));
static assert(is(ElementType!(int[]) == int));
static assert(is(ElementType!(double[4]) == double));

static assert(isDelegate!(int delegate(int)));
static assert(!isDelegate!(int function(int)));
static assert(!isDelegate!int);
static assert(isFunctionPointer!(int function(int)));
static assert(!isFunctionPointer!(int delegate(int)));
static assert(!isFunctionPointer!int);
static assert(isCallable!(int function(int)));
static assert(isCallable!(double delegate(int, int)));
static assert(!isCallable!int);

static assert(is(ReturnType!(int function(double)) == int));
static assert(is(ReturnType!(double delegate(int)) == double));
static assert(is(ReturnType!(SamplePoint* function()) == SamplePoint*));

static assert(__traits(hasMember, SamplePoint, "x"));
static assert(__traits(hasMember, SamplePoint, "sum"));
static assert(!__traits(hasMember, SamplePoint, "missing"));
static assert(__traits(isSame, int*, int*));
static assert(!__traits(isSame, int*, double*));
static assert(__traits(isPOD, SamplePoint));
static assert(!__traits(isAssociativeArray, int));

// OriginalType / enum base type
static assert(is(OriginalType!Color == int));
static assert(is(OriginalType!ByteFlag == ubyte));
static assert(is(OriginalType!double == double));

// StaticArrayLen (N binding in is(T == U[N], U, size_t N))
static assert(StaticArrayLen!(int[7]) == 7);
static assert(StaticArrayLen!(double[3][4]) == 4);
static assert(StaticArrayLen!(int[]) == -1);

// typeof, CommonType, Unsigned, Signed, Largest
static assert(is(typeof(1 + 2) == int));
static assert(is(typeof(1 + 2.5) == double));
static assert(is(typeof(SamplePoint.init.x) == int));
static assert(is(typeof(SamplePoint.init.sum()) == int));
static assert(is(typeof(__traits(getMember, SamplePoint, "y")) == int));
static assert(is(CommonType!(int, double) == double));
static assert(is(CommonType!(int, long) == long));
static assert(is(Unsigned!int == uint));
static assert(is(Unsigned!long == ulong));
static assert(is(Signed!uint == int));
static assert(is(Signed!ubyte == byte));
static assert(is(Largest!(int, long) == long));
static assert(is(Largest!(double, float) == double));

// String traits
static assert(isNarrowString!(char[]));
static assert(isNarrowString!(wchar[]));
static assert(!isNarrowString!(dchar[]));
static assert(isSomeString!(dchar[]));
static assert(!isSomeString!(int[]));

// __traits(compiles, ...) — isAssignable & isInputRange
static assert(isAssignable!(int, int));
static assert(isAssignable!(double, int));
static assert(!isAssignable!(const int, int));
static assert(!isAssignable!(SamplePoint, int));
static assert(isInputRange!CounterRange);
static assert(!isInputRange!SamplePoint);
static assert(!isInputRange!int);

// Reflection: tupleof.length, allMembers.length, CopyTypeQualifiers, isCopyable, hasIndirections
static assert(FieldCount!SamplePoint == 2);
static assert(MemberCount!SamplePoint == 3);
static assert(SamplePoint.tupleof.length == 2);
static assert(__traits(allMembers, SamplePoint).length == 3);
static assert(is(CopyTypeQualifiers!(const int, double) == const(double)));
static assert(is(CopyTypeQualifiers!(immutable int, double) == immutable(double)));
static assert(is(CopyTypeQualifiers!(int, double) == double));
static assert(isCopyable!int);
static assert(isCopyable!SamplePoint);
static assert(hasIndirections!(int*));
static assert(hasIndirections!(int[]));
static assert(hasIndirections!(int delegate(int)));
static assert(!hasIndirections!int);
static assert(!hasIndirections!SamplePoint);

// AliasSeq, Parameters, arity
static assert(AliasSeq!(int, double, long).length == 3);
static assert(is(AliasSeq!(int, double, long)[0] == int));
static assert(is(AliasSeq!(int, double, long)[1] == double));
static assert(is(AliasSeq!(int, double, long)[2] == long));
static assert(arity!(int function(double, long)) == 2);
static assert(arity!(void delegate(int)) == 1);
static assert(is(Parameters!(int function(double, long))[0] == double));
static assert(is(Parameters!(int function(double, long))[1] == long));
static assert(is(Parameters!(void delegate(int))[0] == int));

// Enum members reflection
static assert(__traits(allMembers, Color).length == 3);
static assert(__traits(allMembers, ByteFlag).length == 3);

// UDAs, linkage, and function attributes
static assert(__traits(getAttributes, TaggedRecord).length == 2);
static assert(__traits(getLinkage, c_helper_fn) == "C");
static assert(__traits(getLinkage, d_helper_fn) == "D");
static assert(__traits(getFunctionAttributes, c_helper_fn).length >= 2);
static assert(__traits(getFunctionAttributes, d_helper_fn).length >= 2);
static assert(__traits(identifier, SamplePoint) == "SamplePoint");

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

  Unqual!(const int) u = 42;
  u = u + 8;
  assert(u == 50);

  PointerTarget!(int*) pt = 7;
  assert(pt == 7);

  ElementType!(double[4]) elem = 3.5;
  assert(elem == 3.5);

  ReturnType!(int delegate(int)) rv = 99;
  assert(rv == 99);

  const(char)* sym_name = __traits(identifier, SamplePoint);
  assert(strcmp(sym_name, "SamplePoint") == 0);

  SamplePoint sp;
  sp.x = 12;
  sp.y = 30;
  assert(__traits(getMember, sp, "x") == 12);
  assert(__traits(getMember, sp, "y") == 30);

  typeof(sp.x) xcopy = sp.x + 1;
  assert(xcopy == 13);

  // Compile-time reflection loop over __traits(allMembers, SamplePoint)
  int member_count = 0;
  int field_sum = 0;
  static foreach (m; __traits(allMembers, SamplePoint)) {
    member_count = member_count + 1;
    static if (is(typeof(__traits(getMember, SamplePoint, m)) == int)) {
      field_sum = field_sum + __traits(getMember, sp, m);
    }
  }
  assert(member_count == 3);
  assert(field_sum == 42);

  // Compile-time reflection loop over sp.tupleof[i]
  int tuple_sum = 0;
  int idx_sum = 0;
  assert(sp.tupleof.length == 2);
  static foreach (i; 0 .. SamplePoint.tupleof.length) {
    tuple_sum = tuple_sum + sp.tupleof[i];
    idx_sum = idx_sum + cast(int) i;
  }
  assert(tuple_sum == 42);
  assert(idx_sum == 1);

  // static foreach over AliasSeq
  int seq_size_sum = 0;
  static foreach (T; AliasSeq!(byte, short, int, long)) {
    seq_size_sum = seq_size_sum + cast(int) T.sizeof;
  }
  assert(seq_size_sum == 15);

  // static foreach over enum allMembers
  int enum_mem_count = 0;
  static foreach (m; __traits(allMembers, Color)) {
    enum_mem_count = enum_mem_count + 1;
  }
  assert(enum_mem_count == 3);

  // static foreach over UDAs
  int has_serializable = 0;
  int has_v1 = 0;
  static foreach (a; __traits(getAttributes, TaggedRecord)) {
    static if (a == "serializable") has_serializable = 1;
    static if (a == "v1") has_v1 = 1;
  }
  assert(has_serializable == 1);
  assert(has_v1 == 1);

  // static foreach over function attributes
  int has_pure = 0;
  int has_nothrow = 0;
  static foreach (a; __traits(getFunctionAttributes, d_helper_fn)) {
    static if (a == "pure") has_pure = 1;
    static if (a == "nothrow") has_nothrow = 1;
  }
  assert(has_pure == 1);
  assert(has_nothrow == 1);

  printf("std.traits (-betterC) tests passed!\n");
  return 0;
}

/**
 * Minimal `-betterC` `std.meta`-compatible compile-time metaprogramming library for d2qbe:
 *   - Sequences & aliasing: `AliasSeq`, `Alias`
 *   - Searching & predicates: `staticIndexOf`, `allSatisfy`, `anySatisfy`
 *   - Transformations: `staticMap`, `Filter`, `Reverse`, `Stride`, `Repeat`
 *   - Editing: `Erase`, `EraseAll`, `NoDuplicates`, `Replace`, `ReplaceAll`
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.meta;

// --- AliasSeq & Alias ---

template AliasSeq(TList...) {
  alias AliasSeq = TList;
}

template Alias(alias a) {
  alias Alias = a;
}

template Alias(T) {
  alias Alias = T;
}

// Phobos std.meta: AliasSeq & Alias
@nogc nothrow unittest {
  alias Pair = AliasSeq!(int, double);
  static assert(Pair.length == 2);
  static assert(is(Pair[0] == int));
  static assert(is(Pair[1] == double));

  alias Empty = AliasSeq!();
  static assert(Empty.length == 0);

  alias Nested = AliasSeq!(Pair, char);
  static assert(Nested.length == 3);
  static assert(is(Nested[0] == int) && is(Nested[1] == double) && is(Nested[2] == char));

  alias AInt = Alias!int;
  static assert(is(AInt == int));
}

// --- staticIndexOf ---

template staticIndexOf(T, TList...) {
  static if (TList.length == 0) {
    enum int staticIndexOf = -1;
  } else static if (is(T == TList[0])) {
    enum int staticIndexOf = 0;
  } else static if (staticIndexOf!(T, TList[1 .. $]) == -1) {
    enum int staticIndexOf = -1;
  } else {
    enum int staticIndexOf = 1 + staticIndexOf!(T, TList[1 .. $]);
  }
}

// Phobos std.meta: staticIndexOf
@nogc nothrow unittest {
  alias Types = AliasSeq!(int, long, double, char);
  static assert(staticIndexOf!(int, Types) == 0);
  static assert(staticIndexOf!(long, Types) == 1);
  static assert(staticIndexOf!(double, Types) == 2);
  static assert(staticIndexOf!(char, Types) == 3);
  static assert(staticIndexOf!(float, Types) == -1);
  static assert(staticIndexOf!(int) == -1);
}

// --- Erase & EraseAll & NoDuplicates ---

template Erase(T, TList...) {
  static if (TList.length == 0) {
    alias Erase = AliasSeq!();
  } else static if (is(T == TList[0])) {
    alias Erase = TList[1 .. $];
  } else {
    alias Erase = AliasSeq!(TList[0], Erase!(T, TList[1 .. $]));
  }
}

template EraseAll(T, TList...) {
  static if (TList.length == 0) {
    alias EraseAll = AliasSeq!();
  } else static if (is(T == TList[0])) {
    alias EraseAll = EraseAll!(T, TList[1 .. $]);
  } else {
    alias EraseAll = AliasSeq!(TList[0], EraseAll!(T, TList[1 .. $]));
  }
}

template NoDuplicates(TList...) {
  static if (TList.length == 0) {
    alias NoDuplicates = AliasSeq!();
  } else {
    alias NoDuplicates = AliasSeq!(TList[0], NoDuplicates!(EraseAll!(TList[0], TList[1 .. $])));
  }
}

// Phobos std.meta: Erase, EraseAll, NoDuplicates
@nogc nothrow unittest {
  alias E1 = Erase!(int, int, double, int, char);
  static assert(E1.length == 3);
  static assert(is(E1[0] == double) && is(E1[1] == int) && is(E1[2] == char));

  alias E2 = EraseAll!(int, int, double, int, char);
  static assert(E2.length == 2);
  static assert(is(E2[0] == double) && is(E2[1] == char));

  alias ND = NoDuplicates!(int, double, int, char, double, long);
  static assert(ND.length == 4);
  static assert(is(ND[0] == int) && is(ND[1] == double) && is(ND[2] == char) && is(ND[3] == long));
}

// --- Replace & ReplaceAll ---

template Replace(From, To, TList...) {
  static if (TList.length == 0) {
    alias Replace = AliasSeq!();
  } else static if (is(From == TList[0])) {
    alias Replace = AliasSeq!(To, TList[1 .. $]);
  } else {
    alias Replace = AliasSeq!(TList[0], Replace!(From, To, TList[1 .. $]));
  }
}

template ReplaceAll(From, To, TList...) {
  static if (TList.length == 0) {
    alias ReplaceAll = AliasSeq!();
  } else static if (is(From == TList[0])) {
    alias ReplaceAll = AliasSeq!(To, ReplaceAll!(From, To, TList[1 .. $]));
  } else {
    alias ReplaceAll = AliasSeq!(TList[0], ReplaceAll!(From, To, TList[1 .. $]));
  }
}

// Phobos std.meta: Replace, ReplaceAll
@nogc nothrow unittest {
  alias R1 = Replace!(int, long, int, double, int);
  static assert(R1.length == 3);
  static assert(is(R1[0] == long) && is(R1[1] == double) && is(R1[2] == int));

  alias R2 = ReplaceAll!(int, long, int, double, int);
  static assert(R2.length == 3);
  static assert(is(R2[0] == long) && is(R2[1] == double) && is(R2[2] == long));
}

// --- Reverse, Stride, Repeat ---

template Reverse(TList...) {
  static if (TList.length <= 1) {
    alias Reverse = TList;
  } else {
    alias Reverse = AliasSeq!(Reverse!(TList[1 .. $]), TList[0]);
  }
}

template Stride(int n, TList...) {
  static assert(n >= 1);
  static if (TList.length == 0) {
    alias Stride = AliasSeq!();
  } else static if (TList.length <= n) {
    alias Stride = AliasSeq!(TList[0]);
  } else {
    alias Stride = AliasSeq!(TList[0], Stride!(n, TList[n .. $]));
  }
}

template Repeat(int n, TList...) {
  static assert(n >= 0);
  static if (n == 0) {
    alias Repeat = AliasSeq!();
  } else {
    alias Repeat = AliasSeq!(TList, Repeat!(n - 1, TList));
  }
}

// Phobos std.meta: Reverse, Stride, Repeat
@nogc nothrow unittest {
  alias Rev = Reverse!(int, double, char);
  static assert(Rev.length == 3);
  static assert(is(Rev[0] == char) && is(Rev[1] == double) && is(Rev[2] == int));

  alias St = Stride!(2, int, double, char, long, short);
  static assert(St.length == 3);
  static assert(is(St[0] == int) && is(St[1] == char) && is(St[2] == short));

  alias Rep = Repeat!(3, int, char);
  static assert(Rep.length == 6);
  static assert(is(Rep[0] == int) && is(Rep[1] == char) && is(Rep[4] == int) && is(Rep[5] == char));
}

// --- staticMap, Filter, allSatisfy, anySatisfy ---

template staticMap(alias fun, args...) {
  static if (args.length == 0) {
    alias staticMap = AliasSeq!();
  } else static if (args.length == 1) {
    alias staticMap = AliasSeq!(fun!(args[0]));
  } else {
    alias staticMap = AliasSeq!(fun!(args[0]), staticMap!(fun, args[1 .. $]));
  }
}

template Filter(alias pred, TList...) {
  static if (TList.length == 0) {
    alias Filter = AliasSeq!();
  } else static if (pred!(TList[0])) {
    alias Filter = AliasSeq!(TList[0], Filter!(pred, TList[1 .. $]));
  } else {
    alias Filter = Filter!(pred, TList[1 .. $]);
  }
}

template allSatisfy(alias F, T...) {
  static if (T.length == 0) {
    enum bool allSatisfy = true;
  } else static if (T.length == 1) {
    enum bool allSatisfy = F!(T[0]);
  } else {
    enum bool allSatisfy = F!(T[0]) && allSatisfy!(F, T[1 .. $]);
  }
}

template anySatisfy(alias F, T...) {
  static if (T.length == 0) {
    enum bool anySatisfy = false;
  } else static if (T.length == 1) {
    enum bool anySatisfy = F!(T[0]);
  } else {
    enum bool anySatisfy = F!(T[0]) || anySatisfy!(F, T[1 .. $]);
  }
}

version (unittest) {
  enum bool _metaIsIntegral(T) = is(T == int) || is(T == long) || is(T == short);
  alias _MetaToPtr(T) = T*;
}

// Phobos std.meta: staticMap, Filter, allSatisfy, anySatisfy
@nogc nothrow unittest {
  alias Ptrs = staticMap!(_MetaToPtr, int, double, char);
  static assert(Ptrs.length == 3);
  static assert(is(Ptrs[0] == int*) && is(Ptrs[1] == double*) && is(Ptrs[2] == char*));

  alias Ints = Filter!(_metaIsIntegral, double, int, char, long, float, short);
  static assert(Ints.length == 3);
  static assert(is(Ints[0] == int) && is(Ints[1] == long) && is(Ints[2] == short));

  static assert(allSatisfy!(_metaIsIntegral, int, long, short));
  static assert(!allSatisfy!(_metaIsIntegral, int, double));
  static assert(allSatisfy!(_metaIsIntegral));

  static assert(anySatisfy!(_metaIsIntegral, double, char, long));
  static assert(!anySatisfy!(_metaIsIntegral, double, char, float));
  static assert(!anySatisfy!(_metaIsIntegral));
}

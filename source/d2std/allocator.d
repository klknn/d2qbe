/**
 * Minimal `-betterC` `std.experimental.allocator`-compatible library for d2qbe:
 *   - Traits: `isAllocator`, `hasDeallocate`, `hasDeallocateAll`, `hasOwns`
 *   - Typed helpers: `make!T`, `makeArray!T`, `dispose`
 *   - Composable duck-typed `struct` building blocks (zero classes, zero GC):
 *     `NullAllocator`, `Mallocator`, `Region`, `StackAllocator!N`,
 *     `FallbackAllocator!(Primary, Fallback)`, `StatsCollector!Parent`
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.allocator;

import core.stdc.stdlib;
import core.stdc.string;

// --- Allocator traits ---

enum bool isAllocator(A) = __traits(compiles, {
  A a;
  ubyte[] b = a.allocate(16);
});

enum bool hasDeallocate(A) = isAllocator!A && __traits(compiles, {
  A a;
  ubyte[] b;
  bool ok = a.deallocate(b);
});

enum bool hasDeallocateAll(A) = isAllocator!A && __traits(compiles, {
  A a;
  bool ok = a.deallocateAll();
});

enum bool hasOwns(A) = isAllocator!A && __traits(compiles, {
  A a;
  ubyte[] b;
  int o = a.owns(b);
});

@nogc nothrow size_t _alignUp(size_t n, size_t al) {
  return (n + al - 1) & ~(al - 1);
}

// --- NullAllocator ---

struct NullAllocator {
  enum uint alignment = 64;

  @nogc nothrow ubyte[] allocate(size_t n) {
    return null;
  }

  @nogc nothrow bool deallocate(ubyte[] b) {
    return b.length == 0;
  }

  @nogc nothrow bool deallocateAll() {
    return true;
  }

  @nogc nothrow int owns(ubyte[] b) const {
    return 0;
  }
}

// Phobos std.experimental.allocator: NullAllocator & traits
@nogc nothrow unittest {
  static assert(isAllocator!NullAllocator);
  static assert(hasDeallocate!NullAllocator);
  static assert(hasDeallocateAll!NullAllocator);
  static assert(hasOwns!NullAllocator);
  static assert(!isAllocator!int);

  NullAllocator na;
  ubyte[] b = na.allocate(32);
  assert(b.length == 0 && b.ptr == null);
  assert(na.deallocate(b));
  assert(na.owns(b) == 0);
}

// --- Mallocator (C malloc/realloc/free wrapper) ---

struct Mallocator {
  enum uint alignment = 16;

  @nogc nothrow ubyte[] allocate(size_t n) {
    if (n == 0) return null;
    ubyte* p = cast(ubyte*) malloc(n);
    if (p == null) return null;
    return p[0 .. n];
  }

  @nogc nothrow bool reallocate(ref ubyte[] b, size_t s) {
    if (s == 0) {
      this.deallocate(b);
      b = null;
      return true;
    }
    ubyte* p = cast(ubyte*) realloc(b.ptr, s);
    if (p == null) return false;
    b = p[0 .. s];
    return true;
  }

  @nogc nothrow bool deallocate(ubyte[] b) {
    if (b.ptr != null) free(b.ptr);
    return true;
  }
}

// --- Typed allocation helpers: make, makeArray, dispose ---

T* make(T, Alloc)(ref Alloc alloc) if (isAllocator!Alloc) {
  ubyte[] raw = alloc.allocate(T.sizeof);
  if (raw.ptr == null) return null;
  memset(raw.ptr, 0, T.sizeof);
  return cast(T*) raw.ptr;
}

T* make(T, Alloc)(ref Alloc alloc, T initVal) if (isAllocator!Alloc) {
  T* p = make!T(alloc);
  if (p != null) *p = initVal;
  return p;
}

T[] makeArray(T, Alloc)(ref Alloc alloc, size_t n) if (isAllocator!Alloc) {
  if (n == 0) return null;
  size_t bytes = n * T.sizeof;
  ubyte[] raw = alloc.allocate(bytes);
  if (raw.ptr == null) return null;
  memset(raw.ptr, 0, bytes);
  T* tp = cast(T*) raw.ptr;
  return tp[0 .. n];
}

void dispose(T, Alloc)(ref Alloc alloc, T* p) if (hasDeallocate!Alloc) {
  if (p == null) return;
  ubyte* bp = cast(ubyte*) p;
  alloc.deallocate(bp[0 .. T.sizeof]);
}

void dispose(T, Alloc)(ref Alloc alloc, T[] arr) if (hasDeallocate!Alloc) {
  if (arr.ptr == null) return;
  ubyte* bp = cast(ubyte*) arr.ptr;
  alloc.deallocate(bp[0 .. arr.length * T.sizeof]);
}

// Phobos std.experimental.allocator: Mallocator, make, makeArray, dispose
@nogc nothrow unittest {
  static assert(isAllocator!Mallocator);
  static assert(hasDeallocate!Mallocator);
  static assert(!hasOwns!Mallocator);

  Mallocator ma;
  ubyte[] buf = ma.allocate(16);
  assert(buf.length == 16 && buf.ptr != null);
  buf[0] = 42;
  assert(ma.reallocate(buf, 64));
  assert(buf.length == 64 && buf[0] == 42);
  assert(ma.deallocate(buf));

  int* p = make!int(ma, 123);
  assert(p != null && *p == 123);
  dispose(ma, p);

  int[] arr = makeArray!int(ma, 5);
  assert(arr.length == 5);
  foreach (i; 0 .. 5) arr[i] = cast(int)(i * 10);
  assert(arr[4] == 40);
  dispose(ma, arr);
}

// --- Region (bump-pointer arena over caller-provided buffer) ---

struct Region {
  enum uint alignment = 8;

  ubyte* _begin;
  ubyte* _cur;
  ubyte* _end;

  @nogc nothrow this(ubyte[] store) {
    _begin = store.ptr;
    _cur = store.ptr;
    _end = store.ptr + store.length;
  }

  @nogc nothrow size_t available() const {
    return cast(size_t)(_end - _cur);
  }

  @nogc nothrow bool empty() const {
    return _cur == _begin;
  }

  @nogc nothrow ubyte[] allocate(size_t n) {
    if (n == 0) return null;
    size_t rounded = _alignUp(n, 8);
    if (rounded > this.available()) return null;
    ubyte* p = _cur;
    _cur = _cur + rounded;
    return p[0 .. n];
  }

  @nogc nothrow int owns(ubyte[] b) const {
    if (b.ptr == null) return 0;
    return (b.ptr >= _begin && b.ptr < _end) ? 1 : 0;
  }

  @nogc nothrow bool deallocate(ubyte[] b) {
    if (b.ptr == null) return true;
    size_t rounded = _alignUp(b.length, 8);
    if (b.ptr + rounded == _cur) {
      _cur = b.ptr;
      return true;
    }
    return false;
  }

  @nogc nothrow bool deallocateAll() {
    _cur = _begin;
    return true;
  }
}

// Phobos std.experimental.allocator: Region bump-pointer arena
@nogc nothrow unittest {
  static assert(isAllocator!Region);
  static assert(hasDeallocate!Region);
  static assert(hasDeallocateAll!Region);
  static assert(hasOwns!Region);

  ubyte[64] backing;
  Region reg = Region(backing[]);
  assert(reg.empty() && reg.available() == 64);

  ubyte[] a = reg.allocate(10); // rounded to 16
  assert(a.length == 10 && reg.available() == 48);
  assert(reg.owns(a) == 1);

  ubyte[] b = reg.allocate(24);
  assert(b.length == 24 && reg.available() == 24);
  assert(reg.allocate(32).ptr == null); // exceeds remaining 24 bytes

  // LIFO pop of most recent allocation succeeds
  assert(reg.deallocate(b));
  assert(reg.available() == 48);

  // O(1) arena reset
  assert(reg.deallocateAll());
  assert(reg.empty() && reg.available() == 64);
}

// --- StackAllocator (inline zero-heap bump arena) ---

struct StackAllocator(size_t stackSize) {
  enum uint alignment = 8;

  ubyte[stackSize] _buf;
  size_t _offset;

  @nogc nothrow size_t available() const {
    return stackSize - _offset;
  }

  @nogc nothrow ubyte[] allocate(size_t n) {
    if (n == 0) return null;
    size_t rounded = _alignUp(n, 8);
    if (rounded > stackSize - _offset) return null;
    ubyte* p = &_buf[0] + _offset;
    _offset = _offset + rounded;
    return p[0 .. n];
  }

  @nogc nothrow int owns(ubyte[] b) const {
    if (b.ptr == null) return 0;
    const(ubyte)* start = &_buf[0];
    const(ubyte)* finish = start + stackSize;
    return (b.ptr >= start && b.ptr < finish) ? 1 : 0;
  }

  @nogc nothrow bool deallocate(ubyte[] b) {
    if (b.ptr == null) return true;
    size_t rounded = _alignUp(b.length, 8);
    ubyte* cur = &_buf[0] + _offset;
    if (b.ptr + rounded == cur) {
      _offset = _offset - rounded;
      return true;
    }
    return false;
  }

  @nogc nothrow bool deallocateAll() {
    _offset = 0;
    return true;
  }
}

// Phobos std.experimental.allocator: StackAllocator
@nogc nothrow unittest {
  static assert(isAllocator!(StackAllocator!64));
  static assert(hasOwns!(StackAllocator!64));

  StackAllocator!64 sa;
  assert(sa.available() == 64);
  int[] xs = makeArray!int(sa, 4); // 16 bytes
  assert(xs.length == 4 && sa.available() == 48);
  xs[0] = 7; xs[3] = 9;
  assert(xs[0] == 7 && xs[3] == 9);
  assert(sa.deallocateAll());
  assert(sa.available() == 64);
}

// --- FallbackAllocator (Primary with automatic Fallback) ---

struct FallbackAllocator(Primary, Fallback) {
  Primary primary;
  Fallback fallback;

  @nogc nothrow ubyte[] allocate(size_t n) {
    ubyte[] res = primary.allocate(n);
    if (res.ptr != null) return res;
    return fallback.allocate(n);
  }

  @nogc nothrow int owns(ubyte[] b) const {
    if (primary.owns(b) == 1) return 1;
    static if (hasOwns!Fallback) {
      return fallback.owns(b);
    } else {
      return 0;
    }
  }

  @nogc nothrow bool deallocate(ubyte[] b) {
    if (primary.owns(b) == 1) {
      static if (hasDeallocate!Primary) {
        return primary.deallocate(b);
      } else {
        return false;
      }
    }
    static if (hasDeallocate!Fallback) {
      return fallback.deallocate(b);
    } else {
      return false;
    }
  }
}

// Phobos std.experimental.allocator: FallbackAllocator!(StackAllocator!64, Mallocator)
@nogc nothrow unittest {
  FallbackAllocator!(StackAllocator!64, Mallocator) alloc;

  // Fits in StackAllocator!64 primary
  ubyte[] small = alloc.allocate(32);
  assert(small.length == 32 && alloc.primary.owns(small) == 1);

  // Exceeds remaining 32 bytes -> transparently served by Mallocator fallback
  ubyte[] big = alloc.allocate(128);
  assert(big.length == 128 && alloc.primary.owns(big) == 0);
  big[0] = 99;
  big[127] = 77;
  assert(big[0] == 99 && big[127] == 77);

  // Deallocation routes each block to its owning allocator
  assert(alloc.deallocate(big));
  assert(alloc.deallocate(small));
  assert(alloc.primary.available() == 64);
}

// --- StatsCollector (transparent instrumentation decorator) ---

struct StatsCollector(Parent) {
  Parent parent;
  size_t numAllocate;
  size_t numAllocateOK;
  size_t numDeallocate;
  size_t bytesUsed;
  size_t bytesAllocated;
  size_t bytesHighWaterMark;

  @nogc nothrow ubyte[] allocate(size_t n) {
    numAllocate = numAllocate + 1;
    ubyte[] res = parent.allocate(n);
    if (res.ptr != null) {
      numAllocateOK = numAllocateOK + 1;
      bytesAllocated = bytesAllocated + n;
      bytesUsed = bytesUsed + n;
      if (bytesUsed > bytesHighWaterMark) {
        bytesHighWaterMark = bytesUsed;
      }
    }
    return res;
  }

  @nogc nothrow bool deallocate(ubyte[] b) {
    numDeallocate = numDeallocate + 1;
    bool ok = parent.deallocate(b);
    if (ok && b.length <= bytesUsed) {
      bytesUsed = bytesUsed - b.length;
    }
    return ok;
  }
}

// Phobos std.experimental.allocator: StatsCollector decorator
@nogc nothrow unittest {
  StatsCollector!Mallocator sc;
  ubyte[] a = sc.allocate(24);
  ubyte[] b = sc.allocate(40);
  assert(sc.numAllocate == 2 && sc.numAllocateOK == 2);
  assert(sc.bytesUsed == 64 && sc.bytesHighWaterMark == 64);
  assert(sc.deallocate(a));
  assert(sc.bytesUsed == 40 && sc.bytesHighWaterMark == 64);
  assert(sc.deallocate(b));
  assert(sc.bytesUsed == 0 && sc.bytesAllocated == 64 && sc.numDeallocate == 2);
}

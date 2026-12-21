/**
 * Minimal `-betterC` container library for d2qbe:
 *   - `Array!T`: Phobos `std.container.array.Array!T`-compatible RAII dynamic array
 *     (`length`, `empty`, `capacity`, `reserve`, `insertBack`, `~=`, `removeBack`,
 *     `clear`, `front`, `back`, `opIndex`, `opIndexAssign`, `opSlice`, `~this`)
 *   - `HashMap!(K, V)`: Open-addressing hash map for compiler symbol tables & caches
 *     (`insert`, `opIndexAssign`, `contains`, `get`, `ptr`, `remove`, `clear`, `~this`)
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.container;

import d2std.algorithm;

extern(C) void* malloc(size_t size);
extern(C) void* calloc(size_t nmemb, size_t size);
extern(C) void* realloc(void* ptr, size_t size);
extern(C) void free(void* ptr);

struct Array(T) {
  T* _ptr;
  size_t _len;
  size_t _cap;

  size_t length() const { return _len; }
  bool empty() const { return _len == 0; }
  size_t capacity() const { return _cap; }

  void reserve(size_t newCap) {
    if (newCap <= _cap) return;
    size_t target = _cap == 0 ? 8 : _cap * 2;
    while (target < newCap) target = target * 2;
    T* next = cast(T*) realloc(_ptr, target * T.sizeof);
    assert(next != null);
    _ptr = next;
    _cap = target;
  }

  void insertBack(T val) {
    if (_len >= _cap) this.reserve(_len + 1);
    _ptr[_len] = val;
    _len = _len + 1;
  }

  void opOpAssign(string op)(T val) {
    static if (op == "~") {
      this.insertBack(val);
    }
  }

  void removeBack() {
    assert(_len > 0);
    _len = _len - 1;
  }

  void clear() {
    _len = 0;
  }

  ref T front() {
    assert(_len > 0);
    return _ptr[0];
  }

  ref T back() {
    assert(_len > 0);
    return _ptr[_len - 1];
  }

  ref T opIndex(size_t i) {
    assert(i < _len);
    return _ptr[i];
  }

  void opIndexAssign(T val, size_t i) {
    assert(i < _len);
    _ptr[i] = val;
  }

  size_t opDollar() const {
    return _len;
  }

  T[] opSlice() {
    return _ptr[0 .. _len];
  }

  T[] opSlice(size_t lo, size_t hi) {
    assert(lo <= hi && hi <= _len);
    return _ptr[lo .. hi];
  }

  ~this() {
    if (_ptr != null) {
      free(_ptr);
      _ptr = null;
      _len = 0;
      _cap = 0;
    }
  }
}

// Phobos std.container.array.Array: insertBack, ~=, removeBack, indexing, slicing
unittest {
  Array!int a;
  assert(a.empty());
  assert(a.length() == 0);

  a.insertBack(30);
  a.insertBack(10);
  a ~= 20;
  assert(!a.empty());
  assert(a.length() == 3);
  assert(a.capacity() >= 3);
  assert(a.front() == 30);
  assert(a.back() == 20);
  assert(a[1] == 10);

  a[1] = 15;
  assert(a[1] == 15);

  sort(a[]);
  assert(a[0] == 15 && a[1] == 20 && a[$ - 1] == 30);
  int[] sub = a[1 .. $];
  assert(sub.length == 2 && sub[0] == 20 && sub[$ - 1] == 30);

  a.removeBack();
  assert(a.length() == 2 && a.back() == 20);
  a.clear();
  assert(a.empty());
}

// Array growth across reallocations
unittest {
  Array!int big;
  foreach (i; 0 .. 40) {
    big ~= i * 2;
  }
  assert(big.length() == 40);
  assert(big[0] == 0);
  assert(big[$ - 1] == 78);
  assert(canFind(big[], 50));
  assert(!canFind(big[], 51));
}

size_t _hm_hash(K)(K key) {
  static if (is(K == string) || is(K == const(char)[]) || is(K == char[])) {
    size_t h = 2166136261;
    foreach (c; key) {
      h = (h ^ cast(size_t) c) * 16777619;
    }
    return h;
  } else {
    size_t x = cast(size_t) key;
    x = (x ^ (x >> 16)) * 73244475;
    x = x ^ (x >> 16);
    return x;
  }
}

struct _HMEntry(K, V) {
  K key;
  V val;
  ubyte state; // 0 = empty, 1 = occupied, 2 = tombstone
}

struct HashMap(K, V) {
  _HMEntry!(K, V)* _entries;
  size_t _cap;
  size_t _len;
  size_t _used;

  size_t length() const { return _len; }
  bool empty() const { return _len == 0; }

  void _rehash(size_t newCap) {
    _HMEntry!(K, V)* oldEntries = _entries;
    size_t oldCap = _cap;

    _entries = cast(_HMEntry!(K, V)*) calloc(newCap, _HMEntry!(K, V).sizeof);
    assert(_entries != null);
    _cap = newCap;
    _len = 0;
    _used = 0;

    foreach (i; 0 .. oldCap) {
      if (oldEntries[i].state == 1) {
        this.insert(oldEntries[i].key, oldEntries[i].val);
      }
    }
    if (oldEntries != null) free(oldEntries);
  }

  void insert(K key, V val) {
    if (_cap == 0) {
      this._rehash(16);
    } else if ((_used + 1) * 10 >= _cap * 7) {
      this._rehash(_cap * 2);
    }
    size_t mask = _cap - 1;
    size_t idx = _hm_hash(key) & mask;
    size_t firstTomb = _cap;
    for (;;) {
      ubyte st = _entries[idx].state;
      if (st == 0) {
        size_t dst = firstTomb < _cap ? firstTomb : idx;
        _entries[dst].key = key;
        _entries[dst].val = val;
        if (_entries[dst].state == 0) _used = _used + 1;
        _entries[dst].state = 1;
        _len = _len + 1;
        return;
      }
      if (st == 1 && _entries[idx].key == key) {
        _entries[idx].val = val;
        return;
      }
      if (st == 2 && firstTomb == _cap) {
        firstTomb = idx;
      }
      idx = (idx + 1) & mask;
    }
  }

  void opIndexAssign(V val, K key) {
    this.insert(key, val);
  }

  long _findSlot(K key) const {
    if (_cap == 0) return -1;
    size_t mask = _cap - 1;
    size_t idx = _hm_hash(key) & mask;
    for (;;) {
      ubyte st = _entries[idx].state;
      if (st == 0) return -1;
      if (st == 1 && _entries[idx].key == key) return cast(long) idx;
      idx = (idx + 1) & mask;
    }
  }

  V* ptr(K key) {
    long slot = this._findSlot(key);
    if (slot < 0) return null;
    return &_entries[cast(size_t) slot].val;
  }

  bool contains(K key) const {
    return this._findSlot(key) >= 0;
  }

  V get(K key, V defaultVal) const {
    long slot = this._findSlot(key);
    if (slot >= 0) return _entries[cast(size_t) slot].val;
    return defaultVal;
  }

  bool remove(K key) {
    if (_cap == 0) return false;
    size_t mask = _cap - 1;
    size_t idx = _hm_hash(key) & mask;
    for (;;) {
      ubyte st = _entries[idx].state;
      if (st == 0) return false;
      if (st == 1 && _entries[idx].key == key) {
        _entries[idx].state = 2;
        _len = _len - 1;
        return true;
      }
      idx = (idx + 1) & mask;
    }
  }

  void clear() {
    foreach (i; 0 .. _cap) {
      _entries[i].state = 0;
    }
    _len = 0;
    _used = 0;
  }

  ~this() {
    if (_entries != null) { free(_entries); _entries = null; }
    _cap = 0;
    _len = 0;
    _used = 0;
  }
}

// HashMap with integer keys: insert, opIndexAssign, get, ptr, remove, rehash
unittest {
  HashMap!(int, int) m;
  assert(m.empty());
  m.insert(10, 100);
  m[20] = 200;
  m[10] = 150;
  assert(m.length() == 2);
  assert(m.contains(10) && m.contains(20) && !m.contains(30));
  assert(m.get(10, -1) == 150);
  assert(m.get(30, -1) == -1);

  int* p = m.ptr(20);
  assert(p != null && *p == 200);
  *p = 250;
  assert(m.get(20, 0) == 250);

  assert(m.remove(10));
  assert(!m.remove(10));
  assert(!m.contains(10) && m.length() == 1);

  foreach (i; 0 .. 32) {
    m[i] = i * 3;
  }
  assert(m.length() == 32);
  assert(m.get(25, -1) == 75);
  m.clear();
  assert(m.empty());
}

// HashMap with string keys (symbol table use case)
unittest {
  HashMap!(string, int) syms;
  syms["foo"] = 1;
  syms["bar"] = 2;
  syms["baz"] = 3;
  assert(syms.length() == 3);
  assert(syms.get("foo", 0) == 1);
  assert(syms.get("bar", 0) == 2);
  assert(syms.get("baz", 0) == 3);
  assert(syms.get("missing", -1) == -1);
  syms["bar"] = 42;
  assert(syms.get("bar", 0) == 42);
  assert(syms.remove("foo"));
  assert(!syms.contains("foo"));
  assert(syms.get("bar", 0) == 42);
}

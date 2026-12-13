private int helper_add(immutable int a, const int b) pure nothrow @nogc @safe {
  return a + b;
}

inout(int)* id_ptr(inout(int)* p) pure nothrow @nogc @safe {
  return p;
}

@nogc nothrow int read_shared(shared(int)* p) {
  return *(cast(int*) p);
}

struct Box {
  private int val;
  public int get() const pure nothrow @nogc @safe {
    return val;
  }
}

immutable int G_IMMUT = 77;

extern (C) int main() {
  immutable int a = 10;
  const int b = 32;
  assert(helper_add(a, b) == 42);
  assert(G_IMMUT == 77);

  int x = 99;
  int* px = id_ptr(&x);
  assert(*px == 99);

  immutable int y = 55;
  immutable(int)* py = id_ptr(&y);
  assert(*py == 55);

  shared int s = 123;
  assert(read_shared(&s) == 123);

  Box box;
  box.val = 88;
  assert(box.get() == 88);

  return 0;
}

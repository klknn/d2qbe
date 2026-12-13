union IntFloat {
  int i;
  float f;
}

union Mixed {
  byte b;
  short s;
  int i;
  long l;
  ubyte[8] bytes;
}

extern (C) int main() {
  static assert(IntFloat.sizeof == 4);
  static assert(IntFloat.alignof == 4);
  static assert(Mixed.sizeof == 8);
  static assert(Mixed.alignof == 8);

  // Type-punning int <-> float (IEEE 754: 1.0f == 0x3F800000 == 1065353216)
  IntFloat u;
  u.f = 1.0f;
  assert(u.i == 1065353216);

  // Copy union by value
  IntFloat u2 = u;
  assert(u2.i == 1065353216);

  u2.i = 1073741824; // 2.0f
  assert(u2.f == 2.0f);

  // Little-endian byte inspection in Mixed union
  Mixed m;
  m.l = 0;
  m.i = 258; // 0x00000102
  assert(m.bytes[0] == 2);
  assert(m.bytes[1] == 1);
  assert(m.bytes[2] == 0);
  assert(m.s == 258);

  // Pointer to union
  Mixed* pm = &m;
  pm.i = 515; // 0x00000203
  assert(m.bytes[0] == 3);
  assert(m.bytes[1] == 2);

  return 0;
}

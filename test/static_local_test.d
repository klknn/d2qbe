int next_id() {
  static int counter = 0;
  counter = counter + 1;
  return counter;
}

int accum(int x) {
  static int total = 100;
  total += x;
  return total;
}

int other_counter() {
  static int counter = 10;
  counter = counter + 5;
  return counter;
}

long static_long_inc() {
  static long v = 1000000;
  v = v + 1;
  return v;
}

extern (C) int main() {
  assert(next_id() == 1);
  assert(next_id() == 2);
  assert(next_id() == 3);

  assert(accum(5) == 105);
  assert(accum(10) == 115);

  // Same static local variable name in another function must not collide
  assert(other_counter() == 15);
  assert(other_counter() == 20);
  assert(next_id() == 4);

  // 64-bit static local
  assert(static_long_inc() == 1000001);
  assert(static_long_inc() == 1000002);

  // Static local array persists across loop iterations
  for (int i = 0; i < 3; i++) {
    static int[3] arr;
    arr[i] = (i + 1) * 10;
    if (i == 2) {
      assert(arr[0] == 10);
      assert(arr[1] == 20);
      assert(arr[2] == 30);
    }
  }

  return 0;
}

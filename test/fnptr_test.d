int op_add(int a, int b) {
  return a + b;
}

int op_mul(int a, int b) {
  return a * b;
}

int apply(int function(int, int) fn, int x, int y) {
  return fn(x, y);
}

alias BinOp = int function(int, int);

struct Handler {
  BinOp cb;
}

extern (C) int main() {
  // Basic function pointer variable and indirect call
  int function(int, int) fp = &op_add;
  assert(fp(3, 4) == 7);

  fp = &op_mul;
  assert(fp(3, 4) == 12);

  // Passing function pointer as parameter
  assert(apply(&op_add, 10, 20) == 30);
  assert(apply(fp, 5, 6) == 30);

  // Alias for function pointer + array dispatch table
  BinOp[2] table;
  table[0] = &op_add;
  table[1] = &op_mul;
  assert(table[0](2, 9) == 11);
  assert(table[1](2, 9) == 18);

  // Function pointer stored in struct field
  Handler h;
  h.cb = &op_mul;
  assert(h.cb(7, 6) == 42);

  // auto inference with &func
  auto fp2 = &op_add;
  assert(fp2(100, 23) == 123);

  return 0;
}

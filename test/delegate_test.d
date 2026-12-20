import core.stdc.stdio;

int apply(scope int delegate(int) dg, int x) {
  return dg(x);
}

int applyTwice(scope int delegate(int) dg, int x) {
  return dg(dg(x));
}

struct Accum {
  int total;
  int add(int d) {
    total += d;
    return total;
  }
}

extern (C) int main() {
  // 1. Non-capturing arrow lambda
  scope int delegate(int) dbl = (int x) => x * 2;
  assert(dbl(21) == 42);
  assert(apply(dbl, 10) == 20);
  assert(applyTwice(dbl, 3) == 12);

  // 2. Inline lambda passed directly to higher-order function
  int offset = 7;
  assert(apply((int x) => x + offset, 35) == 42);

  // 3. Capturing block lambda mutating outer local variable
  int sum = 10;
  scope int delegate(int) bump = (int d) {
    sum += d;
    return sum;
  };
  assert(bump(5) == 15);
  assert(apply(bump, 27) == 42);
  assert(sum == 42);

  // 4. Bound struct member delegate (&obj.method)
  Accum acc;
  acc.total = 100;
  auto m = &acc.add;
  assert(m(15) == 115);
  assert(apply(&acc.add, 5) == 120);
  assert(acc.total == 120);

  // 5. Reassign delegate variable
  dbl = &acc.add;
  assert(dbl(3) == 123);
  assert(acc.total == 123);

  // 6. Untyped arrow lambdas (x => expr and (x) => expr)
  scope int delegate(int) u_dbl = x => x * 2;
  assert(u_dbl(21) == 42);
  assert(apply(x => x + offset, 35) == 42);
  assert(apply((x) => x * 3, 14) == 42);

  printf("Delegate and lambda tests passed!\n");
  return 0;
}

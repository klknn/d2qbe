import core.stdc.stdio;

struct NumList {
  int[4] data;
  int len;

  int opApply(scope int delegate(ref int) dg) {
    for (int i = 0; i < len; i++) {
      int r = dg(data[i]);
      if (r != 0) return r;
    }
    return 0;
  }

  int opApplyReverse(scope int delegate(ref int) dg) {
    for (int i = len - 1; i >= 0; i--) {
      int r = dg(data[i]);
      if (r != 0) return r;
    }
    return 0;
  }
}

struct IndexedPairs {
  int[3] vals;

  int opApply(scope int delegate(int, int) dg) {
    for (int i = 0; i < 3; i++) {
      int r = dg(i, vals[i]);
      if (r != 0) return r;
    }
    return 0;
  }
}

extern (C) int main() {
  NumList nl;
  nl.len = 4;
  nl.data[0] = 10;
  nl.data[1] = 20;
  nl.data[2] = 30;
  nl.data[3] = 40;

  // 1. Basic opApply iteration
  int sum = 0;
  foreach (x; nl) {
    sum += x;
  }
  assert(sum == 100);

  // 2. opApply with break and continue
  int partial = 0;
  foreach (x; nl) {
    if (x == 20) continue;
    if (x == 40) break;
    partial += x;
  }
  assert(partial == 40);

  // 3. opApply with ref mutation
  foreach (ref x; nl) {
    x += 1;
  }
  assert(nl.data[0] == 11 && nl.data[1] == 21 && nl.data[2] == 31 && nl.data[3] == 41);

  // 4. opApplyReverse
  int rev = 0;
  foreach_reverse (x; nl) {
    rev = rev * 100 + x;
  }
  assert(rev == 41312111);

  // 5. Two-argument opApply (index, value)
  IndexedPairs ip;
  ip.vals[0] = 5;
  ip.vals[1] = 10;
  ip.vals[2] = 15;
  int weighted = 0;
  foreach (i, v; ip) {
    weighted += (i + 1) * v;
  }
  assert(weighted == 5 + 20 + 45);

  printf("opApply / opApplyReverse tests passed!\n");
  return 0;
}

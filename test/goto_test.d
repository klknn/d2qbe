int find_pair(int target) {
  int found = 0;
  for (int i = 0; i < 10; i++) {
    for (int j = 0; j < 10; j++) {
      if (i * 10 + j == target) {
        found = i * 100 + j;
        goto done;
      }
    }
  }
  return -1;
done:
  return found;
}

extern (C) int main() {
  // Forward goto skipping dead code
  int x = 1;
  goto skip;
  x = 999;
skip:
  assert(x == 1);

  // Backward goto loop
  int sum = 0;
  int i = 1;
loop_start:
  if (i > 5) goto loop_end;
  sum += i;
  i++;
  goto loop_start;
loop_end:
  assert(sum == 15);

  // Breaking out of nested loops via goto
  assert(find_pair(37) == 307);
  assert(find_pair(999) == -1);

  return 0;
}

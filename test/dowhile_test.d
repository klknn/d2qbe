extern (C) int main() {
  // Executes body at least once even when condition is initially false
  int count = 0;
  do {
    count = count + 1;
  } while (0);
  assert(count == 1);

  // Standard do-while loop
  int sum = 0;
  int i = 1;
  do {
    sum += i;
    i++;
  } while (i <= 5);
  assert(sum == 15);

  // do-while with continue (jumps to condition) and break (exits loop)
  int total = 0;
  int j = 0;
  do {
    j++;
    if (j == 3) continue;
    if (j == 6) break;
    total += j;
  } while (j < 10);
  // j = 1, 2, (skip 3), 4, 5, (break at 6) => 1+2+4+5 = 12
  assert(total == 12);
  assert(j == 6);

  return 0;
}

#!/bin/bash

D2QBE=${D2QBE:-./d2qbe}
QBE=${QBE:-./qbe/qbe}

# ==============================================================================
# Host Platform Resolution
# ==============================================================================
HOST_OS=$(uname -s | tr '[:upper:]' '[:lower:]')
HOST_ARCH=$(uname -m)

case "$HOST_OS" in
  linux*)   HOST_OS="linux" ;;
  darwin*)  HOST_OS="macos" ;;
  msys*|mingw*|cygwin*) HOST_OS="windows" ;;
  *)        HOST_OS="unknown" ;;
esac

case "$HOST_ARCH" in
  x86_64|amd64) HOST_ARCH="x64" ;;
  arm64|aarch64) HOST_ARCH="arm64" ;;
esac

# ==============================================================================
# Target Platform Configuration (Default to Host OS, fallback to x64)
# ==============================================================================
TARGET_ARCH=${TARGET_ARCH:-x86_64}
case "$TARGET_ARCH" in
  x86_64|x64) TARGET_ARCH="x64" ;;
  arm64)      TARGET_ARCH="arm64" ;;
esac
TARGET_OS=${TARGET_OS:-$HOST_OS}

# Default native configuration
CC_CROSS="cc"
RUN_CROSS=""
QBE_ARGS=""
OBJ_EXT="o"
LDC_FLAGS="-betterC"

# Resolve tools and environment based on matrix
if [ "$TARGET_OS" = "windows" ]; then
  OBJ_EXT="obj"
fi

if [ "$TARGET_ARCH" = "arm64" ]; then
  QBE_ARGS="-t arm64"
  OBJ_EXT="arm64.o"
  
  if [ "$HOST_OS" = "linux" ] && [ "$HOST_ARCH" = "x64" ]; then
    # Cross compiling linux-x64 -> linux-arm64 via QEMU
    CC_CROSS="aarch64-linux-gnu-gcc"
    RUN_CROSS="qemu-aarch64 -L /usr/aarch64-linux-gnu/"
    LDC_FLAGS="-mtriple=aarch64-linux-gnu -gcc=aarch64-linux-gnu-gcc -betterC"
  fi
  # (Native ARM64 Linux and macOS targets default to CC="cc" and RUN_CROSS="")
fi

assert_v2() {
  expected="$1"
  input="$2"
  output="$3"

  $D2QBE "$input" | $QBE $QBE_ARGS > tmp.s
  $CC_CROSS -o tmp tmp.s ext.${OBJ_EXT} || { echo "Compilation failed for tmp.s!"; exit 1; }
  actual_output=$($RUN_CROSS ./tmp)
  actual="$?"

  if [ "$actual" = "$expected" ]; then
    echo "SUCCESS"
  else
    echo "FAILED: $expected expected, but got $actual"
    echo "--- Output ---"
    echo "$actual_output"
    echo "--------------"
    exit 1
  fi
  if [ -n "$output" ]; then
    if [ "$actual_output" != "$output" ]; then
      echo "stdout mismatch: $output expected, but got $actual_output"
      exit 1
    fi
  fi
}

assert_compile_fail() {
  input="$1"
  $D2QBE "$input" > /dev/null 2>&1
  actual="$?"
  if [ "$actual" = 0 ]; then
    echo "FAILED: Compilation expected to fail, but succeeded for: $input"
    exit 1
  else
    echo "SUCCESS (compile fail)"
  fi
}

# ==============================================================================
# Modern Phased Integration Tests
# ==============================================================================
assert_v2 0 "$(cat test/arith_test.d)"
assert_v2 0 "$(cat test/control_test.d)"
assert_v2 0 "$(cat test/logical_test.d)"
assert_v2 0 "$(cat test/enum_test.d)"
assert_v2 0 "$(cat test/struct_test.d)"
assert_v2 0 "$(cat test/core_primitives_test.d)"
assert_v2 0 "$(cat test/union_test.d)"
assert_v2 0 "$(cat test/dowhile_test.d)"
assert_v2 0 "$(cat test/goto_test.d)"
assert_v2 0 "$(cat test/qualifiers_test.d)"
assert_v2 0 "$(cat test/fnptr_test.d)"
assert_v2 0 "$(cat test/static_local_test.d)"
assert_v2 0 "$(cat test/ref_test.d)"
assert_v2 0 "$(cat test/ctfe_test.d)"

# ==============================================================================
# Famous Snippets (Collatz, Primes, Queen, Switch, Multidim, Template)
# ==============================================================================
assert_v2 0 "$(cat test/collatz_test.d)"
assert_v2 0 "$(cat test/prime_test.d)"
assert_v2 0 "$(cat test/queen_test.d)"
assert_v2 0 "$(cat test/switch_test.d)"
assert_v2 0 "$(cat test/multidim_test.d)"
assert_v2 0 "$(cat test/template_test.d)"
assert_v2 0 "$(cat test/template_adv_test.d)"
assert_v2 0 "$(cat test/std_traits_test.d)"
assert_v2 0 "$(cat test/delegate_test.d)"
# Run colocated d2std unittests directly via `d2qbe -unittest`
# (sumtype.d imports conv.d & typecons.d; container.d imports algorithm.d)
for d2std_mod in source/d2std/meta.d source/d2std/conv.d source/d2std/typecons.d source/d2std/sumtype.d source/d2std/container.d source/d2std/algorithm.d source/d2std/range.d source/d2std/random.d source/d2std/allocator.d; do
  $D2QBE -unittest "$d2std_mod" > tmp.s
  $QBE $QBE_FLAGS < tmp.s > tmp_qbe.s
  cc -o tmp tmp_qbe.s ext.${OBJ_EXT}
  $RUN_CROSS ./tmp
  if [ "$?" != 0 ]; then
    echo "d2qbe -unittest $d2std_mod failed!"
    exit 1
  fi
done
echo "d2std colocated unittests passed under $D2QBE!"
assert_v2 0 "$(cat test/unpack_test.d)"
assert_v2 0 "$(cat test/const_test.d)"
assert_v2 0 "$(cat test/opapply_test.d)"
assert_v2 0 "$(cat test/ufcs_test.d)"
assert_v2 0 "$(cat test/range_foreach_test.d)"

# DMD 2.114 @__ctfe attribute: CTFE-only, zero runtime codegen, runtime call rejected
assert_v2 0 '
@__ctfe int ctfe_mul3(int x) { return x * 3; }
int ctfe_add7(int x) @__ctfe { return x + 7; }
@__ctfe string ctfe_expr() { return "6" ~ " * " ~ "7"; }
enum int V1 = ctfe_mul3(14);
enum int V2 = ctfe_add7(35);
static assert(V1 == 42 && V2 == 42);
int dual_mode(int x) {
  if (__ctfe) return ctfe_mul3(x);
  return x + 1;
}
static assert(dual_mode(10) == 30);
extern(C) int main() {
  assert(V1 == 42 && V2 == 42);
  assert(mixin(ctfe_expr()) == 42);
  assert(dual_mode(10) == 11);
  assert(!__ctfe);
  return 0;
}
'
# Verify @__ctfe functions emit no QBE IR and reject runtime calls
if $D2QBE '@__ctfe int dead_ctfe(int x) { return x; } extern(C) int main() { return 0; }' | grep -q "^export function.*dead_ctfe"; then
  echo "FAIL: @__ctfe function emitted runtime QBE IR!"
  exit 1
fi
if $D2QBE '@__ctfe int dead_ctfe(int x) { return x; } extern(C) int main() { return dead_ctfe(1); }' > /dev/null 2>&1; then
  echo "FAIL: runtime call to @__ctfe function should fail!"
  exit 1
fi

# Phase 9.5: UFCS range primitives (d2qbe extension over plain structs)
assert_v2 0 '
struct PlainRange { int cur; int end; }
bool empty(PlainRange r) { return r.cur >= r.end; }
int front(PlainRange r) { return r.cur; }
void popFront(ref PlainRange r) { r.cur = r.cur + 1; }
int back(PlainRange r) { return r.end - 1; }
void popBack(ref PlainRange r) { r.end = r.end - 1; }
extern(C) int main() {
  PlainRange r; r.cur = 1; r.end = 5;
  int sum = 0;
  foreach (x; r) { sum = sum + x; }
  assert(sum == 10);
  assert(r.cur == 1 && r.end == 5);
  int rev_acc = 0;
  foreach_reverse (y; r) { rev_acc = rev_acc * 10 + y; }
  assert(rev_acc == 4321);
  return 0;
}
'
assert_v2 0 '
struct UfcsPtrRange { int* p; int n; }
bool empty(UfcsPtrRange r) { return r.n <= 0; }
ref int front(ref UfcsPtrRange r) { return r.p[0]; }
void popFront(ref UfcsPtrRange r) { r.p = r.p + 1; r.n = r.n - 1; }
extern(C) int main() {
  int[3] a; a[0] = 2; a[1] = 4; a[2] = 6;
  UfcsPtrRange r; r.p = &a[0]; r.n = 3;
  foreach (ref x; r) { x = x + 1; }
  assert(a[0] == 3 && a[1] == 5 && a[2] == 7);
  return 0;
}
'

# ==============================================================================
# Death Tests (Assert failure resulting in non-zero exit)
# ==============================================================================
assert_v2 1 "extern(C) int main() { assert(0); return 0; }"

# ==============================================================================
# Compile Failure Tests (TDD)
# ==============================================================================
assert_compile_fail "extern(C) int main() { int x; if (x = 1) {} return 0; }"
assert_compile_fail "extern(C) int main() { int x; int* p = &x; int res = 0 && (*p = 1); return 0; }"
assert_compile_fail "extern(C) int main() { int x = 3; switch (x) { case 3: x = 30; case 4: x = 35; break; default: break; } return 0; }"
assert_compile_fail "extern(C) int main() { int x = 1; int y = x.no_such_ufcs_fn(2); return y; }"
assert_compile_fail "void inc(ref int x) { x = x + 1; } extern(C) int main() { inc(5); return 0; }"
assert_compile_fail "void inc(ref int x) { x = x + 1; } extern(C) int main() { int a = 1; inc(a + 1); return 0; }"
assert_compile_fail "void inc(ref int x) { x = x + 1; } extern(C) int main() { 5.inc(); return 0; }"
assert_compile_fail "struct NotARange { int a; } extern(C) int main() { NotARange nr; foreach (x; nr) {} return 0; }"
assert_compile_fail "struct FwdOnly { int cur; int end; bool empty() { return cur >= end; } int front() { return cur; } void popFront() { cur++; } } extern(C) int main() { FwdOnly r; foreach_reverse (x; r) {} return 0; }"
assert_compile_fail "int fib(int n) { if (n <= 1) return n; return fib(n - 1) + fib(n - 2); } static assert(fib(5) == 999); extern(C) int main() { return 0; }"
assert_compile_fail "int inf() { while (1) {} return 0; } enum X = inf(); extern(C) int main() { return X; }"
assert_compile_fail "extern(C) int ext_fn(); enum X = ext_fn(); extern(C) int main() { return X; }"

# ==============================================================================
# Reference Compiler Verification (LDC)
# ==============================================================================
echo "Running LDC reference compiler verification on all test files..."
for test_file in test/arith_test.d test/control_test.d test/logical_test.d test/enum_test.d test/struct_test.d test/core_primitives_test.d test/union_test.d test/dowhile_test.d test/goto_test.d test/qualifiers_test.d test/fnptr_test.d test/static_local_test.d test/ref_test.d test/ctfe_test.d test/collatz_test.d test/prime_test.d test/queen_test.d test/switch_test.d test/multidim_test.d test/template_test.d test/template_adv_test.d test/std_traits_test.d test/delegate_test.d test/opapply_test.d test/ufcs_test.d test/range_foreach_test.d; do
  echo "Verifying $test_file with LDC..."
  ldc2 -Isource $LDC_FLAGS "$test_file" test/ext.d -of=tmp_ldc_test
  actual_ldc="$?"
  if [ "$actual_ldc" != 0 ]; then
    echo "LDC compilation failed for $test_file"
    rm -f tmp_ldc_test tmp_ldc_test.exe tmp_ldc_test.obj
    exit 1
  fi
  $RUN_CROSS ./tmp_ldc_test
  actual_ldc_exit="$?"
  rm -f tmp_ldc_test tmp_ldc_test.exe tmp_ldc_test.obj
  if [ "$actual_ldc_exit" != 0 ]; then
    echo "LDC execution failed for $test_file with exit code $actual_ldc_exit"
    exit 1
  fi
done
echo "All LDC reference compiler verifications passed!"

echo OK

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
assert_v2 0 "$(cat test/ufcs_test.d)"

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
assert_compile_fail "int fib(int n) { if (n <= 1) return n; return fib(n - 1) + fib(n - 2); } static assert(fib(5) == 999); extern(C) int main() { return 0; }"
assert_compile_fail "int inf() { while (1) {} return 0; } enum X = inf(); extern(C) int main() { return X; }"
assert_compile_fail "extern(C) int ext_fn(); enum X = ext_fn(); extern(C) int main() { return X; }"

# ==============================================================================
# Reference Compiler Verification (LDC)
# ==============================================================================
echo "Running LDC reference compiler verification on all test files..."
for test_file in test/arith_test.d test/control_test.d test/logical_test.d test/enum_test.d test/struct_test.d test/core_primitives_test.d test/union_test.d test/dowhile_test.d test/goto_test.d test/qualifiers_test.d test/fnptr_test.d test/static_local_test.d test/ref_test.d test/ctfe_test.d test/collatz_test.d test/prime_test.d test/queen_test.d test/switch_test.d test/multidim_test.d test/template_test.d test/ufcs_test.d; do
  echo "Verifying $test_file with LDC..."
  ldc2 $LDC_FLAGS "$test_file" test/ext.d -of=tmp_ldc_test
  actual_ldc="$?"
  if [ "$actual_ldc" != 0 ]; then
    echo "LDC compilation failed for $test_file"
    rm -f tmp_ldc_test
    exit 1
  fi
  $RUN_CROSS ./tmp_ldc_test
  actual_ldc_exit="$?"
  rm -f tmp_ldc_test
  if [ "$actual_ldc_exit" != 0 ]; then
    echo "LDC execution failed for $test_file with exit code $actual_ldc_exit"
    exit 1
  fi
done
echo "All LDC reference compiler verifications passed!"

echo OK

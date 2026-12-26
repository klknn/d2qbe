/**
 * Pure `-betterC` `@nogc nothrow` unittest runner for all `d2std` modules under LDC.
 *
 * Under `-betterC`, LDC does not link `ModuleInfo` or the D runtime unittest driver,
 * so this entry point discovers and executes every module's unittests statically via
 * `__traits(getUnitTests, ...)`, proving zero-GC, zero-exception, zero-druntime execution.
 */
module d2std_betterc_unittest;

import d2std.meta;
import d2std.conv;
import d2std.typecons;
import d2std.sumtype;
import d2std.algorithm;
import d2std.range;
import d2std.random;
import d2std.allocator;
import d2std.container;

private template _ModSeq(M...) {
  alias _ModSeq = M;
}

extern(C) int main() @nogc nothrow {
  static foreach (m; _ModSeq!(
      d2std.meta,
      d2std.conv,
      d2std.typecons,
      d2std.sumtype,
      d2std.algorithm,
      d2std.range,
      d2std.random,
      d2std.allocator,
      d2std.container)) {
    static foreach (u; __traits(getUnitTests, m)) {
      u();
    }
  }
  return 0;
}

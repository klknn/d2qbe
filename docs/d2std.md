# `d2std` Design & Phobos Roadmap

`d2std` is `d2qbe`'s Phobos-compatible `-betterC` standard library (`source/d2std/`).
It serves two goals simultaneously:
1. **Practical `-betterC` standard library** usable by both `d2qbe`/`dqbe` (dogfooding) and user programs across Linux, macOS, Windows, and WebAssembly (`wasm32`).
2. **Real-world compiler stress test** driving Phobos-grade templates, traits, range constraints, `const`/`immutable`/`inout`, CTFE, and codegen correctness in `d2qbe`.

---

## Design Principles

1. **Strict `-betterC`, `@nogc`, `nothrow`**:
   - Zero GC allocations, zero exceptions, zero `class`/`interface`/`TypeInfo`/`ModuleInfo`.
   - Every colocated `unittest` block is annotated `@nogc nothrow unittest`.
   - Verified under **both** `ldc2 -betterC -unittest` (via `test/d2std_betterc_unittest.d` using `__traits(getUnitTests, ...)` with zero D runtime) **and** `d2qbe -unittest` (across ARM64, x86_64, and self-hosted `d2qbe`).
2. **Phobos API & Trait Compliance First**:
   - Generic algorithms operate on Phobos ranges constrained by range traits (`isInputRange`, `isForwardRange`, `isBidirectionalRange`, `isRandomAccessRange`, `isInfinite`, `hasLength`, `hasSlicing`, `hasSwappableElements`, `hasAssignableElements`, `hasLvalueElements`, `ElementType`) rather than slice-only (`T[]`) special cases.
   - Range adapters propagate underlying capabilities (`save`, `back`/`popBack`, `length`, `opIndex`, `opSlice`) conditionally via `static if`.
3. **Minimal Dependency Graph (Self-Hosting Friendly)**:
   - `d2std.meta`, `d2std.conv`, `d2std.typecons`, `d2std.algorithm` have **zero** inter-module dependencies (except `sumtype` -> `conv`/`typecons`, `range` -> `typecons`/`algorithm`, `container` -> `algorithm`/`core.stdc.stdlib`).
   - `d2std.algorithm` remains self-contained so `d2qbe` and `dqbe` (including `test/self_host_dqbe.sh`) can dogfood it cleanly.
4. **Colocated Phobos-Style Unittests**:
   - Tests live directly adjacent to each implementation block and cover both positive behavior (slices + custom non-slice range structs) and negative constraint rejection (`static assert(!__traits(compiles, ...))`).

---

## Implemented Modules

| Module | Phobos Equivalent | Key Features |
| :--- | :--- | :--- |
| `d2std.meta` | `std.meta` | `AliasSeq`, `Alias`, `staticIndexOf`, `Erase`, `EraseAll`, `NoDuplicates`, `Replace`, `ReplaceAll`, `Reverse`, `Stride`, `Repeat`, `staticMap`, `Filter`, `allSatisfy`, `anySatisfy` |
| `d2std.conv` | `std.conv` | CTFE `to!string`, runtime/CTFE `to!int`/`to!long`, numeric casts, `parse!T` (uses `if (__ctfe)` for `-betterC` + normal D compatibility) |
| `d2std.typecons` | `std.typecons` | `Tuple!(T...)` (`expand`, `alias expand this`, `opCmp`, `~`), `tuple`, `isTuple`, `Nullable!T`, `nullable` |
| `d2std.sumtype` | `std.sumtype` | `SumType!(Ts...)` (`opAssign`, `opEquals`), `match!(handlers...)` (1/2-arg multiple dispatch), `has!T`, `get!T`, `isSumType`, `canMatch` |
| `d2std.algorithm` | `std.algorithm` + `std.range.primitives` | Slice primitives (`empty`/`front`/`popFront`/`back`/`popBack`/`save`), all 11 range traits, generic constrained `equal`/`equal!pred`, `startsWith`, `endsWith`, `countUntil`, `canFind`, `find`, `any`, `all`, `count`, `reverse`, Introsort `sort`/`sort!less`, lazy `map`/`filter`/`fold`/`sum` |
| `d2std.range` | `std.range` | Zero-allocation lazy ranges with capability propagation & constraints: `iota` (1/2/3-arg + slicing), `repeat` (`isInfinite`), `take`, `drop`, `retro`, `stride`, `chain`, `zip`, `enumerate` |
| `d2std.random` | `std.random` | `isUniformRNG`, `LinearCongruentialEngine` (`MinstdRand0`, `MinstdRand`), `Xorshift32`/`64`/`128`, `Mt19937`, `uniform`, `uniform01`, `randomShuffle`, `choice` |
| `d2std.allocator` | `std.experimental.allocator` | `isAllocator`/`hasDeallocate`/`hasDeallocateAll`/`hasOwns`, `make`/`makeArray`/`dispose`, `NullAllocator`, `Mallocator`, `Region`, `StackAllocator!N`, `FallbackAllocator`, `StatsCollector` |
| `d2std.container` | `std.container` | RAII `Array!T`, open-addressing `HashMap!(K, V)` (with `inout` accessors and `HashMap!(K, void)` zero-value specialization), `HashSet!T` |

---

## Phobos Roadmap

### P00 — Phobos Compliance Audit of Existing Modules (Completed)
- [x] Full Phobos range primitives & 11 range traits (`isInputRange` through `ElementType`)
- [x] Eliminate `T[]`-only implementations in `d2std.algorithm` (`reverse`, `equal`, `find`, `startsWith`, `endsWith`, `any`/`all`/`count`, `sort`/`sort!less`)
- [x] Capability propagation & template constraints on `d2std.range` adapters
- [x] Enforce `@nogc nothrow unittest` + pure `ldc2 -betterC -unittest` execution across all modules

### P0 (Priority S) — Metaprogramming, Random Ranges & Allocators (In Progress)
1. **`d2std.meta`** (`std.meta`): `AliasSeq`, `Alias`, `staticIndexOf`, `Erase`, `EraseAll`, `NoDuplicates`, `Replace`, `ReplaceAll`, `Reverse`, `staticMap`, `Filter`, `allSatisfy`, `anySatisfy`, `Stride`, `Repeat`
2. **`d2std.random`** (`std.random`): `struct` InputRange RNGs (`Xorshift32/64/128`, `Mt19937`, `LinearCongruentialEngine` / `MinstdRand0` / `MinstdRand`), `isUniformRNG`, `uniform`, `uniform01`, `randomShuffle`, `choice`
3. **`d2std.allocator`** (`std.experimental.allocator`): duck-typed `struct` allocators (`Mallocator`, `NullAllocator`, `Region`, `StackAllocator`, `FallbackAllocator`, `StatsCollector`, `Freelist`) + allocator injection into `d2std.container`
4. **`d2std.functional`** (`std.functional`): `not`, `pipe`, `compose`, `unaryFun`, `binaryFun`

### P1 (Priority A) — Dogfooding, Bit/Math Utilities & Operator Coverage
- **`d2std.ascii`**: `isAlpha`, `isDigit`, `isAlphaNum`, `isWhite`, `isHexDigit`, `toLower`, `toUpper` (dogfood in `d2qbe/tokenize.d` & `dqbe/parse.d`)
- **`d2std.bitmanip`**: `BitArray`, `bitsSet`, `swapEndian`, `nativeToBigEndian`, `peek`/`read`/`write`, `bitfields` mixin (dogfood in `dqbe` & Wasm emitter)
- **`d2std.math`** & **`d2std.numeric`**: generic math wrappers over `core.stdc.math`, `gcd`, `lcm`, `dotProduct`, `approxEqual`
- **`d2std.checkedint`** & **`d2std.complex`**: `Checked!(T, Hook)` (`Abort`/`Saturate`/`Wrap`), `Complex!T`
- **`d2std.string`** (allocation-free slice subset): `strip`, `startsWith`, `endsWith`, `indexOf`, `lastIndexOf`, `icmp`, `chomp`

### P2 (Priority B) — Practical Tooling & Showcase
- **`d2std.digest`**: `crc32`, `murmurhash`, `sha256` (dogfood in `d2qbe` template mangling hash)
- **`d2std.datetime.stopwatch`**: cross-platform `StopWatch` / `Duration` (`clock_gettime` / `QueryPerformanceCounter`)
- **`d2std.int128`**, **`d2std.base64`**, **`d2std.utf`**, **`d2std.path`** (slice subset), **`d2std.uuid`**
- **`d2std.json`**: `JSONValue` built on `SumType` + `Array` + `HashMap` + `d2std.allocator` as an end-to-end showcase

### Out of Scope (Incompatible with `-betterC` / Zero-Dependency Policy)
- GC/exception/class/druntime-bound modules: `std.exception`, `std.variant`, `std.signals`, `std.outbuffer`, `std.logger`, `std.concurrency`, `std.parallelism`, `std.regex`, `std.csv`, `std.demangle`, `std.encoding`, `std.uni`, `std.bigint`
- Heavy OS / external C library bindings: `std.file`, `std.process`, `std.socket`, `std.mmfile`, `std.net.*`, `std.uri`, `std.zip`, `std.zlib`, `std.windows.*`
- Deprecated / internal / already covered by `core.stdc.*`: `std.typetuple`, `std.internal.*`, `std.stdint`

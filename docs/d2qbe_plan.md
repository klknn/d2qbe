# Roadmap: Supporting Full betterC D Features in d2qbe

This document outlines the phased roadmap to support the complete `betterC` subset of the D programming language in `d2qbe`, ordered by implementation complexity.

---

## Phase 1: Simple Syntactic Extensions (Completed)
These features require minor updates to the parser and symbol resolution, with zero to minimal changes in the code generator.

### 1.1 `alias` Declarations (Completed)
* **Syntax**: `alias myint = int;`
* **Implementation**: Store aliases in a global name-to-type map. When parsing types, resolve any alias identifier to its target type.

### 1.2 `static assert` (Completed)
* **Syntax**: `static assert(Val == 42);`
* **Implementation**: Parse compile-time expressions, evaluate them to constants immediately, and trigger a compiler error if the value is false.

### 1.3 Type Properties (`.init`, `.alignof`) (Completed)
* **Syntax**: `int.init`, `Point.alignof`
* **Implementation**: Expand the `.sizeof` parser and evaluation logic. `.init` returns the default zero pattern of the type; `.alignof` returns the byte alignment.

### 1.4 Conditional Compilation (`version` & `debug` blocks) (Completed)
* **Syntax**: `version(Posix) { ... }`
* **Implementation**: Simple preprocessor-like filtering in the tokenizer/parser to skip block contents that do not match the compiled version flags.

### 1.5 Type Inference (`auto` declarations) (Completed)
* **Syntax**: `auto x = 12;`
* **Implementation**: Infer the type of the initializer expression during parsing (reusing `get_expr_type` which already exists in `codegen.d`) and assign it to the declared variable.

---

## Phase 2: Moderate Structural Features (Completed)
These features require transforming D syntax into basic pointer/structure operations.

### 2.1 Slices (`T[]` types & slicing syntax) (Completed)
* **Syntax**: `int[] slice = arr[1 .. 3];`
* **Implementation**: Represent a slice internally as a compiler-generated struct `struct Slice { size_t length; T* ptr; }`. Rewrite slice indexing `slice[i]` to `slice.ptr[i]`, and slice operations to struct instantiation.

### 2.2 Member Functions in Structs (Completed)
* **Syntax**: `s.foo()`
* **Implementation**: Parse member functions inside struct blocks. Rewrite calls to member functions `s.foo()` to a global call `foo(&s)`, passing the address of the struct instance as the implicit `this` pointer parameter.

### 2.3 `static if` (Completed)
* **Syntax**: `static if (T.sizeof == 4) { ... }`
* **Implementation**: Parse the conditional compile-time expression, evaluate it, and conditionally parse only the active branch.

### 2.4 Floating Point Support (`float` and `double` types) (Completed)
* **Syntax**: `float f = 1.0f;`
* **Behavior**: In D, floating-point variables (`float`, `double`) are default-initialized to `NaN` (IEEE 754 NaN) if no explicit initializer is provided (and not initialized to `void`).
* **Implementation**:
  - Add `float` and `double` to parsed types.
  - Map `float` to QBE `s` (single) and `double` to QBE `d` (double).
  - Implement NaN constant evaluation and emission (e.g. `$nan` or custom data representation for NaN floating-point values in BSS/data).
  - Implement float arithmetic (`adds`, `addd`, `subs`, etc.) and comparisons.

---

## Phase 3: Advanced Compiler Architecture (Completed)
These features require significant restructuring of name resolution, type validation, or code generation.

### 3.1 Function Overloading (Completed)
* **Syntax**: Multiple functions sharing the same name but different signatures.
* **Implementation**: Implement compiler name mangling based on function parameter signatures (e.g. `_D4fooFia` for `foo(int, char)`). Implement overload resolution to select the correct mangled name during code generation.

### 3.2 Struct Constructors (`this()`) & Destructors (`~this()`) (RAII) (Completed)
* **Syntax**: Automatically cleanup resources when struct goes out of scope.
* **Implementation**: Automatically insert constructor calls during variable initialization, and destructor calls at every scope exit point (such as `return`, `break`, or block end).

### 3.3 Modules & Imports (Completed)
* **Syntax**: `module my_module; import other_module;`
* **Implementation**:
  - Update tokenizer/parser to accept `module` and `import` keywords without failing.
  - Implement import path lookup to locate and parse dependent `.d` files dynamically.
  - Support modular symbol tables and namespace scoping to prevent symbol conflicts.

### 3.4 Compile-Time Function Execution (CTFE) (Optional / Proposed)
* **Syntax**: Evaluating arbitrary functions at compile-time.
* **Implementation**: Write a lightweight AST interpreter inside the compiler to execute subset D code during compilation.

---

## Phase 4: Mini Template Support (Completed)

We will support general template blocks (`template Name(T) { ... }`) and eponymous instantiations (`Name!int`) using a lightweight **token-level substitution and mangling** approach.

### 4.1 Template Declaration Parsing (Completed)
* **Syntax**:
  ```d
  template MyTemplate(T) {
      struct Point {
          T x;
          T y;
      }
  }
  ```
* **Implementation**:
  - Introduce a `TemplateSymbol` table storing registered templates.
  - When parsing `template Name(Params)`, capture the start token and end token of the template body (`{ ... }`), and the parameter names (e.g. `T`). We do *not* build an AST at this stage.

### 4.2 Explicit Instantiation & Substitution (Completed)
* **Syntax**: `MyTemplate!int`
* **Implementation**:
  - When the parser encounters `Name!Arg` (e.g. `MyTemplate!int`):
    1. Look up `MyTemplate` in the `TemplateSymbol` table.
    2. Deep-copy the stored token sequence of the template body.
    3. In the copied token list, replace all identifier tokens matching parameter `T` with the argument token `int`.
    4. Save the current parser `token` stream pointer.
    5. Point the parser `token` stream to the substituted token list.
    6. Recursively parse the declarations inside the block (using the standard parser functions).
    7. Restore the original parser `token` stream.

### 4.3 Eponymous Renaming & Mangling (Completed)
* **Implementation**:
  - Rename the eponymous member (the member matching the template name, e.g., `struct MyTemplate` or `void MyTemplate(...)`) inside the instantiated block to a mangled name `MyTemplate_int` or `MyTemplate_char` to avoid collisions across different instantiations.
  - Resolve the instantiation expression `MyTemplate!int` directly to that mangled name.

---

## Phase 5: Floating Point Support (Completed)
This phase introduces support for D `float` and `double` types and floating-point arithmetic.

### 5.1 Type Parsing & Size/Alignment
* **Syntax**: `float`, `double`
* **Implementation**:
  - Register `float` and `double` as base type names in the parser.
  - Implement size (4 bytes for `float`, 8 bytes for `double`) and alignment (4 for `float`, 8 for `double`) logic in `get_type_size` and `get_type_alignment`.
  - Extend type properties `float.sizeof`, `double.sizeof`, `float.alignof`, `double.alignof`.

### 5.2 Tokenizing and Parsing float/double Literals
* **Syntax**: `3.14`, `1.0f`, `0.5F`, `-2.3e-4`
* **Implementation**:
  - Update the tokenizer to recognize numbers containing a decimal point `.` or exponent (`e`/`E`), optionally suffixed with `f` or `F`.
  - Parse float literals into AST nodes (`NK_num` or introduce `NK_float_num` containing float value representation).
  - Since our AST `Node` struct currently stores `int val`, we can store float constants as strings or double values (e.g. adding a `double float_val` or using string literal storage).

### 5.3 Code Generation for Float Registers & Math
* **Implementation**:
  - Map D `float` to QBE register type `s` (single precision).
  - Map D `double` to QBE register type `d` (double precision).
  - Emit QBE float literals with `s_` and `d_` prefixes (e.g., `s_3.14`).
  - Generate float arithmetic instructions (`add`, `sub`, `mul`, `div`) using `s` or `d` type tags.
  - Generate float comparison instructions (`ceqs`, `ceqd`, `cnes`, `cned`, `clts`, `cltd`, `cles`, `cled`, `cgts`, `cgtd`, `cges`, `cged`).
  - Support casting between integers and floats using QBE conversions (`stosi`, `dtosi`, `swtof`, `sltof`).

---

## Phase 6: Self-Assignments (Completed)
This phase adds support for compound assignment operators to avoid expanding `x = x + y` manually.

### 6.1 Tokenizer Changes (Completed)
- Support tokenizing `+=`, `-=`, `*=`, `/=`, `%=`, `&=`, `|=`, `^=`, `<<=`, `>>=`.

### 6.2 Parser Desugaring (Completed)
- Desugar compound assignment operators at parse-time into a binary operation node combined with an assignment node (e.g. `LHS += RHS` becomes `LHS = LHS + RHS`).

---

## Phase 7: Byte-Sized Function Parameter Safety (Completed)
This phase addresses parameter storage bugs that could cause stack corruption.

### 7.1 Parameter Codegen (Completed)
- Use size-appropriate QBE store instructions (`storeb` for `char` and `bool`) instead of blindly using `storew` to prevent out-of-bounds stack writes.

---

## Phase 8: Frontend SSA Optimization (Completed)
This phase optimizes control-flow expression results by emitting SSA `phi` instructions instead of allocating stack temporaries.

### 8.1 Ternary Phi Optimization (Completed)
- Detect ternary expressions `cond ? then : else` of size <= 8 bytes.
- Direct code generation to emit QBE `phi` instructions (`%res =w phi ...`) inside the join block.

---

## Phase 9: Full `-betterC` Feature Roadmap (Dependency-Ordered)

Phases 9.1–9.2 are complete. Below is the audited, dependency-ordered roadmap for completing the remaining standard D `-betterC` features in `d2qbe`, grounded in the current `source/d2qbe/{config,tokenize,parse,codegen}.d` implementation.

### Dependency Graph & Parallelizable Waves

```mermaid
flowchart LR
  P93["9.3 Complete ref & out"] --> P94["9.4 UFCS"]
  P93 --> P95["9.5 Range foreach"]
  P94 --> P95
  P96["9.6 Primitives, Qualifiers, Unions & Fn Ptrs"] --> P99["9.9 Delegates & Lambdas"]
  P93 --> P99
  P95 --> P910["9.10 opApply foreach"]
  P99 --> P910
  P96 --> P97["9.7 CTFE & static foreach"]
  P97 --> P98["9.8 Advanced Templates & Constraints"]
  P96 --> P911["9.11 extern(C++) Classes & Interfaces"]
```

* **Wave 1 (Independent / Parallelizable)**: **9.3** (Complete `ref`/`out`), **9.4** (UFCS), **9.6** (Primitives, Qualifiers, Unions, Function Pointers, `do-while`/`goto`).
* **Wave 2 (Parallelizable after Wave 1)**: **9.5** (Range-based `foreach`), **9.7** (CTFE & `static foreach`), **9.9** (Delegates & Lambdas), **9.11** (`extern(C++)` Classes & Interfaces).
* **Wave 3 (After Wave 2)**: **9.8** (Advanced Templates & Constraints — needs 9.7), **9.10** (`opApply` `foreach` — needs 9.5 & 9.9).

### Cross-Cutting Constraints (Self-Hosting, Wasm32 & TDD)

1. **Self-Hosting Invariant**: `make test-selfhost` (`test/self_host.sh`) and `make test-selfhost-dqbe` (`test/self_host_dqbe.sh`) compile `source/d2qbe/app.d` with `./d2qbe`, assemble with `qbe/qbe` / `./dqbe`, and run `./test/run.sh` with the self-hosted binary.
   * All compiler code in `source/d2qbe/*.d` **must stay within the already-bootstrapped D subset** (no GC, no dynamic arrays in compiler tables, use fixed-size arrays with `config.d` `MAX_*` bounds or `calloc`, no closures/new features in compiler source until bootstrapped).
   * Keep `config.d` table limits (`MAX_FUNCTIONS`, `MAX_STRUCTS`, `MAX_TEMPLATES`, `MAX_CODE`, `MAX_LOCALS`, etc.) sized to avoid overflows during self-hosting.
2. **Dual-Target Layout (`Native64` & `Wasm32`)**: Never hardcode `8` or QBE `l` for pointers, slices, delegates, or vtables. Always use `target_pointer_size()` (`parse.d`) and `qbe_address_type()` (`codegen.d`).
3. **TDD Workflow (per phase)**:
   * Write failing frontend `unittest` blocks in `source/d2qbe/{tokenize,parse,codegen}.d` first and run `MACOSX_DEPLOYMENT_TARGET=15.0 make unittest-frontend` (macOS requires `MACOSX_DEPLOYMENT_TARGET=15.0` for `ldc2`).
   * Add end-to-end execution cases in `test/run.sh` and verify `MACOSX_DEPLOYMENT_TARGET=15.0 make test-integration` (and `test-integration-dqbe` / `test-dqbe-wasm`).
   * Verify `MACOSX_DEPLOYMENT_TARGET=15.0 make test-selfhost` stays green before closing each phase.

---

### 9.1 `foreach` and `foreach_reverse` Loops (Completed)
* **Syntax**: `foreach (elem; array)`, `foreach (i, elem; slice)`, or `foreach (i; start .. end)`
* **Description**: Idiomatic iteration loops over arrays, pointers/ranges, and slices.
* **Implementation**: Lowered `foreach` and `foreach_reverse` loops in the parser directly to standard `for` loops (`NK_for_`) at parse-time. Resolves static arrays and slices properly, bypassing static array copying issues by using direct pointer referencing where applicable. Added support for range syntax `start .. end` by parsing boundary expressions and generating simple loop indices.

### 9.2 `scope(...)` Statements (Completed)
* **Syntax**: `scope(exit) cleanup();`
* **Description**: Registering arbitrary cleanup/post-execution statements at scope exit.
* **Implementation**: Implemented `scope(exit)` by parsing the statement and pushing it onto a unified cleanup stack (`active_raii_stack`) in the code generator. The cleanups are automatically generated in reverse order at block exit and return statements. `scope(success)` and `scope(failure)` are disallowed and trigger compile-time errors to strictly match standard D `-betterC` compilers (like LDC).

---

### 9.3 Complete Reference Parameters, Variables & Returns (`ref` / `out`) (Partially Implemented)
* **Audit of Current State**:
  * *Already present*: `"ref"` keyword (`tokenize.d`), `Type.is_ref` (`parse.d`), `ref` parameter parsing (`parse_function`) and mangling (`mangle_function_name`), `foreach (ref x; arr)` parsing (`parse_foreach`), `auto ref` inference (`collect_locals`), `gen_addr` dereferencing for `t.is_ref`, `NK_funcall` passing `gen_addr` for `ref` params, and `NK_defun` pointer slot allocation.
  * *Missing / Buggy*:
    1. Standalone local `ref` declarations (`ref int r = x;`, `ref auto r = x;`) are not parsed in `stmt()` / `is_decl_statement()`.
    2. `ref` return types (`ref int getRef(ref int x)`) are not parsed or lowered (returning address + lvalue-compatible call result).
    3. `resolve_overload()` (`codegen.d`) ignores `t.is_ref`, causing overload score mismatches when passing pointer-typed `ref` args.
    4. `NK_var_decl` (`codegen.d`) checks struct/slice copy before `t.is_ref`, breaking `foreach (ref Struct s; arr)` and `ref Struct r = s;`.
    5. `gen_addr` and `NK_var_decl` hardcode `=l`/`loadl`/`storel` for `is_ref`, breaking `Wasm32`.
    6. `out` parameter qualifier (default-initialized to `.init` on callee entry, passed by pointer like `ref`).
* **Touch Points**:
  * `source/d2qbe/tokenize.d`: Add `"out"` keyword.
  * `source/d2qbe/parse.d`: `is_decl_statement()`, `stmt()` (local `ref`), `parse_top_level()` / `parse_function()` (`ref` return type + `out` params), `Type` (optional `is_out` flag or lowered to `is_ref` + entry zeroing).
  * `source/d2qbe/codegen.d`: `resolve_overload()` (treat `t.is_ref` as address type), `NK_var_decl` (check `t.is_ref` before struct/slice copy), `gen_addr()` (support `NK_funcall` returning `ref`, use `qbe_address_type()`), `NK_return_` (return `gen_addr(node.lhs)` for `ref` return functions), `NK_defun` (zero-init `out` params on entry).
* **Self-Hosting Notes**: Keep `Type` POD and small; do not change ABI of non-`ref` parameters.
* **TDD Verification**:
  * Unit tests: parsing `ref int r = x;`, `ref int f(ref int a)`, `void g(out int x)`, `resolve_overload` distinguishing `int` vs `ref int`.
  * Integration (`test/run.sh`): mutating `ref` scalar/struct params, `foreach (ref x; arr)` on scalars and structs, `ref` return used as lvalue (`getRef(x) = 42;`), `out` param zero-init + mutation.

---

### 9.4 Uniform Function Call Syntax (UFCS)
* **Syntax**: `value.func(b)` -> `func(value, b)` and paren-less property UFCS `value.prop` -> `prop(value)`.
* **Audit of Current State**:
  * `primary()` (`parse.d`) lowers `a.f(b)` to `NK_funcall` with `lhs = NK_dot(a, f)`.
  * `gen` (`NK_funcall`, `codegen.d`) only looks up `_D_struct_<Type>_<f>` and always passes `this` by pointer; `get_expr_type` (`NK_funcall`) crashes when `node.lhs != null` because `node.ident` is null; `NK_dot` errors on non-struct/non-slice receivers.
* **Touch Points**:
  * `source/d2qbe/parse.d`: `primary()` (support chained UFCS and optional `a.func!T(b)` template calls on postfix `.`).
  * `source/d2qbe/codegen.d`:
    * `gen` (`NK_funcall`): First check struct member `_D_struct_<lt.name>_<method>`. If not found, fall back to free function `<method>` with receiver prepended as argument 0 (passing by value via `gen(node.lhs.lhs)` unless param 0 is `ref`, in which case pass `gen_addr(node.lhs.lhs)`).
    * `get_expr_type()` & `infer_type()`: Resolve return type of both member calls (`node.lhs != null`) and UFCS free calls; in `NK_dot`, if no struct field / built-in property matches, check for 1-arg free function (or 0-arg struct method) for paren-less property calls (`r.empty`, `r.front`).
    * `gen` (`NK_dot`): Emit call when `NK_dot` resolves to a 0-arg member function or 1-arg UFCS free function.
* **Self-Hosting Notes**: Built-in properties (`.sizeof`, `.alignof`, `.init`, `.length`, `.ptr`) and struct fields/methods must always take precedence over UFCS free functions so existing compiler code is unaffected.
* **TDD Verification**:
  * Unit tests: `get_expr_type` on chained method/UFCS calls, member-vs-UFCS precedence.
  * Integration (`test/run.sh`): primitive UFCS (`5.square()`), struct UFCS (`p.norm()`), `ref` UFCS (`x.inc()`), chained UFCS (`x.add(1).mul(2)`), paren-less property UFCS (`arr.first`).

---

### 9.5 Range-Based `foreach` Iteration
* **Dependencies**: Phase 9.3 (`ref`), Phase 9.4 (UFCS & paren-less `.empty`/`.front`).
* **Syntax**: `foreach (elem; range)` / `foreach_reverse (elem; bidir_range)` calling `.empty`, `.front`, `.popFront()` (and `.back`, `.popBack()` for reverse).
* **Audit of Current State**: `parse_foreach()` (`parse.d`) eagerly lowers all non-`..` `foreach` loops to `.length` + `arr[i]` at parse time, where aggregate types are not yet known.
* **Touch Points**:
  * `source/d2qbe/parse.d`: Add `NodeKind.NK_foreach` (storing loop variable `ident`/`type`/`is_ref`, optional index var, `is_reverse`, aggregate `expr`, and `body` stmt). Keep `start .. end` numeric range lowering in `parse_foreach()`, and emit `NK_foreach` for aggregate expressions.
  * `source/d2qbe/codegen.d`:
    * `collect_locals()`: Collect loop variable(s) (inferring element type from array/slice or `.front`/`.back` return type) and body locals.
    * `gen` (`NK_foreach`): Inspect `get_expr_type(agg)`:
      * If static array or slice: emit index loop (preserving existing behavior + `ref` support).
      * If struct with `opApply` / `opApplyReverse`: dispatch to Phase 9.10 lowering.
      * Otherwise (InputRange / BidirectionalRange struct or UFCS range): copy range into a hidden local `__range`, emit `while (!__range.empty) { auto elem = __range.front; body; __range.popFront(); }` (or `.back`/`.popBack()` for `foreach_reverse`), ensuring `continue` still advances via `.popFront()`/`.popBack()` and `break` exits cleanly.
* **Self-Hosting Notes**: Introducing `NK_foreach` also fixes nested/complex aggregate expressions without adding fragile parse-time type inference.
* **TDD Verification**:
  * Unit tests: `NK_foreach` AST construction and local/type collection.
  * Integration (`test/run.sh`): custom `struct Counter` InputRange with `empty`/`front`/`popFront`, BidirectionalRange with `foreach_reverse`, UFCS range primitives on a plain struct, `break`/`continue` inside range `foreach`.

---

### 9.6 Standard `-betterC` Primitives, Qualifiers, Unions, Function Pointers & Control-Flow Gaps
* **Dependencies**: None (parallelizable with 9.3 and 9.4; foundational for 9.7, 9.9, 9.11).
* **Audit of Missing Standard `-betterC` Features**:
  1. **Primitive types & integer ops**: `byte` (1B signed), `short` (2B signed), `long` (8B signed), `ulong` (8B unsigned), `ptrdiff_t`, `wchar` (2B), `dchar` (4B). Currently `emit_load`/`emit_store` lack 8-byte integer `loadl`/`storel` and signed 1B/2B `loadsb`/`loadsh`; `gen_binop`/`gen_comparison` lack unsigned ops (`udiv`, `urem`, `cult*`, `cule*`, `cugt*`, `cuge*`, `shr`).
  2. **Qualifiers & attributes**: `immutable`, `inout`, `shared` in `parse_type` (parsed/accepted like `const`); function/decl attributes (`private`, `public`, `package`, `export`, `nothrow`, `pure`, `@nogc`, `@safe`, `@trusted`, `@system`) parsed and accepted without error.
  3. **`union` declarations**: Struct-like aggregate where every member has `offset = 0`, `size = max(member.size)` rounded to `alignment = max(member.align)`.
  4. **Function pointers**: `int function(int, int) fp = &add; fp(1, 2);` — QBE supports indirect `call %reg(...)`.
  5. **Control-flow & expression gaps**: `do { ... } while (cond);`, `goto label;` + labels, `typeof(expr)` in `parse_type`, `void` initializer (`int x = void;`), `static` local variables (lowered to mangled global data), and default struct literal construction `Point(1, 2)` when no explicit `this(...)` constructor is defined.
* **Touch Points**:
  * `source/d2qbe/tokenize.d`: Add keywords `union`, `function`, `immutable`, `inout`, `shared`, `do`, `goto`, `typeof`, `private`, `public`, `package`, `export`, `nothrow`, `pure`, and `@` attribute handling.
  * `source/d2qbe/parse.d`: `init_types()`, `get_type_size()`, `get_type_alignment()`, `parse_type()` (qualifiers, `typeof`, `Ret function(Args)`), `parse_union()` (reusing `StructType` with `is_union` flag), `stmt()` (`do-while`, `goto`, labels, `static` locals, `= void`).
  * `source/d2qbe/codegen.d`: `emit_load()`/`emit_store()` (`loadsb`/`loadsh`/`loadl`/`storel`), signed vs unsigned `gen_binop`/`gen_comparison`, indirect `NK_funcall` when callee is a function pointer variable/expr, default member-wise struct literal init.
* **Self-Hosting Notes**: Keep `Type` extension minimal (e.g., `bool is_fn_ptr`, `Type* fn_ret_type` or index into a fixed `FnType[MAX_FN_TYPES]` table in `config.d` so `Type` stays small and non-recursive!).
* **TDD Verification**:
  * Unit tests: sizes/alignments of `byte`/`short`/`long`/`ulong`, `union` layout (all offsets 0), function pointer type parsing, `do-while` AST.
  * Integration (`test/run.sh`): 64-bit `long`/`ulong` math, signed `byte`/`short` sign-extension, `union` type-punning (`int`/`float`), function pointer callbacks & tables, `do-while` with `break`/`continue`, `static` local persistence, default struct literal `Point(3, 4)`.

---

### 9.7 Compile-Time Function Execution (CTFE) & `static foreach`
* **Dependencies**: Phase 9.6 (full primitive integer/type support).
* **Syntax**: `enum val = fib(10);`, `static assert(fact(5) == 120);`, `static if (isPowerOf2(N))`, `static foreach (i; 0 .. 4) { ... }`.
* **Audit of Current State**: `eval_const_expr()` (`parse.d`) only folds arithmetic/comparison/bitwise ops on `NK_num`. `parse_enum()` only accepts `expect_number()`.
* **Touch Points**:
  * `source/d2qbe/ctfe.d` (new self-hostable module, added to `Makefile` `OBJS` and `unittest-frontend`):
    * Lightweight AST interpreter (`CtfeValue` tagged union: `int`/`long`/`double`/pointer/struct-bytes, fixed-size `CtfeFrame` stack with `MAX_CTFE_DEPTH` and `MAX_CTFE_STEPS` cycle guard).
    * Evaluates `NK_num`, `NK_float_num`, `NK_lvar`, `NK_var_decl`, `NK_assign`, `NK_block`, `NK_if_`, `NK_while_`, `NK_for_`, `NK_return_`, `NK_funcall` (looking up parsed `NK_defun` nodes in `code[]`), arithmetic/comparison/logical/ternary ops, and simple local arrays/structs.
  * `source/d2qbe/parse.d`:
    * Wire `eval_const_expr()` to delegate `NK_funcall` and complex expressions to `ctfe_eval()`.
    * Upgrade `parse_enum()` and static array dimension parsing in `parse_type()` to call `eval_const_expr()`.
    * Add `parse_static_foreach(bool is_top_level)` in `parse_top_level()` and `stmt()`: capture body token range, evaluate bounds via `eval_const_expr()`, and replay token-substituted copies (reusing the template token-substitution pattern) for each iteration.
* **Self-Hosting Notes**: `ctfe.d` must use only fixed-size arrays / `calloc` and simple structs (no D exceptions, no GC, no associative arrays). Keep `MAX_CTFE_STEPS` (e.g., 100,000) to guarantee termination.
* **TDD Verification**:
  * Unit tests: `ctfe_eval` on recursive `fib(10)`, loop-based `sum(10)`, struct mutation in CTFE, cycle-limit error.
  * Integration (`test/run.sh`): `enum N = fact(6); int[N] arr;`, `static assert(gcd(48, 18) == 6);`, `static foreach (i; 0 .. 4)` generating code at both statement and top-level scope.

---

### 9.8 Advanced Templates & Constraints
* **Dependencies**: Phase 9.7 (CTFE for value parameters and `if (...)` constraints).
* **Syntax**: `template Map(K, V)`, `struct Vec(T, int N)`, `T add(T)(T a, T b)`, `template Foo(T) if (is(T == int))`, variadic `Args...`.
* **Audit of Current State**: `TemplateSymbol` (`parse.d`) stores only a single `const(char)* param_name`. Only `template Name(T) { ... }` with one explicit type argument is supported; no shorthand `struct`/`function` templates, no value params, no constraints, no `is(...)` expressions.
* **Touch Points**:
  * `source/d2qbe/config.d`: Add `MAX_TEMPLATE_PARAMS = 8`.
  * `source/d2qbe/tokenize.d`: Add `"is"` keyword.
  * `source/d2qbe/parse.d`:
    * Expand `TemplateSymbol` to store `param_count`, `param_names[MAX_TEMPLATE_PARAMS]`, `param_kinds` (`TypeParam`, `ValueParam`, `AliasParam`, `VariadicParam`), optional `constraint_start`/`constraint_end` tokens, and `is_shorthand` flag.
    * Support shorthand declarations in `parse_struct()` (`struct Pair(A, B) { ... }`) and `parse_function()` (`T max(T)(T a, T b) { ... }`).
    * Parse `is(T == U)` and `is(T)` inside `primary()` / `eval_const_expr()`.
    * Upgrade `resolve_template_instantiation()`, `mangle_template_name()`, and `copy_and_substitute()` to handle comma-separated multi-arg lists `!(int, 4)`, substitute all parameters, evaluate `if (...)` constraints via `eval_const_expr()` (selecting matching overload/specialization), and support IFTI (implicit function template instantiation `add(1, 2)` by inferring `T` from argument types in `codegen.d` or parser).
* **Self-Hosting Notes**: Token-level substitution must continue to avoid mutating the original template token stream; instantiate each unique mangled specialization at most once.
* **TDD Verification**:
  * Unit tests: multi-param `TemplateSymbol`, value-param substitution (`Vec!(int, 4)`), `is(int == int)` / `is(int == float)`, constraint filtering.
  * Integration (`test/run.sh`): `struct Pair(K, V)`, `struct FixedArray(T, int N)`, shorthand function template `T clamp(T)(T v, T lo, T hi)`, constrained template overloads (`if (is(T == int))` vs `if (is(T == double))`).

---

### 9.9 Delegates & Lambda Functions
* **Dependencies**: Phase 9.3 (`ref`), Phase 9.6 (Function Pointers).
* **Syntax**: `int delegate(int) dg = (int x) => x + 1;`, `scope dg = (int x) { return x + captured; };`, `auto m = &obj.method;`.
* **Audit of Current State**: `"scope"` is tokenized only for `scope(exit)`; `"delegate"` and `"=>"` are not tokenized; no closure capture or 2-word delegate ABI exists.
* **Touch Points**:
  * `source/d2qbe/tokenize.d`: Add `"=>"` multi-punct token (before `"="`) and `"delegate"` keyword.
  * `source/d2qbe/parse.d`:
    * `parse_type()`: Parse `Ret delegate(Params...)` (recording in `FnType` table with `is_delegate = true`) and `scope` storage class on delegate params/locals.
    * `primary()`: Parse lambda literals `(Params) => expr`, `(Params) { stmts }`, and `delegate Ret(Params) { ... }`; add `NodeKind.NK_lambda`.
    * `unary()` (`&`): Detect `&obj.method` to build a bound member delegate (`NodeKind.NK_member_delegate`).
  * `source/d2qbe/codegen.d`:
    * **ABI Layout**: Delegate is `{ void* ptr; void* funcptr; }`, size `2 * target_pointer_size()`, alignment `target_pointer_size()` (16B on `Native64`, 8B on `Wasm32`).
    * **Lambda Lowering**: Collect free variables referenced inside `NK_lambda`.
      * Non-capturing: emit top-level helper function `fn(void* __ctx, params...)`, construct delegate `{ null, &$__lambda_N }`.
      * Capturing: synthesize stack-allocated capture struct storing pointers to captured outer locals (allowing mutation), emit helper function taking `void* __ctx`, construct delegate `{ &__env, &$__lambda_N }`. Enforce `-betterC` no-GC rule: reject returning a capturing delegate that escapes its defining stack frame (require `scope` or non-escaping call argument).
    * **Invocation**: Load `ptr` (offset `0`) and `funcptr` (offset `target_pointer_size()`), emit indirect QBE `call %funcptr(<addr_t> %ptr, args...)`.
* **Self-Hosting Notes**: Hoisted lambda `NK_defun`s must be emitted outside the enclosing QBE function (e.g., appended to a deferred emission list flushed after the current function).
* **TDD Verification**:
  * Unit tests: tokenizing `=>`, parsing `int delegate(int)`, `NK_lambda` free-variable detection, delegate size on `Native64` (16) vs `Wasm32` (8).
  * Integration (`test/run.sh`): non-capturing lambda passed to higher-order `scope` delegate param, capturing lambda mutating outer local, bound struct method delegate `&s.add`, Wasm32 delegate test.

---

### 9.10 `opApply` / `opApplyReverse` Delegate-Based `foreach` Loops
* **Dependencies**: Phase 9.3 (`ref`), Phase 9.5 (`NK_foreach`), Phase 9.9 (Delegates & `scope` capturing lambdas).
* **Syntax**: `foreach (x; custom_struct) { ... }` / `foreach (i, ref x; custom_struct)` calling `int opApply(scope int delegate(ref T) dg)`.
* **Touch Points**:
  * `source/d2qbe/codegen.d`:
    * In `gen` (`NK_foreach`): When the aggregate is a struct with a registered `_D_struct_<Name>_opApply` (or `_opApplyReverse` for `foreach_reverse`), synthesize a `scope` lambda body function `int __opApply_body_N(void* __ctx, <loop params>)`:
      * Capture all outer locals used in the loop body via a stack context struct.
      * Inside the synthesized body: `continue` -> `return 0;`, `break` -> `return 1;`, `return expr;` -> store `expr` into context slot + `return 2;`.
      * At normal body fallthrough -> `return 0;`.
    * Emit `int __res = agg.opApply(dg);` and if `__res == 2`, load saved return value and emit `ret` (running active `scope(exit)` / RAII cleanups).
* **Self-Hosting Notes**: Ensure `push_loop`/`pop_loop` inside synthesized `opApply` bodies maps `break`/`continue` to the callback return codes rather than outer loop labels.
* **TDD Verification**:
  * Unit tests: detecting `opApply` vs Range vs array in `NK_foreach`, `break`/`continue`/`return` code mapping.
  * Integration (`test/run.sh`): custom struct with `opApply`, `foreach (ref x; custom)` mutation, `opApplyReverse`, early `break`, `continue`, and `return` from inside `opApply` loop.

---

### 9.11 `extern(C++)` Classes & Interfaces
* **Dependencies**: Phase 9.6 (Qualifiers, Function Pointers, full primitives).
* **Syntax**: `extern(C++) interface IShape { int area(); }`, `extern(C++) class Rect : IShape { override int area() { ... } }`.
* **Audit of Current State**: `parse_type()` and `parse_top_level()` hardcode `extern(C)` (`tok.len == 1 && tok.str[0] == 'C'`). No `class`, `interface`, `override`, `super`, or vtable dispatch exists.
* **Touch Points**:
  * `source/d2qbe/tokenize.d`: Add keywords `class`, `interface`, `override`, `final`, `abstract`, `super`. (Note: `++` is already a single `TK_reserved` token `"++"`; `extern(C++)` tokenizes as `extern`, `(`, `C`, `++`, `)`.)
  * `source/d2qbe/config.d`: Add `MAX_CLASSES = 50`, `MAX_VTABLE_SLOTS = 32`.
  * `source/d2qbe/parse.d`:
    * Accept `extern(C++)` in `parse_top_level()` and `parse_type()`.
    * Add `ClassType` table (inheriting fields + vtable slot list from base class/interfaces, tracking `is_interface`, `base_name`, `vtable_methods[]`).
    * Register class/interface names as reference types (`is_class_ref = true`, pointer-sized on stack/params; `new` is disallowed under `-betterC` — instances are constructed via stack/malloc/placement or `extern(C++)` factory functions).
    * Parse `class Name : Base { ... }` and `interface Name { ... }`, populating vtable slots (`override` replaces base slot; new virtual methods append).
  * `source/d2qbe/codegen.d`:
    * Emit static vtable globals: `data $__vtable_<Class> = { <addr_t> $method0, ... }`.
    * Class layout: offset `0` holds hidden `__vptr` (`target_pointer_size()`), followed by base fields, then derived fields. Initialize `__vptr` in constructors (and provide a helper/placement init path).
    * Virtual method calls: load `__vptr` from `obj`, load function pointer at `slot * target_pointer_size()`, emit indirect `call %fn(<addr_t> %obj, args...)`. Non-virtual (`final`) calls dispatch directly.
    * Support `extern(C++)` symbol mangling subset for interop with C++ object files.
* **Self-Hosting Notes**: Keep `StructType` and `ClassType` cleanly separated so existing compiler structs retain zero-overhead value semantics (no hidden `__vptr`).
* **TDD Verification**:
  * Unit tests: `extern(C++)` token parsing, vtable slot inheritance/override layout, `ClassType` field offsets (starting after `__vptr`).
  * Integration (`test/run.sh`): `extern(C++) interface` + two implementing `extern(C++) class`es with polymorphic virtual dispatch through base pointer, `override` calling derived method, `final` direct call, and `Wasm32` vtable layout check.




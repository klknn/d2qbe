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

## Phase 9: Future betterC Extensions (Unsupported)
These standard D `betterC` features are currently not implemented in `d2qbe`.

### 9.1 `foreach` and `foreach_reverse` Loops (Completed)
* **Syntax**: `foreach (elem; array)`, `foreach (i, elem; slice)`, or `foreach (i; start .. end)`
* **Description**: Idiomatic iteration loops over arrays, pointers/ranges, and slices.
* **Implementation**: Lowered `foreach` and `foreach_reverse` loops in the parser directly to standard `for` loops (`NK_for_`) at parse-time. Resolves static arrays and slices properly, bypassing static array copying issues by using direct pointer referencing where applicable. Added support for range syntax `start .. end` by parsing boundary expressions and generating simple loop indices.

### 9.2 `scope(...)` Statements (Completed)
* **Syntax**: `scope(exit) cleanup();`
* **Description**: Registering arbitrary cleanup/post-execution statements at scope exit.
* **Implementation**: Implemented `scope(exit)` by parsing the statement and pushing it onto a unified cleanup stack (`active_raii_stack`) in the code generator. The cleanups are automatically generated in reverse order at block exit and return statements. `scope(success)` and `scope(failure)` are disallowed and trigger compile-time errors to strictly match standard D `-betterC` compilers (like LDC).

### 9.3 Reference Parameters & Variables (`ref`)
* **Syntax**: `void foo(ref int x)` and `foreach (ref x; array)`
* **Description**: Passing parameters by reference and defining variables that alias existing memory locations.
* **Proposed Implementation**: Lower `ref` parameters to pointer types (e.g. `T*`) under the hood, and rewrite accesses to `ref` variables in the code generator to implicitly dereference them (e.g. rewriting `NK_lvar` occurrences to `NK_deref`).

### 9.4 Uniform Function Call Syntax (UFCS) (Completed)
* **Syntax**: `value.process()` calling `process(value)`
* **Description**: Universal calling conventions for free-standing functions.
* **Implementation**: Resolved `a.func(b)` (and optional-parens `a.func`) in `codegen.d` by checking built-in properties (`.sizeof`, `.init`, `.alignof`, `.length`, `.ptr`) and struct member functions first, then falling back to overloaded free-standing functions `func(a, b)` for scalars, pointers, structs (by value and `ref`), and slices. Updated `tokenize.d` so integer literal receivers (e.g. `5.add(2)`) tokenize cleanly, and updated `get_expr_type`/`infer_type` for chained UFCS calls and `auto` inference.

### 9.5 Range-Based `foreach` Iteration
* **Syntax**: `foreach (elem; range_struct)` calling `.empty`, `.front`, and `.popFront()`
* **Description**: Support iterating over structs that define standard D range primitives, utilizing UFCS if primitives are free functions.
* **Proposed Implementation**: If a `foreach` statement is used with a struct that does not implement `opApply`, lower the statement in the parser to a loop utilizing `.empty`, `.front`, and `.popFront()` (or `.back` and `.popBack()` for `foreach_reverse`).

### 9.6 Compile-Time Function Execution (CTFE) & Static Loops
* **Syntax**: `enum size = calculateSize(12);` and `foreach (sym; AliasSeq!(...))`
* **Description**: Compiling and evaluating standard user-defined functions and static loops over sequences at compile-time.
* **Proposed Implementation**: Integrate a simple AST interpreter that can evaluate D expression nodes and statement nodes before code generation. For static loop iteration, statically duplicate the loop body once per sequence element.

### 9.7 Advanced Templates & Constraints
* **Syntax**: `template Map(K, V)`, `template Stack(T) if (is(T == int))`
* **Description**: Multi-parameter templates, template specializations, constraints, and variadic template arguments.
* **Proposed Implementation**: Expand `TemplateSymbol` to hold list arrays of parameter names/types, expand substitution parsing to map multiple argument types, and support parser-level condition checking for constraints.

### 9.8 C++ Classes & Interfaces
* **Syntax**: `extern(C++) class MyClass : BaseInterface { ... }`
* **Description**: GC-free classes, single/multiple inheritance, and virtual function polymorphism compatible with C++ ABI.
* **Proposed Implementation**: Implement vtable layout structures, reference pointer syntax, implicit `this` pointer routing, and vtable lookups for virtual method calls.

### 9.9 Delegates & Lambda Functions
* **Syntax**: `int delegate(int) dg = (x) => x + 1;` and `scope` variable declarations.
* **Description**: Support for delegate types (context pointer + function pointer), anonymous function literals, and stack-allocation constraints for non-escaping closures (`scope`).
* **Proposed Implementation**: Parse delegates as 16-byte structures in codegen, compile lambdas to local static functions, and verify `scope` storage constraints to prevent dynamic heap allocations.

### 9.10 `opApply` Delegate-Based `foreach` Loops
* **Syntax**: `foreach (x; custom_struct) { ... }` utilizing `int opApply(scope int delegate(ref T) dg)`
* **Description**: Support for struct-defined aggregate iteration via callback delegates.
* **Proposed Implementation**: Update `parse_foreach` to detect the presence of `opApply` methods in struct symbols, and lower the `foreach` statement into an `opApply` call passing the loop body statements wrapped in a compiler-generated delegate function.



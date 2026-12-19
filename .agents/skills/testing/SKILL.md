---
name: testing
description: Practices for writing and running unittests, integration tests, and monitoring cross-platform CI (Linux, macOS, Windows) for the d2qbe compiler.
---
# Testing & Cross-Platform CI Guidelines for d2qbe

This skill governs unit testing, integration testing, code-quality standards, and multi-OS CI verification for `d2qbe` and `dqbe`.

## Unittests
- **Location**: Native D `unittest` blocks colocated **immediately after the function they test** inside `source/d2qbe/*.d` and `source/dqbe/*.d`. Do NOT pile tests into giant monolithic `unittest` blocks at EOF.
- **Granularity**: Keep each `unittest` block small, focused, and self-contained (reset global compiler tables such as `init_types()`, `code_count = 0`, `locals_count = 0` so tests never depend on execution order). Avoid redundant `// Test 1:` numbering comments.
- **Command**:
  - Linux / Windows (MSYS2 MINGW64): `make unittest` (`unittest-frontend` + `unittest-backend`)
  - macOS (LDC 1.41+): `MACOSX_DEPLOYMENT_TARGET=15.0 make unittest`
- **Rule**: Write failing unit tests before implementing new behavior or refactoring complex logic.

## Integration & Self-Hosting Tests
- **Commands**:
  - `make test` (runs the full suite for the host OS)
  - `make test-selfhost` (self-host via QBE; Linux/macOS)
  - `make test-selfhost-dqbe` (self-host via `dqbe`; x86_64 Linux/Windows)
  - `make test-dqbe-wasm test-wasm-browser-assets test-wasm4-carts` (Wasm32 pipeline & browser/WASM-4 verification)
- On macOS, prefix `make` invocations with `MACOSX_DEPLOYMENT_TARGET=15.0` when `ldc2` links against newer SDK objects.

## Cross-Platform CI Vigilance (Linux, macOS, Windows)
`.github/workflows/ci.yml` runs `make all` and `make test` on **Ubuntu**, **macOS**, and **Windows (MSYS2 `MINGW64`)**. Never break any of the three platforms:
1. **Monitor CI after every push**: Run `gh run list --limit 3` (or `gh run watch`) after pushing to `klknn/main` and verify all three OS matrix jobs pass.
2. **Windows binary stdout**: When emitting binary output (such as Wasm) to `FILE*` / `stdout`, switch the descriptor to binary mode under `version (Windows)` (`fflush` + `_setmode(_fileno(output), _O_BINARY)`) so `0x0a` bytes are never mangled to `0x0d 0x0a`.
3. **Line endings**: Keep `*.sh` and `Makefile` strictly LF (`.gitattributes`).
4. **Windows build artifacts**: Clean up `.exe`, `.obj`, and `.pdb` alongside Unix binaries in `Makefile` and `test/*.sh`.
5. **Cross-platform Wasm execution**: Keep Wasm test scripts compatible with both `jsc` (macOS) and `node` (Linux/Windows).
6. **Self-hosting subset**: All code in `source/d2qbe/*.d` must stay within `d2qbe`'s self-hosted `-betterC` subset (e.g., avoid pointer/bool ternary `phi` mismatches; prefer plain `if`/`else`; no C-style forward function declarations).

## Code Quality & Documentation Standards
- Track function length, block nesting depth (target <= 4), cyclomatic complexity, parameter count, and `unittest` density when refactoring.
- Keep module-level Ddoc comments at the top of every `source/d2qbe/*.d` file and concise Ddoc comments above non-trivial functions.

/**
 * Entry point and CLI driver for the d2qbe compiler.
 * Parses target flags (`-t wasm32`), reads source input, invokes parsing,
 * and emits QBE IR to stdout.
 */
module d2qbe.app;

import d2qbe.codegen_state;
import d2qbe.codegen_type;
import d2qbe.codegen;
import d2qbe.config;
import d2qbe.ctfe;
import d2qbe.ast;
import d2qbe.parse;
import d2qbe.tokenize;
import d2qbe.c_declarations;

extern (C) void* get_stderr();

/// CLI entry point: parses options, tokenizes and parses input, and emits QBE IR.
extern (C)
int main(int argc, char** argv) {
  int input_index = 1;
  while (input_index < argc - 1) {
    if (strcmp(argv[input_index], "-t") == 0 || strcmp(argv[input_index], "--target") == 0) {
      if (input_index + 1 >= argc - 1) {
        fprintf(get_stderr(), "missing target argument\n");
        return 1;
      }
      const(char)* tgt = argv[input_index + 1];
      if (strcmp(tgt, "wasm") == 0 || strcmp(tgt, "wasm32") == 0 || strcmp(tgt, "wasm4") == 0) {
        target_layout = TargetLayout.Wasm32;
      } else {
        fprintf(get_stderr(), "unknown target: %s\n", tgt);
        return 1;
      }
      input_index += 2;
    } else if (strcmp(argv[input_index], "-unittest") == 0) {
      enable_unittest = true;
      input_index++;
    } else {
      fprintf(get_stderr(), "unknown option: %s\n", argv[input_index]);
      return 1;
    }
  }
  if (input_index != argc - 1) {
    fprintf(get_stderr(), "wrong number of args\n");
    return 1;
  }

  char* input_str = argv[input_index];
  void* f_in = fopen(argv[input_index], "r");
  if (f_in) {
    current_source_file = argv[input_index];
    fseek(f_in, 0, 2);
    int size = cast(int) ftell(f_in);
    fseek(f_in, 0, 0);
    char* buf = cast(char*) calloc(1, size + 1);
    int read_bytes = cast(int) fread(buf, 1, size, f_in);
    buf[read_bytes] = 0;
    fclose(f_in);
    input_str = buf;
  } else {
    current_source_file = "<input>";
  }

  user_input = input_str;
  token = tokenize(input_str);
  printf("# DEBUG: tokens:\n");
  Token* tok = token;
  while (tok) {
    printf("# DEBUG:   token '%.*s' kind=%d\n", tok.len, tok.str, tok.kind);
    tok = tok.next;
  }
  program();
  printf("# DEBUG: code_count=%d\n", code_count);

  int ret = 0;
  for (int i = 0; code[i]; i++) {
    if (code[i].kind == NodeKind.NK_gvar_decl) {
      if (code[i].type.name && strcmp(code[i].type.name, "auto") == 0) {
        Type inferred;
        infer_type(code[i].lhs, &inferred);
        code[i].type = inferred;
      }
      add_global(code[i].ident, &code[i].type);
    }
  }
  for (int i = 0; code[i]; i++) {
    gen(code[i]);
  }
  if (enable_unittest && find_function("main") == null) {
    printf("export function w $main() {\n@start\n");
    for (int i = 0; i < unittest_count; i++) {
      printf("  call $__unittest_%d()\n", i);
    }
    printf("  ret 0\n}\n");
  }
  gen_strings();

  return 0;
}

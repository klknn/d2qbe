/**
 * Mutable code-generation state and QBE type/symbol helpers.
 * Tracks string literal pools, global/local variable tables, loop/switch
 * label stacks, and target-aware QBE ABI type mappings.
 */
module d2qbe.codegen_state;

import d2qbe.c_declarations;
import d2qbe.config;

import d2qbe.ast;
import d2qbe.parse;
import d2qbe.tokenize;

__gshared char[128] last_label;
const(char)*[MAX_STRING_POOL] string_pool;
int string_pool_count = 0;

/**
 * Adds a string literal to the string pool if it doesn't already exist.
 * Returns: index of the string literal in the pool.
 */
int add_string_literal(const(Token)* tok) {
  for (int i = 0; i < string_pool_count; i++) {
    if (strlen(string_pool[i]) == tok.len && strncmp(string_pool[i], tok.str, tok.len) == 0) {
      return i;
    }
  }
  assert(string_pool_count < MAX_STRING_POOL, "string_pool overflow");
  char* copy = cast(char*) calloc(1, tok.len + 1);
  memcpy(copy, tok.str, tok.len);
  string_pool[string_pool_count] = copy;
  return string_pool_count++;
}

unittest {
  string_pool_count = 0;
  Token a; a.str = cast(char*) "hello"; a.len = 5;
  Token b; b.str = cast(char*) "world"; b.len = 5;
  int id0 = add_string_literal(&a);
  int id1 = add_string_literal(&b);
  int id2 = add_string_literal(&a);
  assert(id0 == 0 && id1 == 1 && id2 == 0);
  string_pool_count = 0;
}

/**
 * Generates QBE data definitions for all string literals in the pool.
 */
void gen_strings() {
  for (int i = 0; i < string_pool_count; i++) {
    printf("data $str%d = { b \"%.*s\", b 0 }\n", i, cast(int)strlen(string_pool[i]), string_pool[i]);
  }
}

struct GlobalVar {
  const(char)* name;
  Type type;
}

GlobalVar[MAX_GLOBALS] globals;
int globals_count = 0;

/**
 * Adds a global variable to the registry.
 */
void add_global(const(Token)* ident, Type* type) {
  for (int i = 0; i < globals_count; i++) {
    if (strlen(globals[i].name) == ident.len && strncmp(globals[i].name, ident.str, ident.len) == 0) {
      return;
    }
  }
  assert(globals_count < MAX_GLOBALS, "globals overflow");
  char* name = cast(char*) calloc(1, ident.len + 1);
  memcpy(name, ident.str, ident.len);
  globals[globals_count].name = name;
  globals[globals_count].type = *type;
  globals_count++;
}

/**
 * Checks if the given identifier refers to a global variable.
 */
bool is_global(const(Token)* ident) {
  for (int i = 0; i < globals_count; i++) {
    if (strlen(globals[i].name) == ident.len && strncmp(globals[i].name, ident.str, ident.len) == 0) {
      return true;
    }
  }
  return false;
}

/**
 * Retrieves the type of a global variable.
 * Returns: the type of the global variable, or default int if not found.
 */
void get_global_type(const(Token)* ident, Type* out_type) {
  for (int i = 0; i < globals_count; i++) {
    if (strlen(globals[i].name) == ident.len && strncmp(globals[i].name, ident.str, ident.len) == 0) {
      *out_type = globals[i].type;
      return;
    }
  }
  Type t;
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  *out_type = t;
}

unittest {
  globals_count = 0;
  Type g; g.name = "double";
  Token tok; tok.str = cast(char*) "gval"; tok.len = 4;
  add_global(&tok, &g);
  assert(is_global(&tok));
  Type out_t;
  get_global_type(&tok, &out_t);
  assert(strcmp(out_t.name, "double") == 0);
  globals_count = 0;
}

struct LocalVar {
  const(char)* name;
  Type type;
  const(char)* static_label;
}

LocalVar[MAX_LOCALS] locals;
int locals_count = 0;
Node* current_fn;

Node*[MAX_LOCALS] pending_static_locals;
const(char)*[MAX_LOCALS] pending_static_labels;
int pending_static_locals_count = 0;
int static_local_counter = 0;

/// Returns the QBE ABI type character for pointers (`w` on Wasm32, `l` on Native64).
char qbe_address_type() {
  return target_layout == TargetLayout.Wasm32 ? 'w' : 'l';
}

/// Returns true if `t` is a 64-bit integer scalar (`long`, `ulong`, `size_t`, `ptrdiff_t`).
bool is_64bit_int_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0 || t.is_slice || t.array_dims > 0) return false;
  if (strcmp(t.name, "long") == 0 || strcmp(t.name, "ulong") == 0) return true;
  if ((strcmp(t.name, "size_t") == 0 || strcmp(t.name, "ptrdiff_t") == 0) && target_pointer_size() == 8) return true;
  return false;
}

/// Returns true if `t` is an unsigned integer or character type.
bool is_unsigned_type(Type* t) {
  if (!t || !t.name) return false;
  if (t.ptr_depth > 0) return true;
  return strcmp(t.name, "ubyte") == 0 || strcmp(t.name, "ushort") == 0 ||
         strcmp(t.name, "uint") == 0 || strcmp(t.name, "ulong") == 0 ||
         strcmp(t.name, "size_t") == 0 || strcmp(t.name, "char") == 0 ||
         strcmp(t.name, "wchar") == 0 || strcmp(t.name, "dchar") == 0 ||
         strcmp(t.name, "bool") == 0;
}

/// Returns true if `t` requires unsigned division/modulo/comparison ops in QBE.
bool is_unsigned_arith_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0) return false;
  return strcmp(t.name, "uint") == 0 || strcmp(t.name, "ulong") == 0 ||
         strcmp(t.name, "size_t") == 0 || strcmp(t.name, "dchar") == 0;
}

/// Maps a D `Type` to its QBE base type (`w`, `l`, `s`, or `d`).
char qbe_type_for_type(Type* t) {
  if (t.is_ref || t.ptr_depth > 0 || t.fn_type_id > 0 || t.is_slice || (t.name != null && find_struct(t.name) != null)) {
    return qbe_address_type();
  }
  if (strcmp(t.name, "float") == 0) return 's';
  if (strcmp(t.name, "double") == 0) return 'd';
  if (is_64bit_int_type(t)) return 'l';
  return 'w';
}

unittest {
  Type t;
  t.name = "int";
  assert(qbe_type_for_type(&t) == 'w');
  assert(!is_unsigned_type(&t));
  t.name = "ulong";
  assert(qbe_type_for_type(&t) == 'l');
  assert(is_64bit_int_type(&t) && is_unsigned_type(&t) && is_unsigned_arith_type(&t));
  t.name = "float";
  assert(qbe_type_for_type(&t) == 's');
  t.name = "double";
  assert(qbe_type_for_type(&t) == 'd');
  t.ptr_depth = 1;
  assert(qbe_type_for_type(&t) == qbe_address_type());
}

/// Looks up a registered function symbol matching `ident` (mangled or unmangled).
FunctionSymbol* find_function_by_token(const(Token)* ident) {
  if (!ident) return null;
  for (int i = 0; i < registered_functions_count; i++) {
    if (strlen(registered_functions[i].unmangled_name) == ident.len &&
        strncmp(registered_functions[i].unmangled_name, ident.str, ident.len) == 0) {
      return &registered_functions[i];
    }
  }
  for (int i = 0; i < registered_functions_count; i++) {
    if (strlen(registered_functions[i].name) == ident.len &&
        strncmp(registered_functions[i].name, ident.str, ident.len) == 0) {
      return &registered_functions[i];
    }
  }
  return null;
}

/// Creates and registers a `FnType` entry mirroring a `FunctionSymbol` signature.
int fn_type_from_symbol(FunctionSymbol* fs) {
  FnType ft;
  ft.return_type = fs.return_type;
  ft.num_params = fs.num_params;
  ft.is_variadic = fs.is_variadic;
  ft.is_delegate = false;
  for (int i = 0; i < fs.num_params; i++) {
    ft.param_types[i] = fs.params_types[i];
  }
  return register_fn_type(&ft);
}

struct LoopLabels {
  char type; // 'w' or 'f'
  int id;
}
LoopLabels[MAX_LOOP_STACK] loop_stack;
int loop_stack_count = 0;

/// Pushes a loop or switch context (`w`/`f`/`d`/`s`) onto the break/continue stack.
void push_loop(char type, int id) {
  assert(loop_stack_count < MAX_LOOP_STACK, "loop_stack overflow");
  loop_stack[loop_stack_count].type = type;
  loop_stack[loop_stack_count].id = id;
  loop_stack_count++;
}

/// Pops the innermost loop or switch context from the break/continue stack.
void pop_loop() {
  assert(loop_stack_count > 0, "loop_stack underflow");
  loop_stack_count--;
}

/// Returns the kind character of the innermost enclosing breakable construct.
char current_break_type() {
  if (loop_stack_count == 0) {
    error("break statement not within loop or switch");
  }
  return loop_stack[loop_stack_count - 1].type;
}

/// Returns the label ID of the innermost enclosing breakable construct.
int current_break_id() {
  if (loop_stack_count == 0) {
    error("break statement not within loop or switch");
  }
  return loop_stack[loop_stack_count - 1].id;
}

/// Returns the kind character of the innermost enclosing continuable loop.
char current_continue_type() {
  for (int i = loop_stack_count - 1; i >= 0; i--) {
    if (loop_stack[i].type != 's') {
      return loop_stack[i].type;
    }
  }
  error("continue statement not within loop");
  return 0;
}

unittest {
  loop_stack_count = 0;
  push_loop('w', 10);
  push_loop('s', 20);
  assert(current_break_type() == 's' && current_break_id() == 20);
  assert(current_continue_type() == 'w' && current_continue_id() == 10);
  pop_loop();
  assert(current_break_type() == 'w' && current_break_id() == 10);
  pop_loop();
  assert(loop_stack_count == 0);
}

/// Returns the label ID of the innermost enclosing continuable loop.
int current_continue_id() {
  for (int i = loop_stack_count - 1; i >= 0; i--) {
    if (loop_stack[i].type != 's') {
      return loop_stack[i].id;
    }
  }
  error("continue statement not within loop");
  return 0;
}

unittest {
  loop_stack_count = 0;
  push_loop('w', 10);
  push_loop('s', 20);
  assert(current_break_type() == 's' && current_break_id() == 20);
  assert(current_continue_type() == 'w' && current_continue_id() == 10);
  pop_loop();
  assert(current_break_type() == 'w' && current_break_id() == 10);
  pop_loop();
  assert(loop_stack_count == 0);
}

/**
 * Adds a local variable to the registry.
 */
void add_local(const(Token)* ident, Type* type) {
  for (int i = 0; i < locals_count; i++) {
    if (strlen(locals[i].name) == ident.len && strncmp(locals[i].name, ident.str, ident.len) == 0) {
      return;
    }
  }
  assert(locals_count < MAX_LOCALS, "locals overflow");
  char* name = cast(char*) calloc(1, ident.len + 1);
  memcpy(name, ident.str, ident.len);
  locals[locals_count].name = name;
  locals[locals_count].type = *type;
  locals[locals_count].static_label = null;
  const(char)* type_name = type.name;
  if (!type_name) type_name = "null";
  printf("# DEBUG: add_local '%.*s' type '%s' ptr_depth=%d array_dims=%d is_slice=%d outer_size=%d\n",
         ident.len, ident.str, type_name, type.ptr_depth, type.array_dims, cast(int)type.is_slice, type.array_sizes[0]);
  locals_count++;
}

/**
 * Checks if the given identifier refers to a local variable in the current function.
 */
bool is_local(const(Token)* ident) {
  for (int i = 0; i < locals_count; i++) {
    if (strlen(locals[i].name) == ident.len && strncmp(locals[i].name, ident.str, ident.len) == 0) {
      return true;
    }
  }
  return false;
}

/// Returns true if `ident` is registered in the current function local table.
bool has_local(const(Token)* ident) {
  for (int i = 0; i < locals_count; i++) {
    if (strlen(locals[i].name) == ident.len && strncmp(locals[i].name, ident.str, ident.len) == 0) {
      return true;
    }
  }
  return false;
}

/// Looks up a local variable type by C-string without debug logging.
bool get_local_type_silent(const(char)* name, Type* out_type) {
  for (int i = 0; i < locals_count; i++) {
    if (strcmp(locals[i].name, name) == 0) {
      *out_type = locals[i].type;
      return true;
    }
  }
  return false;
}

/// Returns the mangled global label if `ident` is a `static` local variable, else null.
const(char)* get_local_static_label(const(Token)* ident) {
  for (int i = 0; i < locals_count; i++) {
    if (strlen(locals[i].name) == ident.len && strncmp(locals[i].name, ident.str, ident.len) == 0) {
      return locals[i].static_label;
    }
  }
  return null;
}

/// Looks up a struct/union member by token name.
Member* find_member_by_token(StructType* st, const(Token)* ident) {
  for (int i = 0; i < st.members_count; i++) {
    if (strlen(st.members[i].name) == ident.len && strncmp(st.members[i].name, ident.str, ident.len) == 0) {
      return &st.members[i];
    }
  }
  return null;
}

/**
 * Retrieves the type of a local (or global) variable.
 * Returns: the type of the variable, or default int if not found.
 */
void get_local_type(const(Token)* ident, Type* out_type) {
  for (int i = 0; i < locals_count; i++) {
    if (strlen(locals[i].name) == ident.len && strncmp(locals[i].name, ident.str, ident.len) == 0) {
      if (locals[i].type.name == null) {
        locals[i].type.name = "int";
      }
      const(char)* type_name = locals[i].type.name;
      if (!type_name) type_name = "null";
      printf("# DEBUG: get_local_type '%.*s' -> '%s' ptr_depth=%d array_dims=%d is_slice=%d\n",
             ident.len, ident.str, type_name, locals[i].type.ptr_depth, locals[i].type.array_dims, cast(int)locals[i].type.is_slice);
      *out_type = locals[i].type;
      return;
    }
  }
  Type this_type;
  if (get_local_type_silent("this", &this_type)) {
    StructType* st = find_struct(this_type.name);
    if (st) {
      Member* m = find_member_by_token(st, ident);
      if (m) {
        *out_type = m.type;
        return;
      }
    }
  }
  if (is_global(ident)) {
    get_global_type(ident, out_type);
    const(char)* gtype_name = out_type.name;
    if (!gtype_name) gtype_name = "null";
    printf("# DEBUG: get_local_type '%.*s' -> GLOBAL '%s' ptr_depth=%d\n",
           ident.len, ident.str, gtype_name, out_type.ptr_depth);
    return;
  }
  Type t;
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  printf("# DEBUG: get_local_type '%.*s' -> DEFAULT 'int'\n", ident.len, ident.str);
  *out_type = t;
}

// Tracks whether register %ti is 'w' (word) or 'l' (long)
char[MAX_REG_TYPES] reg_types;

int reg_counter = 0;

/**
 * Allocates and returns the next temporary register index.
 */
int next_reg() {
  assert(reg_counter < MAX_REG_COUNT, "register counter overflow");
  return ++reg_counter;
}

/**
 * Records the type of a temporary register.
 */
void set_reg_type(int reg, char type) {
  assert(reg < MAX_REG_TYPES, "reg_types write overflow");
  reg_types[reg] = type;
}

/**
 * Retrieves the recorded type of a temporary register.
 */
void check_reg(int reg) {
  assert(reg < MAX_REG_TYPES, "reg_types read overflow");
}

char get_reg_type(int reg) {
  check_reg(reg);
  return reg_types[reg];
}

/// Resets all mutable codegen state tables (locals, globals, strings, loops).
void reset_codegen_state() {
  locals_count = 0;
  globals_count = 0;
  string_pool_count = 0;
  loop_stack_count = 0;
}

unittest {
  reset_codegen_state();
  push_loop('w', 1);
  assert(loop_stack_count == 1);
  reset_codegen_state();
  assert(locals_count == 0 && globals_count == 0 && string_pool_count == 0 && loop_stack_count == 0);
}


unittest {
  locals_count = 0;
  Type t;
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  Token tok;
  tok.str = cast(char*) "v";
  tok.len = 1;
  add_local(&tok, &t);
  Type out_t;
  get_local_type(&tok, &out_t);
  assert(strcmp(out_t.name, "int") == 0 && out_t.ptr_depth == 0);
  locals_count = 0;
}

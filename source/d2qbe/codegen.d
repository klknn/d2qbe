module d2qbe.codegen;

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

char qbe_address_type() {
  return target_layout == TargetLayout.Wasm32 ? 'w' : 'l';
}

bool is_64bit_int_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0 || t.is_slice || t.array_dims > 0) return false;
  if (strcmp(t.name, "long") == 0 || strcmp(t.name, "ulong") == 0) return true;
  if ((strcmp(t.name, "size_t") == 0 || strcmp(t.name, "ptrdiff_t") == 0) && target_pointer_size() == 8) return true;
  return false;
}

bool is_unsigned_type(Type* t) {
  if (!t || !t.name) return false;
  if (t.ptr_depth > 0) return true;
  return strcmp(t.name, "ubyte") == 0 || strcmp(t.name, "ushort") == 0 ||
         strcmp(t.name, "uint") == 0 || strcmp(t.name, "ulong") == 0 ||
         strcmp(t.name, "size_t") == 0 || strcmp(t.name, "char") == 0 ||
         strcmp(t.name, "wchar") == 0 || strcmp(t.name, "dchar") == 0 ||
         strcmp(t.name, "bool") == 0;
}

bool is_unsigned_arith_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0) return false;
  return strcmp(t.name, "uint") == 0 || strcmp(t.name, "ulong") == 0 ||
         strcmp(t.name, "size_t") == 0 || strcmp(t.name, "dchar") == 0;
}

char qbe_type_for_type(Type* t) {
  if (t.is_ref || t.ptr_depth > 0 || t.fn_type_id > 0) return qbe_address_type();
  if (strcmp(t.name, "float") == 0) return 's';
  if (strcmp(t.name, "double") == 0) return 'd';
  if (is_64bit_int_type(t)) return 'l';
  return 'w';
}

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

int fn_type_from_symbol(FunctionSymbol* fs) {
  FnType ft;
  ft.return_type = fs.return_type;
  ft.num_params = fs.num_params;
  ft.is_variadic = fs.is_variadic;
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

void push_loop(char type, int id) {
  assert(loop_stack_count < MAX_LOOP_STACK, "loop_stack overflow");
  loop_stack[loop_stack_count].type = type;
  loop_stack[loop_stack_count].id = id;
  loop_stack_count++;
}

void pop_loop() {
  assert(loop_stack_count > 0, "loop_stack underflow");
  loop_stack_count--;
}

char current_break_type() {
  if (loop_stack_count == 0) {
    error("break statement not within loop or switch");
  }
  return loop_stack[loop_stack_count - 1].type;
}

int current_break_id() {
  if (loop_stack_count == 0) {
    error("break statement not within loop or switch");
  }
  return loop_stack[loop_stack_count - 1].id;
}

char current_continue_type() {
  for (int i = loop_stack_count - 1; i >= 0; i--) {
    if (loop_stack[i].type != 's') {
      return loop_stack[i].type;
    }
  }
  error("continue statement not within loop");
  return 0;
}

int current_continue_id() {
  for (int i = loop_stack_count - 1; i >= 0; i--) {
    if (loop_stack[i].type != 's') {
      return loop_stack[i].id;
    }
  }
  error("continue statement not within loop");
  return 0;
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

bool has_local(const(Token)* ident) {
  for (int i = 0; i < locals_count; i++) {
    if (strlen(locals[i].name) == ident.len && strncmp(locals[i].name, ident.str, ident.len) == 0) {
      return true;
    }
  }
  return false;
}

bool get_local_type_silent(const(char)* name, Type* out_type) {
  for (int i = 0; i < locals_count; i++) {
    if (strcmp(locals[i].name, name) == 0) {
      *out_type = locals[i].type;
      return true;
    }
  }
  return false;
}

const(char)* get_local_static_label(const(Token)* ident) {
  for (int i = 0; i < locals_count; i++) {
    if (strlen(locals[i].name) == ident.len && strncmp(locals[i].name, ident.str, ident.len) == 0) {
      return locals[i].static_label;
    }
  }
  return null;
}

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

/**
 * Infens the type of an expression node (limited to address-of and dereference).
 */
void infer_type(Node* node, Type* out_type) {
  Type t;
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  if (!node) {
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_addr) {
    if (node.lhs && node.lhs.kind == NodeKind.NK_lvar &&
        !has_local(node.lhs.ident) && !is_global(node.lhs.ident)) {
      FunctionSymbol* fs = find_function_by_token(node.lhs.ident);
      if (fs) {
        t.name = "__fnptr";
        t.ptr_depth = 0;
        t.array_dims = 0;
        t.is_slice = false;
        t.is_ref = false;
        t.fn_type_id = fn_type_from_symbol(fs);
        *out_type = t;
        return;
      }
    }
    Type base;
    infer_type(node.lhs, &base);
    t.name = base.name;
    t.ptr_depth = base.ptr_depth + 1;
    t.is_slice = base.is_slice;
    t.array_dims = base.array_dims;
    for (int i = 0; i < base.array_dims; i++) {
      t.array_sizes[i] = base.array_sizes[i];
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_float_num) {
    t.name = "double";
    if (node.ident.len > 0) {
      char last = node.ident.str[node.ident.len - 1];
      if (last == 'f' || last == 'F') {
        t.name = "float";
      }
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_lvar) {
    if (has_local(node.ident) || is_global(node.ident)) {
      get_local_type(node.ident, out_type);
    } else {
      Type this_type;
      if (get_local_type_silent("this", &this_type)) {
        StructType* st = find_struct(this_type.name);
        if (st) {
          Member* m = find_member_by_token(st, node.ident);
          if (m) {
            *out_type = m.type;
            return;
          }
        }
      }
      get_local_type(node.ident, out_type);
    }
    return;
  }
  if (node.kind == NodeKind.NK_deref) {
    Type base;
    infer_type(node.lhs, &base);
    t.name = base.name;
    int depth = 0;
    if (base.ptr_depth > 0) depth = base.ptr_depth - 1;
    t.ptr_depth = depth;
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_str_literal) {
    t.name = "char";
    t.ptr_depth = 1;
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_cast_) {
    *out_type = node.type;
    return;
  }
  if (node.kind == NodeKind.NK_index) {
    Type base;
    infer_type(node.lhs, &base);
    t.name = base.name;
    t.is_slice = false;
    t.is_ref = false;
    if (base.is_slice) {
      t.ptr_depth = base.ptr_depth;
      t.array_dims = base.array_dims;
      for (int i = 0; i < t.array_dims; i++) {
        t.array_sizes[i] = base.array_sizes[i];
      }
    } else if (base.array_dims > 0) {
      t.ptr_depth = base.ptr_depth;
      t.array_dims = base.array_dims - 1;
      for (int i = 0; i < t.array_dims; i++) {
        t.array_sizes[i] = base.array_sizes[i + 1];
      }
    } else {
      int depth = 0;
      if (base.ptr_depth > 0) depth = base.ptr_depth - 1;
      t.ptr_depth = depth;
      t.array_dims = 0;
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_slice) {
    Type base;
    infer_type(node.lhs, &base);
    t.name = base.name;
    t.is_slice = true;
    t.is_ref = false;
    if (base.is_slice) {
      t.ptr_depth = base.ptr_depth;
      t.array_dims = base.array_dims;
      for (int i = 0; i < t.array_dims; i++) {
        t.array_sizes[i] = base.array_sizes[i];
      }
    } else if (base.array_dims > 0) {
      t.ptr_depth = base.ptr_depth;
      t.array_dims = base.array_dims - 1;
      for (int i = 0; i < t.array_dims; i++) {
        t.array_sizes[i] = base.array_sizes[i + 1];
      }
    } else {
      int depth = 0;
      if (base.ptr_depth > 0) depth = base.ptr_depth - 1;
      t.ptr_depth = depth;
      t.array_dims = 0;
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_dot) {
    if (node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
      *out_type = t;
      return;
    }
    Type lt;
    infer_type(node.lhs, &lt);
    if (lt.is_slice || lt.array_dims > 0) {
      if (node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) {
        t.name = "int";
        t.ptr_depth = 0;
        *out_type = t;
        return;
      }
      if (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0) {
        t.name = lt.name;
        t.ptr_depth = lt.ptr_depth + 1;
        *out_type = t;
        return;
      }
    }
    StructType* st = find_struct(lt.name);
    if (st) {
      Member* m = find_member_by_token(st, node.ident);
      if (m) {
        *out_type = m.type;
        return;
      }
    }
    bool is_mem = false;
    FunctionSymbol* fs = find_dot_ufcs(node, true, &is_mem);
    if (fs) {
      *out_type = fs.return_type;
      return;
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_float_num) {
    t.name = "double";
    if (node.ident && node.ident.len > 0) {
      char last = node.ident.str[node.ident.len - 1];
      if (last == 'f' || last == 'F') {
        t.name = "float";
      }
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_funcall) {
    if (node.type.name != null) {
      *out_type = node.type;
      out_type.ptr_depth = 0;
      out_type.is_slice = false;
      out_type.array_dims = 0;
      return;
    }
    bool is_mem = false;
    FunctionSymbol* fs = resolve_funcall_symbol(node, true, &is_mem);
    if (fs) {
      *out_type = fs.return_type;
      return;
    }
    *out_type = t;
    return;
  }
  *out_type = t;
}

bool has_range_primitive(Node* rng_lvar, const(char)* prim_name, bool allow_field, bool is_infer) {
  Type lt;
  if (is_infer) {
    infer_type(rng_lvar, &lt);
  } else {
    get_expr_type(rng_lvar, &lt);
  }
  Token* prim_tok = make_fake_token(cast(char*) prim_name);
  if (allow_field && lt.name != null && !lt.is_slice && lt.array_dims == 0 && lt.ptr_depth <= 1) {
    StructType* st = find_struct(lt.name);
    if (st && find_member_by_token(st, prim_tok) != null) {
      return true;
    }
  }
  Node* dot = new_node(NodeKind.NK_dot);
  dot.lhs = rng_lvar;
  dot.ident = prim_tok;
  bool is_mem = false;
  return find_dot_ufcs(dot, is_infer, &is_mem) != null;
}

/**
 * Recursively collects all local variables declared in a function AST.
 */
void collect_locals(Node* node) {
  if (!node) return;
  if (node.kind == NodeKind.NK_foreach) {
    collect_locals(node.lhs);
    Type agg_t;
    infer_type(node.lhs, &agg_t);
    if (agg_t.is_slice || agg_t.array_dims > 0) {
      if (node.lhs.kind != NodeKind.NK_lvar) {
        Type tmp_agg_t = agg_t;
        tmp_agg_t.is_ref = false;
        add_local(node.params[1], &tmp_agg_t);
      }
      Type int_t;
      int_t.name = "int";
      int_t.ptr_depth = 0;
      int_t.array_dims = 0;
      int_t.is_slice = false;
      int_t.is_ref = false;
      int_t.fn_type_id = 0;
      add_local(node.params[2], &int_t);
      add_local(node.params[3], &int_t);
      if (node.params[0] != null) {
        if (node.params_types[0].name && strcmp(node.params_types[0].name, "auto") == 0) {
          node.params_types[0] = int_t;
        }
        add_local(node.params[0], &node.params_types[0]);
      }
      Type elem_t;
      elem_t.name = agg_t.name;
      elem_t.is_slice = false;
      elem_t.is_ref = false;
      elem_t.fn_type_id = agg_t.fn_type_id;
      if (agg_t.is_slice) {
        elem_t.ptr_depth = agg_t.ptr_depth;
        elem_t.array_dims = agg_t.array_dims;
        for (int i = 0; i < elem_t.array_dims; i++) {
          elem_t.array_sizes[i] = agg_t.array_sizes[i];
        }
      } else {
        elem_t.ptr_depth = agg_t.ptr_depth;
        elem_t.array_dims = agg_t.array_dims - 1;
        for (int i = 0; i < elem_t.array_dims; i++) {
          elem_t.array_sizes[i] = agg_t.array_sizes[i + 1];
        }
      }
      if (node.type.name && strcmp(node.type.name, "auto") == 0) {
        bool keep_ref = node.type.is_ref;
        node.type = elem_t;
        node.type.is_ref = keep_ref;
      }
      add_local(node.ident, &node.type);
      collect_locals(node.then);
      return;
    }

    // Range-based foreach / foreach_reverse
    if (node.params[0] != null) {
      error("index variable is not supported for range-based foreach");
    }
    Type rng_t = agg_t;
    rng_t.is_ref = false;
    add_local(node.params[1], &rng_t);

    Node* rng_lvar = new_node(NodeKind.NK_lvar);
    rng_lvar.ident = node.params[1];

    bool is_rev = (node.val != 0);
    const(char)* elem_prim = is_rev ? "back" : "front";
    const(char)* pop_prim = is_rev ? "popBack" : "popFront";

    if (!has_range_primitive(rng_lvar, "empty", true, true) ||
        !has_range_primitive(rng_lvar, elem_prim, true, true) ||
        !has_range_primitive(rng_lvar, pop_prim, false, true)) {
      if (is_rev) {
        error("foreach_reverse aggregate must be an array, slice, or bidirectional range defining empty, back, and popBack");
      } else {
        error("foreach aggregate must be an array, slice, or input range defining empty, front, and popFront");
      }
    }

    Token* elem_tok = make_fake_token(cast(char*) elem_prim);
    Type front_t;
    front_t.name = "int";
    front_t.ptr_depth = 0;
    front_t.array_dims = 0;
    front_t.is_slice = false;
    front_t.is_ref = false;
    front_t.fn_type_id = 0;
    bool front_is_lval = false;

    bool found_field = false;
    if (rng_t.name != null && !rng_t.is_slice && rng_t.array_dims == 0 && rng_t.ptr_depth <= 1) {
      StructType* st = find_struct(rng_t.name);
      if (st) {
        Member* m = find_member_by_token(st, elem_tok);
        if (m) {
          front_t = m.type;
          front_t.is_ref = false;
          front_is_lval = true;
          found_field = true;
        }
      }
    }
    if (!found_field) {
      Node* front_dot = new_node(NodeKind.NK_dot);
      front_dot.lhs = rng_lvar;
      front_dot.ident = elem_tok;
      bool is_mem = false;
      FunctionSymbol* fs = find_dot_ufcs(front_dot, true, &is_mem);
      if (fs) {
        front_t = fs.return_type;
        front_is_lval = fs.return_type.is_ref;
        front_t.is_ref = false;
      }
    }

    bool want_ref = node.type.is_ref;
    if (node.type.name && strcmp(node.type.name, "auto") == 0) {
      node.type = front_t;
    }
    node.type.is_ref = (want_ref && front_is_lval);
    add_local(node.ident, &node.type);
    collect_locals(node.then);
    return;
  }
  if (node.kind == NodeKind.NK_var_decl) {
    if (node.type.name && strcmp(node.type.name, "auto") == 0) {
      Type inferred;
      inferred.is_ref = false;
      infer_type(node.lhs, &inferred);
      if (node.type.is_ref) {
        if (inferred.ptr_depth > 0) {
          inferred.ptr_depth--;
        }
        inferred.is_ref = true;
      } else {
        inferred.is_ref = false;
      }
      node.type = inferred;
    }
    add_local(node.ident, &node.type);
    if (node.is_static) {
      char[128] sbuf;
      const(char)* fn_name = (current_fn && current_fn.mangled_name) ? current_fn.mangled_name : "fn";
      snprintf(&sbuf[0], 128, "__static_%s_%.*s_%d", fn_name, node.ident.len, node.ident.str, static_local_counter++);
      char* slabel = cast(char*) calloc(1, strlen(&sbuf[0]) + 1);
      strcpy(slabel, &sbuf[0]);
      for (int i = 0; i < locals_count; i++) {
        if (strlen(locals[i].name) == node.ident.len && strncmp(locals[i].name, node.ident.str, node.ident.len) == 0) {
          locals[i].static_label = slabel;
          break;
        }
      }
      assert(pending_static_locals_count < MAX_LOCALS, "pending_static_locals overflow");
      pending_static_locals[pending_static_locals_count] = node;
      pending_static_labels[pending_static_locals_count] = slabel;
      pending_static_locals_count++;
    }
  }
  else if (node.kind == NodeKind.NK_assign && node.lhs.kind == NodeKind.NK_lvar) {
    if (!is_global(node.lhs.ident) && !has_local(node.lhs.ident)) {
      bool is_implicit_member = false;
      Type this_type;
      if (get_local_type_silent("this", &this_type)) {
        StructType* st = find_struct(this_type.name);
        if (st) {
          Member* m = find_member_by_token(st, node.lhs.ident);
          if (m) {
            is_implicit_member = true;
          }
        }
      }
      if (!is_implicit_member) {
        Type rhs_type;
        infer_type(node.rhs, &rhs_type);
        add_local(node.lhs.ident, &rhs_type);
      }
    }
  }
  else if (node.kind == NodeKind.NK_lvar) {
    if (!is_global(node.ident) && !has_local(node.ident)) {
      bool is_implicit_member = false;
      Type this_type;
      if (get_local_type_silent("this", &this_type)) {
        StructType* st = find_struct(this_type.name);
        if (st) {
          Member* m = find_member_by_token(st, node.ident);
          if (m) {
            is_implicit_member = true;
          }
        }
      }
      if (!is_implicit_member && !find_function_by_token(node.ident)) {
        Type t;
        t.name = "int";
        t.ptr_depth = 0;
        t.array_dims = 0;
        t.is_slice = false;
        t.is_ref = false;
        t.fn_type_id = 0;
        add_local(node.ident, &t);
      }
    }
  }
  collect_locals(node.lhs);
  collect_locals(node.rhs);
  collect_locals(node.begin);
  collect_locals(node.cond);
  collect_locals(node.then);
  collect_locals(node.else_);
  collect_locals(node.advance);
  
  if (node.kind == NodeKind.NK_block) {
    for (NodeList* stmts = &node.statements; stmts; stmts = stmts.next) {
      collect_locals(stmts.value);
    }
  }
}

Node*[MAX_ACTIVE_RAII] active_raii_stack;
int active_raii_stack_count = 0;

FunctionSymbol* find_destructor(const(char)* type_name) {
  if (!type_name) return null;
  char[256] mangled;
  snprintf(&mangled[0], 256, "_D_struct_%s___dtor", type_name);
  return find_function(&mangled[0]);
}

void emit_destructor_call(Node* var_node) {
  Type t;
  get_local_type(var_node.ident, &t);
  FunctionSymbol* dtor = find_destructor(t.name);
  if (!dtor) return;
  
  int addr_reg = gen_addr(var_node);
  int dummy_res = next_reg();
  printf("  %%t%d =w call $%.*s(l %%t%d)\n", dummy_res, cast(int) strlen(dtor.name), dtor.name, addr_reg);
  set_reg_type(dummy_res, 'w');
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

bool is_lvalue_node(Node* node) {
  if (!node) return false;
  if (node.kind == NodeKind.NK_lvar) return true;
  if (node.kind == NodeKind.NK_deref) return true;
  if (node.kind == NodeKind.NK_index) return true;
  if (node.kind == NodeKind.NK_funcall) {
    bool is_mem = false;
    FunctionSymbol* fs = resolve_funcall_symbol(node, false, &is_mem);
    return fs != null && fs.return_type.is_ref;
  }
  if (node.kind == NodeKind.NK_dot) {
    if (node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
      return false;
    }
    Type lt;
    get_expr_type(node.lhs, &lt);
    if (lt.array_dims > 0) {
      if ((node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) ||
          (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0)) {
        return false;
      }
    }
    bool is_slice_prop = lt.is_slice &&
      ((node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) ||
       (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0));
    if (is_slice_prop) return true;
    if (lt.name != null) {
      StructType* st = find_struct(lt.name);
      if (st && find_member_by_token(st, node.ident) != null) {
        return true;
      }
    }
    bool is_mem = false;
    FunctionSymbol* ufcs_fs = find_dot_ufcs(node, false, &is_mem);
    if (ufcs_fs) {
      return ufcs_fs.return_type.is_ref;
    }
    return false;
  }
  return false;
}

FunctionSymbol* resolve_overload_by_nodes(const(char)* base_name, NodeList* args_list, int num_args) {
  Type[21] arg_types;
  bool[21] arg_is_lval;
  int idx = 0;
  for (NodeList* args = args_list; args && args.value && idx < num_args; args = args.next) {
    get_expr_type(args.value, &arg_types[idx]);
    arg_is_lval[idx] = is_lvalue_node(args.value);
    idx++;
  }

  FunctionSymbol* best_candidate = null;
  int best_score = 99999;

  for (int i = 0; i < registered_functions_count; i++) {
    FunctionSymbol* fs = &registered_functions[i];
    if (strcmp(fs.unmangled_name, base_name) != 0 && strcmp(fs.name, base_name) != 0) {
      continue;
    }

    int fs_num_params = fs.num_params;
    int start_param = 0;
    if (fs.is_member) {
      fs_num_params = fs_num_params - 1;
      start_param = 1;
    }

    if (fs.is_variadic) {
      if (num_args < fs_num_params) continue;
    } else {
      if (num_args != fs_num_params) continue;
    }

    int total_score = 0;
    bool compatible = true;
    for (int j = 0; j < fs_num_params; j++) {
      Type* p = &fs.params_types[start_param + j];
      Type* a = &arg_types[j];
      int param_score = 999;

      if (p.is_ref) {
        if (strcmp(p.name, a.name) == 0 &&
            p.ptr_depth == a.ptr_depth &&
            p.is_slice == a.is_slice &&
            p.array_dims == a.array_dims) {
          param_score = arg_is_lval[j] ? 0 : 100;
        }
      } else if (p.is_slice) {
        if (a.is_slice && strcmp(p.name, a.name) == 0 && p.ptr_depth == a.ptr_depth) {
          param_score = 1;
        } else if (a.is_slice) {
          param_score = 2;
        }
      } else if (p.ptr_depth > 0) {
        if ((a.ptr_depth > 0 || a.array_dims > 0) && strcmp(p.name, a.name) == 0) {
          param_score = 1;
        } else if (a.ptr_depth > 0 || a.array_dims > 0) {
          param_score = 2;
        } else if (strcmp(a.name, "int") == 0 || strcmp(a.name, "size_t") == 0) {
          param_score = 3;
        }
      } else if (strcmp(p.name, "double") == 0) {
        if (a.ptr_depth == 0 && strcmp(a.name, "double") == 0) param_score = 1;
        else if (a.ptr_depth == 0 && strcmp(a.name, "float") == 0) param_score = 2;
        else if (a.ptr_depth == 0 && !a.is_slice && !find_struct(a.name)) param_score = 3;
      } else if (strcmp(p.name, "float") == 0) {
        if (a.ptr_depth == 0 && strcmp(a.name, "float") == 0) param_score = 1;
        else if (a.ptr_depth == 0 && strcmp(a.name, "double") == 0) param_score = 2;
        else if (a.ptr_depth == 0 && !a.is_slice && !find_struct(a.name)) param_score = 3;
      } else if (strcmp(p.name, "int") == 0 || strcmp(p.name, "uint") == 0 || strcmp(p.name, "size_t") == 0 || strcmp(p.name, "ushort") == 0) {
        if (a.ptr_depth == 0 && strcmp(a.name, p.name) == 0) param_score = 1;
        else if (a.ptr_depth == 0 && (strcmp(a.name, "int") == 0 || strcmp(a.name, "uint") == 0 || strcmp(a.name, "char") == 0 || strcmp(a.name, "bool") == 0 || strcmp(a.name, "ubyte") == 0 || strcmp(a.name, "ushort") == 0 || strcmp(a.name, "size_t") == 0)) param_score = 2;
        else if (a.ptr_depth > 0) param_score = 3;
        else if (a.ptr_depth == 0 && (strcmp(a.name, "float") == 0 || strcmp(a.name, "double") == 0)) param_score = 4;
      } else if (strcmp(p.name, "char") == 0 || strcmp(p.name, "bool") == 0 || strcmp(p.name, "ubyte") == 0) {
        if (a.ptr_depth == 0 && strcmp(a.name, p.name) == 0) param_score = 1;
        else if (a.ptr_depth == 0 && !a.is_slice && !find_struct(a.name)) param_score = 2;
      } else {
        if (find_struct(p.name)) {
          if (a.ptr_depth == 0 && strcmp(a.name, p.name) == 0) param_score = 1;
        } else {
          if (a.ptr_depth == 0) param_score = 1;
          else param_score = 2;
        }
      }

      if (param_score == 999) {
        compatible = false;
        break;
      }
      total_score = total_score + param_score;
    }

    if (compatible && total_score < best_score) {
      best_score = total_score;
      best_candidate = fs;
    }
  }

  return best_candidate;
}

FunctionSymbol* resolve_overload(const(char)* base_name, int* args_regs, int num_args) {
  FunctionSymbol* best_candidate = null;
  int best_score = 9999;
  
  for (int i = 0; i < registered_functions_count; i++) {
    FunctionSymbol* fs = &registered_functions[i];
    if (strcmp(fs.unmangled_name, base_name) != 0) {
      continue;
    }
    
    int fs_num_params = fs.num_params;
    int start_param = 0;
    if (fs.is_member) {
      fs_num_params = fs_num_params - 1;
      start_param = 1;
    }
    
    if (fs.is_variadic) {
      if (num_args < fs_num_params) continue;
    } else {
      if (num_args != fs_num_params) continue;
    }
    
    int total_score = 0;
    bool compatible = true;
    for (int j = 0; j < fs_num_params; j++) {
      char arg_type = get_reg_type(args_regs[j]);
      int param_score = 999;
      
      Type* t = &fs.params_types[start_param + j];
      if (t.ptr_depth > 0 || t.is_slice || t.fn_type_id > 0) {
        if (arg_type == qbe_address_type()) param_score = 0;
        else if (arg_type == 'w') param_score = 1;
      } else if (strcmp(t.name, "double") == 0) {
        if (arg_type == 'd') param_score = 0;
        else if (arg_type == 's') param_score = 1;
        else if (arg_type == 'w' || arg_type == 'l') param_score = 2;
      } else if (strcmp(t.name, "float") == 0) {
        if (arg_type == 's') param_score = 0;
        else if (arg_type == 'd') param_score = 1;
        else if (arg_type == 'w' || arg_type == 'l') param_score = 2;
      } else if (strcmp(t.name, "int") == 0 || strcmp(t.name, "uint") == 0 || strcmp(t.name, "dchar") == 0 ||
                 strcmp(t.name, "short") == 0 || strcmp(t.name, "ushort") == 0 || strcmp(t.name, "wchar") == 0 ||
                 strcmp(t.name, "byte") == 0 || strcmp(t.name, "ubyte") == 0) {
        if (arg_type == 'w') param_score = 0;
        else if (arg_type == 'l') param_score = 1;
        else if (arg_type == 's' || arg_type == 'd') param_score = 2;
      } else if (is_64bit_int_type(t)) {
        if (arg_type == 'l') param_score = 0;
        else if (arg_type == 'w') param_score = 1;
        else if (arg_type == 's' || arg_type == 'd') param_score = 2;
      } else if (strcmp(t.name, "char") == 0 || strcmp(t.name, "bool") == 0) {
        if (arg_type == 'w' || arg_type == 'l') param_score = 0;
      } else {
        if (find_struct(t.name)) {
          if (arg_type == 'l') param_score = 0;
        } else {
          if (arg_type == 'w') param_score = 0;
          else if (arg_type == 'l') param_score = 1;
        }
      }
      
      if (param_score == 999) {
        compatible = false;
        break;
      }
      total_score = total_score + param_score;
    }
    
    if (compatible) {
      if (total_score < best_score) {
        best_score = total_score;
        best_candidate = fs;
      }
    }
  }
  
  return best_candidate;
}

int score_type_match(Type* arg_t, Type* param_t, bool is_lval) {
  if (param_t.is_ref) {
    if (arg_t.name && param_t.name &&
        strcmp(param_t.name, arg_t.name) == 0 &&
        param_t.ptr_depth == arg_t.ptr_depth &&
        param_t.is_slice == arg_t.is_slice &&
        param_t.array_dims == arg_t.array_dims) {
      return is_lval ? 0 : 100;
    }
    return 999;
  }
  if (param_t.is_slice) {
    if (arg_t.is_slice) {
      if (arg_t.ptr_depth == param_t.ptr_depth && arg_t.name && param_t.name &&
          strcmp(arg_t.name, param_t.name) == 0) {
        return 1;
      }
      return 2;
    }
    return 999;
  }
  if (param_t.ptr_depth > 0) {
    if (arg_t.ptr_depth == param_t.ptr_depth && arg_t.name && param_t.name &&
        strcmp(arg_t.name, param_t.name) == 0) {
      return 1;
    }
    if (arg_t.ptr_depth > 0 || arg_t.array_dims > 0) {
      return 2;
    }
    if (arg_t.name && (strcmp(arg_t.name, "int") == 0 || strcmp(arg_t.name, "size_t") == 0) && arg_t.ptr_depth == 0) {
      return 3;
    }
    return 999;
  }
  if (param_t.name && find_struct(param_t.name) != null) {
    if (!arg_t.is_slice && arg_t.ptr_depth == 0 && arg_t.name &&
        strcmp(arg_t.name, param_t.name) == 0) {
      return 1;
    }
    return 999;
  }
  if (param_t.name && strcmp(param_t.name, "double") == 0) {
    if (arg_t.ptr_depth == 0 && !arg_t.is_slice && arg_t.name) {
      if (strcmp(arg_t.name, "double") == 0) return 1;
      if (strcmp(arg_t.name, "float") == 0) return 2;
      if (!find_struct(arg_t.name)) return 3;
    }
    return 999;
  }
  if (param_t.name && strcmp(param_t.name, "float") == 0) {
    if (arg_t.ptr_depth == 0 && !arg_t.is_slice && arg_t.name) {
      if (strcmp(arg_t.name, "float") == 0) return 1;
      if (strcmp(arg_t.name, "double") == 0) return 2;
      if (!find_struct(arg_t.name)) return 3;
    }
    return 999;
  }
  if (arg_t.is_slice) {
    return 999;
  }
  if (arg_t.ptr_depth == 0) {
    if (arg_t.name && param_t.name && strcmp(arg_t.name, param_t.name) == 0) {
      return 1;
    }
    if (arg_t.name && (strcmp(arg_t.name, "float") == 0 || strcmp(arg_t.name, "double") == 0)) {
      return 4;
    }
    if (arg_t.name && find_struct(arg_t.name) != null) {
      return 999;
    }
    return 2;
  }
  // Allow size_t (.length represented as int* with ptr_depth=1) to match int params
  if (arg_t.name && strcmp(arg_t.name, "int") == 0) {
    return 3;
  }
  return 999;
}

FunctionSymbol* resolve_overload_by_types(const(char)* base_name, Type* arg_types, bool* arg_is_lval, int num_args, bool allow_member, bool allow_free) {
  FunctionSymbol* best = null;
  int best_score = 99999;

  for (int i = 0; i < registered_functions_count; i++) {
    FunctionSymbol* fs = &registered_functions[i];
    if (fs.is_member && !allow_member) continue;
    if (!fs.is_member && !allow_free) continue;
    if (strcmp(fs.unmangled_name, base_name) != 0 && strcmp(fs.name, base_name) != 0) {
      continue;
    }

    int fs_num_params = fs.num_params;
    int start_param = 0;
    if (fs.is_member) {
      fs_num_params = fs_num_params - 1;
      start_param = 1;
    }

    if (fs.is_variadic) {
      if (num_args < fs_num_params) continue;
    } else {
      if (num_args != fs_num_params) continue;
    }

    int total_score = 0;
    bool compatible = true;
    for (int j = 0; j < fs_num_params; j++) {
      bool is_lv = arg_is_lval ? arg_is_lval[j] : false;
      int s = score_type_match(&arg_types[j], &fs.params_types[start_param + j], is_lv);
      if (s == 999) {
        compatible = false;
        break;
      }
      total_score = total_score + s;
    }

    if (compatible && total_score < best_score) {
      best_score = total_score;
      best = fs;
    }
  }

  return best;
}

FunctionSymbol* resolve_funcall_symbol(Node* node, bool is_infer, bool* out_is_member) {
  *out_is_member = false;
  if (!node || node.kind != NodeKind.NK_funcall) return null;
  if (node.type.name != null) return null;

  Type* arg_types = cast(Type*) calloc(21, Type.sizeof);
  bool[21] arg_is_lval;
  int num_args = 0;
  for (NodeList* args = &node.args; args.value; args = args.next) {
    if (is_infer) {
      infer_type(args.value, &arg_types[num_args]);
      arg_is_lval[num_args] = (args.value.kind == NodeKind.NK_lvar || args.value.kind == NodeKind.NK_deref || args.value.kind == NodeKind.NK_index);
    } else {
      get_expr_type(args.value, &arg_types[num_args]);
      arg_is_lval[num_args] = is_lvalue_node(args.value);
    }
    num_args++;
  }

  if (node.lhs) {
    Type lt;
    bool recv_is_lval = false;
    if (is_infer) {
      infer_type(node.lhs.lhs, &lt);
      recv_is_lval = (node.lhs.lhs.kind == NodeKind.NK_lvar || node.lhs.lhs.kind == NodeKind.NK_deref || node.lhs.lhs.kind == NodeKind.NK_index);
    } else {
      get_expr_type(node.lhs.lhs, &lt);
      recv_is_lval = is_lvalue_node(node.lhs.lhs);
    }

    // 1. Struct member function takes precedence over free-standing UFCS functions
    if (lt.name != null && !lt.is_slice && lt.array_dims == 0 && lt.ptr_depth <= 1 && find_struct(lt.name) != null) {
      char[256] mangled;
      snprintf(&mangled[0], 256, "_D_struct_%s_%.*s", lt.name, node.lhs.ident.len, node.lhs.ident.str);
      FunctionSymbol* mem_fs = resolve_overload_by_types(&mangled[0], arg_types, &arg_is_lval[0], num_args, true, false);
      if (mem_fs) {
        *out_is_member = true;
        return mem_fs;
      }
    }

    // 2. UFCS fallback: resolve free-standing function func(recv, args...)
    Type* ufcs_types = cast(Type*) calloc(21, Type.sizeof);
    bool[21] ufcs_is_lval;
    ufcs_types[0] = lt;
    ufcs_is_lval[0] = recv_is_lval;
    for (int i = 0; i < num_args; i++) {
      ufcs_types[i + 1] = arg_types[i];
      ufcs_is_lval[i + 1] = arg_is_lval[i];
    }
    char* fname = cast(char*) calloc(1, node.lhs.ident.len + 1);
    memcpy(fname, node.lhs.ident.str, node.lhs.ident.len);
    FunctionSymbol* ufcs_fs = resolve_overload_by_types(fname, ufcs_types, &ufcs_is_lval[0], num_args + 1, false, true);
    if (ufcs_fs) {
      *out_is_member = false;
      return ufcs_fs;
    }
    return null;
  }

  if (!node.ident) return null;
  char* name = cast(char*) calloc(1, node.ident.len + 1);
  memcpy(name, node.ident.str, node.ident.len);
  FunctionSymbol* fs = resolve_overload_by_types(name, arg_types, &arg_is_lval[0], num_args, false, true);
  if (fs) {
    return fs;
  }
  return find_function(name);
}

FunctionSymbol* find_dot_ufcs(Node* dot_node, bool is_infer, bool* out_is_member) {
  *out_is_member = false;
  if (!dot_node || dot_node.kind != NodeKind.NK_dot || !dot_node.ident) return null;

  Type lt;
  bool recv_is_lval = false;
  if (is_infer) {
    infer_type(dot_node.lhs, &lt);
    recv_is_lval = (dot_node.lhs.kind == NodeKind.NK_lvar || dot_node.lhs.kind == NodeKind.NK_deref || dot_node.lhs.kind == NodeKind.NK_index);
  } else {
    get_expr_type(dot_node.lhs, &lt);
    recv_is_lval = is_lvalue_node(dot_node.lhs);
  }

  // 1. 0-arg member function on struct
  if (lt.name != null && !lt.is_slice && lt.array_dims == 0 && lt.ptr_depth <= 1 && find_struct(lt.name) != null) {
    char[256] mangled;
    snprintf(&mangled[0], 256, "_D_struct_%s_%.*s", lt.name, dot_node.ident.len, dot_node.ident.str);
    FunctionSymbol* mem_fs = resolve_overload_by_types(&mangled[0], null, null, 0, true, false);
    if (mem_fs) {
      *out_is_member = true;
      return mem_fs;
    }
  }

  // 2. 1-arg free-standing UFCS function
  char* fname = cast(char*) calloc(1, dot_node.ident.len + 1);
  memcpy(fname, dot_node.ident.str, dot_node.ident.len);
  FunctionSymbol* ufcs_fs = resolve_overload_by_types(fname, &lt, &recv_is_lval, 1, false, true);
  if (ufcs_fs) {
    *out_is_member = false;
    return ufcs_fs;
  }
  return null;
}

/**
 * Checks if a node (or any statement inside it) is a return statement.
 */
bool is_returned(Node* node) {
  if (!node) {
    return false;
  }
  if (node.kind == NodeKind.NK_return_) {
    return true;
  }
  if (node.kind == NodeKind.NK_block) {
    for (NodeList* stmts = &node.statements; stmts; stmts = stmts.next) {
      if (is_returned(stmts.value)) {
        return true;
      }
    }
  }
  return false;
}

/**
 * Checks if a node (or block) ends with a return statement.
 */
bool ends_with_return(Node* node) {
  if (!node) {
    return false;
  }
  if (node.kind == NodeKind.NK_return_ || node.kind == NodeKind.NK_break_ ||
      node.kind == NodeKind.NK_continue_ || node.kind == NodeKind.NK_goto) {
    return true;
  }
  if (node.kind == NodeKind.NK_block) {
    Node* last = null;
    for (NodeList* stmts = &node.statements; stmts; stmts = stmts.next) {
      if (stmts.value) {
        last = stmts.value;
      }
    }
    return ends_with_return(last);
  }
  if (node.kind == NodeKind.NK_if_) {
    return ends_with_return(node.then) && ends_with_return(node.else_);
  }
  return false;
}

/**
 * Generates QBE IR for a binary operator node.
 * Returns: the register index holding the result.
 */
int gen_binop(Node* node, const char* binop) {
  int l = gen(node.lhs);
  int r = gen(node.rhs);
  
  char l_type = get_reg_type(l);
  char r_type = get_reg_type(r);
  
  char qbe_type = 'w';
  if (l_type == 'd' || r_type == 'd') qbe_type = 'd';
  else if (l_type == 's' || r_type == 's') qbe_type = 's';
  else if (l_type == 'l' || r_type == 'l') qbe_type = 'l';
  
  if (qbe_type == 'd') {
    if (l_type != 'd') {
      int cast_res = next_reg();
      if (l_type == 'l') {
        printf("  %%t%d =d sltof %%t%d\n", cast_res, l);
      } else {
        printf("  %%t%d =d swtof %%t%d\n", cast_res, l);
      }
      set_reg_type(cast_res, 'd');
      l = cast_res;
    }
    if (r_type != 'd') {
      int cast_res = next_reg();
      if (r_type == 'l') {
        printf("  %%t%d =d sltof %%t%d\n", cast_res, r);
      } else {
        printf("  %%t%d =d swtof %%t%d\n", cast_res, r);
      }
      set_reg_type(cast_res, 'd');
      r = cast_res;
    }
  } else if (qbe_type == 's') {
    if (l_type != 's') {
      int cast_res = next_reg();
      if (l_type == 'l') {
        printf("  %%t%d =s sltof %%t%d\n", cast_res, l);
      } else {
        printf("  %%t%d =s swtof %%t%d\n", cast_res, l);
      }
      set_reg_type(cast_res, 's');
      l = cast_res;
    }
    if (r_type != 's') {
      int cast_res = next_reg();
      if (r_type == 'l') {
        printf("  %%t%d =s sltof %%t%d\n", cast_res, r);
      } else {
        printf("  %%t%d =s swtof %%t%d\n", cast_res, r);
      }
      set_reg_type(cast_res, 's');
      r = cast_res;
    }
  } else if (qbe_type == 'l') {
    Type lt_d; get_expr_type(node.lhs, &lt_d);
    Type rt_d; get_expr_type(node.rhs, &rt_d);
    if (l_type == 'w') {
      int cast_res = next_reg();
      if (is_unsigned_arith_type(&lt_d)) {
        printf("  %%t%d =l extuw %%t%d\n", cast_res, l);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", cast_res, l);
      }
      set_reg_type(cast_res, 'l');
      l = cast_res;
    }
    if (r_type == 'w') {
      int cast_res = next_reg();
      if (is_unsigned_arith_type(&rt_d)) {
        printf("  %%t%d =l extuw %%t%d\n", cast_res, r);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", cast_res, r);
      }
      set_reg_type(cast_res, 'l');
      r = cast_res;
    }
  }
  
  const(char)* actual_op = binop;
  if (qbe_type == 'w' || qbe_type == 'l') {
    Type lt_u; get_expr_type(node.lhs, &lt_u);
    Type rt_u; get_expr_type(node.rhs, &rt_u);
    if (is_unsigned_arith_type(&lt_u) || is_unsigned_arith_type(&rt_u)) {
      if (strcmp(binop, "div") == 0) actual_op = "udiv";
      else if (strcmp(binop, "rem") == 0) actual_op = "urem";
      else if (strcmp(binop, "sar") == 0) actual_op = "shr";
    }
  }
  
  int res = next_reg();
  printf("  %%t%d =%c %s %%t%d, %%t%d\n", res, qbe_type, actual_op, l, r);
  set_reg_type(res, qbe_type);
  return res;
}

int gen_comparison(Node* node, const char* op) {
  int l = gen(node.lhs);
  int r = gen(node.rhs);
  int res = next_reg();
  
  char l_type = get_reg_type(l);
  char r_type = get_reg_type(r);
  
  char comp_type = 'w';
  if (l_type == 'd' || r_type == 'd') comp_type = 'd';
  else if (l_type == 's' || r_type == 's') comp_type = 's';
  else if (l_type == 'l' || r_type == 'l') comp_type = 'l';
  
  Type lt_cmp; get_expr_type(node.lhs, &lt_cmp);
  Type rt_cmp; get_expr_type(node.rhs, &rt_cmp);
  bool is_unsigned_cmp = is_unsigned_arith_type(&lt_cmp) || is_unsigned_arith_type(&rt_cmp);

  if (comp_type == 'l') {
    if (l_type == 'w') {
      int ext_res = next_reg();
      if (is_unsigned_arith_type(&lt_cmp)) {
        printf("  %%t%d =l extuw %%t%d\n", ext_res, l);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", ext_res, l);
      }
      set_reg_type(ext_res, 'l');
      l = ext_res;
    }
    if (r_type == 'w') {
      int ext_res = next_reg();
      if (is_unsigned_arith_type(&rt_cmp)) {
        printf("  %%t%d =l extuw %%t%d\n", ext_res, r);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", ext_res, r);
      }
      set_reg_type(ext_res, 'l');
      r = ext_res;
    }
  } else if (comp_type == 'd') {
    if (l_type == 's') {
      int ext_res = next_reg();
      printf("  %%t%d =d exts %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 'd');
      l = ext_res;
    } else if (l_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =d swtof %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 'd');
      l = ext_res;
    } else if (l_type == 'l') {
      int ext_res = next_reg();
      printf("  %%t%d =d sltof %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 'd');
      l = ext_res;
    }
    if (r_type == 's') {
      int ext_res = next_reg();
      printf("  %%t%d =d exts %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 'd');
      r = ext_res;
    } else if (r_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =d swtof %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 'd');
      r = ext_res;
    } else if (r_type == 'l') {
      int ext_res = next_reg();
      printf("  %%t%d =d sltof %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 'd');
      r = ext_res;
    }
  } else if (comp_type == 's') {
    if (l_type == 'd') {
      int ext_res = next_reg();
      printf("  %%t%d =s truncd %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 's');
      l = ext_res;
    } else if (l_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =s swtof %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 's');
      l = ext_res;
    } else if (l_type == 'l') {
      int ext_res = next_reg();
      printf("  %%t%d =s sltof %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 's');
      l = ext_res;
    }
    if (r_type == 'd') {
      int ext_res = next_reg();
      printf("  %%t%d =s truncd %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 's');
      r = ext_res;
    } else if (r_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =s swtof %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 's');
      r = ext_res;
    } else if (r_type == 'l') {
      int ext_res = next_reg();
      printf("  %%t%d =s sltof %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 's');
      r = ext_res;
    }
  }
  
  if (comp_type == 's' || comp_type == 'd') {
    printf("  %%t%d =w c%s%c %%t%d, %%t%d\n", res, op, comp_type, l, r);
  } else if (comp_type == 'l') {
    if (strcmp(op, "eq") == 0 || strcmp(op, "ne") == 0) {
      printf("  %%t%d =w c%sl %%t%d, %%t%d\n", res, op, l, r);
    } else if (is_unsigned_cmp) {
      printf("  %%t%d =w cu%sl %%t%d, %%t%d\n", res, op, l, r);
    } else {
      printf("  %%t%d =w cs%sl %%t%d, %%t%d\n", res, op, l, r);
    }
  } else {
    if (strcmp(op, "eq") == 0 || strcmp(op, "ne") == 0) {
      printf("  %%t%d =w c%sw %%t%d, %%t%d\n", res, op, l, r);
    } else if (is_unsigned_cmp) {
      printf("  %%t%d =w cu%sw %%t%d, %%t%d\n", res, op, l, r);
    } else {
      printf("  %%t%d =w cs%sw %%t%d, %%t%d\n", res, op, l, r);
    }
  }
  set_reg_type(res, 'w');
  return res;
}

/**
 * Resolves the type of an expression node.
 */
void get_expr_type(Node* node, Type* out_type) {
  Type t;
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  if (!node) {
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_num) {
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_str_literal) {
    t.name = "char";
    t.ptr_depth = 1;
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_float_num) {
    t.name = "double";
    if (node.ident.len > 0) {
      char last = node.ident.str[node.ident.len - 1];
      if (last == 'f' || last == 'F') {
        t.name = "float";
      }
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_funcall) {
    if (node.type.name != null) {
      *out_type = node.type;
      out_type.ptr_depth = 0;
      out_type.is_slice = false;
      out_type.array_dims = 0;
      return;
    }
    if (node.lhs != null) {
      if (node.lhs.kind == NodeKind.NK_dot && node.lhs.ident != null) {
        Type lt;
        get_expr_type(node.lhs.lhs, &lt);
        if (lt.name) {
          StructType* st = find_struct(lt.name);
          if (st) {
            Member* m = find_member_by_token(st, node.lhs.ident);
            if (m && m.type.fn_type_id > 0) {
              FnType* ft = get_fn_type(m.type.fn_type_id);
              if (ft) {
                *out_type = ft.return_type;
                return;
              }
            }
          }
        }
      } else {
        Type callee_t;
        get_expr_type(node.lhs, &callee_t);
        if (callee_t.fn_type_id > 0) {
          FnType* ft = get_fn_type(callee_t.fn_type_id);
          if (ft) {
            *out_type = ft.return_type;
            return;
          }
        }
      }
    } else if (node.ident != null && (is_local(node.ident) || is_global(node.ident))) {
      Type var_t;
      get_local_type(node.ident, &var_t);
      if (var_t.fn_type_id > 0) {
        FnType* ft = get_fn_type(var_t.fn_type_id);
        if (ft) {
          *out_type = ft.return_type;
          return;
        }
      }
    }
    bool is_mem = false;
    FunctionSymbol* fs = resolve_funcall_symbol(node, false, &is_mem);
    if (fs) {
      *out_type = fs.return_type;
      return;
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_lvar) {
    get_local_type(node.ident, out_type);
    return;
  }
  if (node.kind == NodeKind.NK_addr) {
    if (node.lhs && node.lhs.kind == NodeKind.NK_lvar &&
        !has_local(node.lhs.ident) && !is_global(node.lhs.ident)) {
      FunctionSymbol* fs = find_function_by_token(node.lhs.ident);
      if (fs) {
        t.name = "__fnptr";
        t.ptr_depth = 0;
        t.array_dims = 0;
        t.is_slice = false;
        t.is_ref = false;
        t.fn_type_id = fn_type_from_symbol(fs);
        *out_type = t;
        return;
      }
    }
    Type base;
    get_expr_type(node.lhs, &base);
    t.name = base.name;
    t.ptr_depth = base.ptr_depth + 1;
    t.fn_type_id = base.fn_type_id;
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_deref) {
    Type base;
    get_expr_type(node.lhs, &base);
    t.name = base.name;
    int depth = 0;
    if (base.ptr_depth > 0) depth = base.ptr_depth - 1;
    t.ptr_depth = depth;
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_cast_) {
    *out_type = node.type;
    return;
  }
  if (node.kind == NodeKind.NK_index) {
    Type base;
    get_expr_type(node.lhs, &base);
    t.name = base.name;
    t.fn_type_id = base.fn_type_id;
    t.is_slice = false;
    t.is_ref = false;
    if (base.is_slice) {
      t.ptr_depth = base.ptr_depth;
      t.array_dims = base.array_dims;
      for (int i = 0; i < t.array_dims; i++) {
        t.array_sizes[i] = base.array_sizes[i];
      }
    } else if (base.array_dims > 0) {
      t.ptr_depth = base.ptr_depth;
      t.array_dims = base.array_dims - 1;
      for (int i = 0; i < t.array_dims; i++) {
        t.array_sizes[i] = base.array_sizes[i + 1];
      }
    } else {
      int depth = 0;
      if (base.ptr_depth > 0) depth = base.ptr_depth - 1;
      t.ptr_depth = depth;
      t.array_dims = 0;
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_slice) {
    Type base;
    get_expr_type(node.lhs, &base);
    t.name = base.name;
    t.is_slice = true;
    if (base.is_slice) {
      t.ptr_depth = base.ptr_depth;
      t.array_dims = base.array_dims;
    } else if (base.array_dims > 0) {
      t.ptr_depth = base.ptr_depth;
      t.array_dims = base.array_dims - 1;
      for (int i = 0; i < t.array_dims; i++) {
        t.array_sizes[i] = base.array_sizes[i + 1];
      }
    } else {
      int depth = 0;
      if (base.ptr_depth > 0) depth = base.ptr_depth - 1;
      t.ptr_depth = depth;
      t.array_dims = 0;
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_ternary) {
    get_expr_type(node.then, out_type);
    return;
  }
  if (node.kind == NodeKind.NK_assign) {
    get_expr_type(node.lhs, out_type);
    return;
  }
  if (node.kind == NodeKind.NK_dot) {
    if (node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
      t.name = "int";
      t.ptr_depth = 0;
      t.array_dims = 0;
      *out_type = t;
      return;
    }
    Type lt;
    get_expr_type(node.lhs, &lt);
    if (lt.is_slice || lt.array_dims > 0) {
      if (node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) {
        t.name = "int";
        t.ptr_depth = 1;
        t.array_dims = 0;
        t.is_slice = false;
        *out_type = t;
        return;
      }
      if (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0) {
        t.name = lt.name;
        t.ptr_depth = lt.ptr_depth + 1;
        t.array_dims = 0;
        t.is_slice = false;
        *out_type = t;
        return;
      }
    }
    StructType* st = find_struct(lt.name);
    if (st) {
      Member* m = find_member(st, node.ident);
      if (m) {
        *out_type = m.type;
        return;
      }
    }
    bool is_mem = false;
    FunctionSymbol* ufcs_fs = find_dot_ufcs(node, false, &is_mem);
    if (ufcs_fs) {
      *out_type = ufcs_fs.return_type;
      return;
    }
    char[100] buf;
    const(char)* name = lt.name;
    if (!name) name = "null";
    snprintf(&buf[0], 100, "struct type expected for member access in get_expr_type, got '%s'", name);
    error(&buf[0]);
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_add || node.kind == NodeKind.NK_sub ||
      node.kind == NodeKind.NK_mul || node.kind == NodeKind.NK_div ||
      node.kind == NodeKind.NK_mod || node.kind == NodeKind.NK_bitwise_and ||
      node.kind == NodeKind.NK_bitwise_or || node.kind == NodeKind.NK_bitwise_xor ||
      node.kind == NodeKind.NK_lshift || node.kind == NodeKind.NK_rshift) {
    Type lt;
    get_expr_type(node.lhs, &lt);
    Type rt;
    get_expr_type(node.rhs, &rt);
    if (lt.ptr_depth > 0) {
      *out_type = lt;
      return;
    }
    if (rt.ptr_depth > 0) {
      *out_type = rt;
      return;
    }
    if (strcmp(lt.name, "double") == 0 || strcmp(rt.name, "double") == 0) {
      t.name = "double"; *out_type = t; return;
    }
    if (strcmp(lt.name, "float") == 0 || strcmp(rt.name, "float") == 0) {
      t.name = "float"; *out_type = t; return;
    }
    if (strcmp(lt.name, "ulong") == 0 || strcmp(rt.name, "ulong") == 0 ||
        strcmp(lt.name, "size_t") == 0 || strcmp(rt.name, "size_t") == 0) {
      t.name = "ulong"; *out_type = t; return;
    }
    if (strcmp(lt.name, "long") == 0 || strcmp(rt.name, "long") == 0 ||
        strcmp(lt.name, "ptrdiff_t") == 0 || strcmp(rt.name, "ptrdiff_t") == 0) {
      t.name = "long"; *out_type = t; return;
    }
    if (strcmp(lt.name, "uint") == 0 || strcmp(rt.name, "uint") == 0 ||
        strcmp(lt.name, "dchar") == 0 || strcmp(rt.name, "dchar") == 0) {
      t.name = "uint"; *out_type = t; return;
    }
    *out_type = lt;
    return;
  }
  *out_type = t;
}
/**
 * Generates QBE IR to calculate the address of an lvalue expression.
 * Returns: the register index holding the calculated address.
 */
int gen_addr(Node* node) {
  char address_type = qbe_address_type();
  if (node.kind == NodeKind.NK_lvar) {
    if (!has_local(node.ident) && !is_global(node.ident)) {
      Type this_type;
      if (get_local_type_silent("this", &this_type)) {
        StructType* st = find_struct(this_type.name);
        if (st) {
          Member* m = find_member_by_token(st, node.ident);
          if (m) {
            int this_reg = next_reg();
            printf("  %%t%d =l loadl %%this_addr\n", this_reg);
            set_reg_type(this_reg, 'l');
            if (m.offset == 0) {
              return this_reg;
            }
            int res = next_reg();
            printf("  %%t%d =l add %%t%d, %d\n", res, this_reg, m.offset);
            set_reg_type(res, 'l');
            return res;
          }
        }
      }
    }
    
    int res = next_reg();
    if (!is_local(node.ident) && !is_global(node.ident)) {
      FunctionSymbol* fs = find_function_by_token(node.ident);
      if (fs) {
        printf("  %%t%d =%c copy $%s\n", res, address_type, fs.name);
        set_reg_type(res, address_type);
        return res;
      }
    }
    if (!is_local(node.ident) && is_global(node.ident)) {
      printf("  %%t%d =%c copy $%.*s\n", res, address_type, node.ident.len, node.ident.str);
    } else {
      const(char)* slabel = get_local_static_label(node.ident);
      if (slabel != null) {
        printf("  %%t%d =%c copy $%s\n", res, address_type, slabel);
      } else {
        Type t;
        get_local_type(node.ident, &t);
        if (t.is_ref) {
          if (target_layout == TargetLayout.Wasm32) {
            printf("  %%t%d =w loadw %%%.*s_addr\n", res, node.ident.len, node.ident.str);
          } else {
            printf("  %%t%d =l loadl %%%.*s_addr\n", res, node.ident.len, node.ident.str);
          }
        } else {
          printf("  %%t%d =%c copy %%%.*s_addr\n", res, address_type, node.ident.len, node.ident.str);
        }
      }
    }
    set_reg_type(res, address_type);
    return res;
  }
  if (node.kind == NodeKind.NK_deref) {
    return gen(node.lhs);
  }
  if (node.kind == NodeKind.NK_index) {
      Type lt;
      get_expr_type(node.lhs, &lt);
      int l;
      Type tmp_type;
      if (lt.is_slice) {
        int slice_addr = gen_addr(node.lhs);
        int ptr_addr = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_addr, slice_addr);
        set_reg_type(ptr_addr, 'l');
        
        l = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", l, ptr_addr);
        set_reg_type(l, 'l');
        
        tmp_type.name = lt.name;
        tmp_type.ptr_depth = lt.ptr_depth;
        tmp_type.array_dims = lt.array_dims;
        tmp_type.is_slice = false;
        tmp_type.fn_type_id = lt.fn_type_id;
      } else {
        if (lt.array_dims > 0) {
          l = gen_addr(node.lhs);
        } else {
          l = gen(node.lhs);
        }
        tmp_type.name = lt.name;
        tmp_type.is_slice = false;
        tmp_type.fn_type_id = lt.fn_type_id;
        if (lt.array_dims > 0) {
          tmp_type.ptr_depth = lt.ptr_depth;
          tmp_type.array_dims = lt.array_dims - 1;
          for (int i = 0; i < tmp_type.array_dims; i++) {
            tmp_type.array_sizes[i] = lt.array_sizes[i + 1];
          }
        } else {
          tmp_type.ptr_depth = lt.ptr_depth - 1;
          tmp_type.array_dims = 0;
        }
      }
      int r = gen(node.rhs);
      int scale = get_type_size(&tmp_type);
      int offset_reg = r;
      if (scale > 1) {
        int mul_res = next_reg();
        printf("  %%t%d =w mul %%t%d, %d\n", mul_res, r, scale);
        offset_reg = mul_res;
      }
      int add_res = next_reg();
      if (target_layout == TargetLayout.Wasm32) {
        printf("  %%t%d =w add %%t%d, %%t%d\n", add_res, l, offset_reg);
        set_reg_type(add_res, 'w');
      } else {
        int ext_res = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
        printf("  %%t%d =l add %%t%d, %%t%d\n", add_res, l, ext_res);
        set_reg_type(add_res, 'l');
      }
      return add_res;
  }
  if (node.kind == NodeKind.NK_funcall) {
    bool is_mem = false;
    FunctionSymbol* fs = resolve_funcall_symbol(node, false, &is_mem);
    if (fs && fs.return_type.is_ref) {
      return gen_funcall_impl(node, false);
    }
    error("lvalue expected");
  }
  if (node.kind == NodeKind.NK_dot) {
    if (node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
      error("sizeof property has no address");
    }
    Type lt;
    get_expr_type(node.lhs, &lt);
    if (lt.is_slice) {
      int struct_addr = gen_addr(node.lhs);
      if (node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) {
        return struct_addr;
      }
      if (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0) {
        int res = next_reg();
        printf("  %%t%d =%c add %%t%d, 8\n", res, qbe_address_type(), struct_addr);
        set_reg_type(res, qbe_address_type());
        return res;
      }
    }
    StructType* st = null;
    if (lt.name != null && !lt.is_slice) {
      st = find_struct(lt.name);
    }
    Member* m = null;
    if (st) {
      m = find_member(st, node.ident);
    }
    if (!m) {
      bool is_mem = false;
      FunctionSymbol* ufcs_fs = find_dot_ufcs(node, false, &is_mem);
      if (ufcs_fs && ufcs_fs.return_type.is_ref) {
        Node* call_node = new_node(NodeKind.NK_funcall);
        call_node.lhs = node;
        return gen_funcall_impl(call_node, false);
      }
      if (!st) {
        char[100] buf;
        const(char)* name = lt.name;
        if (!name) name = "null";
        snprintf(&buf[0], 100, "struct type expected for member access, got '%s'", name);
        error(&buf[0]);
      }
      char[100] buf;
      snprintf(&buf[0], 100, "member '%.*s' not found in struct '%s'",
               node.ident.len, node.ident.str, st.name);
      error(&buf[0]);
    }
    
    int struct_addr;
    if (lt.ptr_depth > 0) {
      struct_addr = gen(node.lhs);
    } else {
      struct_addr = gen_addr(node.lhs);
    }
    
    if (m.offset == 0) {
      return struct_addr;
    }
    int res = next_reg();
    printf("  %%t%d =%c add %%t%d, %d\n", res, qbe_address_type(), struct_addr, m.offset);
    set_reg_type(res, qbe_address_type());
    return res;
  }
  error("lvalue expected");
  return 0;
}

/**
 * Emits QBE IR to load a value of type `t` from the address in `addr_reg`.
 * Returns: the register index holding the loaded value.
 */
int emit_load(int addr_reg, Type* t) {
  int size = get_type_size(t);
  int ret = next_reg();
  if (t.ptr_depth > 0 || t.fn_type_id > 0) {
    if (target_layout == TargetLayout.Wasm32) {
      printf("  %%t%d =w loadw %%t%d\n", ret, addr_reg);
      set_reg_type(ret, 'w');
    } else {
      printf("  %%t%d =l loadl %%t%d\n", ret, addr_reg);
      set_reg_type(ret, 'l');
    }
  } else if (strcmp(t.name, "float") == 0) {
    printf("  %%t%d =s loads %%t%d\n", ret, addr_reg);
    set_reg_type(ret, 's');
  } else if (strcmp(t.name, "double") == 0) {
    printf("  %%t%d =d loadd %%t%d\n", ret, addr_reg);
    set_reg_type(ret, 'd');
  } else if (is_64bit_int_type(t)) {
    printf("  %%t%d =l loadl %%t%d\n", ret, addr_reg);
    set_reg_type(ret, 'l');
  } else if (size == 1) {
    if (strcmp(t.name, "byte") == 0) {
      printf("  %%t%d =w loadsb %%t%d\n", ret, addr_reg);
    } else {
      printf("  %%t%d =w loadub %%t%d\n", ret, addr_reg);
    }
    set_reg_type(ret, 'w');
  } else if (size == 2) {
    if (strcmp(t.name, "short") == 0) {
      printf("  %%t%d =w loadsh %%t%d\n", ret, addr_reg);
    } else {
      printf("  %%t%d =w loaduh %%t%d\n", ret, addr_reg);
    }
    set_reg_type(ret, 'w');
  } else if (size == 4) {
    printf("  %%t%d =w loadw %%t%d\n", ret, addr_reg);
    set_reg_type(ret, 'w');
  } else {
    char[100] buf;
    const(char)* tname = t.name;
    if (!tname) tname = "null";
    snprintf(&buf[0], 100, "cannot load struct value directly: '%s' ptr_depth=%d", tname, t.ptr_depth);
    error(&buf[0]);
  }
  return ret;
}

/**
 * Emits QBE IR to store a value from `val_reg` to the address in `addr_reg`.
 */
void emit_store(int val_reg, int addr_reg, Type* t) {
  int size = get_type_size(t);
  if (t.ptr_depth > 0 || t.fn_type_id > 0) {
    if (target_layout == TargetLayout.Wasm32) {
      printf("  storew %%t%d, %%t%d\n", val_reg, addr_reg);
      return;
    }
    char val_type = get_reg_type(val_reg);
    if (val_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =l extsw %%t%d\n", ext_res, val_reg);
      set_reg_type(ext_res, 'l');
      val_reg = ext_res;
    }
    printf("  storel %%t%d, %%t%d\n", val_reg, addr_reg);
  } else if (strcmp(t.name, "float") == 0) {
    printf("  stores %%t%d, %%t%d\n", val_reg, addr_reg);
  } else if (strcmp(t.name, "double") == 0) {
    printf("  stored %%t%d, %%t%d\n", val_reg, addr_reg);
  } else if (is_64bit_int_type(t)) {
    char val_type = get_reg_type(val_reg);
    if (val_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =l extsw %%t%d\n", ext_res, val_reg);
      set_reg_type(ext_res, 'l');
      val_reg = ext_res;
    }
    printf("  storel %%t%d, %%t%d\n", val_reg, addr_reg);
  } else if (size == 1 || size == 2 || size == 4) {
    char val_type = get_reg_type(val_reg);
    if (val_type == 'l') {
      int trunc_res = next_reg();
      printf("  %%t%d =w copy %%t%d\n", trunc_res, val_reg);
      set_reg_type(trunc_res, 'w');
      val_reg = trunc_res;
    }
    if (size == 1) {
      printf("  storeb %%t%d, %%t%d\n", val_reg, addr_reg);
    } else if (size == 2) {
      printf("  storeh %%t%d, %%t%d\n", val_reg, addr_reg);
    } else {
      printf("  storew %%t%d, %%t%d\n", val_reg, addr_reg);
    }
  } else {
    error("cannot store struct value directly");
  }
}

/**
 * Generates QBE IR to copy struct members recursively (for struct assignment).
 */
void copy_struct_members(const(char)* struct_name, int lhs_addr_reg, int rhs_addr_reg) {
  StructType* st = find_struct(struct_name);
  if (st.is_union) {
    char addr_t = qbe_address_type();
    int off = 0;
    while (off < st.size) {
      int dst = lhs_addr_reg;
      int src = rhs_addr_reg;
      if (off > 0) {
        dst = next_reg();
        printf("  %%t%d =%c add %%t%d, %d\n", dst, addr_t, lhs_addr_reg, off);
        set_reg_type(dst, addr_t);
        src = next_reg();
        printf("  %%t%d =%c add %%t%d, %d\n", src, addr_t, rhs_addr_reg, off);
        set_reg_type(src, addr_t);
      }
      int rem = st.size - off;
      if (rem >= 8) {
        int v = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", v, src);
        set_reg_type(v, 'l');
        printf("  storel %%t%d, %%t%d\n", v, dst);
        off = off + 8;
      } else if (rem >= 4) {
        int v = next_reg();
        printf("  %%t%d =w loadw %%t%d\n", v, src);
        set_reg_type(v, 'w');
        printf("  storew %%t%d, %%t%d\n", v, dst);
        off = off + 4;
      } else {
        int v = next_reg();
        printf("  %%t%d =w loadub %%t%d\n", v, src);
        set_reg_type(v, 'w');
        printf("  storeb %%t%d, %%t%d\n", v, dst);
        off = off + 1;
      }
    }
    return;
  }
  for (int i = 0; i < st.members_count; i++) {
    Member* m = &st.members[i];
    
    int mem_lhs_addr = next_reg();
    printf("  %%t%d =l add %%t%d, %d\n", mem_lhs_addr, lhs_addr_reg, m.offset);
    set_reg_type(mem_lhs_addr, 'l');
    
    int mem_rhs_addr = next_reg();
    printf("  %%t%d =l add %%t%d, %d\n", mem_rhs_addr, rhs_addr_reg, m.offset);
    set_reg_type(mem_rhs_addr, 'l');
    
    int array_len = 1;
    if (m.type.array_dims > 0) {
      for (int j = 0; j < m.type.array_dims; j++) {
        array_len = array_len * m.type.array_sizes[j];
      }
    }
    Type elem_type = m.type;
    elem_type.array_dims = 0;
    int elem_size = get_type_size(&elem_type);
    
    for (int j = 0; j < array_len; j++) {
      int elem_lhs_addr = mem_lhs_addr;
      int elem_rhs_addr = mem_rhs_addr;
      if (m.type.array_dims > 0 && j > 0) {
        elem_lhs_addr = next_reg();
        printf("  %%t%d =l add %%t%d, %d\n", elem_lhs_addr, mem_lhs_addr, j * elem_size);
        set_reg_type(elem_lhs_addr, 'l');
        
        elem_rhs_addr = next_reg();
        printf("  %%t%d =l add %%t%d, %d\n", elem_rhs_addr, mem_rhs_addr, j * elem_size);
        set_reg_type(elem_rhs_addr, 'l');
      }
      
      if (elem_type.ptr_depth == 0 && find_struct(elem_type.name)) {
        copy_struct_members(elem_type.name, elem_lhs_addr, elem_rhs_addr);
      } else {
        int val = emit_load(elem_rhs_addr, &elem_type);
        emit_store(val, elem_lhs_addr, &elem_type);
      }
    }
  }
}

int gen_inc_dec(Node* node, bool is_inc, bool is_prefix) {
  int addr = gen_addr(node.lhs);
  Type t;
  get_expr_type(node.lhs, &t);
  int val = emit_load(addr, &t);
  
  int scale = 1;
  if (t.ptr_depth > 0) {
    Type tmp_type;
    tmp_type.name = t.name;
    tmp_type.ptr_depth = t.ptr_depth - 1;
    tmp_type.array_dims = 0;
    tmp_type.is_slice = false;
    tmp_type.is_ref = false;
    tmp_type.fn_type_id = t.fn_type_id;
    scale = get_type_size(&tmp_type);
  }
  
  char qbe_type = get_reg_type(val);
  if (qbe_type != 'w' && qbe_type != 'l') qbe_type = 'w';
  
  int new_val = next_reg();
  if (is_inc) {
    printf("  %%t%d =%c add %%t%d, %d\n", new_val, qbe_type, val, scale);
  } else {
    printf("  %%t%d =%c sub %%t%d, %d\n", new_val, qbe_type, val, scale);
  }
  set_reg_type(new_val, qbe_type);
  
  emit_store(new_val, addr, &t);
  
  if (is_prefix) {
    return new_val;
  } else {
    return val;
  }
}


int gen_indirect_funcall(Node* node, bool* out_handled) {
  *out_handled = false;
  if (node.type.name != null) return 0;

  bool is_indirect_call = false;
  int indirect_fn_reg = 0;
  FnType* indirect_ft = null;

  if (node.lhs == null && node.ident != null && (is_local(node.ident) || is_global(node.ident))) {
    Type var_t;
    get_local_type(node.ident, &var_t);
    if (var_t.fn_type_id > 0) {
      is_indirect_call = true;
      Node* lvar_n = new_node(NodeKind.NK_lvar);
      lvar_n.ident = node.ident;
      indirect_fn_reg = emit_load(gen_addr(lvar_n), &var_t);
      indirect_ft = get_fn_type(var_t.fn_type_id);
    }
  } else if (node.lhs != null && node.lhs.kind == NodeKind.NK_dot && node.lhs.ident != null) {
    Type lt;
    get_expr_type(node.lhs.lhs, &lt);
    StructType* st = find_struct(lt.name);
    if (st) {
      Member* m = find_member_by_token(st, node.lhs.ident);
      if (m && m.type.fn_type_id > 0) {
        is_indirect_call = true;
        indirect_fn_reg = gen(node.lhs);
        indirect_ft = get_fn_type(m.type.fn_type_id);
      }
    }
  } else if (node.lhs != null && node.lhs.kind != NodeKind.NK_dot) {
    Type callee_t;
    get_expr_type(node.lhs, &callee_t);
    if (callee_t.fn_type_id > 0) {
      is_indirect_call = true;
      indirect_fn_reg = gen(node.lhs);
      indirect_ft = get_fn_type(callee_t.fn_type_id);
    }
  }

  if (!is_indirect_call || !indirect_ft) return 0;
  *out_handled = true;

  int[21] iargs;
  int in_arg = 0;
  for (NodeList* args = &node.args; args.value; args = args.next) {
    if (in_arg < indirect_ft.num_params && indirect_ft.param_types[in_arg].is_ref) {
      iargs[in_arg] = gen_addr(args.value);
    } else {
      iargs[in_arg] = gen(args.value);
    }
    if (in_arg < indirect_ft.num_params && !indirect_ft.param_types[in_arg].is_ref && !indirect_ft.param_types[in_arg].is_slice) {
      char expected_c = qbe_type_for_type(&indirect_ft.param_types[in_arg]);
      char actual_c = get_reg_type(iargs[in_arg]);
      if (expected_c == 'l' && actual_c == 'w') {
        int ext_res = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", ext_res, iargs[in_arg]);
        set_reg_type(ext_res, 'l');
        iargs[in_arg] = ext_res;
      } else if (expected_c == 'w' && actual_c == 'l') {
        int trunc_res = next_reg();
        printf("  %%t%d =w copy %%t%d\n", trunc_res, iargs[in_arg]);
        set_reg_type(trunc_res, 'w');
        iargs[in_arg] = trunc_res;
      }
    }
    in_arg++;
  }
  bool returns_void_i = indirect_ft.return_type.ptr_depth == 0 &&
    !indirect_ft.return_type.is_ref &&
    indirect_ft.return_type.fn_type_id == 0 &&
    strcmp(indirect_ft.return_type.name, "void") == 0;
  char ret_type_i = qbe_type_for_type(&indirect_ft.return_type);
  int res_i = returns_void_i ? 0 : next_reg();
  if (returns_void_i) {
    printf("  call %%t%d(", indirect_fn_reg);
  } else {
    printf("  %%t%d =%c call %%t%d(", res_i, ret_type_i, indirect_fn_reg);
  }
  for (int i = 0; i < in_arg; ++i) {
    if (indirect_ft.is_variadic && i == indirect_ft.num_params) {
      printf("..., ");
    }
    char c = get_reg_type(iargs[i]);
    if (c != 'w' && c != 'l' && c != 's' && c != 'd') c = 'w';
    printf("%c %%t%d", c, iargs[i]);
    if (i != in_arg - 1) {
      printf(", ");
    }
  }
  printf(")\n");
  if (!returns_void_i) set_reg_type(res_i, ret_type_i);
  return res_i;
}

int gen_funcall_receiver(Node* node, FunctionSymbol* fs, bool is_member_call) {
  if (is_member_call) {
    Type lt;
    get_expr_type(node.lhs.lhs, &lt);
    if (lt.ptr_depth > 0) {
      return gen(node.lhs.lhs);
    }
    return gen_addr(node.lhs.lhs);
  }
  if (fs) {
    Type* p0 = null;
    if (fs.num_params > 0) {
      p0 = &fs.params_types[0];
    }
    if (p0 && p0.is_ref) {
      return gen_addr(node.lhs.lhs);
    }
    if (p0 && (p0.is_slice || (p0.ptr_depth == 0 && p0.name != null && find_struct(p0.name) != null))) {
      if (node.lhs.lhs.kind == NodeKind.NK_slice || node.lhs.lhs.kind == NodeKind.NK_funcall || node.lhs.lhs.kind == NodeKind.NK_ternary) {
        return gen(node.lhs.lhs);
      }
      return gen_addr(node.lhs.lhs);
    }
    return gen(node.lhs.lhs);
  }
  char[256] err_buf;
  snprintf(&err_buf[0], 256, "unknown member or UFCS function '%.*s'",
           node.lhs.ident.len, node.lhs.ident.str);
  error(&err_buf[0]);
  return 0;
}

int gen_funcall_arg(Node* arg_node, Type* pt) {
  if (pt && pt.is_ref) {
    return gen_addr(arg_node);
  }
  if (pt && (pt.is_slice || (pt.ptr_depth == 0 && pt.name != null && find_struct(pt.name) != null))) {
    if (arg_node.kind == NodeKind.NK_slice || arg_node.kind == NodeKind.NK_funcall || arg_node.kind == NodeKind.NK_ternary) {
      return gen(arg_node);
    }
    return gen_addr(arg_node);
  }
  return gen(arg_node);
}

void widen_funcall_args(FunctionSymbol* fs, int* args_vars, int n_arg) {
  if (!fs) return;
  for (int i = 0; i < n_arg && i < fs.num_params; ++i) {
    if (!fs.params_types[i].is_ref && !fs.params_types[i].is_slice) {
      char expected_c = qbe_type_for_type(&fs.params_types[i]);
      char actual_c = get_reg_type(args_vars[i]);
      if (expected_c == 'l' && actual_c == 'w') {
        int ext_res = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", ext_res, args_vars[i]);
        set_reg_type(ext_res, 'l');
        args_vars[i] = ext_res;
      } else if (expected_c == 'w' && actual_c == 'l') {
        int trunc_res = next_reg();
        printf("  %%t%d =w copy %%t%d\n", trunc_res, args_vars[i]);
        set_reg_type(trunc_res, 'w');
        args_vars[i] = trunc_res;
      }
    }
  }
}

int emit_direct_funcall(FunctionSymbol* fs, char* mangled_func_name, int mangled_func_len, int* args_vars, int n_arg, bool deref_ref_ret) {
  bool returns_void = fs && fs.return_type.ptr_depth == 0 && !fs.return_type.is_ref &&
    fs.return_type.fn_type_id == 0 &&
    strcmp(fs.return_type.name, "void") == 0;
  char ret_type = 'w';
  if (fs) {
    ret_type = qbe_type_for_type(&fs.return_type);
  }
  widen_funcall_args(fs, args_vars, n_arg);
  int res = returns_void ? 0 : next_reg();
  if (returns_void) {
    printf("  call $%.*s(", mangled_func_len, mangled_func_name);
  } else {
    printf("  %%t%d =%c call $%.*s(", res, ret_type, mangled_func_len, mangled_func_name);
  }
  for (int i = 0; i < n_arg; ++i) {
    if (fs && fs.is_variadic && i == fs.num_params) {
      printf("..., ");
    }
    char c = get_reg_type(args_vars[i]);
    if (c != 'w' && c != 'l' && c != 's' && c != 'd') c = 'w';
    printf("%c %%t%d", c, args_vars[i]);
    if (i != n_arg - 1) {
      printf(", ");
    }
  }
  printf(")\n");
  if (!returns_void) set_reg_type(res, ret_type);
  if (deref_ref_ret && fs && fs.return_type.is_ref) {
    Type val_t = fs.return_type;
    val_t.is_ref = false;
    bool is_agg = val_t.is_slice || (val_t.ptr_depth == 0 && val_t.name != null && find_struct(val_t.name) != null);
    if (!is_agg) {
      return emit_load(res, &val_t);
    }
  }
  return res;
}

int gen_funcall_impl(Node* node, bool deref_ref_ret) {
  bool handled_indirect = false;
  int indirect_res = gen_indirect_funcall(node, &handled_indirect);
  if (handled_indirect) {
    return indirect_res;
  }

  int[21] args_vars;
  int n_arg = 0;
  FunctionSymbol* fs = null;
  int start_arg_idx = 0;
  int struct_addr = 0;
  bool is_member_call = false;

  if (node.type.name != null) {
    int size = get_type_size(&node.type);
    int alignment = get_type_alignment(&node.type);
    if (alignment < 4) alignment = 4;
    struct_addr = next_reg();
    printf("  %%t%d =%c alloc%d %d\n", struct_addr, qbe_address_type(), alignment, size);
    set_reg_type(struct_addr, qbe_address_type());
    args_vars[0] = struct_addr;
    start_arg_idx = 1;
  } else {
    fs = resolve_funcall_symbol(node, false, &is_member_call);
  }

  if (node.lhs) {
    args_vars[0] = gen_funcall_receiver(node, fs, is_member_call);
    start_arg_idx = 1;
  }

  int num_args = 0;
  for (NodeList* args = &node.args; args.value; args = args.next) {
    num_args++;
  }

  FunctionSymbol* candidate_fs = fs;
  if (!candidate_fs && node.type.name != null && node.ident) {
    char* name = cast(char*) calloc(1, node.ident.len + 1);
    memcpy(name, node.ident.str, node.ident.len);
    candidate_fs = resolve_overload_by_nodes(name, &node.args, num_args);
  }

  n_arg = start_arg_idx;
  int user_arg_idx = 0;
  for (NodeList* args = &node.args; args.value; args = args.next) {
    int param_idx = (node.lhs || (candidate_fs && candidate_fs.is_member)) ? (user_arg_idx + 1) : user_arg_idx;
    Type* pt = null;
    if (candidate_fs && param_idx < candidate_fs.num_params) {
      pt = &candidate_fs.params_types[param_idx];
    }
    args_vars[n_arg] = gen_funcall_arg(args.value, pt);
    n_arg++;
    user_arg_idx++;
  }
  assert(n_arg < 21);

  char* mangled_func_name = null;
  int mangled_func_len = 0;
  if (!fs && candidate_fs) {
    fs = candidate_fs;
  }
  if (!fs && !node.lhs) {
    char* name = cast(char*) calloc(1, node.ident.len + 1);
    memcpy(name, node.ident.str, node.ident.len);
    fs = resolve_overload(name, &args_vars[start_arg_idx], n_arg - start_arg_idx);
    if (!fs) {
      mangled_func_name = name;
      mangled_func_len = node.ident.len;
    }
  }
  if (fs) {
    mangled_func_name = cast(char*) fs.name;
    mangled_func_len = cast(int) strlen(mangled_func_name);
  }

  int res = emit_direct_funcall(fs, mangled_func_name, mangled_func_len, &args_vars[0], n_arg, deref_ref_ret);
  if (node.type.name != null) {
    return struct_addr;
  }
  return res;
}

void gen_foreach_array(Node* node, Type* agg_t) {
  bool is_reverse = (node.val != 0);
  Node* arr_ref = new_node(NodeKind.NK_lvar);
  if (node.lhs.kind == NodeKind.NK_lvar) {
    arr_ref.ident = node.lhs.ident;
  } else {
    Node* arr_decl = new_node(NodeKind.NK_var_decl);
    arr_decl.ident = node.params[1];
    arr_decl.type = *agg_t;
    arr_decl.type.is_ref = false;
    arr_decl.lhs = node.lhs;
    gen(arr_decl);
    arr_ref.ident = node.params[1];
  }

  Node* len_dot = new_node(NodeKind.NK_dot);
  len_dot.lhs = arr_ref;
  len_dot.ident = make_fake_token("length");

  Node* len_decl = new_node(NodeKind.NK_var_decl);
  len_decl.ident = node.params[2];
  len_decl.lhs = len_dot;
  gen(len_decl);

  Node* idx_decl = new_node(NodeKind.NK_var_decl);
  idx_decl.ident = node.params[3];
  if (!is_reverse) {
    idx_decl.lhs = new_node_num(0);
  } else {
    Node* len_var = new_node(NodeKind.NK_lvar);
    len_var.ident = node.params[2];
    idx_decl.lhs = new_node_binop(NodeKind.NK_sub, len_var, new_node_num(1));
  }
  gen(idx_decl);

  Node* idx_var = new_node(NodeKind.NK_lvar);
  idx_var.ident = node.params[3];

  Node* cond_node = null;
  if (!is_reverse) {
    Node* len_var_c = new_node(NodeKind.NK_lvar);
    len_var_c.ident = node.params[2];
    cond_node = new_node_binop(NodeKind.NK_lt_op, idx_var, len_var_c);
  } else {
    cond_node = new_node_binop(NodeKind.NK_le, new_node_num(0), idx_var);
  }

  Node* advance_node = new_node(!is_reverse ? NodeKind.NK_post_inc : NodeKind.NK_post_dec);
  advance_node.lhs = idx_var;

  int label_id = next_reg();
  printf("@forcond%d\n", label_id);
  int cond_reg = gen(cond_node);
  printf("  jnz %%t%d, @forthen%d, @forend%d\n", cond_reg, label_id, label_id);
  printf("@forthen%d\n", label_id);

  if (node.params[0] != null) {
    Node* user_idx_decl = new_node(NodeKind.NK_var_decl);
    user_idx_decl.ident = node.params[0];
    user_idx_decl.type = node.params_types[0];
    user_idx_decl.lhs = idx_var;
    gen(user_idx_decl);
  }

  Node* elem_idx = new_node(NodeKind.NK_index);
  elem_idx.lhs = arr_ref;
  elem_idx.rhs = idx_var;

  Node* elem_decl = new_node(NodeKind.NK_var_decl);
  elem_decl.ident = node.ident;
  elem_decl.type = node.type;
  if (node.type.is_ref) {
    Node* addr_node = new_node(NodeKind.NK_addr);
    addr_node.lhs = elem_idx;
    elem_decl.lhs = addr_node;
  } else {
    elem_decl.lhs = elem_idx;
  }
  gen(elem_decl);

  push_loop('f', label_id);
  gen(node.then);
  pop_loop();

  printf("@forpost%d\n", label_id);
  gen(advance_node);
  printf("  jmp @forcond%d\n", label_id);
  printf("@forend%d\n", label_id);
}

void gen_foreach_range(Node* node, Type* agg_t) {
  bool is_reverse = (node.val != 0);
  const(char)* elem_prim = is_reverse ? "back" : "front";
  const(char)* pop_prim = is_reverse ? "popBack" : "popFront";

  // Copy aggregate into hidden local __foreach_agg_N
  Node* rng_decl = new_node(NodeKind.NK_var_decl);
  rng_decl.ident = node.params[1];
  rng_decl.type = *agg_t;
  rng_decl.type.is_ref = false;
  rng_decl.lhs = node.lhs;
  gen(rng_decl);

  Node* rng_lvar = new_node(NodeKind.NK_lvar);
  rng_lvar.ident = node.params[1];

  Node* empty_dot = new_node(NodeKind.NK_dot);
  empty_dot.lhs = rng_lvar;
  empty_dot.ident = make_fake_token("empty");

  Node* front_dot = new_node(NodeKind.NK_dot);
  front_dot.lhs = rng_lvar;
  front_dot.ident = make_fake_token(cast(char*) elem_prim);

  Node* pop_dot = new_node(NodeKind.NK_dot);
  pop_dot.lhs = rng_lvar;
  pop_dot.ident = make_fake_token(cast(char*) pop_prim);

  Node* pop_call = new_node(NodeKind.NK_funcall);
  pop_call.lhs = pop_dot;

  int label_id = next_reg();
  printf("@forcond%d\n", label_id);
  int empty_val = gen(empty_dot);
  printf("  jnz %%t%d, @forend%d, @forthen%d\n", empty_val, label_id, label_id);
  printf("@forthen%d\n", label_id);

  Node* elem_decl = new_node(NodeKind.NK_var_decl);
  elem_decl.ident = node.ident;
  elem_decl.type = node.type;
  if (node.type.is_ref) {
    Node* addr_node = new_node(NodeKind.NK_addr);
    addr_node.lhs = front_dot;
    elem_decl.lhs = addr_node;
  } else {
    elem_decl.lhs = front_dot;
  }
  gen(elem_decl);

  push_loop('f', label_id);
  gen(node.then);
  pop_loop();

  printf("@forpost%d\n", label_id);
  gen(pop_call);
  printf("  jmp @forcond%d\n", label_id);
  printf("@forend%d\n", label_id);
}

/**
 * Recursively generates QBE IR for the given AST node.
 * Returns: the register index holding the result of the node expression, or 0 if none.
 */
int gen(Node* node) {
  if (!node) {
    return 0;
  }
  if (node.kind == NodeKind.NK_scope_exit) {
    assert(active_raii_stack_count < MAX_ACTIVE_RAII, "active_raii_stack overflow");
    active_raii_stack[active_raii_stack_count++] = node;
    return 0;
  }
  if (node.kind == NodeKind.NK_continue_) {
      char type = current_continue_type();
      int id = current_continue_id();
      if (type == 'w') {
        printf("  jmp @cond%d\n", id);
      } else if (type == 'f') {
        printf("  jmp @forpost%d\n", id);
      } else if (type == 'd') {
        printf("  jmp @docond%d\n", id);
      }
      return 0;
    }
  if (node.kind == NodeKind.NK_break_) {
      char type = current_break_type();
      int id = current_break_id();
      if (type == 'w') {
        printf("  jmp @break%d\n", id);
      } else if (type == 'f') {
        printf("  jmp @forend%d\n", id);
      } else if (type == 'd') {
        printf("  jmp @doend%d\n", id);
      } else if (type == 's') {
        printf("  jmp @switch_end%d\n", id);
      }
      return 0;
    }
    if (node.kind == NodeKind.NK_addr) {
      return gen_addr(node.lhs);
    }
  if (node.kind == NodeKind.NK_deref) {
    int addr = gen(node.lhs);
    Type t;
    get_expr_type(node, &t);
    return emit_load(addr, &t);
  }
  if (node.kind == NodeKind.NK_num) {
      int res = next_reg();
      printf("  %%t%d =w copy %d\n", res, node.val);
      set_reg_type(res, 'w');
      return res;
    }
  if (node.kind == NodeKind.NK_float_num) {
      Type t;
      get_expr_type(node, &t);
      char qbe_type = (strcmp(t.name, "float") == 0) ? 's' : 'd';
      int res = next_reg();
      int lit_len = node.ident.len;
      if (lit_len > 0 && (node.ident.str[lit_len - 1] == 'f' || node.ident.str[lit_len - 1] == 'F')) {
        lit_len--;
      }
      printf("  %%t%d =%c copy %c_%.*s\n", res, qbe_type, qbe_type, lit_len, node.ident.str);
      set_reg_type(res, qbe_type);
      return res;
    }
  if (node.kind == NodeKind.NK_lvar) {
      int addr = gen_addr(node);
      Type t;
      get_local_type(node.ident, &t);
      return emit_load(addr, &t);
    }
  if (node.kind == NodeKind.NK_slice) {
      int tmp_slice = next_reg();
      printf("  %%t%d =l alloc8 16\n", tmp_slice);
      set_reg_type(tmp_slice, 'l');
      
      int start_val = gen(node.rhs);
      int end_val = gen(node.cond);
      int len_val = next_reg();
      printf("  %%t%d =w sub %%t%d, %%t%d\n", len_val, end_val, start_val);
      set_reg_type(len_val, 'w');
      
      int len_ext = next_reg();
      printf("  %%t%d =l extsw %%t%d\n", len_ext, len_val);
      set_reg_type(len_ext, 'l');
      printf("  storel %%t%d, %%t%d\n", len_ext, tmp_slice);
      
      Type lt;
      get_expr_type(node.lhs, &lt);
      
      int base_ptr;
      if (lt.is_slice) {
        int slice_addr = gen_addr(node.lhs);
        int ptr_loc = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_loc, slice_addr);
        set_reg_type(ptr_loc, 'l');
        base_ptr = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", base_ptr, ptr_loc);
        set_reg_type(base_ptr, 'l');
      } else if (lt.array_dims > 0) {
        base_ptr = gen_addr(node.lhs);
      } else {
        base_ptr = gen(node.lhs);
      }
      
      Type element_type;
      element_type.name = lt.name;
      element_type.is_slice = false;
      element_type.is_ref = false;
      element_type.fn_type_id = lt.fn_type_id;
      if (lt.is_slice) {
        element_type.ptr_depth = lt.ptr_depth;
        element_type.array_dims = lt.array_dims;
        element_type.is_slice = false;
      } else if (lt.array_dims > 0) {
        element_type.ptr_depth = lt.ptr_depth;
        element_type.array_dims = lt.array_dims - 1;
        for (int i = 0; i < element_type.array_dims; i++) {
          element_type.array_sizes[i] = lt.array_sizes[i + 1];
        }
      } else {
        element_type.ptr_depth = lt.ptr_depth - 1;
        element_type.array_dims = 0;
      }
      
      int elem_size = get_type_size(&element_type);
      int offset_reg = start_val;
      if (elem_size > 1) {
        int mul_res = next_reg();
        printf("  %%t%d =w mul %%t%d, %d\n", mul_res, start_val, elem_size);
        set_reg_type(mul_res, 'w');
        offset_reg = mul_res;
      }
      int ext_res = next_reg();
      printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
      set_reg_type(ext_res, 'l');
      
      int start_ptr = next_reg();
      printf("  %%t%d =l add %%t%d, %%t%d\n", start_ptr, base_ptr, ext_res);
      set_reg_type(start_ptr, 'l');
      
      int dst_ptr = next_reg();
      printf("  %%t%d =l add %%t%d, 8\n", dst_ptr, tmp_slice);
      set_reg_type(dst_ptr, 'l');
      printf("  storel %%t%d, %%t%d\n", start_ptr, dst_ptr);
      
      return tmp_slice;
    }
  if (node.kind == NodeKind.NK_assign) {
      Type lt;
      get_expr_type(node.lhs, &lt);
      if ((lt.ptr_depth == 0 && find_struct(lt.name)) || lt.is_slice) {
        int lhs_addr = gen_addr(node.lhs);
        int rhs_addr;
        if (node.rhs.kind == NodeKind.NK_slice || node.rhs.kind == NodeKind.NK_ternary || node.rhs.kind == NodeKind.NK_funcall) {
          rhs_addr = gen(node.rhs);
        } else {
          rhs_addr = gen_addr(node.rhs);
        }
        if (lt.is_slice) {
          int len_reg = next_reg();
          printf("  %%t%d =l loadl %%t%d\n", len_reg, rhs_addr);
          set_reg_type(len_reg, 'l');
          printf("  storel %%t%d, %%t%d\n", len_reg, lhs_addr);
          
          int ptr_src = next_reg();
          printf("  %%t%d =l add %%t%d, 8\n", ptr_src, rhs_addr);
          set_reg_type(ptr_src, 'l');
          int ptr_val = next_reg();
          printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
          set_reg_type(ptr_val, 'l');
          
          int ptr_dst = next_reg();
          printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, lhs_addr);
          set_reg_type(ptr_dst, 'l');
          printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
        } else {
          copy_struct_members(lt.name, lhs_addr, rhs_addr);
        }
        return rhs_addr;
      } else {
        int rhs = gen(node.rhs);
        int lhs_addr = gen_addr(node.lhs);
        emit_store(rhs, lhs_addr, &lt);
        return rhs;
      }
    }
  if (node.kind == NodeKind.NK_var_decl) {
      if (node.is_static) {
        return 0;
      }
      if (node.lhs) {
        Type t;
        get_local_type(node.ident, &t);
        if (t.is_ref) {
          char address_type = qbe_address_type();
          int lhs_addr = next_reg();
          printf("  %%t%d =%c copy %%%.*s_addr\n", lhs_addr, address_type, node.ident.len, node.ident.str);
          set_reg_type(lhs_addr, address_type);
          int rhs = gen(node.lhs);
          if (target_layout == TargetLayout.Wasm32) {
            printf("  storew %%t%d, %%t%d\n", rhs, lhs_addr);
          } else {
            char val_type = get_reg_type(rhs);
            if (val_type == 'w') {
              int ext_res = next_reg();
              printf("  %%t%d =l extsw %%t%d\n", ext_res, rhs);
              set_reg_type(ext_res, 'l');
              rhs = ext_res;
            }
            printf("  storel %%t%d, %%t%d\n", rhs, lhs_addr);
          }
          return rhs;
        }
        Node lvar_node;
        lvar_node.kind = NodeKind.NK_lvar;
        lvar_node.ident = node.ident;
        int lhs_addr = gen_addr(&lvar_node);
        if ((t.ptr_depth == 0 && find_struct(t.name)) || t.is_slice) {
          int rhs_addr;
          if (node.lhs.kind == NodeKind.NK_slice || node.lhs.kind == NodeKind.NK_ternary || node.lhs.kind == NodeKind.NK_funcall) {
            rhs_addr = gen(node.lhs);
          } else {
            rhs_addr = gen_addr(node.lhs);
          }
          if (t.is_slice) {
            int len_reg = next_reg();
            printf("  %%t%d =l loadl %%t%d\n", len_reg, rhs_addr);
            set_reg_type(len_reg, 'l');
            printf("  storel %%t%d, %%t%d\n", len_reg, lhs_addr);
            
            int ptr_src = next_reg();
            printf("  %%t%d =l add %%t%d, 8\n", ptr_src, rhs_addr);
            set_reg_type(ptr_src, 'l');
            int ptr_val = next_reg();
            printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
            set_reg_type(ptr_val, 'l');
            
            int ptr_dst = next_reg();
            printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, lhs_addr);
            set_reg_type(ptr_dst, 'l');
            printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
          } else {
            copy_struct_members(t.name, lhs_addr, rhs_addr);
          }
          return rhs_addr;
        } else {
          int rhs = gen(node.lhs);
          emit_store(rhs, lhs_addr, &t);
          return rhs;
        }
      }
      return 0;
    }
  if (node.kind == NodeKind.NK_gvar_decl) {
      if (node.is_extern_c) {
        return 0;
      }
      int size = get_type_size(&node.type);
      printf("data $%.*s = ", node.ident.len, node.ident.str);
      if (node.lhs) {
        if (node.lhs.kind == NodeKind.NK_num ||
            (node.lhs.kind == NodeKind.NK_sub && node.lhs.lhs && node.lhs.rhs &&
             node.lhs.lhs.kind == NodeKind.NK_num && node.lhs.rhs.kind == NodeKind.NK_num)) {
          int init_val = (node.lhs.kind == NodeKind.NK_num) ? node.lhs.val : (node.lhs.lhs.val - node.lhs.rhs.val);
          char c = 'w';
          if (node.type.ptr_depth > 0) {
            c = qbe_address_type();
          } else if (is_64bit_int_type(&node.type)) {
            c = 'l';
          } else if (size == 1) {
            c = 'b';
          } else if (size == 2) {
            c = 'h';
          }
          printf("{ %c %d }\n", c, init_val);
        } else if (node.lhs.kind == NodeKind.NK_float_num) {
          char c = (strcmp(node.type.name, "float") == 0) ? 's' : 'd';
          int lit_len = node.lhs.ident.len;
          if (lit_len > 0 && (node.lhs.ident.str[lit_len - 1] == 'f' || node.lhs.ident.str[lit_len - 1] == 'F')) {
            lit_len--;
          }
          printf("{ %c %c_%.*s }\n", c, c, lit_len, node.lhs.ident.str);
        } else {
          printf("{ z %d }\n", size);
        }
      } else {
        printf("{ z %d }\n", size);
      }
      return 0;
    }
  if (node.kind == NodeKind.NK_str_literal) {
      int idx = add_string_literal(node.ident);
      int res = next_reg();
      char address_type = qbe_address_type();
      printf("  %%t%d =%c copy $str%d\n", res, address_type, idx);
      set_reg_type(res, address_type);
      return res;
    }
  if (node.kind == NodeKind.NK_cast_) {
      int lhs = gen(node.lhs);
      char tgt_char = qbe_type_for_type(&node.type);
      char src_char = get_reg_type(lhs);
      if (src_char != 'w' && src_char != 'l' && src_char != 's' && src_char != 'd') {
        src_char = 'w';
      }
      int res = next_reg();
      if (tgt_char == src_char) {
        if (tgt_char == 'w' && node.type.ptr_depth == 0) {
          if (strcmp(node.type.name, "byte") == 0) {
            printf("  %%t%d =w extsb %%t%d\n", res, lhs);
          } else if (strcmp(node.type.name, "ubyte") == 0 || strcmp(node.type.name, "char") == 0) {
            printf("  %%t%d =w extub %%t%d\n", res, lhs);
          } else if (strcmp(node.type.name, "short") == 0) {
            printf("  %%t%d =w extsh %%t%d\n", res, lhs);
          } else if (strcmp(node.type.name, "ushort") == 0 || strcmp(node.type.name, "wchar") == 0) {
            printf("  %%t%d =w extuh %%t%d\n", res, lhs);
          } else {
            printf("  %%t%d =%c copy %%t%d\n", res, tgt_char, lhs);
          }
        } else {
          printf("  %%t%d =%c copy %%t%d\n", res, tgt_char, lhs);
        }
      } else if (src_char == 's' && tgt_char == 'd') {
        printf("  %%t%d =d exts %%t%d\n", res, lhs);
      } else if (src_char == 'd' && tgt_char == 's') {
        printf("  %%t%d =s truncd %%t%d\n", res, lhs);
      } else if ((src_char == 'w' || src_char == 'l') && (tgt_char == 's' || tgt_char == 'd')) {
        if (src_char == 'w') {
          printf("  %%t%d =%c swtof %%t%d\n", res, tgt_char, lhs);
        } else {
          printf("  %%t%d =%c sltof %%t%d\n", res, tgt_char, lhs);
        }
      } else if ((src_char == 's' || src_char == 'd') && (tgt_char == 'w' || tgt_char == 'l')) {
        if (src_char == 's') {
          printf("  %%t%d =%c stosi %%t%d\n", res, tgt_char, lhs);
        } else {
          printf("  %%t%d =%c dtosi %%t%d\n", res, tgt_char, lhs);
        }
      } else if (tgt_char == 'l') {
        Type src_t;
        get_expr_type(node.lhs, &src_t);
        if (is_unsigned_type(&src_t)) {
          printf("  %%t%d =l extuw %%t%d\n", res, lhs);
        } else {
          printf("  %%t%d =l extsw %%t%d\n", res, lhs);
        }
      } else {
        printf("  %%t%d =w copy %%t%d\n", res, lhs);
        if (node.type.ptr_depth == 0) {
          if (strcmp(node.type.name, "byte") == 0) {
            int res2 = next_reg();
            printf("  %%t%d =w extsb %%t%d\n", res2, res);
            res = res2;
          } else if (strcmp(node.type.name, "ubyte") == 0 || strcmp(node.type.name, "char") == 0) {
            int res2 = next_reg();
            printf("  %%t%d =w extub %%t%d\n", res2, res);
            res = res2;
          } else if (strcmp(node.type.name, "short") == 0) {
            int res2 = next_reg();
            printf("  %%t%d =w extsh %%t%d\n", res2, res);
            res = res2;
          } else if (strcmp(node.type.name, "ushort") == 0 || strcmp(node.type.name, "wchar") == 0) {
            int res2 = next_reg();
            printf("  %%t%d =w extuh %%t%d\n", res2, res);
            res = res2;
          }
        }
      }
      set_reg_type(res, tgt_char);
      return res;
    }
  if (node.kind == NodeKind.NK_index) {
      int addr = gen_addr(node);
      Type t;
      get_expr_type(node, &t);
      return emit_load(addr, &t);
    }
  if (node.kind == NodeKind.NK_assert_) {
      int cond = gen(node.cond);
      int label_id = next_reg();
      printf("  jnz %%t%d, @assert_ok%d, @assert_fail%d\n", cond, label_id, label_id);
      printf("@assert_fail%d\n", label_id);
      printf("  call $exit(w 1)\n");
      printf("@assert_ok%d\n", label_id);
      return cond;
    }
  if (node.kind == NodeKind.NK_return_) {
      if (node.lhs) {
        int lhs = current_fn.return_type.is_ref ? gen_addr(node.lhs) : gen(node.lhs);
        char lhs_type = get_reg_type(lhs);
        char fn_ret_type = qbe_type_for_type(&current_fn.return_type);
        if (fn_ret_type == 'l' && lhs_type == 'w') {
          int ext_res = next_reg();
          Type ret_expr_t;
          get_expr_type(node.lhs, &ret_expr_t);
          if (is_unsigned_type(&ret_expr_t)) {
            printf("  %%t%d =l extuw %%t%d\n", ext_res, lhs);
          } else {
            printf("  %%t%d =l extsw %%t%d\n", ext_res, lhs);
          }
          set_reg_type(ext_res, 'l');
          lhs = ext_res;
        } else if (fn_ret_type == 'w' && lhs_type == 'l') {
          int trunc_res = next_reg();
          printf("  %%t%d =w copy %%t%d\n", trunc_res, lhs);
          set_reg_type(trunc_res, 'w');
          lhs = trunc_res;
        }
        
        for (int i = active_raii_stack_count - 1; i >= 0; i--) {
          Node* cleanup_node = active_raii_stack[i];
          if (cleanup_node.kind == NodeKind.NK_scope_exit) {
            gen(cleanup_node.lhs);
          } else {
            Node lvar;
            lvar.kind = NodeKind.NK_lvar;
            lvar.ident = cleanup_node.ident;
            emit_destructor_call(&lvar);
          }
        }
        
        printf("  ret %%t%d\n", lhs);
        return lhs;
      } else {
        for (int i = active_raii_stack_count - 1; i >= 0; i--) {
          Node* cleanup_node = active_raii_stack[i];
          if (cleanup_node.kind == NodeKind.NK_scope_exit) {
            gen(cleanup_node.lhs);
          } else {
            Node lvar;
            lvar.kind = NodeKind.NK_lvar;
            lvar.ident = cleanup_node.ident;
            emit_destructor_call(&lvar);
          }
        }
        
        printf("  ret\n");
        return 0;
      }
    }
  if (node.kind == NodeKind.NK_if_) {
      int cond = gen(node.cond);
      int label_id = next_reg();
      printf("  jnz %%t%d, @then%d, @else%d\n", cond, label_id, label_id);
      printf("@then%d\n", label_id);
      int then = gen(node.then);
      if (!ends_with_return(node.then)) {
        printf("  jmp @endif%d\n", label_id);
      }
      printf("@else%d\n", label_id);
      int else_val = gen(node.else_);
      if (!ends_with_return(node.then) || !ends_with_return(node.else_)) {
        printf("@endif%d\n", label_id);
      }
      return then;
    }
  if (node.kind == NodeKind.NK_while_) {
      int label_id = next_reg();
      printf("@cond%d\n", label_id);
      int cond = gen(node.cond);
      printf("  jnz %%t%d, @body%d, @break%d\n", cond, label_id, label_id);
      printf("@body%d\n", label_id);
      push_loop('w', label_id);
      int then = gen(node.then);
      pop_loop();
      printf("  jmp @cond%d\n", label_id);
      printf("@break%d\n", label_id);
      return then;
    }
  if (node.kind == NodeKind.NK_do_while) {
      int label_id = next_reg();
      printf("@dobody%d\n", label_id);
      push_loop('d', label_id);
      int then = gen(node.then);
      pop_loop();
      printf("@docond%d\n", label_id);
      int cond = gen(node.cond);
      printf("  jnz %%t%d, @dobody%d, @doend%d\n", cond, label_id, label_id);
      printf("@doend%d\n", label_id);
      return then;
    }
  if (node.kind == NodeKind.NK_for_) {
      int label_id = next_reg();
      gen(node.begin);
      printf("@forcond%d\n", label_id);
      if (node.cond) {
        int cond = gen(node.cond);
        printf("  jnz %%t%d, @forthen%d, @forend%d\n", cond, label_id, label_id);
      }
      printf("@forthen%d\n", label_id);
      push_loop('f', label_id);
      gen(node.then);
      pop_loop();
      printf("@forpost%d\n", label_id);
      gen(node.advance);
      printf("  jmp @forcond%d\n", label_id);
      printf("@forend%d\n", label_id);
      return 0;
    }
  if (node.kind == NodeKind.NK_foreach) {
      Type agg_t;
      get_expr_type(node.lhs, &agg_t);
      if (agg_t.is_slice || agg_t.array_dims > 0) {
        gen_foreach_array(node, &agg_t);
      } else {
        gen_foreach_range(node, &agg_t);
      }
      return 0;
    }
  if (node.kind == NodeKind.NK_switch_) {
      int label_id = next_reg();
      int cond = gen(node.lhs);
      
      int[100] case_vals;
      int case_count = 0;
      bool has_default = false;
      
      if (node.rhs && node.rhs.kind == NodeKind.NK_block) {
        for (NodeList* curr = &node.rhs.statements; curr && curr.value; curr = curr.next) {
          if (curr.value.kind == NodeKind.NK_case_) {
            case_vals[case_count] = curr.value.val;
            case_count++;
          } else if (curr.value.kind == NodeKind.NK_default_) {
            has_default = true;
          }
        }
      }
      
      for (int i = 0; i < case_count; i++) {
        int comp = next_reg();
        printf("  %%t%d =w ceqw %%t%d, %d\n", comp, cond, case_vals[i]);
        set_reg_type(comp, 'w');
        
        int branch_label = next_reg();
        if (i == case_count - 1) {
          if (has_default) {
            printf("  jnz %%t%d, @switch%d_case_%d, @switch%d_default\n", comp, label_id, case_vals[i], label_id);
          } else {
            printf("  jnz %%t%d, @switch%d_case_%d, @switch_end%d\n", comp, label_id, case_vals[i], label_id);
          }
        } else {
          printf("  jnz %%t%d, @switch%d_case_%d, @switch%d_check%d\n", comp, label_id, case_vals[i], label_id, branch_label);
          printf("@switch%d_check%d\n", label_id, branch_label);
        }
      }
      
      if (case_count == 0) {
        if (has_default) {
          printf("  jmp @switch%d_default\n", label_id);
        } else {
          printf("  jmp @switch_end%d\n", label_id);
        }
      }
      
      push_loop('s', label_id);
      int body_val = gen(node.rhs);
      pop_loop();
      
      printf("@switch_end%d\n", label_id);
      return body_val;
    }
  if (node.kind == NodeKind.NK_block) {
      int ret = 0;
      bool dead = false;
      int stack_base = active_raii_stack_count;
      
      NodeList* stmts = &node.statements;
      while (stmts) {
        if (stmts.value) {
          if (stmts.value.kind == NodeKind.NK_case_ || stmts.value.kind == NodeKind.NK_default_ || stmts.value.kind == NodeKind.NK_label) {
            dead = false;
          }
          if (!dead) {
            ret = gen(stmts.value);
            
            if (stmts.value.kind == NodeKind.NK_var_decl) {
              Type t;
              get_local_type(stmts.value.ident, &t);
              if (!t.is_ref && t.ptr_depth == 0 && t.array_dims == 0 && !t.is_slice && find_destructor(t.name)) {
                assert(active_raii_stack_count < MAX_ACTIVE_RAII, "active_raii_stack overflow");
                active_raii_stack[active_raii_stack_count++] = stmts.value;
              }
            }
            
            if (ends_with_return(stmts.value)) {
              dead = true;
            }
          }
        }
        stmts = stmts.next;
      }
      
      while (active_raii_stack_count > stack_base) {
        Node* cleanup_node = active_raii_stack[--active_raii_stack_count];
        if (!dead) {
          if (cleanup_node.kind == NodeKind.NK_scope_exit) {
            gen(cleanup_node.lhs);
          } else {
            Node lvar;
            lvar.kind = NodeKind.NK_lvar;
            lvar.ident = cleanup_node.ident;
            emit_destructor_call(&lvar);
          }
        }
      }
      
      return ret;
    }
  if (node.kind == NodeKind.NK_funcall) {
      return gen_funcall_impl(node, true);
    }
  if (node.kind == NodeKind.NK_defun) {
      if (node.is_decl_only) {
        return 0;
      }
      current_fn = node;
      
      reg_counter = 0;
      active_raii_stack_count = 0;
      
      locals_count = 0;
      pending_static_locals_count = 0;
      for (int i = 0; node.params[i]; ++i) {
        add_local(node.params[i], &node.params_types[i]);
      }
      collect_locals(node.then);
      
      const(char)* ret_type_str = "w";
      bool returns_void = node.return_type.ptr_depth == 0 && !node.return_type.is_ref &&
        strcmp(node.return_type.name, "void") == 0;
      char ret_c = qbe_type_for_type(&node.return_type);
      if (ret_c == 'l') ret_type_str = "l";
      else if (ret_c == 's') ret_type_str = "s";
      else if (ret_c == 'd') ret_type_str = "d";
      if (returns_void) {
        printf("export function $%s(", node.mangled_name);
      } else {
        printf("export function %s $%s(", ret_type_str, node.mangled_name);
      }
      for (int i = 0; node.params[i]; ++i) {
        const(Token)* p = node.params[i];
        Type t = node.params_types[i];
        const(char)* t_str = "w";
        if (t.is_slice || (t.name != null && find_struct(t.name) != null)) {
          t_str = target_layout == TargetLayout.Wasm32 ? "w" : "l";
        } else {
          char pc = qbe_type_for_type(&t);
          if (pc == 'l') t_str = "l";
          else if (pc == 's') t_str = "s";
          else if (pc == 'd') t_str = "d";
        }
        printf("%s %%%.*s", t_str, p.len, p.str);
        if (node.params[i + 1]) {
          printf(", ");
        }
      }
      if (node.is_variadic) {
        printf(", ...");
      }
      printf(") {\n@%.*s\n", node.ident.len, node.ident.str);
      
      // Emit stack allocations for all variables and parameters
      for (int i = 0; i < locals_count; ++i) {
        if (locals[i].static_label != null) continue;
        Type t = locals[i].type;
        int size = t.is_ref ? target_pointer_size() : get_type_size(&t);
        int align_ = t.is_ref ? target_pointer_size() : get_type_alignment(&t);
        int qbe_align = 4;
        if (align_ > 8) qbe_align = 16;
        else if (align_ > 4) qbe_align = 8;
        printf("  %%%.*s_addr =%c alloc%d %d\n", cast(int)strlen(locals[i].name), locals[i].name, qbe_address_type(), qbe_align, size);
      }
      
      // Store incoming parameters into stack slots
      for (int i = 0; node.params[i]; ++i) {
        const(Token)* p = node.params[i];
        Type t = node.params_types[i];
        if (t.is_ref || t.ptr_depth > 0 || t.fn_type_id > 0) {
          printf(target_layout == TargetLayout.Wasm32 ?
              "  storew %%%.*s, %%%.*s_addr\n" :
              "  storel %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        } else if (t.is_slice) {
          int dst_addr = next_reg();
          printf("  %%t%d =%c copy %%%.*s_addr\n", dst_addr, qbe_address_type(), p.len, p.str);
          set_reg_type(dst_addr, qbe_address_type());
          int src_addr = next_reg();
          printf("  %%t%d =%c copy %%%.*s\n", src_addr, qbe_address_type(), p.len, p.str);
          set_reg_type(src_addr, qbe_address_type());

          int len_reg = next_reg();
          printf("  %%t%d =l loadl %%t%d\n", len_reg, src_addr);
          set_reg_type(len_reg, 'l');
          printf("  storel %%t%d, %%t%d\n", len_reg, dst_addr);

          int ptr_src = next_reg();
          printf("  %%t%d =l add %%t%d, 8\n", ptr_src, src_addr);
          set_reg_type(ptr_src, 'l');
          int ptr_val = next_reg();
          printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
          set_reg_type(ptr_val, 'l');

          int ptr_dst = next_reg();
          printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, dst_addr);
          set_reg_type(ptr_dst, 'l');
          printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
        } else if (t.name != null && find_struct(t.name) != null) {
          int dst_addr = next_reg();
          printf("  %%t%d =%c copy %%%.*s_addr\n", dst_addr, qbe_address_type(), p.len, p.str);
          set_reg_type(dst_addr, qbe_address_type());
          int src_addr = next_reg();
          printf("  %%t%d =%c copy %%%.*s\n", src_addr, qbe_address_type(), p.len, p.str);
          set_reg_type(src_addr, qbe_address_type());
          copy_struct_members(t.name, dst_addr, src_addr);
        } else if (strcmp(t.name, "double") == 0) {
          printf("  stored %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        } else if (strcmp(t.name, "float") == 0) {
          printf("  stores %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        } else if (is_64bit_int_type(&t)) {
          printf("  storel %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        } else if (get_type_size(&t) == 1) {
          printf("  storeb %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        } else if (get_type_size(&t) == 2) {
          printf("  storeh %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        } else {
          printf("  storew %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        }
      }
      
      gen(node.then);
      if (!ends_with_return(node.then)) {
        printf("  ret\n");
      }
      printf("}\n");
      for (int i = 0; i < pending_static_locals_count; ++i) {
        Node* snode = pending_static_locals[i];
        const(char)* slabel = pending_static_labels[i];
        int ssize = get_type_size(&snode.type);
        printf("data $%s = ", slabel);
        if (snode.lhs) {
          if (snode.lhs.kind == NodeKind.NK_num ||
              (snode.lhs.kind == NodeKind.NK_sub && snode.lhs.lhs && snode.lhs.rhs &&
               snode.lhs.lhs.kind == NodeKind.NK_num && snode.lhs.rhs.kind == NodeKind.NK_num)) {
            int init_val = (snode.lhs.kind == NodeKind.NK_num) ? snode.lhs.val : (snode.lhs.lhs.val - snode.lhs.rhs.val);
            char c = 'w';
            if (snode.type.ptr_depth > 0 || snode.type.fn_type_id > 0) {
              c = qbe_address_type();
            } else if (is_64bit_int_type(&snode.type)) {
              c = 'l';
            } else if (ssize == 1) {
              c = 'b';
            } else if (ssize == 2) {
              c = 'h';
            }
            printf("{ %c %d }\n", c, init_val);
          } else if (snode.lhs.kind == NodeKind.NK_float_num) {
            char c = (strcmp(snode.type.name, "float") == 0) ? 's' : 'd';
            int lit_len = snode.lhs.ident.len;
            if (lit_len > 0 && (snode.lhs.ident.str[lit_len - 1] == 'f' || snode.lhs.ident.str[lit_len - 1] == 'F')) {
              lit_len--;
            }
            printf("{ %c %c_%.*s }\n", c, c, lit_len, snode.lhs.ident.str);
          } else {
            printf("{ z %d }\n", ssize);
          }
        } else {
          printf("{ z %d }\n", ssize);
        }
      }
      return 0;
    }
  if (node.kind == NodeKind.NK_add) {
      Type lt; get_expr_type(node.lhs, &lt);
      Type rt; get_expr_type(node.rhs, &rt);
      if (lt.ptr_depth > 0) {
        int l = gen(node.lhs);
        int r = gen(node.rhs);
        Type tmp_type;
        tmp_type.name = lt.name;
        tmp_type.ptr_depth = lt.ptr_depth - 1;
        tmp_type.array_dims = 0;
        tmp_type.is_slice = false;
        tmp_type.is_ref = false;
        tmp_type.fn_type_id = lt.fn_type_id;
        int scale = get_type_size(&tmp_type);
        int offset_reg = r;
        if (scale > 1) {
          int mul_res = next_reg();
          printf("  %%t%d =w mul %%t%d, %d\n", mul_res, r, scale);
          offset_reg = mul_res;
        }
        int add_res = next_reg();
        if (target_layout == TargetLayout.Wasm32) {
          printf("  %%t%d =w add %%t%d, %%t%d\n", add_res, l, offset_reg);
          set_reg_type(add_res, 'w');
        } else {
          int ext_res = next_reg();
          printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
          printf("  %%t%d =l add %%t%d, %%t%d\n", add_res, l, ext_res);
          set_reg_type(add_res, 'l');
        }
        return add_res;
      }
      if (rt.ptr_depth > 0) {
        int l = gen(node.lhs);
        int r = gen(node.rhs);
        Type tmp_type;
        tmp_type.name = rt.name;
        tmp_type.ptr_depth = rt.ptr_depth - 1;
        tmp_type.array_dims = 0;
        tmp_type.is_slice = false;
        tmp_type.is_ref = false;
        tmp_type.fn_type_id = rt.fn_type_id;
        int scale = get_type_size(&tmp_type);
        int offset_reg = l;
        if (scale > 1) {
          int mul_res = next_reg();
          printf("  %%t%d =w mul %%t%d, %d\n", mul_res, l, scale);
          offset_reg = mul_res;
        }
        int add_res = next_reg();
        if (target_layout == TargetLayout.Wasm32) {
          printf("  %%t%d =w add %%t%d, %%t%d\n", add_res, r, offset_reg);
          set_reg_type(add_res, 'w');
        } else {
          int ext_res = next_reg();
          printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
          printf("  %%t%d =l add %%t%d, %%t%d\n", add_res, r, ext_res);
          set_reg_type(add_res, 'l');
        }
        return add_res;
      }
      return gen_binop(node, "add");
    }
  if (node.kind == NodeKind.NK_sub) {
      Type lt; get_expr_type(node.lhs, &lt);
      Type rt; get_expr_type(node.rhs, &rt);
      if (lt.ptr_depth > 0 && rt.ptr_depth > 0) {
        int l = gen(node.lhs);
        int r = gen(node.rhs);
        int sub_res = next_reg();
        printf(target_layout == TargetLayout.Wasm32 ?
            "  %%t%d =w sub %%t%d, %%t%d\n" :
            "  %%t%d =l sub %%t%d, %%t%d\n", sub_res, l, r);
        Type tmp_type;
        tmp_type.name = lt.name;
        tmp_type.ptr_depth = lt.ptr_depth - 1;
        tmp_type.array_dims = 0;
        tmp_type.is_slice = false;
        tmp_type.is_ref = false;
        tmp_type.fn_type_id = lt.fn_type_id;
        int scale = get_type_size(&tmp_type);
        int div_res = sub_res;
        if (scale > 1) {
          div_res = next_reg();
          printf(target_layout == TargetLayout.Wasm32 ?
              "  %%t%d =w div %%t%d, %d\n" :
              "  %%t%d =l div %%t%d, %d\n", div_res, sub_res, scale);
        }
        if (target_layout == TargetLayout.Wasm32) {
          set_reg_type(div_res, 'w');
          return div_res;
        }
        int copy_res = next_reg();
        printf("  %%t%d =w copy %%t%d\n", copy_res, div_res);
        set_reg_type(copy_res, 'w');
        return copy_res;
      }
      if (lt.ptr_depth > 0) {
        int l = gen(node.lhs);
        int r = gen(node.rhs);
        Type tmp_type;
        tmp_type.name = lt.name;
        tmp_type.ptr_depth = lt.ptr_depth - 1;
        tmp_type.array_dims = 0;
        tmp_type.is_slice = false;
        tmp_type.is_ref = false;
        tmp_type.fn_type_id = lt.fn_type_id;
        int scale = get_type_size(&tmp_type);
        int offset_reg = r;
        if (scale > 1) {
          int mul_res = next_reg();
          printf("  %%t%d =w mul %%t%d, %d\n", mul_res, r, scale);
          offset_reg = mul_res;
        }
        int sub_res = next_reg();
        if (target_layout == TargetLayout.Wasm32) {
          printf("  %%t%d =w sub %%t%d, %%t%d\n", sub_res, l, offset_reg);
          set_reg_type(sub_res, 'w');
        } else {
          int ext_res = next_reg();
          printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
          printf("  %%t%d =l sub %%t%d, %%t%d\n", sub_res, l, ext_res);
          set_reg_type(sub_res, 'l');
        }
        return sub_res;
      }
      return gen_binop(node, "sub");
    }
  if (node.kind == NodeKind.NK_mul) {
      return gen_binop(node, "mul");
    }
  if (node.kind == NodeKind.NK_div) {
      return gen_binop(node, "div");
    }
  if (node.kind == NodeKind.NK_mod) {
      return gen_binop(node, "rem");
    }
  if (node.kind == NodeKind.NK_bitwise_and) {
      return gen_binop(node, "and");
    }
  if (node.kind == NodeKind.NK_bitwise_or) {
      return gen_binop(node, "or");
    }
  if (node.kind == NodeKind.NK_bitwise_xor) {
      return gen_binop(node, "xor");
    }
  if (node.kind == NodeKind.NK_lshift) {
      return gen_binop(node, "shl");
    }
  if (node.kind == NodeKind.NK_rshift) {
      return gen_binop(node, "sar");
    }
  if (node.kind == NodeKind.NK_lt_op) {
      return gen_comparison(node, "lt");
    }
  if (node.kind == NodeKind.NK_le) {
      return gen_comparison(node, "le");
    }
  if (node.kind == NodeKind.NK_eq) {
      return gen_comparison(node, "eq");
    }
  if (node.kind == NodeKind.NK_ne) {
      return gen_comparison(node, "ne");
    }
  if (node.kind == NodeKind.NK_logical_and) {
      int addr = next_reg();
      printf("  %%t%d =l alloc4 4\n", addr);
      set_reg_type(addr, 'l');
      
      int label_id = next_reg();
      int l = gen(node.lhs);
      printf("  jnz %%t%d, @and_eval_b%d, @and_false%d\n", l, label_id, label_id);
      
      printf("@and_eval_b%d\n", label_id);
      sprintf(last_label.ptr, "@and_eval_b%d", label_id);
      int r = gen(node.rhs);
      int r_bool = next_reg();
      printf("  %%t%d =w cnew %%t%d, 0\n", r_bool, r);
      set_reg_type(r_bool, 'w');
      printf("  storew %%t%d, %%t%d\n", r_bool, addr);
      printf("  jmp @and_end%d\n", label_id);
      
      printf("@and_false%d\n", label_id);
      sprintf(last_label.ptr, "@and_false%d", label_id);
      int zero = next_reg();
      printf("  %%t%d =w copy 0\n", zero);
      set_reg_type(zero, 'w');
      printf("  storew %%t%d, %%t%d\n", zero, addr);
      printf("  jmp @and_end%d\n", label_id);
      
      printf("@and_end%d\n", label_id);
      sprintf(last_label.ptr, "@and_end%d", label_id);
      int res = next_reg();
      printf("  %%t%d =w loadw %%t%d\n", res, addr);
      set_reg_type(res, 'w');
      return res;
    }
  if (node.kind == NodeKind.NK_logical_or) {
      int addr = next_reg();
      printf("  %%t%d =l alloc4 4\n", addr);
      set_reg_type(addr, 'l');
      
      int label_id = next_reg();
      int l = gen(node.lhs);
      printf("  jnz %%t%d, @or_true%d, @or_eval_b%d\n", l, label_id, label_id);
      
      printf("@or_eval_b%d\n", label_id);
      sprintf(last_label.ptr, "@or_eval_b%d", label_id);
      int r = gen(node.rhs);
      int r_bool = next_reg();
      printf("  %%t%d =w cnew %%t%d, 0\n", r_bool, r);
      set_reg_type(r_bool, 'w');
      printf("  storew %%t%d, %%t%d\n", r_bool, addr);
      printf("  jmp @or_end%d\n", label_id);
      
      printf("@or_true%d\n", label_id);
      sprintf(last_label.ptr, "@or_true%d", label_id);
      int one = next_reg();
      printf("  %%t%d =w copy 1\n", one);
      set_reg_type(one, 'w');
      printf("  storew %%t%d, %%t%d\n", one, addr);
      printf("  jmp @or_end%d\n", label_id);
      
      printf("@or_end%d\n", label_id);
      sprintf(last_label.ptr, "@or_end%d", label_id);
      int res = next_reg();
      printf("  %%t%d =w loadw %%t%d\n", res, addr);
      set_reg_type(res, 'w');
      return res;
    }
  if (node.kind == NodeKind.NK_ternary) {
      Type t;
      get_expr_type(node, &t);
      int size = get_type_size(&t);
      
      if (size <= 8) {
        char c = qbe_type_for_type(&t);
        
        int cond = gen(node.cond);
        int label_id = next_reg();
        printf("  jnz %%t%d, @ternary_then%d, @ternary_else%d\n", cond, label_id, label_id);
        
        printf("@ternary_then%d\n", label_id);
        sprintf(last_label.ptr, "@ternary_then%d", label_id);
        int val_then = gen(node.then);
        char[128] then_pred;
        strcpy(then_pred.ptr, last_label.ptr);
        printf("  jmp @ternary_end%d\n", label_id);
        
        printf("@ternary_else%d\n", label_id);
        sprintf(last_label.ptr, "@ternary_else%d", label_id);
        int val_else = gen(node.else_);
        char[128] else_pred;
        strcpy(else_pred.ptr, last_label.ptr);
        printf("  jmp @ternary_end%d\n", label_id);
        
        printf("@ternary_end%d\n", label_id);
        sprintf(last_label.ptr, "@ternary_end%d", label_id);
        int res = next_reg();
        printf("  %%t%d =%c phi %s %%t%d, %s %%t%d\n", res, c, then_pred.ptr, val_then, else_pred.ptr, val_else);
        set_reg_type(res, c);
        return res;
      }
      
      int align_ = get_type_alignment(&t);
      int qbe_align = 4;
      if (align_ > 8) qbe_align = 16;
      else if (align_ > 4) qbe_align = 8;
      
      int addr = next_reg();
      printf("  %%t%d =l alloc%d %d\n", addr, qbe_align, size);
      set_reg_type(addr, 'l');
      
      int cond = gen(node.cond);
      int label_id = next_reg();
      printf("  jnz %%t%d, @ternary_then%d, @ternary_else%d\n", cond, label_id, label_id);
      
      printf("@ternary_then%d\n", label_id);
      if (size == 16 && t.is_slice) {
        int val_addr;
        if (node.then.kind == NodeKind.NK_slice) val_addr = gen(node.then);
        else val_addr = gen_addr(node.then);
        int len_reg = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", len_reg, val_addr);
        set_reg_type(len_reg, 'l');
        printf("  storel %%t%d, %%t%d\n", len_reg, addr);
        int ptr_src = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_src, val_addr);
        set_reg_type(ptr_src, 'l');
        int ptr_val = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
        set_reg_type(ptr_val, 'l');
        int ptr_dst = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, addr);
        set_reg_type(ptr_dst, 'l');
        printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
      } else if (size > 8) {
        int val_addr = gen_addr(node.then);
        copy_struct_members(t.name, addr, val_addr);
      } else {
        int val = gen(node.then);
        emit_store(val, addr, &t);
      }
      printf("  jmp @ternary_end%d\n", label_id);
      
      printf("@ternary_else%d\n", label_id);
      if (size == 16 && t.is_slice) {
        int val_addr;
        if (node.else_.kind == NodeKind.NK_slice) val_addr = gen(node.else_);
        else val_addr = gen_addr(node.else_);
        int len_reg = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", len_reg, val_addr);
        set_reg_type(len_reg, 'l');
        printf("  storel %%t%d, %%t%d\n", len_reg, addr);
        int ptr_src = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_src, val_addr);
        set_reg_type(ptr_src, 'l');
        int ptr_val = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
        set_reg_type(ptr_val, 'l');
        int ptr_dst = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, addr);
        set_reg_type(ptr_dst, 'l');
        printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
      } else if (size > 8) {
        int val_addr = gen_addr(node.else_);
        copy_struct_members(t.name, addr, val_addr);
      } else {
        int val = gen(node.else_);
        emit_store(val, addr, &t);
      }
      printf("  jmp @ternary_end%d\n", label_id);
      
      printf("@ternary_end%d\n", label_id);
      return addr;
    }
  if (node.kind == NodeKind.NK_logical_not) {
      int val = gen(node.lhs);
      int res = next_reg();
      char c = get_reg_type(val);
      if (c != 'w' && c != 'l') c = 'w';
      printf("  %%t%d =w ceq%c %%t%d, 0\n", res, c, val);
      set_reg_type(res, 'w');
      return res;
    }
  if (node.kind == NodeKind.NK_bitwise_not) {
      int val = gen(node.lhs);
      int res = next_reg();
      char c = get_reg_type(val);
      if (c != 'w' && c != 'l') c = 'w';
      printf("  %%t%d =%c xor %%t%d, -1\n", res, c, val);
      set_reg_type(res, c);
      return res;
    }
  if (node.kind == NodeKind.NK_dot) {
      if (node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
        int res = next_reg();
        Type t;
        get_expr_type(node.lhs, &t);
        printf("  %%t%d =w copy %d\n", res, get_type_size(&t));
        set_reg_type(res, 'w');
        return res;
      }
      Type lt;
      get_expr_type(node.lhs, &lt);
      if (lt.array_dims > 0) {
        if (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0) {
          return gen_addr(node.lhs);
        }
        if (node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) {
          int res = next_reg();
          printf("  %%t%d =w copy %d\n", res, lt.array_sizes[0]);
          set_reg_type(res, 'w');
          return res;
        }
      }
      bool is_slice_prop = lt.is_slice &&
        ((node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) ||
         (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0));
      bool is_struct_field = false;
      if (!is_slice_prop && lt.name != null) {
        StructType* st = find_struct(lt.name);
        if (st && find_member(st, node.ident) != null) {
          is_struct_field = true;
        }
      }
      if (!is_slice_prop && !is_struct_field) {
        bool is_mem = false;
        FunctionSymbol* ufcs_fs = find_dot_ufcs(node, false, &is_mem);
        if (ufcs_fs) {
          Node call_node;
          call_node.kind = NodeKind.NK_funcall;
          call_node.lhs = node;
          call_node.ident = null;
          call_node.type.name = null;
          call_node.args.value = null;
          call_node.args.next = null;
          return gen(&call_node);
        }
      }
      int addr = gen_addr(node);
      Type t;
      get_expr_type(node, &t);
      return emit_load(addr, &t);
    }
  if (node.kind == NodeKind.NK_pre_inc) {
      return gen_inc_dec(node, true, true);
    }
  if (node.kind == NodeKind.NK_pre_dec) {
      return gen_inc_dec(node, false, true);
    }
  if (node.kind == NodeKind.NK_post_inc) {
      return gen_inc_dec(node, true, false);
    }
  if (node.kind == NodeKind.NK_post_dec) {
      return gen_inc_dec(node, false, false);
    }
  if (node.kind == NodeKind.NK_case_) {
      int sw_id = current_break_id();
      printf("@switch%d_case_%d\n", sw_id, node.val);
      return 0;
    }
  if (node.kind == NodeKind.NK_default_) {
      int sw_id = current_break_id();
      printf("@switch%d_default\n", sw_id);
      return 0;
    }
  if (node.kind == NodeKind.NK_goto) {
      printf("  jmp @user_lbl_%.*s\n", node.ident.len, node.ident.str);
      return 0;
    }
  if (node.kind == NodeKind.NK_label) {
      printf("@user_lbl_%.*s\n", node.ident.len, node.ident.str);
      return 0;
    }
  assert(0);
}

unittest {
  Node* var1 = new_node(NodeKind.NK_var_decl);
  Token t1;
  t1.str = cast(char*) "abc";
  t1.len = 3;
  var1.ident = &t1;
  var1.type.name = "int";
  
  locals_count = 0;
  collect_locals(var1);
  assert(locals_count == 1);
  assert(strcmp(locals[0].name, "abc") == 0);
  assert(strcmp(locals[0].type.name, "int") == 0);

  // Test type inference: b = &abc
  Node* var2 = new_node(NodeKind.NK_lvar);
  var2.ident = &t1; // "abc"
  
  Node* addr = new_node(NodeKind.NK_addr);
  addr.lhs = var2; // &abc
  
  Node* assign = new_node(NodeKind.NK_assign);
  Token t2;
  t2.str = cast(char*) "b";
  t2.len = 1;
  assign.lhs = new_node(NodeKind.NK_lvar);
  assign.lhs.ident = &t2;
  assign.rhs = addr;
  
  collect_locals(assign);
  Type b_type;
  get_local_type(&t2, &b_type);
  assert(strcmp(b_type.name, "int") == 0);
  assert(b_type.ptr_depth == 1); // should be int*

  // Test auto local variable type inference in collect_locals
  Token t_auto;
  t_auto.str = cast(char*) "auto_var";
  t_auto.len = 8;
  
  Node* auto_decl = new_node(NodeKind.NK_var_decl);
  auto_decl.ident = &t_auto;
  auto_decl.type.name = "auto";
  auto_decl.lhs = new_node_num(42); // auto auto_var = 42;

  collect_locals(auto_decl);
  Type auto_type;
  get_local_type(&t_auto, &auto_type);
  assert(strcmp(auto_type.name, "int") == 0);
  assert(auto_type.ptr_depth == 0);

  // Test UFCS resolution & type inference (get_expr_type / infer_type)
  init_types();
  code_count = 0;
  registered_functions_count = 0;
  registered_structs_count = 0;
  locals_count = 0;
  user_input = cast(char*) "struct Box { int v; int get() { return v; } } int get(Box b) { return b.v + 100; } int add(int a, int b) { return a + b; } double to_d(int a) { return 1.0; } int main() { int x = 3; Box b; auto y = x.add(2); auto d = x.to_d(); int g = b.get(); return 0; }";
  token = tokenize(user_input);
  program();

  // Check get_expr_type on UFCS call x.to_d() -> double
  Token tx;
  tx.str = cast(char*) "x";
  tx.len = 1;
  Type int_t;
  int_t.name = "int";
  add_local(&tx, &int_t);

  user_input = cast(char*) "x.to_d();";
  token = tokenize(user_input);
  Node* ufcs_d = stmt();
  Type ufcs_d_type;
  get_expr_type(ufcs_d, &ufcs_d_type);
  assert(strcmp(ufcs_d_type.name, "double") == 0 && ufcs_d_type.ptr_depth == 0);

  // Check chained UFCS get_expr_type: x.add(2).to_d() -> double
  user_input = cast(char*) "x.add(2).to_d();";
  token = tokenize(user_input);
  Node* ufcs_chain = stmt();
  Type ufcs_chain_type;
  get_expr_type(ufcs_chain, &ufcs_chain_type);
  assert(strcmp(ufcs_chain_type.name, "double") == 0 && ufcs_chain_type.ptr_depth == 0);

  // Check member function precedence over free function with same name
  Token tb;
  tb.str = cast(char*) "b";
  tb.len = 1;
  Type box_t;
  box_t.name = "Box";
  add_local(&tb, &box_t);
  user_input = cast(char*) "b.get();";
  token = tokenize(user_input);
  Node* mem_call = stmt();
  bool is_mem_flag = false;
  FunctionSymbol* resolved_mem = resolve_funcall_symbol(mem_call, false, &is_mem_flag);
  assert(resolved_mem != null && is_mem_flag && resolved_mem.is_member);

  // Check UFCS fallback on scalar: x.add(2) resolves to free function _D_add_i_i
  user_input = cast(char*) "x.add(2);";
  token = tokenize(user_input);
  Node* ufcs_add = stmt();
  bool is_ufcs_mem = true;
  FunctionSymbol* resolved_ufcs = resolve_funcall_symbol(ufcs_add, false, &is_ufcs_mem);
  assert(resolved_ufcs != null && !is_ufcs_mem && !resolved_ufcs.is_member);
  assert(strcmp(resolved_ufcs.unmangled_name, "add") == 0);

  // Test collect_locals + infer_type for foreach (ref x; slice_expr) and pointer slices (Phase 9.3)
  registered_structs_count = 0;
  init_types();
  user_input = cast(char*) "struct URefPt { int x; int y; } void f() { int[4] arr; foreach (ref se; arr[1 .. 3]) { se = 1; } int*[] ps; foreach (ref pe; ps) { } URefPt[2] pts; foreach (ref rp; pts) { rp.x = 1; } }";
  token = tokenize(user_input);
  code_count = 0;
  program();
  assert(code_count == 1 && code[0].kind == NodeKind.NK_defun);
  locals_count = 0;
  collect_locals(code[0].then);

  Token t_se;
  t_se.str = cast(char*) "se";
  t_se.len = 2;
  Type se_type;
  get_local_type(&t_se, &se_type);
  assert(se_type.is_ref);
  assert(strcmp(se_type.name, "int") == 0);
  assert(se_type.ptr_depth == 0);

  Token t_pe;
  t_pe.str = cast(char*) "pe";
  t_pe.len = 2;
  Type pe_type;
  get_local_type(&t_pe, &pe_type);
  assert(pe_type.is_ref);
  assert(strcmp(pe_type.name, "int") == 0);
  assert(pe_type.ptr_depth == 1);

  Token t_rp;
  t_rp.str = cast(char*) "rp";
  t_rp.len = 2;
  Type rp_type;
  get_local_type(&t_rp, &rp_type);
  assert(rp_type.is_ref);
  assert(strcmp(rp_type.name, "URefPt") == 0);
  assert(rp_type.ptr_depth == 0);

  // Test resolve_overload_by_nodes for ref vs value and ref int vs ref double
  registered_functions_count = 0;
  code_count = 0;
  user_input = cast(char*) "void ov(int x) {} void ov(ref int x) {} void ov(ref double d) {} void caller() { int iv = 1; double dv = 2.0; ov(iv); ov(5); ov(dv); }";
  token = tokenize(user_input);
  program();
  assert(code_count == 4);
  locals_count = 0;
  collect_locals(code[3].then);
  NodeList* st = &code[3].then.statements;
  st = st.next; // dv
  st = st.next; // ov(iv)
  FunctionSymbol* ov_lval = resolve_overload_by_nodes("ov", &st.value.args, 1);
  assert(ov_lval != null && strcmp(ov_lval.name, "_D_ov_refi") == 0);
  st = st.next; // ov(5)
  FunctionSymbol* ov_rval = resolve_overload_by_nodes("ov", &st.value.args, 1);
  assert(ov_rval != null && strcmp(ov_rval.name, "_D_ov_i") == 0);
  st = st.next; // ov(dv)
  FunctionSymbol* ov_dbl = resolve_overload_by_nodes("ov", &st.value.args, 1);
  assert(ov_dbl != null && strcmp(ov_dbl.name, "_D_ov_refd") == 0);

  // Test Phase 9.5: Range-based foreach local/type collection (member, ref front, value front, bidir, UFCS)
  registered_functions_count = 0;
  registered_structs_count = 0;
  code_count = 0;
  init_types();
  user_input = cast(char*) "struct UValRng { int cur; int end; bool empty() { return cur >= end; } double front() { return 1.5; } void popFront() { cur = cur + 1; } double back() { return 2.5; } void popBack() { end = end - 1; } } struct URefRng { int* p; int n; bool empty() { return n <= 0; } ref int front() { return p[0]; } void popFront() { p = p + 1; n = n - 1; } } struct UUfcsRng { int cur; int end; } bool empty(UUfcsRng r) { return r.cur >= r.end; } int front(UUfcsRng r) { return r.cur; } void popFront(ref UUfcsRng r) { r.cur = r.cur + 1; } void test_ranges() { UValRng vr; foreach (v1; vr) {} foreach (ref v2; vr) {} foreach_reverse (v3; vr) {} URefRng rr; foreach (r1; rr) {} foreach (ref r2; rr) {} UUfcsRng ur; foreach (u1; ur) {} }";
  token = tokenize(user_input);
  program();
  Node* test_ranges_fn = code[code_count - 1];
  assert(test_ranges_fn != null && test_ranges_fn.kind == NodeKind.NK_defun);
  locals_count = 0;
  collect_locals(test_ranges_fn.then);

  Token tv1; tv1.str = cast(char*) "v1"; tv1.len = 2;
  Type ty_v1; get_local_type(&tv1, &ty_v1);
  assert(!ty_v1.is_ref && strcmp(ty_v1.name, "double") == 0);

  Token tv2; tv2.str = cast(char*) "v2"; tv2.len = 2;
  Type ty_v2; get_local_type(&tv2, &ty_v2);
  // front() returns double by value, so ref loop var falls back to local copy (is_ref == false)
  assert(!ty_v2.is_ref && strcmp(ty_v2.name, "double") == 0);

  Token tv3; tv3.str = cast(char*) "v3"; tv3.len = 2;
  Type ty_v3; get_local_type(&tv3, &ty_v3);
  assert(!ty_v3.is_ref && strcmp(ty_v3.name, "double") == 0);

  Token tr1; tr1.str = cast(char*) "r1"; tr1.len = 2;
  Type ty_r1; get_local_type(&tr1, &ty_r1);
  assert(!ty_r1.is_ref && strcmp(ty_r1.name, "int") == 0);

  Token tr2; tr2.str = cast(char*) "r2"; tr2.len = 2;
  Type ty_r2; get_local_type(&tr2, &ty_r2);
  // front() returns ref int, so ref loop var binds by reference (is_ref == true)
  assert(ty_r2.is_ref && strcmp(ty_r2.name, "int") == 0);

  Token tu1; tu1.str = cast(char*) "u1"; tu1.len = 2;
  Type ty_u1; get_local_type(&tu1, &ty_u1);
  assert(!ty_u1.is_ref && strcmp(ty_u1.name, "int") == 0);

  // Reset global state so other module unittests start clean
  code_count = 0;
  registered_functions_count = 0;
  registered_structs_count = 0;
  locals_count = 0;
}

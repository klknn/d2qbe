/**
 * AST node definitions, type representation, and global symbol tables
 * (functions, structs/unions, enums/constants, templates, aliases, imports).
 * Shared across the parser, CTFE interpreter, and QBE code generator.
 */
module d2qbe.ast;

import d2qbe.tokenize;
import d2qbe.c_declarations;
import d2qbe.config;

extern (C) void* get_stderr();

enum NodeKind {
  NK_add, // +
  NK_sub, // -
  NK_mul, // *
  NK_div, // /
  NK_lt_op, // <
  NK_le, // <=
  NK_eq, // ==
  NK_ne, // !=
  NK_num, // -?[0-9]+
  NK_assign, // int x = 1
  NK_lvar, // x
  NK_return_, // return x
  NK_if_, // if (...) ...
  NK_while_, // while (...) ...
  NK_for_, // for (...) ...
  NK_block, // { ... }
  NK_funcall, // f(...)
  NK_defun, // f(...) { ... }
  NK_addr, // &...
  NK_deref, // *...
  NK_var_decl, // Type x; or Type x = init;
  NK_gvar_decl, // Type x; at global scope
  NK_cast_, // cast(Type) expr
  NK_index, // x[y]
  NK_str_literal, // "hello"
  NK_assert_, // assert(x)
  NK_dot, // x.y
  NK_logical_and, // &&
  NK_logical_or, // ||
  NK_logical_not, // !
  NK_pre_inc, // ++x
  NK_pre_dec, // --x
  NK_post_inc, // x++
  NK_post_dec, // x--
  NK_continue_, // continue;
  NK_break_, // break;
  NK_mod, // %
  NK_bitwise_and, // &
  NK_bitwise_or, // |
  NK_bitwise_xor, // ^
  NK_bitwise_not, // ~
  NK_lshift, // <<
  NK_rshift, // >>
  NK_switch_, // switch (x) { ... }
  NK_case_, // case val:
  NK_default_, // default:
  NK_slice, // x[start .. end]
  NK_ternary, // cond ? then : else
  NK_float_num, // float or double literal
  NK_scope_exit, // scope(exit) stmt;
  NK_scope_success, // scope(success) stmt;
  NK_scope_failure, // scope(failure) stmt;
  NK_foreach, // foreach / foreach_reverse over array, slice, or range
  NK_do_while, // do stmt while (expr);
  NK_goto, // goto label;
  NK_label, // label:
  NK_lambda, // (params) => expr or (params) { stmts }
  NK_member_delegate, // &obj.method
  NK_cat, // ~ (compile-time string/slice concatenation)
}

enum int QUAL_CONST = 1;
enum int QUAL_IMMUTABLE = 2;
enum int QUAL_SHARED = 4;
enum int QUAL_INOUT = 8;

struct Type {
  const(char)* name;
  int ptr_depth;
  int[5] array_sizes;
  int array_dims;
  bool is_slice;
  bool is_ref;
  int fn_type_id;
  int qualifiers;
}

struct FnType {
  Type return_type;
  Type[MAX_PARAM_SIZE] param_types;
  int num_params;
  bool is_variadic;
  bool is_delegate;
}

FnType[MAX_FN_TYPES] registered_fn_types;
int registered_fn_types_count = 0;

/// Registers a function-pointer signature in `registered_fn_types` and returns its 1-based ID.
int register_fn_type(FnType* ft) {
  assert(registered_fn_types_count < MAX_FN_TYPES, "registered_fn_types overflow");
  registered_fn_types[registered_fn_types_count] = *ft;
  registered_fn_types_count++;
  return registered_fn_types_count;
}

/// Returns the `FnType` descriptor for a 1-based `fn_type_id`, or null if invalid.
FnType* get_fn_type(int fn_type_id) {
  if (fn_type_id <= 0 || fn_type_id > registered_fn_types_count) {
    return null;
  }
  return &registered_fn_types[fn_type_id - 1];
}

struct Member {
  const(char)* name;
  Type type;
  int offset;
  Node* default_init;
}

struct StructType {
  const(char)* name;
  Member[MAX_STRUCT_MEMBERS] members;
  int members_count;
  int size;
  int alignment;
  bool is_union;
  const(char)* alias_this_member;
}

StructType[MAX_STRUCTS] registered_structs;
int registered_structs_count = 0;

struct EnumInfo {
  const(char)* name;
  Type base_type;
  const(char)*[32] member_names;
  int[32] member_vals;
  int member_count;
}

EnumInfo[MAX_STRUCTS] registered_enums;
int registered_enums_count = 0;

/// Registers a named enum type and its underlying base type (default `int`).
void register_enum(const(char)* name, Type* base_type) {
  for (int i = 0; i < registered_enums_count; i++) {
    if (strcmp(registered_enums[i].name, name) == 0) {
      if (base_type) registered_enums[i].base_type = *base_type;
      return;
    }
  }
  assert(registered_enums_count < MAX_STRUCTS, "registered_enums overflow");
  registered_enums[registered_enums_count].name = name;
  registered_enums[registered_enums_count].member_count = 0;
  if (base_type) {
    registered_enums[registered_enums_count].base_type = *base_type;
  } else {
    Type def_t;
    def_t.name = "int";
    def_t.ptr_depth = 0;
    def_t.array_dims = 0;
    def_t.is_slice = false;
    def_t.is_ref = false;
    def_t.fn_type_id = 0;
    def_t.qualifiers = 0;
    registered_enums[registered_enums_count].base_type = def_t;
  }
  registered_enums_count++;
}

/// Records a member name and value on a registered named enum.
void add_enum_member(const(char)* enum_name, const(char)* mem_name, int val) {
  EnumInfo* ei = find_enum(enum_name);
  if (!ei || ei.member_count >= 32) return;
  ei.member_names[ei.member_count] = mem_name;
  ei.member_vals[ei.member_count] = val;
  ei.member_count++;
}

enum TemplateArgKind {
  TA_type,
  TA_int,
  TA_float,
  TA_string,
  TA_alias,
}

struct TemplateArg {
  TemplateArgKind kind;
  bool is_value;
  Type type_val;
  long int_val;
  double float_val;
  const(char)* str_val;
  Token* tok_start;
  Token* tok_end;
}

enum MAX_SEQ_ITEMS = 16;
enum MAX_TYPE_SEQS = 256;

struct TypeSeq {
  const(char)* name;
  Type[MAX_SEQ_ITEMS] items;
  TemplateArg[MAX_SEQ_ITEMS] arg_items;
  bool has_arg_items;
  int count;
}

TypeSeq[MAX_TYPE_SEQS] registered_type_seqs;
int registered_type_seqs_count = 0;

/// Registers or updates a named compile-time type sequence (for `AliasSeq` and `Parameters`).
void register_type_seq(const(char)* name, Type* items, int count) {
  if (!name) return;
  if (count > MAX_SEQ_ITEMS) count = MAX_SEQ_ITEMS;
  for (int i = 0; i < registered_type_seqs_count; i++) {
    if (strcmp(registered_type_seqs[i].name, name) == 0) {
      registered_type_seqs[i].count = count;
      registered_type_seqs[i].has_arg_items = false;
      for (int j = 0; j < count; j++) registered_type_seqs[i].items[j] = items[j];
      return;
    }
  }
  assert(registered_type_seqs_count < MAX_TYPE_SEQS, "registered_type_seqs overflow");
  registered_type_seqs[registered_type_seqs_count].name = name;
  registered_type_seqs[registered_type_seqs_count].count = count;
  registered_type_seqs[registered_type_seqs_count].has_arg_items = false;
  for (int j = 0; j < count; j++) registered_type_seqs[registered_type_seqs_count].items[j] = items[j];
  registered_type_seqs_count++;
}

/// Registers or updates a named compile-time template argument sequence (types, values, and aliases).
void register_arg_seq(const(char)* name, TemplateArg* args, int count) {
  if (!name) return;
  if (count > MAX_SEQ_ITEMS) count = MAX_SEQ_ITEMS;
  TypeSeq* dst = null;
  for (int i = 0; i < registered_type_seqs_count; i++) {
    if (strcmp(registered_type_seqs[i].name, name) == 0) {
      dst = &registered_type_seqs[i];
      break;
    }
  }
  if (!dst) {
    assert(registered_type_seqs_count < MAX_TYPE_SEQS, "registered_type_seqs overflow");
    dst = &registered_type_seqs[registered_type_seqs_count++];
    dst.name = name;
  }
  dst.count = count;
  dst.has_arg_items = true;
  for (int j = 0; j < count; j++) {
    dst.arg_items[j] = args[j];
    dst.items[j] = args[j].type_val;
  }
}

/// Finds a registered compile-time type sequence by name, or returns `null`.
TypeSeq* find_type_seq(const(char)* name) {
  if (!name) return null;
  for (int i = 0; i < registered_type_seqs_count; i++) {
    if (strcmp(registered_type_seqs[i].name, name) == 0) return &registered_type_seqs[i];
  }
  return null;
}

enum MAX_UDAS = 128;
enum MAX_SYM_UDAS = 8;

struct UDAEntry {
  const(char)* sym_name;
  const(char)*[MAX_SYM_UDAS] attrs;
  int count;
}

UDAEntry[MAX_UDAS] registered_udas;
int registered_udas_count = 0;

/// Attaches a UDA attribute string to `sym_name`.
void register_uda(const(char)* sym_name, const(char)* attr_str) {
  if (!sym_name || !attr_str) return;
  for (int i = 0; i < registered_udas_count; i++) {
    if (strcmp(registered_udas[i].sym_name, sym_name) == 0) {
      if (registered_udas[i].count < MAX_SYM_UDAS) {
        registered_udas[i].attrs[registered_udas[i].count++] = attr_str;
      }
      return;
    }
  }
  assert(registered_udas_count < MAX_UDAS, "registered_udas overflow");
  registered_udas[registered_udas_count].sym_name = sym_name;
  registered_udas[registered_udas_count].attrs[0] = attr_str;
  registered_udas[registered_udas_count].count = 1;
  registered_udas_count++;
}

/// Looks up the UDA list attached to `sym_name`, or returns `null`.
UDAEntry* find_uda(const(char)* sym_name) {
  if (!sym_name) return null;
  for (int i = 0; i < registered_udas_count; i++) {
    if (strcmp(registered_udas[i].sym_name, sym_name) == 0) return &registered_udas[i];
  }
  return null;
}

/// Finds a registered named enum descriptor, or returns `null`.
EnumInfo* find_enum(const(char)* name) {
  if (!name) return null;
  for (int i = 0; i < registered_enums_count; i++) {
    if (strcmp(registered_enums[i].name, name) == 0) return &registered_enums[i];
  }
  return null;
}

/// Returns true if `name` is a registered named enum type.
bool is_registered_enum(const(char)* name) {
  return find_enum(name) != null;
}

struct ParseVar {
  const(char)* name;
  Type type;
}

ParseVar[256] parse_locals;
int parse_locals_count = 0;
ParseVar[256] parse_globals;
int parse_globals_count = 0;

struct TupleParam {
  const(char)* name;
  int count;
  const(char)*[MAX_SEQ_ITEMS] elem_names;
  Type[MAX_SEQ_ITEMS] elem_types;
}

TupleParam[16] parse_tuple_params;
int parse_tuple_params_count = 0;

/// Clears parser-tracked local variable types and variadic tuple parameters.
void reset_parse_locals() {
  parse_locals_count = 0;
  parse_tuple_params_count = 0;
}

/// Registers an expanded variadic function parameter tuple (e.g. `T args`).
void register_tuple_param(const(char)* name, int count, const(char)** elem_names, Type* elem_types) {
  if (!name || parse_tuple_params_count >= 16) return;
  TupleParam* tp = &parse_tuple_params[parse_tuple_params_count++];
  tp.name = name;
  tp.count = count > MAX_SEQ_ITEMS ? MAX_SEQ_ITEMS : count;
  for (int i = 0; i < tp.count; i++) {
    tp.elem_names[i] = elem_names[i];
    tp.elem_types[i] = elem_types[i];
  }
}

/// Finds an active variadic tuple parameter by identifier token, or returns `null`.
TupleParam* find_tuple_param(Token* ident) {
  if (!ident) return null;
  for (int i = parse_tuple_params_count - 1; i >= 0; i--) {
    if (strlen(parse_tuple_params[i].name) == ident.len && strncmp(parse_tuple_params[i].name, ident.str, ident.len) == 0) {
      return &parse_tuple_params[i];
    }
  }
  return null;
}

/// Records a local variable's type during parsing (for `typeof(x)` and `__traits(compiles, ...)`).
void register_parse_local(const(char)* name, Type* t) {
  if (!name || !t) return;
  for (int i = 0; i < parse_locals_count; i++) {
    if (strcmp(parse_locals[i].name, name) == 0) {
      parse_locals[i].type = *t;
      return;
    }
  }
  if (parse_locals_count < 256) {
    parse_locals[parse_locals_count].name = name;
    parse_locals[parse_locals_count].type = *t;
    parse_locals_count++;
  }
}

/// Records a global variable's type during parsing.
void register_parse_global(const(char)* name, Type* t) {
  if (!name || !t) return;
  for (int i = 0; i < parse_globals_count; i++) {
    if (strcmp(parse_globals[i].name, name) == 0) {
      parse_globals[i].type = *t;
      return;
    }
  }
  if (parse_globals_count < 256) {
    parse_globals[parse_globals_count].name = name;
    parse_globals[parse_globals_count].type = *t;
    parse_globals_count++;
  }
}

/// Looks up a parser-tracked local or global variable type by token.
bool find_parse_var(const(Token)* ident, Type* out_t) {
  if (!ident || !out_t) return false;
  for (int i = parse_locals_count - 1; i >= 0; i--) {
    if (strlen(parse_locals[i].name) == ident.len && strncmp(parse_locals[i].name, ident.str, ident.len) == 0) {
      *out_t = parse_locals[i].type;
      return true;
    }
  }
  for (int i = parse_globals_count - 1; i >= 0; i--) {
    if (strlen(parse_globals[i].name) == ident.len && strncmp(parse_globals[i].name, ident.str, ident.len) == 0) {
      *out_t = parse_globals[i].type;
      return true;
    }
  }
  return false;
}

struct TemplateSymbol {
  const(char)* name;
  const(char)* param_name;
  const(char)*[MAX_TEMPLATE_PARAMS] param_names;
  bool[MAX_TEMPLATE_PARAMS] param_is_value;
  bool[MAX_TEMPLATE_PARAMS] param_is_alias;
  bool[MAX_TEMPLATE_PARAMS] has_default;
  Token*[MAX_TEMPLATE_PARAMS] default_starts;
  Token*[MAX_TEMPLATE_PARAMS] default_ends;
  bool[MAX_TEMPLATE_PARAMS] has_spec;
  Token*[MAX_TEMPLATE_PARAMS] spec_starts;
  Token*[MAX_TEMPLATE_PARAMS] spec_ends;
  int param_count;
  bool is_variadic_param;
  bool is_fn_template;
  const(char)* struct_name;
  Token* fn_params_start;
  Token* fn_params_end;
  Token* body_start;
  Token* body_end;
  Token* constraint_start;
  Token* constraint_end;
}
TemplateSymbol[MAX_TEMPLATES] registered_templates;
int registered_templates_count = 0;

const(char)*[512] instantiated_templates;
int instantiated_templates_count = 0;

/// Returns true if a template with mangled name `name` has already been instantiated.
bool is_template_instantiated(const(char)* name) {
  for (int i = 0; i < instantiated_templates_count; i++) {
    if (strcmp(instantiated_templates[i], name) == 0) return true;
  }
  return false;
}

/// Marks a mangled template instantiation name as already instantiated.
void mark_template_instantiated(const(char)* name) {
  if (is_template_instantiated(name)) return;
  if (instantiated_templates_count < 512) {
    instantiated_templates[instantiated_templates_count++] = name;
  }
}

struct TypeAlias {
  const(char)* alias_name;
  Type target_type;
}
TypeAlias[MAX_ALIASES] registered_aliases;
int registered_aliases_count = 0;

const(char)*[MAX_MODULES] parsed_modules;
int parsed_modules_count = 0;

/// Reads an entire source file into a null-terminated heap buffer.
char* read_file_to_string(const(char)* path) {
  void* f = fopen(path, "r");
  if (!f) return null;
  fseek(f, 0, 2);
  int size = cast(int) ftell(f);
  fseek(f, 0, 0);
  char* buf = cast(char*) calloc(1, size + 1);
  int read_bytes = cast(int) fread(buf, 1, size, f);
  buf[read_bytes] = 0;
  fclose(f);
  return buf;
}

/// Returns true if `mod_name` has already been parsed during this compilation.
bool has_parsed_module(const(char)* mod_name) {
  for (int i = 0; i < parsed_modules_count; i++) {
    if (strcmp(parsed_modules[i], mod_name) == 0) return true;
  }
  return false;
}

/// Marks `mod_name` as parsed to prevent duplicate module imports.
void register_parsed_module(const(char)* mod_name) {
  if (has_parsed_module(mod_name)) return;
  assert(parsed_modules_count < MAX_MODULES, "parsed_modules overflow");
  parsed_modules[parsed_modules_count++] = mod_name;
}

/// Resolves a dotted D module name (e.g. `d2qbe.ast`) to a filesystem `.d` path.
char* resolve_import_filepath(const(char)* mod_name) {
  int len = cast(int) strlen(mod_name);
  char* path = cast(char*) calloc(1, len + 5);
  strcpy(path, mod_name);
  for (int i = 0; i < len; i++) {
    if (path[i] == '.') {
      path[i] = '/';
    }
  }
  strcat(path, ".d");
  
  void* f = fopen(path, "r");
  if (f) {
    fclose(f);
    return path;
  }
  
  char* src_path = cast(char*) calloc(1, len + 15);
  strcpy(src_path, "source/");
  strcat(src_path, path);
  f = fopen(src_path, "r");
  if (f) {
    fclose(f);
    free(path);
    return src_path;
  }
  
  free(src_path);
  return path;
}

struct FunctionSymbol {
  const(char)* name;
  const(char)* unmangled_name;
  bool is_extern_c;
  bool is_member;
  bool is_variadic;
  bool is_nothrow;
  bool is_pure;
  bool is_nogc;
  int num_params;
  int min_params;
  Type return_type;
  Type[MAX_PARAM_SIZE] params_types;
  Node*[MAX_PARAM_SIZE] default_args;
}
FunctionSymbol[MAX_FUNCTIONS] registered_functions;
int registered_functions_count = 0;

/**
 * Registers a function signature.
 */
void register_function(const(char)* name, const(char)* unmangled_name, bool is_extern_c, bool is_member, bool is_variadic, int num_params, Type* return_type, Type* params_types) {
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].name, name) == 0) {
      return;
    }
  }
  assert(registered_functions_count < MAX_FUNCTIONS, "registered_functions overflow");
  registered_functions[registered_functions_count].name = name;
  registered_functions[registered_functions_count].unmangled_name = unmangled_name;
  registered_functions[registered_functions_count].is_extern_c = is_extern_c;
  registered_functions[registered_functions_count].is_member = is_member;
  registered_functions[registered_functions_count].is_variadic = is_variadic;
  registered_functions[registered_functions_count].is_nothrow = false;
  registered_functions[registered_functions_count].is_pure = false;
  registered_functions[registered_functions_count].is_nogc = false;
  registered_functions[registered_functions_count].num_params = num_params;
  registered_functions[registered_functions_count].min_params = num_params;
  registered_functions[registered_functions_count].return_type = *return_type;
  for (int j = 0; j < num_params; j++) {
    registered_functions[registered_functions_count].params_types[j] = params_types[j];
    registered_functions[registered_functions_count].default_args[j] = null;
  }
  const(char)* ret_name = return_type.name;
  if (!ret_name) ret_name = "null";
  printf("# DEBUG: register_function '%s' (unmangled='%s') ret='%s' ptr_depth=%d is_extern_c=%d is_member=%d\n",
         name, unmangled_name, ret_name, return_type.ptr_depth, is_extern_c, is_member);
  registered_functions_count++;
}

/// Mangles a D function name with its parameter types (or returns it verbatim for `extern(C)`).
char* mangle_function_name(const(char)* base_name, Type* params_types, int num_params, bool is_extern_c) {
  if (is_extern_c) {
    char* name = cast(char*) calloc(1, strlen(base_name) + 1);
    strcpy(name, base_name);
    return name;
  }
  
  int len = 4 + cast(int) strlen(base_name);
  for (int i = 0; i < num_params; i++) {
    len = len + 50;
  }
  
  char* buf = cast(char*) calloc(1, len);
  if (strncmp(base_name, "_D_", 3) == 0) {
    strcpy(buf, base_name);
  } else {
    strcpy(buf, "_D_");
    strcat(buf, base_name);
  }
  
  for (int i = 0; i < num_params; i++) {
    strcat(buf, "_");
    Type* t = &params_types[i];
    if (t.is_ref) {
      strcat(buf, "ref");
    }
    for (int p = 0; p < t.ptr_depth; p++) {
      strcat(buf, "p");
    }
    if (t.is_slice) {
      strcat(buf, "s");
    }
    if (t.fn_type_id > 0) {
      strcat(buf, "fn");
    } else if (strcmp(t.name, "int") == 0) strcat(buf, "i");
    else if (strcmp(t.name, "char") == 0) strcat(buf, "c");
    else if (strcmp(t.name, "bool") == 0) strcat(buf, "b");
    else if (strcmp(t.name, "void") == 0) strcat(buf, "v");
    else if (strcmp(t.name, "float") == 0) strcat(buf, "f");
    else if (strcmp(t.name, "double") == 0) strcat(buf, "d");
    else {
      strcat(buf, t.name);
    }
  }
  return buf;
}

unittest {
  Type[2] params;
  params[0].name = "int";
  params[1].name = "int";
  params[1].is_ref = true;
  assert(strcmp(mangle_function_name("foo", &params[0], 2, false), "_D_foo_i_refi") == 0);
  assert(strcmp(mangle_function_name("foo", &params[0], 2, true), "foo") == 0);
  assert(strcmp(mangle_function_name("bar", &params[0], 0, false), "_D_bar") == 0);
}

/**
 * Finds a registered function signature by name.
 * Returns: pointer to FunctionSymbol if found, null otherwise.
 */
FunctionSymbol* find_function(const(char)* name) {
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].name, name) == 0) {
      return &registered_functions[i];
    }
  }
  return null;
}

/**
 * Finds a registered struct type by name.
 * Returns: pointer to StructType if found, null otherwise.
 */
StructType* find_struct(const(char)* name) {
  for (int i = 0; i < registered_structs_count; i++) {
    if (strcmp(registered_structs[i].name, name) == 0) {
      return &registered_structs[i];
    }
  }
  return null;
}

/**
 * Finds a member in a struct by name.
 * Returns: pointer to Member if found, null otherwise.
 */
Member* find_member(StructType* st, const(Token)* ident) {
  printf("# DEBUG: find_member in struct '%s' looking for '%.*s'\n", st.name, ident.len, ident.str);
  for (int i = 0; i < st.members_count; i++) {
    printf("# DEBUG:   checking member '%s'\n", st.members[i].name);
    if (strlen(st.members[i].name) == ident.len && strncmp(st.members[i].name, ident.str, ident.len) == 0) {
      printf("# DEBUG:     FOUND!\n");
      return &st.members[i];
    }
  }
  printf("# DEBUG:     NOT FOUND!\n");
  return null;
}

struct Constant {
  const(char)* name;
  int val;
}

Constant[MAX_CONSTANTS] constants;
int constants_count = 0;

/**
 * Adds a compile-time constant (enum member) to the registry.
 */
void add_constant(const(char)* name, int val) {
  assert(constants_count < MAX_CONSTANTS, "constants overflow");
  constants[constants_count].name = name;
  constants[constants_count].val = val;
  constants_count++;
}

/// Updates an existing compile-time constant or adds a new one if absent.
void set_constant(const(char)* name, int val) {
  for (int i = 0; i < constants_count; i++) {
    if (strcmp(constants[i].name, name) == 0) {
      constants[i].val = val;
      return;
    }
  }
  add_constant(name, val);
}

/**
 * Looks up a compile-time constant by name.
 * Returns: true if found (value written to val), false otherwise.
 */
bool lookup_constant(const(Token)* ident, int* val) {
  for (int i = 0; i < constants_count; i++) {
    if (strlen(constants[i].name) == ident.len && strncmp(constants[i].name, ident.str, ident.len) == 0) {
      *val = constants[i].val;
      return true;
    }
  }
  return false;
}

unittest {
  constants_count = 0;
  add_constant("ANSWER", 42);
  Token tok;
  tok.str = cast(char*) "ANSWER";
  tok.len = 6;
  int v = 0;
  assert(lookup_constant(&tok, &v) && v == 42);
  constants_count = 0;
}

/// Consumes and returns an identifier token, or aborts with a syntax error.
Token* expect_ident() {
  Token* tok = consume_ident();
  if (!tok) {
    error_at(token.str, "identifier expected");
  }
  return tok;
}

/// Parses an optional top-level `module a.b.c;` declaration and registers it as parsed.
void parse_module_decl() {
  if (consume("module")) {
    Token* start_tok = expect_ident();
    Token* last_tok = start_tok;
    while (consume(".")) {
      last_tok = expect_ident();
    }
    expect(";");
    int name_len = cast(int) (last_tok.str + last_tok.len - start_tok.str);
    char* mod_name = cast(char*) calloc(1, name_len + 1);
    memcpy(mod_name, start_tok.str, name_len);
    current_module_name = mod_name;
    if (!has_parsed_module(mod_name)) {
      register_parsed_module(mod_name);
    }
  }
}

const(char)*[MAX_KNOWN_TYPES] known_types;
int known_types_count = 0;

/**
 * Registers a new type name in the compiler.
 */
void register_type(const(char)* name) {
  assert(known_types_count < MAX_KNOWN_TYPES, "known_types overflow");
  known_types[known_types_count++] = name;
}

/// Returns true if `str[0..len]` is a D type qualifier (`const`, `immutable`, `inout`, `shared`).
bool is_type_qualifier(const(char)* str, int len) {
  if (len == 5 && strncmp(str, "const", 5) == 0) return true;
  if (len == 9 && strncmp(str, "immutable", 9) == 0) return true;
  if (len == 5 && strncmp(str, "inout", 5) == 0) return true;
  if (len == 6 && strncmp(str, "shared", 6) == 0) return true;
  return false;
}

/// Consumes a leading type qualifier token if present.
bool consume_type_qualifier() {
  return consume("const") || consume("immutable") || consume("inout") || consume("shared");
}

/// Consumes a storage/visibility/function attribute (`private`, `nothrow`, `@nogc`, etc.) if present.
bool consume_attr() {
  if (consume("private") || consume("public") || consume("package") ||
      consume("export") || consume("nothrow") || consume("pure")) {
    return true;
  }
  if (consume("@")) {
    Token* attr_tok = consume_ident();
    if (!attr_tok) {
      error_at(token.str, "attribute name expected after '@'");
    }
    return true;
  }
  return false;
}

/**
 * Checks if the given string is a registered type name.
 */
bool is_type_name(const(char)* str, int len) {
  if (is_type_qualifier(str, len)) return true;
  if (len == 6 && strncmp(str, "extern", 6) == 0) return true;
  for (int i = 0; i < known_types_count; i++) {
    if (strlen(known_types[i]) == len && strncmp(known_types[i], str, len) == 0) {
      return true;
    }
  }
  for (int i = 0; i < registered_aliases_count; i++) {
    if (strlen(registered_aliases[i].alias_name) == len && strncmp(registered_aliases[i].alias_name, str, len) == 0) {
      return true;
    }
  }
  for (int i = 0; i < registered_type_seqs_count; i++) {
    if (strlen(registered_type_seqs[i].name) == len && strncmp(registered_type_seqs[i].name, str, len) == 0) {
      return true;
    }
  }
  return false;
}

unittest {
  init_types();
  assert(is_type_name("int", 3));
  assert(is_type_name("double", 6));
  assert(!is_type_name("NoSuchType", 10));
  register_type("MyType");
  assert(is_type_name("MyType", 6));
  assert(is_type_qualifier("const", 5));
  assert(is_type_qualifier("immutable", 9));
  assert(!is_type_qualifier("int", 3));
}

/**
 * Initializes the built-in types.
 */
void init_types() {
  known_types_count = 0;
  register_type("int");
  // Wasm i32 uses the same storage and arithmetic lowering for signed and
  // unsigned word values.  Keeping the spelling preserves betterC source
  // compatibility without inventing a distinct QBE integer type.
  register_type("uint");
  register_type("char");
  register_type("wchar");
  register_type("dchar");
  register_type("byte");
  register_type("ubyte");
  register_type("short");
  register_type("ushort");
  register_type("long");
  register_type("ulong");
  register_type("bool");
  register_type("void");
  register_type("float");
  register_type("double");
  register_type("FILE");
  register_type("size_t");
  register_type("ptrdiff_t");
  register_type("string");
}

/**
 * Computes the size in bytes of a D type.
 */
int target_pointer_size() {
  return target_layout == TargetLayout.Wasm32 ? 4 : 8;
}

/// Returns true if `t` is a non-pointer delegate type (`Ret delegate(Params)`).
bool is_delegate_type(Type* t) {
  if (!t || t.ptr_depth > 0 || t.is_slice || t.array_dims > 0 || t.fn_type_id <= 0) return false;
  FnType* ft = get_fn_type(t.fn_type_id);
  return ft != null && ft.is_delegate;
}

/// Computes the target-aware byte size of `t` (scalars, pointers, slices, arrays, structs/unions).
int get_type_size(Type* t) {
  if (t.is_slice) {
    return target_pointer_size() * 2;
  }
  int base_size;
  if (t.ptr_depth > 0) {
    base_size = target_pointer_size();
  } else if (t.fn_type_id > 0) {
    FnType* ft = get_fn_type(t.fn_type_id);
    if (ft && ft.is_delegate) {
      base_size = target_pointer_size() * 2;
    } else {
      base_size = target_pointer_size();
    }
  } else {
    base_size = 4;
    if (strcmp(t.name, "int") == 0 || strcmp(t.name, "uint") == 0 || strcmp(t.name, "dchar") == 0) base_size = 4;
    else if (strcmp(t.name, "float") == 0) base_size = 4;
    else if (strcmp(t.name, "double") == 0 || strcmp(t.name, "long") == 0 || strcmp(t.name, "ulong") == 0) base_size = 8;
    else if (strcmp(t.name, "char") == 0 || strcmp(t.name, "bool") == 0 || strcmp(t.name, "byte") == 0 || strcmp(t.name, "ubyte") == 0) base_size = 1;
    else if (strcmp(t.name, "short") == 0 || strcmp(t.name, "ushort") == 0 || strcmp(t.name, "wchar") == 0) base_size = 2;
    else if (strcmp(t.name, "void") == 0) base_size = 1;
    else if (strcmp(t.name, "size_t") == 0 || strcmp(t.name, "ptrdiff_t") == 0) base_size = target_pointer_size();
    else {
      StructType* st = find_struct(t.name);
      if (st) {
        base_size = st.size;
      }
    }
  }
  if (t.array_dims > 0) {
    int total_size = base_size;
    for (int i = 0; i < t.array_dims; i++) {
      total_size = total_size * t.array_sizes[i];
    }
    return total_size;
  }
  return base_size;
}

/**
 * Computes the alignment requirement in bytes of a D type.
 */
int get_type_alignment(Type* t) {
  if (t.is_slice) return target_pointer_size();
  if (t.ptr_depth > 0 || t.fn_type_id > 0) return target_pointer_size();
  if (strcmp(t.name, "int") == 0 || strcmp(t.name, "uint") == 0 || strcmp(t.name, "dchar") == 0) return 4;
  if (strcmp(t.name, "float") == 0) return 4;
  if (strcmp(t.name, "double") == 0 || strcmp(t.name, "long") == 0 || strcmp(t.name, "ulong") == 0) return 8;
  if (strcmp(t.name, "size_t") == 0 || strcmp(t.name, "ptrdiff_t") == 0) return target_pointer_size();
  if (strcmp(t.name, "char") == 0 || strcmp(t.name, "bool") == 0 || strcmp(t.name, "byte") == 0 || strcmp(t.name, "ubyte") == 0) return 1;
  if (strcmp(t.name, "short") == 0 || strcmp(t.name, "ushort") == 0 || strcmp(t.name, "wchar") == 0) return 2;
  StructType* st = find_struct(t.name);
  if (st) {
    return st.alignment;
  }
  return 4;
}

/// Looks up a registered `alias` symbol by name.
TypeAlias* find_alias(const(char)* name) {
  for (int i = 0; i < registered_aliases_count; i++) {
    if (strcmp(registered_aliases[i].alias_name, name) == 0) {
      return &registered_aliases[i];
    }
  }
  return null;
}

/// Registers or updates a type alias (used for scoped `is(...)` pattern bindings).
void set_alias(const(char)* name, Type* target) {
  for (int i = 0; i < registered_aliases_count; i++) {
    if (strcmp(registered_aliases[i].alias_name, name) == 0) {
      registered_aliases[i].target_type = *target;
      return;
    }
  }
  assert(registered_aliases_count < MAX_ALIASES, "registered_aliases overflow");
  registered_aliases[registered_aliases_count].alias_name = name;
  registered_aliases[registered_aliases_count].target_type = *target;
  registered_aliases_count++;
}

/// Registers a new `alias name = target;` mapping in `registered_aliases`.
void register_alias(const(char)* name, Type* target) {
  for (int i = 0; i < registered_aliases_count; i++) {
    if (strcmp(registered_aliases[i].alias_name, name) == 0) {
      error("duplicate alias definition");
    }
  }
  assert(registered_aliases_count < MAX_ALIASES, "registered_aliases overflow");
  registered_aliases[registered_aliases_count].alias_name = name;
  registered_aliases[registered_aliases_count].target_type = *target;
  registered_aliases_count++;
}

struct NodeList {
  NodeList* next;
  Node* value;
}

/// Zero-allocates a single instance of `T` on the heap (dogfooded template helper).
T* alloc_one(T)() {
  return cast(T*) calloc(1, T.sizeof);
}

/// Allocates a fresh `TK_eof` sentinel token.
Token* make_eof_token() {
  Token* eof_tok = alloc_one!Token();
  eof_tok.kind = TokenKind.TK_eof;
  eof_tok.str = cast(char*) "";
  return eof_tok;
}

/**
 * Appends a node to the node list.
 * Returns: pointer to the next list node.
 */
NodeList* push_back(NodeList* nl, Node* v) {
  nl.value = v;
  nl.next = alloc_one!NodeList();
  return nl.next;
}

struct Node {
  NodeKind kind;
  Node* lhs; Node* rhs;
  int val;
  const(Token)* ident;

  Node* begin; Node* advance;
  Node* cond; Node* then; Node* else_;
  NodeList statements;
  NodeList args;
  const(Token)*[MAX_PARAM_SIZE] params;

  Type type;
  Type return_type;
  Type[MAX_PARAM_SIZE] params_types;
  bool is_decl_only;
  bool is_variadic;
  bool is_extern_c;
  bool is_static;
  char* mangled_name;
}

Node*[MAX_CODE] code;
int code_count = 0;

/// Appends a top-level AST node to the global `code[]` array.
void add_to_code(Node* n) {
  assert(code_count < MAX_CODE - 1, "code array overflow");
  code[code_count++] = n;
}

const(char)* current_source_file = "";
const(char)* current_module_name = "";
const(char)* current_function_name = "";

/// Computes the 1-based line number of `loc` within `user_input`.
int compute_line_number(const(char)* loc) {
  if (!user_input || !loc) return 1;
  int total_len = cast(int) strlen(user_input);
  if (loc < user_input || loc > user_input + total_len) return 1;
  int line = 1;
  for (const(char)* p = user_input; p < loc; p++) {
    if (*p == '\n') line++;
  }
  return line;
}

struct WithStruct {
  Token* var_tok;
  StructType* st;
}

EnumInfo*[16] active_with_enums;
int active_with_enums_count = 0;
WithStruct[16] active_with_structs;
int active_with_structs_count = 0;

/// Resets all global AST and symbol tables to a clean initial state.
void reset_ast_state() {
  init_types();
  registered_structs_count = 0;
  registered_enums_count = 0;
  registered_type_seqs_count = 0;
  registered_udas_count = 0;
  parse_locals_count = 0;
  parse_tuple_params_count = 0;
  parse_globals_count = 0;
  registered_functions_count = 0;
  registered_templates_count = 0;
  instantiated_templates_count = 0;
  registered_aliases_count = 0;
  registered_fn_types_count = 0;
  constants_count = 0;
  parsed_modules_count = 0;
  active_with_enums_count = 0;
  active_with_structs_count = 0;
  code_count = 0;
  code[0] = null;
}

unittest {
  reset_ast_state();
  add_constant("TMP_RESET", 1);
  assert(constants_count == 1);
  reset_ast_state();
  assert(constants_count == 0 && registered_functions_count == 0);
}

unittest {
  registered_aliases_count = 0;
  Type t;
  t.name = "int";
  t.ptr_depth = 1;
  register_alias("IntPtr", &t);
  TypeAlias* found = find_alias("IntPtr");
  assert(found != null && strcmp(found.target_type.name, "int") == 0 && found.target_type.ptr_depth == 1);
  assert(find_alias("Missing") == null);
  registered_aliases_count = 0;
}

unittest {
  init_types();
  Type t;
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  assert(get_type_size(&t) == 4);
  assert(get_type_alignment(&t) == 4);

  t.ptr_depth = 1;
  assert(get_type_size(&t) == target_pointer_size());

  t.ptr_depth = 0;
  t.is_slice = true;
  assert(get_type_size(&t) == target_pointer_size() * 2);

  t.is_slice = false;
  t.array_dims = 2;
  t.array_sizes[0] = 3;
  t.array_sizes[1] = 4;
  assert(get_type_size(&t) == 48);
}

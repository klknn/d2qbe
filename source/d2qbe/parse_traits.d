/**
 * Compile-time type predicates, `typeof(...)` expression type inference,
 * `__traits(...)` evaluation, and `is(...)` pattern matching for d2qbe.
 */
module d2qbe.parse_traits;

import d2qbe.ast;
import d2qbe.parse;
import d2qbe.parse_template;
import d2qbe.tokenize;
import d2qbe.c_declarations;
import d2qbe.config;

/// Returns true if `tok` matches the C string `s`.
bool tok_eq(const(Token)* tok, const(char)* s) {
  return cstr_eq_tok(s, tok);
}

/// Advances `token` until a top-level `)` (at paren-depth 0) or EOF.
void skip_to_matching_rparen() {
  int depth = 0;
  while (token && !at_eof()) {
    if (token.len == 1 && token.str[0] == '(') depth++;
    else if (token.len == 1 && token.str[0] == ')') {
      if (depth == 0) break;
      depth--;
    }
    token = token.next;
  }
}

/// Consumes a D type qualifier token and returns its `QUAL_*` bit, or 0 if none.
int consume_qualifier_bit() {
  if (consume("const")) return QUAL_CONST;
  if (consume("immutable")) return QUAL_IMMUTABLE;
  if (consume("shared")) return QUAL_SHARED;
  if (consume("inout")) return QUAL_INOUT;
  return 0;
}

/// Returns true if `name` appears as a space-delimited word in `list`.
bool name_in_list(const(char)* name, const(char)* list) {
  if (!name || !list) return false;
  int nlen = cast(int) strlen(name);
  int i = 0;
  while (list[i] != 0) {
    int start = i;
    while (list[i] != 0 && list[i] != ' ') i++;
    if (i - start == nlen && strncmp(name, list + start, nlen) == 0) return true;
    if (list[i] == ' ') i++;
  }
  return false;
}

/// Returns true if `t` is a bare named type with no pointers, slices, arrays, or fn types.
bool is_plain_type(Type* t) {
  return t != null && t.name != null && t.ptr_depth == 0 && !t.is_slice && t.array_dims == 0 && t.fn_type_id == 0;
}

/// Returns true if `t` is a direct function pointer or delegate type.
bool is_unwrapped_callable(Type* t) {
  return t != null && t.fn_type_id > 0 && t.ptr_depth == 0 && !t.is_slice && t.array_dims == 0;
}

/// Collects field/method names of a struct or member names of a named enum.
int collect_struct_member_names(const(char)* struct_name, const(char)** out_names, int max_names) {
  int count = 0;
  StructType* st = find_struct(struct_name);
  if (!st) {
    EnumInfo* ei = find_enum(struct_name);
    if (!ei) return 0;
    for (int i = 0; i < ei.member_count && count < max_names; i++) {
      out_names[count++] = ei.member_names[i];
    }
    return count;
  }
  for (int i = 0; i < st.members_count && count < max_names; i++) {
    out_names[count++] = st.members[i].name;
  }
  char[256] prefix;
  snprintf(&prefix[0], 256, "_D_struct_%s_", struct_name);
  int plen = cast(int) strlen(&prefix[0]);
  for (int i = 0; i < registered_functions_count && count < max_names; i++) {
    const(char)* uname = registered_functions[i].unmangled_name;
    if (strncmp(uname, &prefix[0], plen) != 0) continue;
    const(char)* mname = uname + plen;
    if (strcmp(mname, "__ctor") == 0 || strcmp(mname, "__dtor") == 0) continue;
    bool dup = false;
    for (int j = 0; j < count; j++) {
      if (strcmp(out_names[j], mname) == 0) { dup = true; break; }
    }
    if (!dup) out_names[count++] = mname;
  }
  return count;
}

/// Finds a registered `FunctionSymbol` by unmangled or mangled name.
FunctionSymbol* find_fn_symbol_by_name(const(char)* name) {
  if (!name) return null;
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, name) == 0 ||
        strcmp(registered_functions[i].name, name) == 0) {
      return &registered_functions[i];
    }
  }
  return null;
}

/// Collects function attribute strings (`"pure"`, `"nothrow"`, `"@nogc"`) for `fn_name`.
int collect_fn_attr_names(const(char)* fn_name, const(char)** out_names, int max_names) {
  FunctionSymbol* fs = find_fn_symbol_by_name(fn_name);
  if (!fs) return 0;
  int count = 0;
  if (fs.is_pure && count < max_names) out_names[count++] = "pure";
  if (fs.is_nothrow && count < max_names) out_names[count++] = "nothrow";
  if (fs.is_nogc && count < max_names) out_names[count++] = "@nogc";
  if (fs.is_ctfe_only && count < max_names) out_names[count++] = "@__ctfe";
  return count;
}

/// Returns true if two `Type` descriptors represent the exact same type.
bool types_equal(Type* a, Type* b) {
  if (!a || !b || !a.name || !b.name) return false;
  if (strcmp(a.name, b.name) != 0) return false;
  if (a.ptr_depth != b.ptr_depth || a.is_slice != b.is_slice) return false;
  if (a.array_dims != b.array_dims || a.fn_type_id != b.fn_type_id || a.qualifiers != b.qualifiers) return false;
  for (int i = 0; i < a.array_dims; i++) {
    if (a.array_sizes[i] != b.array_sizes[i]) return false;
  }
  return true;
}

/// Returns true if `t` is a D integral type (matching `__traits(isIntegral, T)`).
bool is_d_integral_type(Type* t) {
  return is_plain_type(t) &&
         name_in_list(t.name, "bool byte ubyte char short ushort wchar int uint dchar long ulong size_t ptrdiff_t");
}

/// Returns true if `t` is a D floating-point type (matching `__traits(isFloating, T)`).
bool is_d_floating_type(Type* t) {
  return is_plain_type(t) && name_in_list(t.name, "float double");
}

/// Returns true if `t` is a built-in scalar numeric type (for `is(T : U)` checks).
bool is_numeric_scalar_type(Type* t) {
  return is_d_integral_type(t) || is_d_floating_type(t);
}

/// Returns true if `t` is a D unsigned integral/character type (matching `__traits(isUnsigned, T)`).
bool is_d_unsigned_type(Type* t) {
  return is_plain_type(t) && name_in_list(t.name, "bool ubyte ushort uint ulong size_t char wchar dchar");
}

/// Returns true if `struct_name` has a field or member function named `mem_str[0..mem_len]`.
bool struct_has_member_name(const(char)* struct_name, const(char)* mem_str, int mem_len) {
  StructType* st = find_struct(struct_name);
  if (!st) return false;
  Token mt;
  mt.str = cast(char*) mem_str;
  mt.len = mem_len;
  if (find_member(st, &mt) != null) return true;
  char[256] buf;
  snprintf(&buf[0], 256, "_D_struct_%s_%.*s", struct_name, mem_len, mem_str);
  if (find_fn_symbol_by_name(&buf[0]) != null) return true;
  snprintf(&buf[0], 256, "%s__%.*s", struct_name, mem_len, mem_str);
  Token ct;
  ct.str = &buf[0];
  ct.len = cast(int) strlen(&buf[0]);
  int dummy_val = 0;
  return lookup_constant(&ct, &dummy_val);
}

/// Initializes a plain unqualified scalar/named `Type` descriptor.
void init_plain_type(Type* t, const(char)* name) {
  t.name = name;
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  t.qualifiers = 0;
  t.elem_qualifiers = 0;
  for (int i = 0; i < 5; i++) t.array_sizes[i] = 0;
}

/// Returns numeric promotion rank (higher wins in `CommonType` / binary ops).
int numeric_promo_rank(Type* t) {
  if (!is_plain_type(t)) return -1;
  if (strcmp(t.name, "double") == 0) return 6;
  if (strcmp(t.name, "float") == 0) return 5;
  if (strcmp(t.name, "ulong") == 0 || strcmp(t.name, "size_t") == 0) return 4;
  if (strcmp(t.name, "long") == 0 || strcmp(t.name, "ptrdiff_t") == 0) return 3;
  if (strcmp(t.name, "uint") == 0 || strcmp(t.name, "dchar") == 0) return 2;
  if (strcmp(t.name, "int") == 0) return 1;
  if (is_d_integral_type(t)) return 0;
  return -1;
}

/// Computes the common promoted type of `a` and `b` into `out_t`.
bool promote_common_type(Type* a, Type* b, Type* out_t) {
  if (types_equal(a, b)) { *out_t = *a; return true; }
  int ra = numeric_promo_rank(a);
  int rb = numeric_promo_rank(b);
  if (ra >= 0 && rb >= 0) {
    if (ra == 0 && rb == 0) { init_plain_type(out_t, "int"); return true; }
    if (ra >= rb) *out_t = *a;
    else *out_t = *b;
    out_t.qualifiers = 0;
    return true;
  }
  *out_t = *a;
  return true;
}

/// Looks up a struct member function's return type by struct name and method token.
bool find_method_return_type(const(char)* struct_name, const(Token)* mem_tok, Type* out_t) {
  if (!struct_name || !mem_tok) return false;
  char[256] buf;
  snprintf(&buf[0], 256, "_D_struct_%s_%.*s", struct_name, mem_tok.len, mem_tok.str);
  FunctionSymbol* fs = find_fn_symbol_by_name(&buf[0]);
  if (!fs) return false;
  *out_t = fs.return_type;
  return true;
}

/// Infers the type of a `.member` expression node.
bool infer_dot_type(Node* e, Type* out_t) {
  Type base;
  if (!infer_expr_type(e.lhs, &base)) return false;
  if (tok_eq(e.ident, "length") && (base.is_slice || base.array_dims > 0)) {
    init_plain_type(out_t, "size_t");
    return true;
  }
  if (tok_eq(e.ident, "ptr") && (base.is_slice || base.array_dims > 0)) {
    *out_t = base;
    int pq = (base.qualifiers | base.elem_qualifiers) & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
    out_t.is_slice = false;
    out_t.array_dims = 0;
    out_t.ptr_depth = out_t.ptr_depth + 1;
    out_t.qualifiers = 0;
    out_t.elem_qualifiers = pq;
    return true;
  }
  StructType* st = find_struct(base.name);
  if (!st) return false;
  Member* m = find_member(st, e.ident);
  if (m) {
    *out_t = m.type;
    int base_q = base.qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
    if (base.ptr_depth > 0) base_q |= base.elem_qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
    if (base_q != 0) {
      out_t.qualifiers |= base_q;
      if (out_t.ptr_depth > 0 || out_t.is_slice || out_t.array_dims > 0) {
        out_t.elem_qualifiers |= base_q;
      }
    }
    return true;
  }
  if (!find_method_return_type(base.name, e.ident, out_t)) return false;
  if (e.lhs.kind == NodeKind.NK_num && e.lhs.type.name != null) {
    init_plain_type(out_t, "__fnptr");
    out_t.fn_type_id = 1;
  }
  return true;
}

/// Returns true if two `Type`s have identical base type, pointer depth, slice, and array dims (ignoring qualifiers).
bool types_match_ignoring_quals(Type* a, Type* b) {
  if (!a || !b || !a.name || !b.name) return false;
  if (a.ptr_depth != b.ptr_depth || a.is_slice != b.is_slice || a.array_dims != b.array_dims) return false;
  if (strcmp(a.name, b.name) != 0) return false;
  for (int i = 0; i < a.array_dims; i++) {
    if (a.array_sizes[i] != b.array_sizes[i]) return false;
  }
  return true;
}

/// Finds the first `NK_return_` inside a parsed statement subtree.
Node* find_first_return_traits(Node* n) {
  if (!n) return null;
  if (n.kind == NodeKind.NK_return_) return n;
  if (n.kind == NodeKind.NK_block) {
    for (NodeList* st = &n.statements; st && st.value; st = st.next) {
      Node* r = find_first_return_traits(st.value);
      if (r) return r;
    }
  }
  Node* r = find_first_return_traits(n.then);
  if (r) return r;
  return find_first_return_traits(n.else_);
}

/// Substitutes `QUAL_INOUT` in `t` with the resolved call-site qualifier `eff_q`.
void substitute_inout_qual(Type* t, int eff_q) {
  if ((t.qualifiers & QUAL_INOUT) != 0) {
    t.qualifiers = (t.qualifiers & ~QUAL_INOUT) | eff_q;
  }
  if ((t.elem_qualifiers & QUAL_INOUT) != 0) {
    t.elem_qualifiers = (t.elem_qualifiers & ~QUAL_INOUT) | eff_q;
  }
}

/// Extracts the effective mutability qualifier (`QUAL_CONST`, `QUAL_IMMUTABLE`, `QUAL_INOUT`, or 0) from `t`.
int extract_inout_source_qual(Type* t) {
  int q = t.qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
  if (t.ptr_depth > 0 || t.is_slice || t.array_dims > 0) {
    q |= t.elem_qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
  }
  if ((q & QUAL_CONST) != 0) return QUAL_CONST;
  if ((q & QUAL_IMMUTABLE) != 0) return QUAL_IMMUTABLE;
  if ((q & QUAL_INOUT) != 0) return QUAL_INOUT;
  return 0;
}

/// Returns true if `e` denotes an addressable lvalue (variable, deref, index, field, or `ref`-returning call).
bool is_lvalue_expr(Node* e) {
  if (!e) return false;
  if (e.kind == NodeKind.NK_lvar || e.kind == NodeKind.NK_deref || e.kind == NodeKind.NK_index) return true;
  if (e.kind == NodeKind.NK_dot) {
    Type base;
    if (infer_expr_type(e.lhs, &base) && base.name != null && find_struct(base.name) != null) {
      if (find_member(find_struct(base.name), e.ident) != null) return true;
      Type mt;
      if (find_method_return_type(base.name, e.ident, &mt)) return mt.is_ref;
    }
    return true;
  }
  if (e.kind == NodeKind.NK_funcall) {
    Type rt;
    if (infer_call_type(e, &rt)) return rt.is_ref;
    return false;
  }
  return false;
}

/// Infers the return type of a function, lambda, or method call expression node.
bool infer_call_type(Node* e, Type* out_t) {
  if (e.type.name != null) { *out_t = e.type; return true; }
  if (e.lhs && e.lhs.kind == NodeKind.NK_lambda) {
    Node* lam = e.lhs;
    int argc = 0;
    for (NodeList* a = &e.args; a && a.value; a = a.next) argc++;
    if (argc != lam.val) return false;
    int saved_locals = parse_locals_count;
    int j = 0;
    for (NodeList* a = &e.args; a && a.value; a = a.next) {
      Type at;
      if (!infer_expr_type(a.value, &at)) { parse_locals_count = saved_locals; return false; }
      if (lam.params_types[j].name != null) {
        if (!types_match_ignoring_quals(&lam.params_types[j], &at)) {
          parse_locals_count = saved_locals;
          return false;
        }
        register_parse_local(dup_tok_str(lam.params[j]), &lam.params_types[j]);
      } else {
        register_parse_local(dup_tok_str(lam.params[j]), &at);
      }
      j++;
    }
    Node* ret = find_first_return_traits(lam.then);
    bool ok = true;
    if (ret && ret.lhs) ok = infer_expr_type(ret.lhs, out_t);
    else init_plain_type(out_t, "void");
    parse_locals_count = saved_locals;
    return ok;
  }
  if (e.lhs && e.lhs.kind == NodeKind.NK_dot) {
    Type base;
    if (infer_expr_type(e.lhs.lhs, &base) && find_method_return_type(base.name, e.lhs.ident, out_t)) {
      if (((out_t.qualifiers | out_t.elem_qualifiers) & QUAL_INOUT) != 0) {
        substitute_inout_qual(out_t, extract_inout_source_qual(&base));
      }
      return true;
    }
  }
  if (!e.ident) return false;
  char* fn_name = dup_tok_str(e.ident);
  FunctionSymbol* fs = find_fn_symbol_by_name(fn_name);
  if (!fs) return false;
  if (in_compiles_check) {
    int ridx = 0;
    for (NodeList* a = &e.args; a && a.value && ridx < fs.num_params; a = a.next) {
      if (fs.params_types[ridx].is_ref) {
        if (!is_lvalue_expr(a.value)) return false;
        Type at;
        if (infer_expr_type(a.value, &at)) {
          int aq = at.qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
          int pq = fs.params_types[ridx].qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
          if (aq != 0 && pq == 0) return false;
        }
      }
      ridx++;
    }
  }
  *out_t = fs.return_type;
  if (((out_t.qualifiers | out_t.elem_qualifiers) & QUAL_INOUT) != 0) {
    int eff_q = 0;
    int idx = 0;
    for (NodeList* a = &e.args; a && a.value && idx < fs.num_params; a = a.next) {
      if (((fs.params_types[idx].qualifiers | fs.params_types[idx].elem_qualifiers) & QUAL_INOUT) != 0) {
        Type at;
        if (infer_expr_type(a.value, &at)) {
          int aq = extract_inout_source_qual(&at);
          if (aq == QUAL_CONST) eff_q = QUAL_CONST;
          else if (aq != 0 && eff_q == 0) eff_q = aq;
        }
      }
      idx++;
    }
    substitute_inout_qual(out_t, eff_q);
  }
  return true;
}

/// Infers the static `Type` of an AST expression node (used by `typeof(...)` and `__traits`).
bool infer_expr_type(Node* e, Type* out_t) {
  if (!e || !out_t) return false;
  if (e.kind == NodeKind.NK_num) {
    if (e.type.name != null) *out_t = e.type;
    else init_plain_type(out_t, "int");
    return true;
  }
  if (e.kind == NodeKind.NK_float_num) { init_plain_type(out_t, "double"); return true; }
  if (e.kind == NodeKind.NK_str_literal) {
    init_plain_type(out_t, "char");
    out_t.is_slice = true;
    out_t.elem_qualifiers = QUAL_IMMUTABLE;
    return true;
  }
  if (e.kind == NodeKind.NK_lvar) {
    if (e.ident && e.ident.len == 6 && strncmp(e.ident.str, "__ctfe", 6) == 0) {
      init_plain_type(out_t, "bool");
      return true;
    }
    if (find_parse_var(e.ident, out_t)) return true;
    Token this_tok;
    this_tok.str = cast(char*) "this";
    this_tok.len = 4;
    Type this_t;
    if (find_parse_var(&this_tok, &this_t) && this_t.name != null) {
      StructType* st = find_struct(this_t.name);
      if (st) {
        Member* m = find_member(st, e.ident);
        if (m) {
          *out_t = m.type;
          int bq = (this_t.qualifiers | this_t.elem_qualifiers) & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
          if (bq != 0) {
            out_t.qualifiers |= bq;
            if (out_t.ptr_depth > 0 || out_t.is_slice || out_t.array_dims > 0) {
              out_t.elem_qualifiers |= bq;
            }
          }
          return true;
        }
      }
    }
    int dummy_val;
    if (lookup_constant(e.ident, &dummy_val)) { init_plain_type(out_t, "int"); return true; }
    return false;
  }
  if (e.kind == NodeKind.NK_cast_) { *out_t = e.type; return true; }
  if (e.kind == NodeKind.NK_addr) {
    if (in_compiles_check && !is_lvalue_expr(e.lhs)) return false;
    if (!infer_expr_type(e.lhs, out_t)) return false;
    out_t.ptr_depth = out_t.ptr_depth + 1;
    out_t.elem_qualifiers = out_t.qualifiers | out_t.elem_qualifiers;
    out_t.qualifiers = 0;
    return true;
  }
  if (e.kind == NodeKind.NK_deref || e.kind == NodeKind.NK_index) {
    if (!infer_expr_type(e.lhs, out_t)) return false;
    int head_q = out_t.qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
    int tail_q = out_t.elem_qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
    if (out_t.array_dims > 0) {
      out_t.array_dims = out_t.array_dims - 1;
      for (int i = 0; i < out_t.array_dims; i++) out_t.array_sizes[i] = out_t.array_sizes[i + 1];
    } else if (out_t.is_slice) {
      out_t.is_slice = false;
    } else if (out_t.ptr_depth > 0) {
      out_t.ptr_depth = out_t.ptr_depth - 1;
    } else {
      return false;
    }
    if (out_t.ptr_depth == 0 && !out_t.is_slice && out_t.array_dims == 0) {
      out_t.qualifiers = head_q | tail_q;
      out_t.elem_qualifiers = 0;
    } else {
      out_t.qualifiers = head_q;
      out_t.elem_qualifiers = head_q | tail_q;
    }
    return true;
  }
  if (e.kind == NodeKind.NK_slice) {
    if (!infer_expr_type(e.lhs, out_t)) return false;
    int prop_q = (out_t.qualifiers | out_t.elem_qualifiers) & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
    if (out_t.array_dims > 0) {
      out_t.array_dims = out_t.array_dims - 1;
      for (int i = 0; i < out_t.array_dims; i++) out_t.array_sizes[i] = out_t.array_sizes[i + 1];
    } else if (out_t.ptr_depth > 0 && !out_t.is_slice) {
      out_t.ptr_depth = out_t.ptr_depth - 1;
    } else if (!out_t.is_slice) {
      return false;
    }
    out_t.is_slice = true;
    out_t.qualifiers = 0;
    out_t.elem_qualifiers = prop_q;
    return true;
  }
  if (e.kind == NodeKind.NK_dot) return infer_dot_type(e, out_t);
  if (e.kind == NodeKind.NK_funcall) return infer_call_type(e, out_t);
  if (e.kind == NodeKind.NK_ternary) {
    Type t1;
    Type t2;
    if (!infer_expr_type(e.then, &t1) || !infer_expr_type(e.else_, &t2)) return false;
    return promote_common_type(&t1, &t2, out_t);
  }
  if (e.kind == NodeKind.NK_eq || e.kind == NodeKind.NK_ne || e.kind == NodeKind.NK_lt_op ||
      e.kind == NodeKind.NK_le || e.kind == NodeKind.NK_logical_and || e.kind == NodeKind.NK_logical_or ||
      e.kind == NodeKind.NK_logical_not) {
    init_plain_type(out_t, "bool");
    return true;
  }
  if (e.kind == NodeKind.NK_add || e.kind == NodeKind.NK_sub || e.kind == NodeKind.NK_mul ||
      e.kind == NodeKind.NK_div || e.kind == NodeKind.NK_mod || e.kind == NodeKind.NK_bitwise_and ||
      e.kind == NodeKind.NK_bitwise_or || e.kind == NodeKind.NK_bitwise_xor || e.kind == NodeKind.NK_lshift ||
      e.kind == NodeKind.NK_rshift) {
    Type t1;
    Type t2;
    if (!infer_expr_type(e.lhs, &t1) || !infer_expr_type(e.rhs, &t2)) return false;
    return promote_common_type(&t1, &t2, out_t);
  }
  if (e.lhs) return infer_expr_type(e.lhs, out_t);
  return false;
}

/// Checks a single statement inside a `__traits(compiles, { ... })` block.
bool eval_compiles_block_stmt() {
  if (consume("enum")) {
    if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
      Type et;
      parse_type(&et);
    }
    Token* id = consume_ident();
    if (!id || !consume("=")) return false;
    if (token.kind == TokenKind.TK_identifier && token.next && token.next.text() == ".") {
      char* sname = dup_tok_str(token);
      if (find_struct(sname) == null) return false;
      Node* init_e = expr();
      if (!init_e || init_e.kind != NodeKind.NK_num) return false;
      return consume(";");
    }
    return false;
  }
  if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
    Type vt;
    parse_type(&vt);
    Token* id = consume_ident();
    if (!id) return false;
    register_parse_local(dup_tok_str(id), &vt);
    if (consume("=")) {
      Node* init_e = expr();
      Type rt;
      if (!infer_expr_type(init_e, &rt)) return false;
      check_qualifier_compat(&vt, init_e);
      if (compiles_check_failed) return false;
    }
    return consume(";");
  }
  if (consume("auto")) {
    Token* id = consume_ident();
    if (!id || !consume("=")) return false;
    Type rt;
    if (!infer_expr_type(expr(), &rt)) return false;
    register_parse_local(dup_tok_str(id), &rt);
    return consume(";");
  }
  Node* e = expr();
  if (!e) return false;
  if (e.kind == NodeKind.NK_assign) {
    if (!is_lvalue_expr(e.lhs)) return false;
    Type lt;
    Type rt;
    if (!infer_expr_type(e.lhs, &lt) || !infer_expr_type(e.rhs, &rt)) return false;
    if ((lt.qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT)) != 0) return false;
    if (!types_equal(&lt, &rt) && !(is_numeric_scalar_type(&lt) && is_numeric_scalar_type(&rt))) return false;
  } else {
    Type et;
    if (!infer_expr_type(e, &et)) return false;
  }
  return consume(";");
}

bool in_compiles_check = false;
bool compiles_check_failed = false;

/// Evaluates a speculative `__traits(compiles, ...)` query without aborting on errors.
int eval_traits_compiles() {
  int saved_locals = parse_locals_count;
  bool prev_in = in_compiles_check;
  bool prev_failed = compiles_check_failed;
  in_compiles_check = true;
  compiles_check_failed = false;
  int ok = 1;
  if (consume("{")) {
    while (token && !at_eof() && !consume("}")) {
      if (!eval_compiles_block_stmt() || compiles_check_failed) { ok = 0; break; }
    }
    skip_to_matching_rparen();
  } else if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
    Type t;
    parse_type(&t);
    if (consume(".")) {
      Token* mem = consume_ident();
      if (!mem) ok = 0;
      else if (!tok_eq(mem, "init") && !tok_eq(mem, "sizeof") && !tok_eq(mem, "alignof") &&
               !struct_has_member_name(t.name, mem.str, mem.len)) ok = 0;
    }
    skip_to_matching_rparen();
  } else {
    Type et;
    if (!infer_expr_type(expr(), &et)) ok = 0;
    skip_to_matching_rparen();
  }
  if (compiles_check_failed) ok = 0;
  in_compiles_check = prev_in;
  compiles_check_failed = prev_failed;
  parse_locals_count = saved_locals;
  expect(")");
  return ok;
}

/// Consumes an optional `.length` suffix after a tuple-returning `__traits(...)` call.
Node* parse_traits_length_prop(int count) {
  if (!consume(".")) return new_node_num(0);
  Token* prop = expect_ident();
  if (!tok_eq(prop, "length")) error_at(prop.str, "unsupported __traits property");
  return new_node_num(count);
}

/// Evaluates a single-type predicate `__traits(kind, T)`.
int eval_single_type_trait(Token* kind, Type* t) {
  if (tok_eq(kind, "isIntegral")) return is_d_integral_type(t) ? 1 : 0;
  if (tok_eq(kind, "isFloating")) return is_d_floating_type(t) ? 1 : 0;
  if (tok_eq(kind, "isArithmetic")) return is_numeric_scalar_type(t) ? 1 : 0;
  if (tok_eq(kind, "isUnsigned")) return is_d_unsigned_type(t) ? 1 : 0;
  if (tok_eq(kind, "isScalar")) {
    bool sc = is_numeric_scalar_type(t) || t.ptr_depth > 0 ||
              (t.fn_type_id > 0 && !is_delegate_type(t)) || is_registered_enum(t.name);
    return sc ? 1 : 0;
  }
  if (tok_eq(kind, "isStaticArray")) return (!t.is_slice && t.array_dims > 0) ? 1 : 0;
  if (tok_eq(kind, "isPOD")) return 1;
  if (tok_eq(kind, "isZeroInit")) {
    bool zi = !is_d_floating_type(t) && !name_in_list(t.name, "char wchar dchar");
    return zi ? 1 : 0;
  }
  if (tok_eq(kind, "isDelegate")) return (is_unwrapped_callable(t) && is_delegate_type(t)) ? 1 : 0;
  if (tok_eq(kind, "isFunction")) return (is_unwrapped_callable(t) && !is_delegate_type(t)) ? 1 : 0;
  if (tok_eq(kind, "isCallable")) return is_unwrapped_callable(t) ? 1 : 0;
  if (tok_eq(kind, "isEnum")) return (is_plain_type(t) && is_registered_enum(t.name)) ? 1 : 0;
  if (tok_eq(kind, "isAssociativeArray") || tok_eq(kind, "isAbstractClass") ||
      tok_eq(kind, "isFinalClass") || tok_eq(kind, "isNested")) {
    return 0;
  }
  error_at(kind.str, "unsupported __traits query");
  return 0;
}

/// Parses and evaluates a compile-time `__traits(kind, args...)` expression.
Node* parse_traits_expr() {
  expect("(");
  Token* kind = expect_ident();
  expect(",");

  if (tok_eq(kind, "compiles")) return new_node_num(eval_traits_compiles());
  if (tok_eq(kind, "getLinkage")) {
    char* sname = dup_tok_str(expect_ident());
    expect(")");
    FunctionSymbol* fs = find_fn_symbol_by_name(sname);
    const(char)* link_str = "D";
    if (fs && fs.is_extern_c) link_str = "C";
    Node* snode = new_node(NodeKind.NK_str_literal);
    snode.ident = make_synth_token(TokenKind.TK_str_literal, link_str);
    return snode;
  }
  if (tok_eq(kind, "getAttributes")) {
    char* sname = dup_tok_str(expect_ident());
    expect(")");
    UDAEntry* u = find_uda(sname);
    return parse_traits_length_prop(u ? u.count : 0);
  }
  if (tok_eq(kind, "getFunctionAttributes")) {
    char* sname = dup_tok_str(expect_ident());
    expect(")");
    const(char)*[8] attrs;
    return parse_traits_length_prop(collect_fn_attr_names(sname, &attrs[0], 8));
  }
  if (tok_eq(kind, "allMembers") || tok_eq(kind, "derivedMembers")) {
    Type mt;
    parse_type(&mt);
    expect(")");
    const(char)*[64] mnames;
    return parse_traits_length_prop(collect_struct_member_names(mt.name, &mnames[0], 64));
  }
  if (tok_eq(kind, "getMember")) {
    Node* base = null;
    Type dummy_v;
    if ((is_type_start(token) || is_type_qualifier(token.str, token.len)) && !find_parse_var(token, &dummy_v)) {
      Type st_t;
      parse_type(&st_t);
      base = new_node_num(0);
      base.type = st_t;
    } else {
      base = expr();
    }
    expect(",");
    if (token.kind != TokenKind.TK_str_literal) error_at(token.str, "string literal expected in __traits(getMember, ...)");
    Node* mnode = new_node(NodeKind.NK_dot);
    mnode.lhs = base;
    mnode.ident = token;
    token = token.next;
    expect(")");
    return mnode;
  }
  if (tok_eq(kind, "hasMember")) {
    Type st_t;
    parse_type(&st_t);
    expect(",");
    if (token.kind != TokenKind.TK_str_literal) error_at(token.str, "string literal expected in __traits(hasMember, ...)");
    int res = (is_plain_type(&st_t) && struct_has_member_name(st_t.name, token.str, token.len)) ? 1 : 0;
    token = token.next;
    expect(")");
    return new_node_num(res);
  }
  if (tok_eq(kind, "isSame")) {
    Type a;
    parse_type(&a);
    expect(",");
    Type b;
    parse_type(&b);
    expect(")");
    return new_node_num(types_equal(&a, &b) ? 1 : 0);
  }
  if (tok_eq(kind, "identifier")) {
    Token* sym_tok = expect_ident();
    expect(")");
    Node* snode = new_node(NodeKind.NK_str_literal);
    snode.ident = sym_tok;
    return snode;
  }

  Type t;
  parse_type(&t);
  expect(")");
  return new_node_num(eval_single_type_trait(kind, &t));
}

unittest {
  reset_ast_state();
  user_input = cast(char*) "struct TrPt { int x; int get() { return x; } }";
  token = tokenize(user_input); program();

  user_input = cast(char*) "__traits(isIntegral, int);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(isIntegral, double);"; token = tokenize(user_input);
  assert(stmt().val == 0);
  user_input = cast(char*) "__traits(isFloating, double);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(isUnsigned, uint);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(isUnsigned, int);"; token = tokenize(user_input);
  assert(stmt().val == 0);
  user_input = cast(char*) "__traits(isStaticArray, int[4]);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(isStaticArray, int[]);"; token = tokenize(user_input);
  assert(stmt().val == 0);
  user_input = cast(char*) "__traits(hasMember, TrPt, \"x\");"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(hasMember, TrPt, \"get\");"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(hasMember, TrPt, \"nope\");"; token = tokenize(user_input);
  assert(stmt().val == 0);
  user_input = cast(char*) "__traits(isSame, int*, int*);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(isDelegate, int delegate(int));"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(isFunction, int function(int));"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(isCallable, int delegate());"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(identifier, TrPt);"; token = tokenize(user_input);
  Node* id_node = stmt();
  assert(id_node.kind == NodeKind.NK_str_literal && id_node.ident.len == 4 && strncmp(id_node.ident.str, "TrPt", 4) == 0);
  reset_ast_state();
}

/// Returns true if a `,` occurs at paren-depth 0 before the matching `)`.
bool has_top_level_comma(Token* start) {
  int depth = 0;
  for (Token* c = start; c && c.kind != TokenKind.TK_eof; c = c.next) {
    if (c.len == 1 && c.str[0] == '(') depth++;
    else if (c.len == 1 && c.str[0] == ')') {
      if (depth == 0) return false;
      depth--;
    } else if (depth == 0 && c.len == 1 && c.str[0] == ',') {
      return true;
    }
  }
  return false;
}

/// Binds a pattern identifier token to `target` as a type alias.
void bind_is_pattern_alias(Token* id_tok, Type* target) {
  if (!id_tok) return;
  set_alias(dup_tok_str(id_tok), target);
}

/// Evaluates `is(T == <pattern>, <params>)` patterns (qualifier stripping, pointer, slice, static array).
int eval_is_pattern_match(Type* lhs) {
  int res = 0;
  int qbit = consume_qualifier_bit();
  if (qbit != 0) {
    if (consume("(")) {
      Token* pat = consume_ident();
      expect(")");
      if ((lhs.qualifiers & qbit) != 0) {
        res = 1;
        Type stripped = *lhs;
        stripped.qualifiers = stripped.qualifiers & ~qbit;
        bind_is_pattern_alias(pat, &stripped);
      }
    }
  } else if (token.kind == TokenKind.TK_identifier) {
    Token* pat = consume_ident();
    if (consume("*") && lhs.ptr_depth > 0 && !lhs.is_slice && lhs.array_dims == 0) {
      res = 1;
      Type target = *lhs;
      target.ptr_depth = target.ptr_depth - 1;
      target.qualifiers = 0;
      bind_is_pattern_alias(pat, &target);
    } else if (consume("[")) {
      if (consume("]")) {
        if (lhs.is_slice) {
          res = 1;
          Type elem = *lhs;
          elem.is_slice = false;
          elem.qualifiers = 0;
          bind_is_pattern_alias(pat, &elem);
        }
      } else {
        Token* len_tok = consume_ident();
        consume("]");
        if (!lhs.is_slice && lhs.array_dims > 0) {
          res = 1;
          int outer_len = lhs.array_sizes[0];
          Type elem = *lhs;
          elem.array_dims = elem.array_dims - 1;
          for (int i = 0; i < elem.array_dims; i++) elem.array_sizes[i] = lhs.array_sizes[i + 1];
          elem.qualifiers = 0;
          bind_is_pattern_alias(pat, &elem);
          if (len_tok) set_constant(dup_tok_str(len_tok), outer_len);
        }
      }
    }
  }
  skip_to_matching_rparen();
  return res;
}

/// Evaluates the `==` branch of `is(T [Id] == ...)`.
int eval_is_eq_branch(Type* lhs, Token* bind_id, bool* bound_special) {
  if (consume("return")) {
    FnType* ft = null;
    if (lhs.fn_type_id > 0) ft = get_fn_type(lhs.fn_type_id);
    if (!ft) return 0;
    bind_is_pattern_alias(bind_id, &ft.return_type);
    *bound_special = true;
    return 1;
  }
  if (consume("struct")) {
    StructType* st = null;
    if (is_plain_type(lhs)) st = find_struct(lhs.name);
    return (st && !st.is_union) ? 1 : 0;
  }
  if (consume("union")) {
    StructType* st = null;
    if (is_plain_type(lhs)) st = find_struct(lhs.name);
    return (st && st.is_union) ? 1 : 0;
  }
  if (consume("enum")) {
    EnumInfo* ei = null;
    if (is_plain_type(lhs)) ei = find_enum(lhs.name);
    if (!ei) return 0;
    if (bind_id) { bind_is_pattern_alias(bind_id, &ei.base_type); *bound_special = true; }
    return 1;
  }
  if (consume("delegate")) {
    if (!is_unwrapped_callable(lhs) || !is_delegate_type(lhs)) return 0;
    if (bind_id) {
      FnType* dft = get_fn_type(lhs.fn_type_id);
      if (dft) {
        FnType fn_copy = *dft;
        fn_copy.is_delegate = false;
        Type fn_t;
        init_plain_type(&fn_t, "__fnptr");
        fn_t.fn_type_id = register_fn_type(&fn_copy);
        bind_is_pattern_alias(bind_id, &fn_t);
        *bound_special = true;
      }
    }
    return 1;
  }
  if (consume("function")) {
    if (!is_unwrapped_callable(lhs) || is_delegate_type(lhs)) return 0;
    if (bind_id) {
      FnType* ft = get_fn_type(lhs.fn_type_id);
      if (ft) { register_type_seq(dup_tok_str(bind_id), &ft.param_types[0], ft.num_params); *bound_special = true; }
    }
    return 1;
  }
  if (has_top_level_comma(token)) return eval_is_pattern_match(lhs);
  if (is_type_qualifier(token.str, token.len) && token.next && token.next.len == 1 && token.next.str[0] == ')') {
    int qbit = consume_qualifier_bit();
    return (lhs.qualifiers & qbit) != 0 ? 1 : 0;
  }
  if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
    Type rhs;
    parse_type(&rhs);
    return types_equal(lhs, &rhs) ? 1 : 0;
  }
  skip_to_matching_rparen();
  return 0;
}

/// Parses and evaluates a compile-time `is(...)` type expression.
Node* parse_is_expr() {
  expect("(");
  if (!is_type_start(token) && !is_type_qualifier(token.str, token.len)) {
    skip_to_matching_rparen();
    expect(")");
    return new_node_num(0);
  }
  Type lhs;
  parse_type(&lhs);

  Token* bind_id = null;
  if (token.kind == TokenKind.TK_identifier && !is_token(")") && !is_token("==") && !is_token(":")) {
    bind_id = consume_ident();
  }
  if (consume(")")) {
    bind_is_pattern_alias(bind_id, &lhs);
    return new_node_num(1);
  }

  int res = 0;
  bool bound_special = false;
  if (consume("==")) {
    res = eval_is_eq_branch(&lhs, bind_id, &bound_special);
  } else if (consume(":")) {
    if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
      Type rhs;
      parse_type(&rhs);
      if (types_equal(&lhs, &rhs) || (is_numeric_scalar_type(&lhs) && is_numeric_scalar_type(&rhs))) res = 1;
    } else {
      skip_to_matching_rparen();
    }
  } else {
    skip_to_matching_rparen();
  }
  if (res == 1 && bind_id && !bound_special) bind_is_pattern_alias(bind_id, &lhs);
  expect(")");
  return new_node_num(res);
}

unittest {
  reset_ast_state();
  user_input = cast(char*) "is(int);"; token = tokenize(user_input);
  Node* n1 = stmt(); assert(n1.kind == NodeKind.NK_num && n1.val == 1);
  user_input = cast(char*) "is(NoSuchType);"; token = tokenize(user_input);
  Node* n2 = stmt(); assert(n2.kind == NodeKind.NK_num && n2.val == 0);
  user_input = cast(char*) "is(int == int);"; token = tokenize(user_input);
  Node* n3 = stmt(); assert(n3.kind == NodeKind.NK_num && n3.val == 1);
  user_input = cast(char*) "is(int == double);"; token = tokenize(user_input);
  Node* n4 = stmt(); assert(n4.kind == NodeKind.NK_num && n4.val == 0);
  user_input = cast(char*) "is(int* == int*);"; token = tokenize(user_input);
  Node* n5 = stmt(); assert(n5.kind == NodeKind.NK_num && n5.val == 1);
  user_input = cast(char*) "struct IsSt { int x; } union IsUn { int a; float b; }";
  token = tokenize(user_input); program();
  user_input = cast(char*) "is(IsSt == struct);"; token = tokenize(user_input);
  Node* n6 = stmt(); assert(n6.kind == NodeKind.NK_num && n6.val == 1);
  user_input = cast(char*) "is(IsUn == union);"; token = tokenize(user_input);
  Node* n7 = stmt(); assert(n7.kind == NodeKind.NK_num && n7.val == 1);
  user_input = cast(char*) "is(int == struct);"; token = tokenize(user_input);
  Node* n8 = stmt(); assert(n8.kind == NodeKind.NK_num && n8.val == 0);

  // Extended traits, typeof, enum base, UDAs, and compiles checks
  user_input = cast(char*) "enum UEnum : ubyte { A = 1, B = 2 } @(\"tag1\") struct USt { int v; int get() { return v; } } extern(C) int uc_fn(int a) nothrow @nogc { return a; } int ud_fn(int a) pure nothrow { return a; }";
  token = tokenize(user_input); program();

  user_input = cast(char*) "is(UEnum B == enum);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  assert(find_alias("B") != null && strcmp(find_alias("B").target_type.name, "ubyte") == 0);

  user_input = cast(char*) "is(int[5] == E[N], E, size_t N);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  assert(find_alias("E") != null && strcmp(find_alias("E").target_type.name, "int") == 0);
  int nval = 0;
  Token ntok; ntok.str = cast(char*) "N"; ntok.len = 1;
  assert(lookup_constant(&ntok, &nval) && nval == 5);

  user_input = cast(char*) "is(typeof(1 + 2.5) == double);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "is(typeof(USt.init.v) == int);"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(allMembers, USt).length;"; token = tokenize(user_input);
  assert(stmt().val == 2);
  user_input = cast(char*) "__traits(allMembers, UEnum).length;"; token = tokenize(user_input);
  assert(stmt().val == 2);
  user_input = cast(char*) "__traits(getAttributes, USt).length;"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(getFunctionAttributes, ud_fn).length;"; token = tokenize(user_input);
  assert(stmt().val == 2);
  user_input = cast(char*) "__traits(compiles, { int a; int b; a = b; });"; token = tokenize(user_input);
  assert(stmt().val == 1);
  user_input = cast(char*) "__traits(compiles, { const int a; int b; a = b; });"; token = tokenize(user_input);
  assert(stmt().val == 0);
  reset_ast_state();
}

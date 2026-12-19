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
    if (strncmp(uname, &prefix[0], plen) == 0) {
      const(char)* mname = uname + plen;
      if (strcmp(mname, "__ctor") == 0 || strcmp(mname, "__dtor") == 0) continue;
      bool dup = false;
      for (int j = 0; j < count; j++) {
        if (strcmp(out_names[j], mname) == 0) { dup = true; break; }
      }
      if (!dup) out_names[count++] = mname;
    }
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
  return count;
}


/// Returns true if two `Type` descriptors represent the exact same type.
bool types_equal(Type* a, Type* b) {
  if (!a || !b || !a.name || !b.name) return false;
  if (strcmp(a.name, b.name) != 0) return false;
  if (a.ptr_depth != b.ptr_depth) return false;
  if (a.is_slice != b.is_slice) return false;
  if (a.array_dims != b.array_dims) return false;
  if (a.fn_type_id != b.fn_type_id) return false;
  if (a.qualifiers != b.qualifiers) return false;
  for (int i = 0; i < a.array_dims; i++) {
    if (a.array_sizes[i] != b.array_sizes[i]) return false;
  }
  return true;
}

/// Returns true if `t` is a built-in scalar numeric type (for `is(T : U)` checks).
bool is_numeric_scalar_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0 || t.is_slice || t.array_dims > 0 || t.fn_type_id > 0) return false;
  return strcmp(t.name, "bool") == 0 || strcmp(t.name, "byte") == 0 || strcmp(t.name, "ubyte") == 0 ||
         strcmp(t.name, "char") == 0 || strcmp(t.name, "short") == 0 || strcmp(t.name, "ushort") == 0 ||
         strcmp(t.name, "wchar") == 0 || strcmp(t.name, "int") == 0 || strcmp(t.name, "uint") == 0 ||
         strcmp(t.name, "dchar") == 0 || strcmp(t.name, "long") == 0 || strcmp(t.name, "ulong") == 0 ||
         strcmp(t.name, "size_t") == 0 || strcmp(t.name, "ptrdiff_t") == 0 ||
         strcmp(t.name, "float") == 0 || strcmp(t.name, "double") == 0;
}

/// Returns true if `t` is a D integral type (matching `__traits(isIntegral, T)`).
bool is_d_integral_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0 || t.is_slice || t.array_dims > 0 || t.fn_type_id > 0) return false;
  return strcmp(t.name, "bool") == 0 || strcmp(t.name, "byte") == 0 || strcmp(t.name, "ubyte") == 0 ||
         strcmp(t.name, "char") == 0 || strcmp(t.name, "short") == 0 || strcmp(t.name, "ushort") == 0 ||
         strcmp(t.name, "wchar") == 0 || strcmp(t.name, "int") == 0 || strcmp(t.name, "uint") == 0 ||
         strcmp(t.name, "dchar") == 0 || strcmp(t.name, "long") == 0 || strcmp(t.name, "ulong") == 0 ||
         strcmp(t.name, "size_t") == 0 || strcmp(t.name, "ptrdiff_t") == 0;
}

/// Returns true if `t` is a D floating-point type (matching `__traits(isFloating, T)`).
bool is_d_floating_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0 || t.is_slice || t.array_dims > 0 || t.fn_type_id > 0) return false;
  return strcmp(t.name, "float") == 0 || strcmp(t.name, "double") == 0;
}

/// Returns true if `t` is a D unsigned integral/character type (matching `__traits(isUnsigned, T)`).
bool is_d_unsigned_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0 || t.is_slice || t.array_dims > 0 || t.fn_type_id > 0) return false;
  return strcmp(t.name, "bool") == 0 || strcmp(t.name, "ubyte") == 0 || strcmp(t.name, "ushort") == 0 ||
         strcmp(t.name, "uint") == 0 || strcmp(t.name, "ulong") == 0 || strcmp(t.name, "size_t") == 0 ||
         strcmp(t.name, "char") == 0 || strcmp(t.name, "wchar") == 0 || strcmp(t.name, "dchar") == 0;
}

/// Returns true if `struct_name` has a field or member function named `mem_tok`.
bool struct_has_member_name(const(char)* struct_name, const(char)* mem_str, int mem_len) {
  StructType* st = find_struct(struct_name);
  if (!st) return false;
  Token mt;
  mt.str = cast(char*) mem_str;
  mt.len = mem_len;
  if (find_member(st, &mt) != null) return true;
  char[256] buf;
  snprintf(&buf[0], 256, "_D_struct_%s_%.*s", struct_name, mem_len, mem_str);
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, &buf[0]) == 0) return true;
  }
  return false;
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
  for (int i = 0; i < 5; i++) t.array_sizes[i] = 0;
}

/// Returns numeric promotion rank (higher wins in `CommonType` / binary ops).
int numeric_promo_rank(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0 || t.is_slice || t.array_dims > 0 || t.fn_type_id > 0) return -1;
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
  if (types_equal(a, b)) {
    *out_t = *a;
    return true;
  }
  int ra = numeric_promo_rank(a);
  int rb = numeric_promo_rank(b);
  if (ra >= 0 && rb >= 0) {
    if (ra == 0 && rb == 0) {
      init_plain_type(out_t, "int");
      return true;
    }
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
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, &buf[0]) == 0) {
      *out_t = registered_functions[i].return_type;
      return true;
    }
  }
  return false;
}

/// Infers the static `Type` of an AST expression node (used by `typeof(...)` and `__traits`).
bool infer_expr_type(Node* e, Type* out_t) {
  if (!e || !out_t) return false;
  if (e.kind == NodeKind.NK_num) {
    if (e.type.name != null) {
      *out_t = e.type;
      return true;
    }
    init_plain_type(out_t, "int");
    return true;
  }
  if (e.kind == NodeKind.NK_float_num) {
    init_plain_type(out_t, "double");
    return true;
  }
  if (e.kind == NodeKind.NK_str_literal) {
    init_plain_type(out_t, "char");
    out_t.ptr_depth = 1;
    out_t.qualifiers = QUAL_CONST;
    return true;
  }
  if (e.kind == NodeKind.NK_lvar) {
    if (find_parse_var(e.ident, out_t)) return true;
    int dummy_val;
    if (lookup_constant(e.ident, &dummy_val)) {
      init_plain_type(out_t, "int");
      return true;
    }
    return false;
  }
  if (e.kind == NodeKind.NK_cast_) {
    *out_t = e.type;
    return true;
  }
  if (e.kind == NodeKind.NK_addr) {
    if (!infer_expr_type(e.lhs, out_t)) return false;
    out_t.ptr_depth = out_t.ptr_depth + 1;
    out_t.qualifiers = 0;
    return true;
  }
  if (e.kind == NodeKind.NK_deref || e.kind == NodeKind.NK_index) {
    if (!infer_expr_type(e.lhs, out_t)) return false;
    if (out_t.ptr_depth > 0) out_t.ptr_depth = out_t.ptr_depth - 1;
    else if (out_t.is_slice) out_t.is_slice = false;
    else if (out_t.array_dims > 0) {
      out_t.array_dims = out_t.array_dims - 1;
      for (int i = 0; i < out_t.array_dims; i++) out_t.array_sizes[i] = out_t.array_sizes[i + 1];
    }
    out_t.qualifiers = 0;
    return true;
  }
  if (e.kind == NodeKind.NK_dot) {
    Type base;
    if (!infer_expr_type(e.lhs, &base)) return false;
    if (e.ident && e.ident.len == 6 && strncmp(e.ident.str, "length", 6) == 0 && (base.is_slice || base.array_dims > 0)) {
      init_plain_type(out_t, "size_t");
      return true;
    }
    if (e.ident && e.ident.len == 3 && strncmp(e.ident.str, "ptr", 3) == 0 && (base.is_slice || base.array_dims > 0)) {
      *out_t = base;
      out_t.is_slice = false;
      out_t.array_dims = 0;
      out_t.ptr_depth = out_t.ptr_depth + 1;
      return true;
    }
    StructType* st = find_struct(base.name);
    if (st) {
      Member* m = find_member(st, e.ident);
      if (m) {
        *out_t = m.type;
        return true;
      }
      if (find_method_return_type(base.name, e.ident, out_t)) {
        if (e.lhs.kind == NodeKind.NK_num && e.lhs.type.name != null) {
          init_plain_type(out_t, "__fnptr");
          out_t.fn_type_id = 1;
        }
        return true;
      }
    }
    return false;
  }
  if (e.kind == NodeKind.NK_funcall) {
    if (e.type.name != null) {
      *out_t = e.type;
      return true;
    }
    if (e.lhs && e.lhs.kind == NodeKind.NK_dot) {
      Type base;
      if (infer_expr_type(e.lhs.lhs, &base) && find_method_return_type(base.name, e.lhs.ident, out_t)) {
        return true;
      }
    }
    if (e.ident) {
      char[256] fn_buf;
      int flen = e.ident.len < 255 ? e.ident.len : 255;
      memcpy(&fn_buf[0], e.ident.str, flen);
      fn_buf[flen] = '\0';
      for (int i = 0; i < registered_functions_count; i++) {
        if (strcmp(registered_functions[i].unmangled_name, &fn_buf[0]) == 0 ||
            strcmp(registered_functions[i].name, &fn_buf[0]) == 0) {
          *out_t = registered_functions[i].return_type;
          return true;
        }
      }
    }
    return false;
  }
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

/// Evaluates a speculative `__traits(compiles, ...)` query without aborting on errors.
int eval_traits_compiles() {
  int saved_locals = parse_locals_count;
  int ok = 1;
  if (consume("{")) {
    while (token && !at_eof() && !consume("}")) {
      if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
        Type vt;
        parse_type(&vt);
        Token* id = consume_ident();
        if (!id) { ok = 0; break; }
        char* vname = cast(char*) calloc(1, id.len + 1);
        memcpy(vname, id.str, id.len);
        register_parse_local(vname, &vt);
        if (consume("=")) {
          Node* rhs = expr();
          Type rt;
          if (!infer_expr_type(rhs, &rt)) { ok = 0; break; }
        }
        if (!consume(";")) { ok = 0; break; }
      } else if (consume("auto")) {
        Token* id = consume_ident();
        if (!id || !consume("=")) { ok = 0; break; }
        Node* rhs = expr();
        Type rt;
        if (!infer_expr_type(rhs, &rt)) { ok = 0; break; }
        char* vname = cast(char*) calloc(1, id.len + 1);
        memcpy(vname, id.str, id.len);
        register_parse_local(vname, &rt);
        if (!consume(";")) { ok = 0; break; }
      } else {
        Node* e = expr();
        if (!e) { ok = 0; break; }
        if (e.kind == NodeKind.NK_assign) {
          Type lt;
          Type rt;
          if (!infer_expr_type(e.lhs, &lt) || !infer_expr_type(e.rhs, &rt)) { ok = 0; break; }
          if ((lt.qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT)) != 0) { ok = 0; break; }
          if (!types_equal(&lt, &rt) && !(is_numeric_scalar_type(&lt) && is_numeric_scalar_type(&rt))) { ok = 0; break; }
        } else {
          Type et;
          if (!infer_expr_type(e, &et)) { ok = 0; break; }
        }
        if (!consume(";")) { ok = 0; break; }
      }
    }
    int depth = 0;
    while (token && !at_eof()) {
      if (token.len == 1 && token.str[0] == '(') depth++;
      else if (token.len == 1 && token.str[0] == ')') {
        if (depth == 0) break;
        depth--;
      }
      token = token.next;
    }
  } else if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
    Type t;
    parse_type(&t);
    if (is_token(".")) {
      consume(".");
      Token* mem = consume_ident();
      if (!mem) ok = 0;
      else if (mem.len == 4 && strncmp(mem.str, "init", 4) == 0) ok = 1;
      else if (mem.len == 6 && strncmp(mem.str, "sizeof", 6) == 0) ok = 1;
      else if (mem.len == 7 && strncmp(mem.str, "alignof", 7) == 0) ok = 1;
      else if (!struct_has_member_name(t.name, mem.str, mem.len)) ok = 0;
    }
    while (token && !at_eof() && !is_token(")")) token = token.next;
  } else {
    Node* e = expr();
    Type et;
    if (!e || !infer_expr_type(e, &et)) ok = 0;
    while (token && !at_eof() && !is_token(")")) token = token.next;
  }
  parse_locals_count = saved_locals;
  expect(")");
  return ok;
}

/// Parses and evaluates a compile-time `__traits(kind, args...)` expression.
Node* parse_traits_expr() {
  expect("(");
  Token* kind = expect_ident();
  expect(",");
  int res = 0;

  if (kind.len == 10 && strncmp(kind.str, "getLinkage", 10) == 0) {
    Token* sym_tok = expect_ident();
    expect(")");
    char* sname = cast(char*) calloc(1, sym_tok.len + 1);
    memcpy(sname, sym_tok.str, sym_tok.len);
    FunctionSymbol* fs = find_fn_symbol_by_name(sname);
    const(char)* link_str = "D";
    if (fs && fs.is_extern_c) link_str = "C";
    Node* snode = new_node(NodeKind.NK_str_literal);
    snode.ident = make_synth_token(TokenKind.TK_str_literal, link_str);
    return snode;
  }

  if (kind.len == 13 && strncmp(kind.str, "getAttributes", 13) == 0) {
    Token* sym_tok = expect_ident();
    expect(")");
    char* sname = cast(char*) calloc(1, sym_tok.len + 1);
    memcpy(sname, sym_tok.str, sym_tok.len);
    if (consume(".")) {
      Token* prop = expect_ident();
      if (prop.len == 6 && strncmp(prop.str, "length", 6) == 0) {
        UDAEntry* u = find_uda(sname);
        return new_node_num(u ? u.count : 0);
      }
      error_at(prop.str, "unsupported getAttributes property");
    }
    return new_node_num(0);
  }

  if (kind.len == 21 && strncmp(kind.str, "getFunctionAttributes", 21) == 0) {
    Token* sym_tok = expect_ident();
    expect(")");
    char* sname = cast(char*) calloc(1, sym_tok.len + 1);
    memcpy(sname, sym_tok.str, sym_tok.len);
    if (consume(".")) {
      Token* prop = expect_ident();
      if (prop.len == 6 && strncmp(prop.str, "length", 6) == 0) {
        const(char)*[8] attrs;
        return new_node_num(collect_fn_attr_names(sname, &attrs[0], 8));
      }
      error_at(prop.str, "unsupported getFunctionAttributes property");
    }
    return new_node_num(0);
  }

  if ((kind.len == 10 && strncmp(kind.str, "allMembers", 10) == 0) ||
      (kind.len == 14 && strncmp(kind.str, "derivedMembers", 14) == 0)) {
    Type mt;
    parse_type(&mt);
    expect(")");
    if (consume(".")) {
      Token* prop = expect_ident();
      if (prop.len == 6 && strncmp(prop.str, "length", 6) == 0) {
        const(char)*[64] mnames;
        return new_node_num(collect_struct_member_names(mt.name, &mnames[0], 64));
      }
      error_at(prop.str, "unsupported allMembers property");
    }
    return new_node_num(0);
  }

  if (kind.len == 8 && strncmp(kind.str, "compiles", 8) == 0) {
    return new_node_num(eval_traits_compiles());
  }

  if (kind.len == 9 && strncmp(kind.str, "getMember", 9) == 0) {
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
    if (token.kind != TokenKind.TK_str_literal) {
      error_at(token.str, "string literal expected in __traits(getMember, ...)");
    }
    Token* mem_tok = token;
    token = token.next;
    expect(")");
    Node* mnode = new_node(NodeKind.NK_dot);
    mnode.lhs = base;
    mnode.ident = mem_tok;
    return mnode;
  }

  if (kind.len == 9 && strncmp(kind.str, "hasMember", 9) == 0) {
    Type st_t;
    parse_type(&st_t);
    expect(",");
    if (token.kind == TokenKind.TK_str_literal) {
      if (st_t.ptr_depth == 0 && !st_t.is_slice && st_t.array_dims == 0 &&
          struct_has_member_name(st_t.name, token.str, token.len)) {
        res = 1;
      }
      token = token.next;
    } else {
      error_at(token.str, "string literal expected in __traits(hasMember, ...)");
    }
    expect(")");
    return new_node_num(res);
  }

  if (kind.len == 6 && strncmp(kind.str, "isSame", 6) == 0) {
    Type a;
    parse_type(&a);
    expect(",");
    Type b;
    parse_type(&b);
    if (types_equal(&a, &b)) res = 1;
    expect(")");
    return new_node_num(res);
  }

  if (kind.len == 10 && strncmp(kind.str, "identifier", 10) == 0) {
    Token* sym_tok = consume_ident();
    if (!sym_tok) error_at(token.str, "identifier expected in __traits(identifier, ...)");
    expect(")");
    Node* snode = new_node(NodeKind.NK_str_literal);
    snode.ident = sym_tok;
    return snode;
  }

  Type t;
  parse_type(&t);
  expect(")");

  if (kind.len == 10 && strncmp(kind.str, "isIntegral", 10) == 0) {
    if (is_d_integral_type(&t)) res = 1;
  } else if (kind.len == 10 && strncmp(kind.str, "isFloating", 10) == 0) {
    if (is_d_floating_type(&t)) res = 1;
  } else if (kind.len == 12 && strncmp(kind.str, "isArithmetic", 12) == 0) {
    if (is_d_integral_type(&t) || is_d_floating_type(&t)) res = 1;
  } else if (kind.len == 10 && strncmp(kind.str, "isUnsigned", 10) == 0) {
    if (is_d_unsigned_type(&t)) res = 1;
  } else if (kind.len == 8 && strncmp(kind.str, "isScalar", 8) == 0) {
    if (is_d_integral_type(&t) || is_d_floating_type(&t) || t.ptr_depth > 0 ||
        (t.fn_type_id > 0 && !is_delegate_type(&t)) || is_registered_enum(t.name)) res = 1;
  } else if (kind.len == 13 && strncmp(kind.str, "isStaticArray", 13) == 0) {
    if (!t.is_slice && t.array_dims > 0) res = 1;
  } else if (kind.len == 5 && strncmp(kind.str, "isPOD", 5) == 0) {
    res = 1;
  } else if (kind.len == 10 && strncmp(kind.str, "isZeroInit", 10) == 0) {
    if (!is_d_floating_type(&t) && strcmp(t.name, "char") != 0 &&
        strcmp(t.name, "wchar") != 0 && strcmp(t.name, "dchar") != 0) res = 1;
  } else if (kind.len == 10 && strncmp(kind.str, "isDelegate", 10) == 0) {
    if (is_delegate_type(&t) && t.ptr_depth == 0 && !t.is_slice && t.array_dims == 0) res = 1;
  } else if (kind.len == 10 && strncmp(kind.str, "isFunction", 10) == 0) {
    if (t.fn_type_id > 0 && !is_delegate_type(&t) && t.ptr_depth == 0 && !t.is_slice && t.array_dims == 0) res = 1;
  } else if (kind.len == 10 && strncmp(kind.str, "isCallable", 10) == 0) {
    if (t.fn_type_id > 0 && t.ptr_depth == 0 && !t.is_slice && t.array_dims == 0) res = 1;
  } else if (kind.len == 6 && strncmp(kind.str, "isEnum", 6) == 0) {
    if (t.ptr_depth == 0 && !t.is_slice && t.array_dims == 0 && t.fn_type_id == 0 && is_registered_enum(t.name)) res = 1;
  } else if ((kind.len == 18 && strncmp(kind.str, "isAssociativeArray", 18) == 0) ||
             (kind.len == 15 && strncmp(kind.str, "isAbstractClass", 15) == 0) ||
             (kind.len == 12 && strncmp(kind.str, "isFinalClass", 12) == 0) ||
             (kind.len == 8 && strncmp(kind.str, "isNested", 8) == 0)) {
    res = 0;
  } else {
    error_at(kind.str, "unsupported __traits query");
  }
  return new_node_num(res);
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
  char* name = cast(char*) calloc(1, id_tok.len + 1);
  memcpy(name, id_tok.str, id_tok.len);
  set_alias(name, target);
}

/// Evaluates `is(T == <pattern>, <params>)` patterns (qualifier stripping, pointer, slice, static array).
int eval_is_pattern_match(Type* lhs) {
  int res = 0;
  int qbit = 0;
  if (consume("const")) qbit = QUAL_CONST;
  else if (consume("immutable")) qbit = QUAL_IMMUTABLE;
  else if (consume("shared")) qbit = QUAL_SHARED;
  else if (consume("inout")) qbit = QUAL_INOUT;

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
    if (consume("*")) {
      if (lhs.ptr_depth > 0 && !lhs.is_slice && lhs.array_dims == 0) {
        res = 1;
        Type target = *lhs;
        target.ptr_depth = target.ptr_depth - 1;
        target.qualifiers = 0;
        bind_is_pattern_alias(pat, &target);
      }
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
          for (int i = 0; i < elem.array_dims; i++) {
            elem.array_sizes[i] = lhs.array_sizes[i + 1];
          }
          elem.qualifiers = 0;
          bind_is_pattern_alias(pat, &elem);
          if (len_tok) {
            char* lname = cast(char*) calloc(1, len_tok.len + 1);
            memcpy(lname, len_tok.str, len_tok.len);
            set_constant(lname, outer_len);
          }
        }
      }
    }
  }
  int depth = 0;
  while (token && !at_eof()) {
    if (token.len == 1 && token.str[0] == '(') depth++;
    else if (token.len == 1 && token.str[0] == ')') {
      if (depth == 0) break;
      depth--;
    }
    token = token.next;
  }
  return res;
}

/// Parses and evaluates a compile-time `is(...)` type expression (`is(T)`, `is(T == U)`, `is(T : U)`, `is(T == struct/union/enum/function/delegate/const/...)`, and pattern bindings).
Node* parse_is_expr() {
  expect("(");
  if (!is_type_start(token) && !is_type_qualifier(token.str, token.len)) {
    token = skip_balanced_tokens(token, '(', ')');
    while (token && !at_eof() && !consume(")")) token = token.next;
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
    if (consume("return")) {
      if (lhs.fn_type_id > 0) {
        FnType* ft = get_fn_type(lhs.fn_type_id);
        if (ft) {
          res = 1;
          bind_is_pattern_alias(bind_id, &ft.return_type);
          bound_special = true;
        }
      }
    } else if (consume("struct")) {
      StructType* st = null;
      if (lhs.ptr_depth == 0 && !lhs.is_slice && lhs.array_dims == 0 && lhs.fn_type_id == 0) st = find_struct(lhs.name);
      if (st && !st.is_union) res = 1;
    } else if (consume("union")) {
      StructType* st = null;
      if (lhs.ptr_depth == 0 && !lhs.is_slice && lhs.array_dims == 0 && lhs.fn_type_id == 0) st = find_struct(lhs.name);
      if (st && st.is_union) res = 1;
    } else if (consume("enum")) {
      if (lhs.ptr_depth == 0 && !lhs.is_slice && lhs.array_dims == 0 && lhs.fn_type_id == 0) {
        EnumInfo* ei = find_enum(lhs.name);
        if (ei) {
          res = 1;
          if (bind_id) {
            bind_is_pattern_alias(bind_id, &ei.base_type);
            bound_special = true;
          }
        }
      }
    } else if (consume("delegate")) {
      if (is_delegate_type(&lhs) && lhs.ptr_depth == 0 && !lhs.is_slice && lhs.array_dims == 0) {
        res = 1;
        if (bind_id) {
          FnType* dft = get_fn_type(lhs.fn_type_id);
          if (dft) {
            FnType fn_copy = *dft;
            fn_copy.is_delegate = false;
            int fn_id = register_fn_type(&fn_copy);
            Type fn_t;
            init_plain_type(&fn_t, "__fnptr");
            fn_t.fn_type_id = fn_id;
            bind_is_pattern_alias(bind_id, &fn_t);
            bound_special = true;
          }
        }
      }
    } else if (consume("function")) {
      if (lhs.fn_type_id > 0 && !is_delegate_type(&lhs) && lhs.ptr_depth == 0 && !lhs.is_slice && lhs.array_dims == 0) {
        res = 1;
        if (bind_id) {
          FnType* ft = get_fn_type(lhs.fn_type_id);
          if (ft) {
            char* bname = cast(char*) calloc(1, bind_id.len + 1);
            memcpy(bname, bind_id.str, bind_id.len);
            register_type_seq(bname, &ft.param_types[0], ft.num_params);
            bound_special = true;
          }
        }
      }
    } else if (has_top_level_comma(token)) {
      res = eval_is_pattern_match(&lhs);
    } else if (is_token("const") && token.next && token.next.len == 1 && token.next.str[0] == ')') {
      consume("const");
      if ((lhs.qualifiers & QUAL_CONST) != 0) res = 1;
    } else if (is_token("immutable") && token.next && token.next.len == 1 && token.next.str[0] == ')') {
      consume("immutable");
      if ((lhs.qualifiers & QUAL_IMMUTABLE) != 0) res = 1;
    } else if (is_token("shared") && token.next && token.next.len == 1 && token.next.str[0] == ')') {
      consume("shared");
      if ((lhs.qualifiers & QUAL_SHARED) != 0) res = 1;
    } else if (is_token("inout") && token.next && token.next.len == 1 && token.next.str[0] == ')') {
      consume("inout");
      if ((lhs.qualifiers & QUAL_INOUT) != 0) res = 1;
    } else if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
      Type rhs;
      parse_type(&rhs);
      if (types_equal(&lhs, &rhs)) res = 1;
    } else {
      while (token && !at_eof() && !is_token(")")) token = token.next;
    }
  } else if (consume(":")) {
    if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
      Type rhs;
      parse_type(&rhs);
      if (types_equal(&lhs, &rhs) || (is_numeric_scalar_type(&lhs) && is_numeric_scalar_type(&rhs))) {
        res = 1;
      }
    } else {
      while (token && !at_eof() && !is_token(")")) token = token.next;
    }
  } else {
    while (token && !at_eof() && !is_token(")")) token = token.next;
  }
  if (res == 1 && bind_id && !bound_special) {
    bind_is_pattern_alias(bind_id, &lhs);
  }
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

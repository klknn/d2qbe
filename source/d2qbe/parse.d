/**
 * Recursive-descent parser for the d2qbe `-betterC` D subset.
 * Parses declarations, types, expressions, statements, templates, and
 * compile-time conditionals (`version`, `debug`, `static if`, `static foreach`)
 * into AST nodes stored in `code[]`.
 */
module d2qbe.parse;

import d2qbe.ast;
import d2qbe.parse_traits;
import d2qbe.parse_op;
import d2qbe.parse_template;
import d2qbe.ctfe;
import d2qbe.tokenize;
import d2qbe.c_declarations;
import d2qbe.config;


const(char)*[MAX_SYM_UDAS] pending_udas;
int pending_uda_count = 0;
bool pending_fn_nothrow = false;
bool pending_fn_pure = false;
bool pending_fn_nogc = false;
bool pending_fn_ctfe_only = false;

/// Attaches any pending UDAs to `sym_name` and clears the pending buffer.
void flush_pending_udas(const(char)* sym_name) {
  for (int i = 0; i < pending_uda_count; i++) {
    register_uda(sym_name, pending_udas[i]);
  }
  pending_uda_count = 0;
}

/// Returns true if `tok` is a built-in `@` function attribute rather than a UDA.
bool is_builtin_at_attr(Token* tok) {
  if (!tok) return false;
  return (tok.len == 4 && strncmp(tok.str, "nogc", 4) == 0) ||
         (tok.len == 4 && strncmp(tok.str, "safe", 4) == 0) ||
         (tok.len == 7 && strncmp(tok.str, "trusted", 7) == 0) ||
         (tok.len == 6 && strncmp(tok.str, "system", 6) == 0) ||
         (tok.len == 8 && strncmp(tok.str, "property", 8) == 0) ||
         (tok.len == 6 && strncmp(tok.str, "__ctfe", 6) == 0);
}

/// Consumes leading `@("...")` or `@Ident` UDAs into `pending_udas`.
void consume_leading_udas() {
  while (is_token("@")) {
    Token* nxt = token.next;
    if (!nxt) break;
    if (nxt.len == 1 && nxt.str[0] == '(') {
      expect("@");
      expect("(");
      while (!consume(")")) {
        if (token.kind == TokenKind.TK_str_literal || token.kind == TokenKind.TK_identifier) {
          char* astr = cast(char*) calloc(1, token.len + 1);
          memcpy(astr, token.str, token.len);
          if (pending_uda_count < MAX_SYM_UDAS) pending_udas[pending_uda_count++] = astr;
          token = token.next;
        } else {
          token = token.next;
        }
        consume(",");
      }
    } else if (nxt.kind == TokenKind.TK_identifier && !is_builtin_at_attr(nxt)) {
      expect("@");
      Token* id = consume_ident();
      char* astr = cast(char*) calloc(1, id.len + 1);
      memcpy(astr, id.str, id.len);
      if (pending_uda_count < MAX_SYM_UDAS) pending_udas[pending_uda_count++] = astr;
    } else {
      break;
    }
  }
}

void parse_alias() {
  expect("alias");
  Token* alias_tok = consume_ident();
  if (!alias_tok) {
    error_at(token.str, "alias name expected");
  }
  char* alias_name = cast(char*) calloc(1, alias_tok.len + 1);
  memcpy(alias_name, alias_tok.str, alias_tok.len);

  if (is_token("(")) {
    assert(registered_templates_count < MAX_TEMPLATES, "registered_templates overflow");
    TemplateSymbol* tmpl = &registered_templates[registered_templates_count];
    tmpl.name = alias_name;
    parse_template_params(tmpl);
    parse_template_constraint(tmpl);
    expect("=");
    Token* astart = token;
    int pnest = 0;
    while (token && token.kind != TokenKind.TK_eof) {
      if (token.len == 1 && token.str[0] == '(') pnest++;
      else if (token.len == 1 && token.str[0] == ')') pnest--;
      else if (pnest == 0 && token.len == 1 && token.str[0] == ';') break;
      token = token.next;
    }
    Token* aend = token;
    expect(";");
    Token* kw_tok = make_synth_token(TokenKind.TK_reserved, "alias");
    Token* nm_tok = make_synth_token(TokenKind.TK_identifier, alias_name);
    Token* eq_tok = make_synth_token(TokenKind.TK_reserved, "=");
    Token* semi_tok = make_synth_token(TokenKind.TK_reserved, ";");
    Token* rhs_tail = null;
    Token* rhs_head = clone_token_range(astart, aend, &rhs_tail);
    kw_tok.next = nm_tok;
    nm_tok.next = eq_tok;
    if (rhs_head) {
      eq_tok.next = rhs_head;
      rhs_tail.next = semi_tok;
    } else {
      eq_tok.next = semi_tok;
    }
    tmpl.body_start = kw_tok;
    tmpl.body_end = null;
    registered_templates_count++;
    return;
  }

  expect("=");
  if (token.kind == TokenKind.TK_identifier && !is_type_qualifier(token.str, token.len)) {
    Token* saved_rhs = token;
    Token* rhs_tok = consume_ident();
    char* rhs_base = dup_tok_str(rhs_tok);
    char* rhs_name = rhs_base;
    if (is_token("!")) {
      rhs_name = resolve_template_instantiation(rhs_base);
    }
    TypeSeq* seq = find_type_seq(rhs_name);
    if (seq && is_token(";")) {
      if (seq.has_arg_items) {
        register_arg_seq(alias_name, &seq.arg_items[0], seq.count);
      } else {
        register_type_seq(alias_name, &seq.items[0], seq.count);
      }
      expect(";");
      return;
    }
    token = saved_rhs;
  }
  Type target_type;
  parse_type(&target_type);
  expect(";");

  if (target_type.ptr_depth == 0 && target_type.array_dims == 0 && !target_type.is_slice &&
      target_type.qualifiers == 0 && target_type.name != null) {
    TypeSeq* tseq = find_type_seq(target_type.name);
    if (tseq) {
      if (tseq.has_arg_items) register_arg_seq(alias_name, &tseq.arg_items[0], tseq.count);
      else register_type_seq(alias_name, &tseq.items[0], tseq.count);
      return;
    }
  }
  set_alias(alias_name, &target_type);
}

unittest {
  init_types();
  registered_aliases_count = 0;
  user_input = cast(char*) "alias myint = int; alias pint = int*;";
  token = tokenize(user_input);
  program();
  assert(registered_aliases_count == 2);
  assert(strcmp(registered_aliases[0].alias_name, "myint") == 0);
  assert(strcmp(registered_aliases[0].target_type.name, "int") == 0);
  assert(registered_aliases[0].target_type.ptr_depth == 0);
  assert(strcmp(registered_aliases[1].alias_name, "pint") == 0);
  assert(strcmp(registered_aliases[1].target_type.name, "int") == 0);
  assert(registered_aliases[1].target_type.ptr_depth == 1);

  user_input = cast(char*) "myint x;";
  token = tokenize(user_input);
  Node* alias_var1 = stmt();
  assert(alias_var1 != null);
  assert(strcmp(alias_var1.type.name, "int") == 0);
  assert(alias_var1.type.ptr_depth == 0);

  user_input = cast(char*) "pint* y;";
  token = tokenize(user_input);
  Node* alias_var2 = stmt();
  assert(alias_var2 != null);
  assert(strcmp(alias_var2.type.name, "int") == 0);
  assert(alias_var2.type.ptr_depth == 2);

}

/**
 * Parses a type declaration (e.g. const(int)*[10]).
 */
void parse_type(Type* out_type) {
  Type t;
  for (int i = 0; i < 5; i++) t.array_sizes[i] = 0;
  int outer_quals = 0;
  bool is_const_paren = false;
  while (is_type_qualifier(token.str, token.len)) {
    outer_quals |= consume_qualifier_bit();
    if (consume("(")) {
      parse_type(&t);
      expect(")");
      t.qualifiers |= outer_quals;
      is_const_paren = true;
      break;
    }
  }
  
  if (!is_const_paren) {
    while (consume("extern")) {
      if (consume("(")) {
        Token* tok = consume_ident();
        if (!tok || tok.len != 1 || tok.str[0] != 'C') {
          error_at(token.str, "Expected 'C'");
        }
        expect(")");
      }
    }
    if (consume("typeof")) {
      expect("(");
      Node* te = expr();
      expect(")");
      if (!infer_expr_type(te, &t)) {
        error_at(token.str, "cannot infer typeof(...) expression");
      }
      t.qualifiers |= outer_quals;
    } else {
      Token* base_tok = consume_ident();
      if (!base_tok) {
        error_at(token.str, "type name expected");
      }
      char* base_name = dup_tok_str(base_tok);

      char* name;
      if (is_token("!")) {
        name = resolve_template_instantiation(base_name);
      } else {
        name = base_name;
      }

      TypeSeq* seq = find_type_seq(name);
      if (seq && consume("[")) {
        int sidx = 0;
        if (consume("$")) {
          sidx = seq.count;
          if (consume("-")) sidx -= eval_const_expr(expr());
          else if (consume("+")) sidx += eval_const_expr(expr());
        } else {
          sidx = eval_const_expr(expr());
        }
        if (consume("..")) {
          int eidx = 0;
          if (consume("$")) {
            eidx = seq.count;
            if (consume("-")) eidx -= eval_const_expr(expr());
            else if (consume("+")) eidx += eval_const_expr(expr());
          } else {
            eidx = eval_const_expr(expr());
          }
          expect("]");
          if (sidx < 0 || eidx < sidx || eidx > seq.count) {
            error_at(token.str, "type sequence slice out of bounds");
          }
          char* slice_name = make_unique_name("__seq_slice");
          int scnt = eidx - sidx;
          if (seq.has_arg_items) {
            TemplateArg[MAX_SEQ_ITEMS] sargs;
            for (int si = 0; si < scnt; si++) sargs[si] = seq.arg_items[sidx + si];
            register_arg_seq(slice_name, &sargs[0], scnt);
          } else {
            Type[MAX_SEQ_ITEMS] sitems;
            for (int si = 0; si < scnt; si++) sitems[si] = seq.items[sidx + si];
            register_type_seq(slice_name, &sitems[0], scnt);
          }
          t.name = slice_name;
          t.ptr_depth = 0;
          t.array_dims = 0;
          t.is_slice = false;
          t.fn_type_id = 0;
          t.qualifiers = outer_quals;
          t.elem_qualifiers = 0;
        } else {
          expect("]");
          if (sidx < 0 || sidx >= seq.count) {
            error_at(token.str, "type sequence index out of bounds");
          }
          t = seq.items[sidx];
          t.qualifiers |= outer_quals;
        }
      } else {
        TypeAlias* al = find_alias(name);
        if (al) {
          t.name = al.target_type.name;
          t.ptr_depth = al.target_type.ptr_depth;
          t.array_dims = al.target_type.array_dims;
          t.is_slice = al.target_type.is_slice;
          t.fn_type_id = al.target_type.fn_type_id;
          t.qualifiers = al.target_type.qualifiers | outer_quals;
          for (int i = t.array_dims - 1; i >= 0; i--) {
            t.array_sizes[i] = al.target_type.array_sizes[i];
          }
        } else if (strcmp(name, "string") == 0) {
          t.name = "char";
          t.ptr_depth = 0;
          t.array_dims = 0;
          t.is_slice = true;
          t.fn_type_id = 0;
          t.qualifiers = outer_quals;
          t.elem_qualifiers = QUAL_IMMUTABLE | outer_quals;
        } else {
          t.name = name;
          t.ptr_depth = 0;
          t.array_dims = 0;
          t.fn_type_id = 0;
          t.qualifiers = outer_quals;
        }
      }
    }
  }
  
  while (consume("*")) {
    t.ptr_depth++;
    if (is_const_paren) {
      t.elem_qualifiers |= t.qualifiers;
      t.qualifiers = 0;
    }
  }
  if (is_token("function") || is_token("delegate")) {
    bool is_dg = consume("delegate");
    if (!is_dg) expect("function");
    FnType ft;
    ft.return_type = t;
    ft.num_params = 0;
    ft.is_variadic = false;
    ft.is_delegate = is_dg;
    expect("(");
    while (!consume(")")) {
      if (consume("...")) {
        ft.is_variadic = true;
        expect(")");
        break;
      }
      assert(ft.num_params < MAX_PARAM_SIZE);
      consume("scope");
      bool is_param_ref = consume("ref");
      parse_type(&ft.param_types[ft.num_params]);
      ft.param_types[ft.num_params].is_ref = is_param_ref;
      // Optional parameter name
      if (token.kind == TokenKind.TK_identifier &&
          token.next && (token.next.len == 1 && (token.next.str[0] == ',' || token.next.str[0] == ')'))) {
        consume_ident();
      }
      ft.num_params++;
      consume(",");
    }
    while (consume_attr()) {}
    int fn_id = register_fn_type(&ft);
    t.name = "__fnptr";
    if (is_dg) t.name = "__delegate";
    t.ptr_depth = 0;
    t.array_dims = 0;
    t.is_slice = false;
    t.fn_type_id = fn_id;
    while (consume("*")) {
      t.ptr_depth++;
    }
  }
  while (consume("[")) {
    if (is_const_paren) {
      t.elem_qualifiers |= t.qualifiers;
      t.qualifiers = 0;
    }
    if (consume("]")) {
      t.is_slice = true;
    } else {
      int size = parse_const_expr();
      if (size < 0) {
        error("array size must be non-negative");
      }
      for (int i = t.array_dims; i > 0; i--) {
        t.array_sizes[i] = t.array_sizes[i - 1];
      }
      t.array_sizes[0] = size;
      t.array_dims++;
      expect("]");
    }
  }
  *out_type = t;
}

unittest {
  init_types();
  user_input = cast(char*) "int[] slice_var; slice_var = arr[1 .. 5];";
  token = tokenize(user_input);
  Node* s1 = stmt();
  assert(s1 != null && s1.kind == NodeKind.NK_var_decl && s1.type.is_slice);
  assert(strcmp(s1.type.name, "int") == 0);
  assert(s1.type.ptr_depth == 0);

  Node* s2 = stmt();
  assert(s2 != null && s2.kind == NodeKind.NK_assign && s2.rhs.kind == NodeKind.NK_slice);
  assert(strncmp(s2.rhs.lhs.ident.str, "arr", 3) == 0);
  assert(s2.rhs.rhs.kind == NodeKind.NK_num && s2.rhs.rhs.val == 1);
  assert(s2.rhs.cond.kind == NodeKind.NK_num && s2.rhs.cond.val == 5);

}

unittest {
  init_types();
  user_input = cast(char*) "float x; double y; int fs = float.sizeof; int da = double.alignof;";
  token = tokenize(user_input);
  Node* f1 = stmt();
  assert(f1 != null && f1.kind == NodeKind.NK_var_decl && strcmp(f1.type.name, "float") == 0);
  Node* f2 = stmt();
  assert(f2 != null && f2.kind == NodeKind.NK_var_decl && strcmp(f2.type.name, "double") == 0);
  
  Node* f3 = stmt();
  assert(f3 != null && f3.kind == NodeKind.NK_var_decl && f3.lhs != null && f3.lhs.kind == NodeKind.NK_num && f3.lhs.val == 4);
  
  Node* f4 = stmt();
  assert(f4 != null && f4.kind == NodeKind.NK_var_decl && f4.lhs != null && f4.lhs.kind == NodeKind.NK_num && f4.lhs.val == 8);

}

unittest {
  init_types();
  user_input = cast(char*) "byte b; short s; long l; ulong ul; ptrdiff_t pd; wchar wc; dchar dc;";
  token = tokenize(user_input);
  Node* pb = stmt();
  assert(pb != null && pb.kind == NodeKind.NK_var_decl && strcmp(pb.type.name, "byte") == 0);
  assert(get_type_size(&pb.type) == 1 && get_type_alignment(&pb.type) == 1);
  Node* ps = stmt();
  assert(ps != null && ps.kind == NodeKind.NK_var_decl && strcmp(ps.type.name, "short") == 0);
  assert(get_type_size(&ps.type) == 2 && get_type_alignment(&ps.type) == 2);
  Node* pl = stmt();
  assert(pl != null && pl.kind == NodeKind.NK_var_decl && strcmp(pl.type.name, "long") == 0);
  assert(get_type_size(&pl.type) == 8 && get_type_alignment(&pl.type) == 8);
  Node* pul = stmt();
  assert(pul != null && pul.kind == NodeKind.NK_var_decl && strcmp(pul.type.name, "ulong") == 0);
  assert(get_type_size(&pul.type) == 8 && get_type_alignment(&pul.type) == 8);
  Node* ppd = stmt();
  assert(ppd != null && ppd.kind == NodeKind.NK_var_decl && strcmp(ppd.type.name, "ptrdiff_t") == 0);
  assert(get_type_size(&ppd.type) == 8 && get_type_alignment(&ppd.type) == 8);
  Node* pwc = stmt();
  assert(pwc != null && pwc.kind == NodeKind.NK_var_decl && strcmp(pwc.type.name, "wchar") == 0);
  assert(get_type_size(&pwc.type) == 2 && get_type_alignment(&pwc.type) == 2);
  Node* pdc = stmt();
  assert(pdc != null && pdc.kind == NodeKind.NK_var_decl && strcmp(pdc.type.name, "dchar") == 0);
  assert(get_type_size(&pdc.type) == 4 && get_type_alignment(&pdc.type) == 4);

}

unittest {
  init_types();
  user_input = cast(char*) "immutable int ix = 1; immutable(char)* icp; shared(int)* sip; inout(int)* iop;";
  token = tokenize(user_input);
  Node* q1 = stmt();
  assert(q1 != null && q1.kind == NodeKind.NK_var_decl && strcmp(q1.type.name, "int") == 0);
  Node* q2 = stmt();
  assert(q2 != null && q2.kind == NodeKind.NK_var_decl && strcmp(q2.type.name, "char") == 0 && q2.type.ptr_depth == 1);
  Node* q3 = stmt();
  assert(q3 != null && q3.kind == NodeKind.NK_var_decl && strcmp(q3.type.name, "int") == 0 && q3.type.ptr_depth == 1);
  Node* q4 = stmt();
  assert(q4 != null && q4.kind == NodeKind.NK_var_decl && strcmp(q4.type.name, "int") == 0 && q4.type.ptr_depth == 1);

  registered_functions_count = 0;
  user_input = cast(char*) "private @nogc nothrow pure int qfn(immutable int a) @safe { return a; }";
  token = tokenize(user_input);
  program();
  assert(registered_functions_count == 1);
  assert(strcmp(registered_functions[0].unmangled_name, "qfn") == 0);

  // Test Phase 9.6 Slice 6: function pointer type parsing
  user_input = cast(char*) "int function(int, int) fp;";
  token = tokenize(user_input);
  Node* fpn = stmt();
  assert(fpn != null && fpn.kind == NodeKind.NK_var_decl);
  assert(fpn.type.fn_type_id > 0);
  assert(get_type_size(&fpn.type) == target_pointer_size());
  FnType* ft = get_fn_type(fpn.type.fn_type_id);
  assert(ft != null && ft.num_params == 2);
  assert(strcmp(ft.return_type.name, "int") == 0);

}

int eval_const_expr(Node* node) {
  if (!node) {
    error("null node in constant evaluation");
  }
  if (node.kind == NodeKind.NK_num) {
    return node.val;
  }
  if (node.kind == NodeKind.NK_cast_) {
    return eval_const_expr(node.lhs);
  }
  if (node.kind == NodeKind.NK_add) {
    return eval_const_expr(node.lhs) + eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_sub) {
    return eval_const_expr(node.lhs) - eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_mul) {
    return eval_const_expr(node.lhs) * eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_div) {
    int r = eval_const_expr(node.rhs);
    if (r == 0) error("division by zero in compile-time constant expression");
    return eval_const_expr(node.lhs) / r;
  }
  if (node.kind == NodeKind.NK_mod) {
    int r = eval_const_expr(node.rhs);
    if (r == 0) error("modulo by zero in compile-time constant expression");
    return eval_const_expr(node.lhs) % r;
  }
  if (node.kind == NodeKind.NK_eq) {
    if (node.lhs.kind == NodeKind.NK_str_literal && node.rhs.kind == NodeKind.NK_str_literal) {
      if (node.lhs.ident.len == node.rhs.ident.len &&
          strncmp(node.lhs.ident.str, node.rhs.ident.str, node.lhs.ident.len) == 0) {
        return 1;
      }
      return 0;
    }
    return eval_const_expr(node.lhs) == eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_ne) {
    if (node.lhs.kind == NodeKind.NK_str_literal && node.rhs.kind == NodeKind.NK_str_literal) {
      if (node.lhs.ident.len == node.rhs.ident.len &&
          strncmp(node.lhs.ident.str, node.rhs.ident.str, node.lhs.ident.len) == 0) {
        return 0;
      }
      return 1;
    }
    return eval_const_expr(node.lhs) != eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_lt_op) {
    return eval_const_expr(node.lhs) < eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_le) {
    return eval_const_expr(node.lhs) <= eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_bitwise_and) {
    return eval_const_expr(node.lhs) & eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_bitwise_or) {
    return eval_const_expr(node.lhs) | eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_bitwise_xor) {
    return eval_const_expr(node.lhs) ^ eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_lshift) {
    return eval_const_expr(node.lhs) << eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_rshift) {
    return eval_const_expr(node.lhs) >> eval_const_expr(node.rhs);
  }
  if (node.kind == NodeKind.NK_bitwise_not) {
    return ~eval_const_expr(node.lhs);
  }
  if (node.kind == NodeKind.NK_logical_not) {
    return !eval_const_expr(node.lhs);
  }
  if (node.kind == NodeKind.NK_logical_and) {
    if (!eval_const_expr(node.lhs)) return 0;
    return eval_const_expr(node.rhs) != 0 ? 1 : 0;
  }
  if (node.kind == NodeKind.NK_logical_or) {
    if (eval_const_expr(node.lhs)) return 1;
    return eval_const_expr(node.rhs) != 0 ? 1 : 0;
  }
  if (node.kind == NodeKind.NK_ternary) {
    return eval_const_expr(node.cond) ? eval_const_expr(node.then) : eval_const_expr(node.else_);
  }
  return ctfe_eval_const(node);
}

int parse_const_expr() {
  return eval_const_expr(expr());
}

void parse_static_assert() {
  expect("static");
  expect("assert");
  expect("(");
  Node* cond = expr();
  if (consume(",")) {
    if (token.kind != TokenKind.TK_str_literal) {
      error_at(token.str, "string literal expected for static assert message");
    }
    token = token.next;
  }
  expect(")");
  expect(";");
  
  int val = eval_const_expr(cond);
  if (!val) {
    error("static assert failure");
  }
}

unittest {
  init_types();
  user_input = cast(char*) "static assert(1 == 1); static assert(2 * 3 == 6, \"error msg\");";
  token = tokenize(user_input);
  program();

  user_input = cast(char*) "5 * 5 - 20 == 5";
  token = tokenize(user_input);
  Node* const_node = expr();
  assert(eval_const_expr(const_node) == 1);

}

bool is_version_active(Token* ident) {
  if (ident.len == 8 && strncmp(ident.str, "unittest", 8) == 0) return enable_unittest;
  version (Windows) {
    if (ident.len == 7 && strncmp(ident.str, "Windows", 7) == 0) return true;
  }
  version (Posix) {
    if (ident.len == 5 && strncmp(ident.str, "Posix", 5) == 0) return true;
    if (ident.len == 5 && strncmp(ident.str, "Linux", 5) == 0) return true;
  }
  return false;
}

bool is_debug_active() {
  return false;
}

void skip_statement() {
  if (consume("{")) {
    int nest = 1;
    while (nest > 0 && token.kind != TokenKind.TK_eof) {
      if (is_token("{")) nest++;
      else if (is_token("}")) nest--;
      token = token.next;
    }
    return;
  }
  if ((is_token("static") && token.next && token.next.len == 2 && strncmp(token.next.str, "if", 2) == 0) ||
      is_token("if") || is_token("version") || is_token("debug")) {
    consume("static");
    if (!consume("if") && !consume("version")) consume("debug");
    if (is_token("(")) {
      token = skip_balanced_tokens(token, '(', ')');
      consume(")");
    }
    skip_statement();
    if (consume("else")) {
      skip_statement();
    }
    return;
  }
  while (token.kind != TokenKind.TK_eof && !consume(";")) {
    token = token.next;
  }
}

Node* parse_conditional_block(bool is_top_level, bool active) {
  Node* block = null;
  if (!is_top_level) {
    block = alloc_one!Node();
    block.kind = NodeKind.NK_block;
  }
  NodeList* stmts = null;
  if (block) {
    stmts = &block.statements;
  }

  if (active) {
    if (consume("{")) {
      while (!consume("}")) {
        if (is_top_level) {
          parse_top_level();
        } else {
          stmts = push_back(stmts, stmt());
        }
      }
    } else {
      if (is_top_level) {
        parse_top_level();
      } else {
        stmts = push_back(stmts, stmt());
      }
    }
    if (consume("else")) {
      skip_statement();
    }
  } else {
    skip_statement();
    if (consume("else")) {
      if (consume("{")) {
        while (!consume("}")) {
          if (is_top_level) {
            parse_top_level();
          } else {
            stmts = push_back(stmts, stmt());
          }
        }
      } else {
        if (is_top_level) {
          parse_top_level();
        } else {
          stmts = push_back(stmts, stmt());
        }
      }
    }
  }
  return block;
}

Node* parse_version(bool is_top_level) {
  expect("version");
  expect("(");
  Token* ident = null;
  if (token.kind == TokenKind.TK_identifier) {
    ident = token;
    token = token.next;
  } else if (token.kind == TokenKind.TK_reserved && token.len == 8 && strncmp(token.str, "unittest", 8) == 0) {
    ident = token;
    token = token.next;
  }
  if (!ident) error_at(token.str, "version identifier expected");
  expect(")");
  return parse_conditional_block(is_top_level, is_version_active(ident));
}

unittest {
  init_types();
  registered_functions_count = 0;
  user_input = cast(char*) "version(Posix) { void posix_func() {} } version(Windows) { void win_func() {} } else { void other_func() {} }";
  token = tokenize(user_input);
  program();
  version (Windows) {
    assert(registered_functions_count == 1);
    assert(strcmp(registered_functions[0].unmangled_name, "win_func") == 0);
  } else {
    assert(registered_functions_count == 2);
    assert(strcmp(registered_functions[0].unmangled_name, "posix_func") == 0);
    assert(strcmp(registered_functions[1].unmangled_name, "other_func") == 0);
  }

}

Node* parse_debug(bool is_top_level) {
  expect("debug");
  return parse_conditional_block(is_top_level, is_debug_active());
}

Node* parse_static_if(bool is_top_level) {
  expect("static");
  expect("if");
  expect("(");
  Node* cond = expr();
  expect(")");
  int val = eval_const_expr(cond);
  return parse_conditional_block(is_top_level, val != 0);
}

unittest {
  init_types();
  registered_functions_count = 0;
  user_input = cast(char*) "static if (5 * 2 == 10) { void true_func() {} } else { void false_func() {} }";
  token = tokenize(user_input);
  program();
  assert(registered_functions_count == 1);
  assert(strcmp(registered_functions[0].unmangled_name, "true_func") == 0);

  registered_functions_count = 0;
  user_input = cast(char*) "static if (3 > 5) { void true_func() {} } else { void false_func() {} }";
  token = tokenize(user_input);
  program();
  assert(registered_functions_count == 1);
  assert(strcmp(registered_functions[0].unmangled_name, "false_func") == 0);

}

Token* copy_tokens_subst_int(Token* start, Token* end, Token* var_tok, int val) {
  TokenBuf tb;
  for (Token* curr = start; curr && curr != end; curr = curr.next) {
    if (curr.kind == TokenKind.TK_identifier && curr.text() == var_tok.text()) {
      tb.push_int(val);
    } else {
      tb.push_clone(curr);
    }
  }
  return tb.head;
}

/// Copies `[start, end)` substituting optional `idx_tok` with `idx_val` and `var_tok` with `val_tokens`.
Token* copy_tokens_subst_var(Token* start, Token* end, Token* idx_tok, int idx_val, Token* var_tok, Token* val_tokens) {
  TokenBuf tb;
  for (Token* curr = start; curr && curr != end; curr = curr.next) {
    if (idx_tok && curr.kind == TokenKind.TK_identifier && curr.text() == idx_tok.text()) {
      tb.push_int(idx_val);
    } else if (var_tok && curr.kind == TokenKind.TK_identifier && curr.text() == var_tok.text()) {
      bool wrap = val_tokens && val_tokens.next && curr.next && curr.next.text() == "(";
      if (wrap) tb.push_synth(TokenKind.TK_reserved, "(");
      tb.push_clone_list(val_tokens);
      if (wrap) tb.push_synth(TokenKind.TK_reserved, ")");
    } else {
      tb.push_clone(curr);
    }
  }
  return tb.head;
}

/// Captures the body token span `[body_start, body_end)` of a `static foreach`.
void capture_static_foreach_body(Token** body_start, Token** body_end) {
  if (consume("{")) {
    *body_start = token;
    int nest = 1;
    while (token && token.kind != TokenKind.TK_eof) {
      if (token.len == 1 && token.str[0] == '{') {
        nest++;
      } else if (token.len == 1 && token.str[0] == '}') {
        nest--;
        if (nest == 0) {
          *body_end = token;
          token = token.next;
          break;
        }
      }
      token = token.next;
    }
    if (nest != 0) {
      error_at((*body_start).str, "unclosed static foreach body");
    }
    return;
  }
  *body_start = token;
  int pnest = 0;
  int bnest = 0;
  while (token && token.kind != TokenKind.TK_eof) {
    if (token.len == 1 && token.str[0] == '(') pnest++;
    else if (token.len == 1 && token.str[0] == ')') pnest--;
    else if (token.len == 1 && token.str[0] == '{') bnest++;
    else if (token.len == 1 && token.str[0] == '}') {
      bnest--;
      if (bnest == 0 && pnest == 0) {
        token = token.next;
        *body_end = token;
        break;
      }
    } else if (token.len == 1 && token.str[0] == ';' && pnest == 0 && bnest == 0) {
      token = token.next;
      *body_end = token;
      break;
    }
    token = token.next;
  }
}

/// Parses a single `static foreach` iteration's expanded token list.
void run_static_foreach_iter(bool is_top_level, Token* iter_tokens, Token* saved_token, NodeList** stmts_ptr) {
  if (!iter_tokens) return;
  Token* tail = iter_tokens;
  while (tail.next) tail = tail.next;
  tail.next = saved_token;
  token = iter_tokens;
  while (token && token != saved_token) {
    if (is_top_level) {
      parse_top_level();
    } else {
      *stmts_ptr = push_back(*stmts_ptr, stmt());
    }
  }
  token = saved_token;
}

/// Parses one loop variable (with optional leading type) in a `static foreach` header.
Token* parse_static_foreach_var(bool allow_comma) {
  if (is_type_name(token.str, token.len) || is_type_start(token)) {
    Token* cp = token;
    Type t;
    parse_type(&t);
    Token* id = consume_ident();
    if (id && (is_token(";") || (allow_comma && is_token(",")))) return id;
    token = cp;
  }
  return expect_ident();
}

/// Allocates the result block node for a statement-level `static foreach`, or returns `null` at top level.
Node* init_static_foreach_block(bool is_top_level, NodeList** stmts_out) {
  *stmts_out = null;
  if (is_top_level) return null;
  Node* block = new_empty_block();
  *stmts_out = &block.statements;
  return block;
}

Node* parse_static_foreach(bool is_top_level) {
  expect("static");
  expect("foreach");
  expect("(");

  Token* idx_tok = null;
  Token* var_tok = parse_static_foreach_var(true);
  if (consume(",")) {
    idx_tok = var_tok;
    consume("alias");
    var_tok = parse_static_foreach_var(false);
  }
  expect(";");

  NodeList* stmts = null;
  Token* body_start = null;
  Token* body_end = null;

  // Mode 1: static foreach ([i,] m; __traits(allMembers/derivedMembers/getAttributes/getFunctionAttributes, Sym))
  if (consume("__traits")) {
    expect("(");
    Token* kind = expect_ident();
    expect(",");
    const(char)* target_name = null;
    if (tok_eq(kind, "getAttributes") || tok_eq(kind, "getFunctionAttributes")) {
      target_name = dup_tok_str(expect_ident());
    } else {
      Type target_t;
      parse_type(&target_t);
      target_name = target_t.name;
    }
    expect(")");
    expect(")");
    capture_static_foreach_body(&body_start, &body_end);
    Node* block = init_static_foreach_block(is_top_level, &stmts);

    const(char)*[64] mnames;
    int mcount = 0;
    if (tok_eq(kind, "allMembers") || tok_eq(kind, "derivedMembers")) {
      mcount = collect_struct_member_names(target_name, &mnames[0], 64);
    } else if (tok_eq(kind, "getAttributes")) {
      UDAEntry* u = find_uda(target_name);
      if (u) { for (int ui = 0; ui < u.count; ui++) mnames[mcount++] = u.attrs[ui]; }
    } else if (tok_eq(kind, "getFunctionAttributes")) {
      mcount = collect_fn_attr_names(target_name, &mnames[0], 64);
    }
    Token* saved_token = token;
    for (int k = 0; k < mcount; k++) {
      Token* str_tok = make_synth_token(TokenKind.TK_str_literal, mnames[k]);
      run_static_foreach_iter(is_top_level, copy_tokens_subst_var(body_start, body_end, idx_tok, k, var_tok, str_tok), saved_token, &stmts);
    }
    return block;
  }

  // Mode 2: static foreach ([i,] T; AliasSeq!(...) / TypeSeq / variadic tuple param)
  if (token.kind == TokenKind.TK_identifier) {
    Token* seq_cp = token;
    Token* seq_tok = consume_ident();
    TupleParam* tp = find_tuple_param(seq_tok);
    if (tp && consume(")")) {
      capture_static_foreach_body(&body_start, &body_end);
      Node* block = init_static_foreach_block(is_top_level, &stmts);
      Token* saved_token = token;
      for (int k = 0; k < tp.count; k++) {
        Token* et = make_synth_token(TokenKind.TK_identifier, tp.elem_names[k]);
        run_static_foreach_iter(is_top_level, copy_tokens_subst_var(body_start, body_end, idx_tok, k, var_tok, et), saved_token, &stmts);
      }
      return block;
    }
    char* seq_name = dup_tok_str(seq_tok);
    if (is_token("!")) seq_name = resolve_template_instantiation(seq_name);
    TypeSeq* seq = find_type_seq(seq_name);
    if (seq && consume(")")) {
      capture_static_foreach_body(&body_start, &body_end);
      Node* block = init_static_foreach_block(is_top_level, &stmts);
      Token* saved_token = token;
      for (int k = 0; k < seq.count; k++) {
        Token* item_toks;
        if (seq.has_arg_items) item_toks = template_arg_to_tokens(&seq.arg_items[k]);
        else item_toks = type_to_tokens(&seq.items[k]);
        run_static_foreach_iter(is_top_level, copy_tokens_subst_var(body_start, body_end, idx_tok, k, var_tok, item_toks), saved_token, &stmts);
      }
      return block;
    }
    token = seq_cp;
  }

  // Mode 3: static foreach ([i,] f; obj.tupleof)
  if (token.kind == TokenKind.TK_identifier && token.next && token.next.len == 1 && token.next.str[0] == '.' &&
      tok_eq(token.next.next, "tupleof")) {
    Token* obj_tok = consume_ident();
    expect(".");
    consume_ident();
    expect(")");
    capture_static_foreach_body(&body_start, &body_end);
    Node* block = init_static_foreach_block(is_top_level, &stmts);
    Type vt;
    StructType* st = null;
    if (find_parse_var(obj_tok, &vt)) st = find_struct(vt.name);
    Token* saved_token = token;
    if (st) {
      for (int k = 0; k < st.members_count; k++) {
        Token* ot = make_synth_token(TokenKind.TK_identifier, dup_tok_str(obj_tok));
        Token* dot_t = make_synth_token(TokenKind.TK_reserved, ".");
        Token* mt = make_synth_token(TokenKind.TK_identifier, st.members[k].name);
        ot.next = dot_t;
        dot_t.next = mt;
        run_static_foreach_iter(is_top_level, copy_tokens_subst_var(body_start, body_end, idx_tok, k, var_tok, ot), saved_token, &stmts);
      }
    }
    return block;
  }

  // Mode 4: numeric range static foreach (i; start .. end)
  int start_val = eval_const_expr(expr());
  expect("..");
  int end_val = eval_const_expr(expr());
  expect(")");
  capture_static_foreach_body(&body_start, &body_end);
  Node* block = init_static_foreach_block(is_top_level, &stmts);
  Token* saved_token = token;
  for (int idx = start_val; idx < end_val; idx++) {
    run_static_foreach_iter(is_top_level, copy_tokens_subst_int(body_start, body_end, var_tok, idx), saved_token, &stmts);
  }
  return block;
}

/**
 * Creates a new AST node of the given kind.
 */
Node* new_node(NodeKind kind) {
  Node* node = alloc_one!Node();
  node.kind = kind;
  return node;
}

/**
 * Creates a new binary operator AST node.
 */
Node* new_node_binop(NodeKind kind, Node* lhs, Node* rhs) {
  Node* node = new_node(kind);
  node.lhs = lhs;
  node.rhs = rhs;
  return node;
}

/**
 * Creates a new number literal AST node.
 */
Node* new_node_num(int val) {
  Node* node = new_node(NodeKind.NK_num);
  node.val = val;
  return node;
}

/// Parses a comma-separated argument list up to the closing `)`.
void parse_call_args(Node* call) {
  NodeList* args = &call.args;
  while (!consume(")")) {
    if (token.kind == TokenKind.TK_identifier && token.next &&
        (tok_eq(token.next, ",") || tok_eq(token.next, ")"))) {
      TupleParam* tp = find_tuple_param(token);
      if (tp) {
        token = token.next;
        for (int k = 0; k < tp.count; k++) {
          Node* ev = new_node(NodeKind.NK_lvar);
          ev.ident = make_synth_token(TokenKind.TK_identifier, tp.elem_names[k]);
          args = push_back(args, ev);
        }
        consume(",");
        continue;
      }
    }
    args = push_back(args, expr());
    consume(",");
  }
}

/// Parses a type-led expression (`.sizeof`/`.init`/`.alignof`, struct constructor, or template call).
Node* parse_type_expr() {
  if (is_type_property_expression(token)) {
    Type t;
    parse_type(&t);
    expect(".");
    if (consume("sizeof")) return new_node_num(get_type_size(&t));
    if (consume("init")) {
      Node* init_n = new_node_num(0);
      init_n.type = t;
      return init_n;
    }
    if (find_type_seq(t.name) != null && tok_eq(token, "length")) {
      token = token.next;
      return new_node_num(find_type_seq(t.name).count);
    }
    if (consume("alignof")) return new_node_num(get_type_alignment(&t));
    if (token.kind == TokenKind.TK_identifier && token.len == 7 && strncmp(token.str, "tupleof", 7) == 0) {
      token = token.next;
      expect(".");
      Token* prop = expect_ident();
      if (prop.len == 6 && strncmp(prop.str, "length", 6) == 0) {
        StructType* st = find_struct(t.name);
        return new_node_num(st ? st.members_count : 0);
      }
      error_at(prop.str, "unsupported tupleof property");
    }
    if (token.kind == TokenKind.TK_identifier && token.len == 6 && strncmp(token.str, "length", 6) == 0) {
      token = token.next;
      TypeSeq* seq = find_type_seq(t.name);
      if (seq) return new_node_num(seq.count);
      if (t.name != null) {
        char[256] qconst;
        snprintf(&qconst[0], 256, "%s__length", t.name);
        Token qtok;
        qtok.str = &qconst[0];
        qtok.len = cast(int) strlen(&qconst[0]);
        int scval = 0;
        if (lookup_constant(&qtok, &scval)) return new_node_num(scval);
      }
      return new_node_num(0);
    }
    error_at(token.str, "unknown type property");
  }
  if (token.kind == TokenKind.TK_identifier && token.next && tok_eq(token.next, "!")) {
    char* bname = dup_tok_str(token);
    if (find_template(bname) != null) {
      Token* cp = token;
      token = token.next.next; // past `!`
      TemplateArg[MAX_TEMPLATE_PARAMS] expl_args;
      int expl_count = parse_template_args(&expl_args[0]);
      if (!match_template_overload(bname, &expl_args[0], expl_count) && is_token("(")) {
        Node* pnode = new_node(NodeKind.NK_funcall);
        expect("(");
        parse_call_args(pnode);
        char* ifti_name = try_instantiate_ifti(bname, pnode, &expl_args[0], expl_count);
        if (!ifti_name) error("no matching template overload for instantiation");
        pnode.ident = make_synth_token(TokenKind.TK_identifier, ifti_name);
        return pnode;
      }
      token = cp;
    }
  }
  Type t;
  parse_type(&t);
  if (!is_token("(")) {
    int cval = 0;
    Token ct;
    ct.str = cast(char*) t.name;
    ct.len = cast(int) strlen(t.name);
    if (lookup_constant(&ct, &cval)) return new_node_num(cval);
    expect(".");
    if (consume("sizeof")) return new_node_num(get_type_size(&t));
    if (consume("alignof")) return new_node_num(get_type_alignment(&t));
    if (consume("init")) {
      Node* init_n = new_node_num(0);
      init_n.type = t;
      return init_n;
    }
    if (find_type_seq(t.name) != null && tok_eq(token, "length")) {
      token = token.next;
      return new_node_num(find_type_seq(t.name).count);
    }
    if (t.name != null && token.kind == TokenKind.TK_identifier) {
      char[256] qconst;
      snprintf(&qconst[0], 256, "%s__%.*s", t.name, token.len, token.str);
      Token qtok;
      qtok.str = &qconst[0];
      qtok.len = cast(int) strlen(&qconst[0]);
      if (lookup_constant(&qtok, &cval)) {
        token = token.next;
        return new_node_num(cval);
      }
    }
    return primary();
  }
  Node* node = new_node(NodeKind.NK_funcall);
  Token* fn_tok = alloc_one!Token();
  fn_tok.kind = TokenKind.TK_identifier;
  if (find_struct(t.name)) {
    node.type = t;
    char[256] mangled;
    snprintf(&mangled[0], 256, "_D_struct_%s___ctor", t.name);
    char* ctor_name = cast(char*) calloc(1, strlen(&mangled[0]) + 1);
    strcpy(ctor_name, &mangled[0]);
    fn_tok.str = ctor_name;
    fn_tok.len = cast(int) strlen(ctor_name);
  } else {
    fn_tok.str = cast(char*) t.name;
    fn_tok.len = cast(int) strlen(t.name);
  }
  node.ident = fn_tok;
  expect("(");
  parse_call_args(node);
  if (find_template(fn_tok.str) != null) {
    char* ifti_fn = try_instantiate_ifti(fn_tok.str, node, null, 0);
    if (ifti_fn) node.ident = make_synth_token(TokenKind.TK_identifier, ifti_fn);
  }
  return node;
}


/// Parses an identifier-led primary expression (special token, constant, `with` member, template call, function call, or variable).
Node* parse_ident_primary(Token* tok) {
  if (tok_eq(tok, "__LINE__")) return new_node_num(compute_line_number(tok.str));
  if (tok_eq(tok, "__FILE__")) {
    Node* s = new_node(NodeKind.NK_str_literal);
    s.ident = make_synth_token(TokenKind.TK_str_literal, current_source_file);
    return s;
  }
  if (tok_eq(tok, "__MODULE__")) {
    Node* s = new_node(NodeKind.NK_str_literal);
    s.ident = make_synth_token(TokenKind.TK_str_literal, current_module_name);
    return s;
  }
  if (tok_eq(tok, "__FUNCTION__")) {
    Node* s = new_node(NodeKind.NK_str_literal);
    s.ident = make_synth_token(TokenKind.TK_str_literal, current_function_name);
    return s;
  }

  int const_val;
  if (lookup_constant(tok, &const_val)) return new_node_num(const_val);

  for (int wi = active_with_enums_count - 1; wi >= 0; wi--) {
    EnumInfo* ei = active_with_enums[wi];
    for (int mi = 0; mi < ei.member_count; mi++) {
      if (strlen(ei.member_names[mi]) == tok.len && strncmp(ei.member_names[mi], tok.str, tok.len) == 0) {
        return new_node_num(ei.member_vals[mi]);
      }
    }
  }
  if (active_with_structs_count > 0 && !is_token("!")) {
    Type dummy_vt;
    if (!find_parse_var(tok, &dummy_vt)) {
      for (int wi = active_with_structs_count - 1; wi >= 0; wi--) {
        StructType* wst = active_with_structs[wi].st;
        bool found_m = (find_member(wst, tok) != null);
        if (!found_m) {
          char[256] mk;
          snprintf(&mk[0], 256, "_D_struct_%s_%.*s", wst.name, tok.len, tok.str);
          if (find_template(&mk[0]) != null) found_m = true;
          else {
            for (int fi = 0; fi < registered_functions_count; fi++) {
              if (strcmp(registered_functions[fi].unmangled_name, &mk[0]) == 0) { found_m = true; break; }
            }
          }
        }
        if (found_m) {
          Node* base_v = new_node(NodeKind.NK_lvar);
          base_v.ident = active_with_structs[wi].var_tok;
          Node* dot = new_node(NodeKind.NK_dot);
          dot.lhs = base_v;
          dot.ident = tok;
          if (consume("(")) {
            Node* call = new_node(NodeKind.NK_funcall);
            call.lhs = dot;
            parse_call_args(call);
            return call;
          }
          return dot;
        }
      }
    }
  }

  TupleParam* tp = find_tuple_param(tok);
  if (tp) {
    if (is_token(".") && token.next && token.next.len == 6 && strncmp(token.next.str, "length", 6) == 0) {
      token = token.next.next;
      return new_node_num(tp.count);
    }
    if (consume("[")) {
      int tidx = eval_const_expr(expr());
      expect("]");
      if (tidx < 0 || tidx >= tp.count) error_at(tok.str, "tuple parameter index out of bounds");
      Node* ev = new_node(NodeKind.NK_lvar);
      ev.ident = make_synth_token(TokenKind.TK_identifier, tp.elem_names[tidx]);
      return ev;
    }
  }

  if (is_token("[")) {
    ParseVar* this_pv = find_by_name!ParseVar(&parse_locals[0], parse_locals_count, "this");
    StructType* this_st = (this_pv && this_pv.type.name != null) ? find_struct(this_pv.type.name) : null;
    if (this_st && this_st.tuple_field_count > 0 && this_st.tuple_field_name != null &&
        tok_eq(tok, this_st.tuple_field_name)) {
      expect("[");
      int k = eval_const_expr(expr());
      expect("]");
      if (k < 0 || k >= this_st.tuple_field_count) error_at(tok.str, "tuple field index out of bounds");
      char* fname = cast(char*) calloc(1, 32);
      snprintf(fname, 32, "_%d", k);
      Node* this_n = new_node(NodeKind.NK_lvar);
      this_n.ident = make_synth_token(TokenKind.TK_identifier, "this");
      Node* dot = new_node(NodeKind.NK_dot);
      dot.lhs = this_n;
      dot.ident = make_synth_token(TokenKind.TK_identifier, fname);
      return dot;
    }
  }

  Token* final_tok = tok;
  bool had_bang = false;
  if (is_token("!")) {
    had_bang = true;
    char* base_name = dup_tok_str(tok);
    Token* bang_cp = token;
    expect("!");
    TemplateArg[MAX_TEMPLATE_PARAMS] expl_args;
    int expl_count = parse_template_args(&expl_args[0]);
    TemplateSymbol* matched_t = match_template_overload(base_name, &expl_args[0], expl_count);
    if (!matched_t && is_token("(")) {
      Node* pnode = new_node(NodeKind.NK_funcall);
      expect("(");
      parse_call_args(pnode);
      char* ifti_name = try_instantiate_ifti(base_name, pnode, &expl_args[0], expl_count);
      if (!ifti_name) error("no matching template overload for instantiation");
      pnode.ident = make_synth_token(TokenKind.TK_identifier, ifti_name);
      return pnode;
    }
    token = bang_cp;
    char* tmpl_mangled = resolve_template_instantiation(base_name);
    final_tok = make_synth_token(TokenKind.TK_identifier, tmpl_mangled);
    if (lookup_constant(final_tok, &const_val)) return new_node_num(const_val);
  }
  TypeSeq* seq = find_type_seq(dup_tok_str(final_tok));
  if (seq) {
    if (is_token(".") && token.next && token.next.len == 6 && strncmp(token.next.str, "length", 6) == 0) {
      token = token.next.next;
      return new_node_num(seq.count);
    }
    if (consume("[")) {
      int sidx = eval_const_expr(expr());
      expect("]");
      if (sidx < 0 || sidx >= seq.count || !seq.has_arg_items) {
        error_at(final_tok.str, "sequence index out of bounds");
      }
      Token* itoks = template_arg_to_tokens(&seq.arg_items[sidx]);
      Token* eof_tok = make_eof_token();
      if (itoks) {
        Token* itail = itoks;
        while (itail.next) itail = itail.next;
        itail.next = eof_tok;
      } else {
        itoks = eof_tok;
      }
      Token* saved = token;
      scope(exit) token = saved;
      token = itoks;
      return expr();
    }
  }
  Node* node = new_node(NodeKind.NK_lvar);
  if (consume("(")) {
    node.kind = NodeKind.NK_funcall;
    parse_call_args(node);
    if (!had_bang) {
      Node* recv = new_node(NodeKind.NK_lvar);
      recv.ident = final_tok;
      Node* op_call = try_lower_struct_call(recv, node);
      if (op_call) return op_call;
    }
    char* bname = dup_tok_str(final_tok);
    if (find_template(bname) != null) {
      bool has_fn = (find_function(bname) != null);
      if (!has_fn) {
        for (int fi = 0; fi < registered_functions_count; fi++) {
          if (strcmp(registered_functions[fi].unmangled_name, bname) == 0) { has_fn = true; break; }
        }
      }
      if (!has_fn) {
        char* ifti_name = try_instantiate_ifti(bname, node, null, 0);
        if (ifti_name) final_tok = make_synth_token(TokenKind.TK_identifier, ifti_name);
      }
    }
  }
  node.ident = final_tok;
  return node;
}

/// Checks that `lhs` is not `const`, `immutable`, or `inout` before mutating it (`=`, `+=`, `++`, `--`).
void check_mutable_lvalue(Node* lhs) {
  if (lhs && lhs.kind == NodeKind.NK_funcall && !is_lvalue_expr(lhs)) {
    if (in_compiles_check) { compiles_check_failed = true; return; }
    error_at(token ? token.str : user_input, "cannot modify rvalue expression");
  }
  Type lt;
  if (infer_expr_type(lhs, &lt) && (lt.qualifiers & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT)) != 0) {
    if (in_compiles_check) { compiles_check_failed = true; return; }
    error_at(token ? token.str : user_input, "cannot modify const or immutable expression");
  }
}

/// Checks qualifier compatibility when assigning/initializing a pointer or slice `lhs_t = rhs_node`.
void check_qualifier_compat(Type* lhs_t, Node* rhs_node) {
  if (!lhs_t || !rhs_node) return;
  if (lhs_t.ptr_depth == 0 && !lhs_t.is_slice) return;
  if (rhs_node.kind == NodeKind.NK_num && rhs_node.val == 0) return;
  Type rhs_t;
  if (!infer_expr_type(rhs_node, &rhs_t)) return;
  if (rhs_t.ptr_depth == 0 && !rhs_t.is_slice && rhs_t.array_dims == 0) return;
  int lq = (lhs_t.qualifiers | lhs_t.elem_qualifiers) & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
  int rq = (rhs_t.qualifiers | rhs_t.elem_qualifiers) & (QUAL_CONST | QUAL_IMMUTABLE | QUAL_INOUT);
  if ((lq == QUAL_IMMUTABLE && rq != QUAL_IMMUTABLE) || (lq == 0 && rq != 0)) {
    if (in_compiles_check) { compiles_check_failed = true; return; }
    error_at(token ? token.str : user_input, "incompatible const/immutable qualifier conversion");
  }
}

/// Checks that calling `struct_name.mem_tok` on `recv` matches the method's `mutable`/`const`/`immutable`/`inout` qualifier.
void check_const_receiver_method(Node* recv, const(char)* struct_name, const(Token)* mem_tok) {
  if (!recv || !struct_name || !mem_tok) return;
  Type rt;
  if (!infer_expr_type(recv, &rt)) return;
  int recv_q = extract_inout_source_qual(&rt);
  char[256] mkey;
  snprintf(&mkey[0], 256, "_D_struct_%s_%.*s", struct_name, mem_tok.len, mem_tok.str);
  bool found_any = false;
  bool found_compat = false;
  for (int fi = 0; fi < registered_functions_count; fi++) {
    if (strcmp(registered_functions[fi].unmangled_name, &mkey[0]) == 0) {
      found_any = true;
      FunctionSymbol* fs = &registered_functions[fi];
      bool ok = false;
      if (fs.is_const || fs.is_inout) ok = true;
      else if (fs.is_immutable) ok = (recv_q == QUAL_IMMUTABLE);
      else ok = (recv_q == 0);
      if (ok) {
        found_compat = true;
        break;
      }
    }
  }
  if (found_any && !found_compat) {
    if (in_compiles_check) { compiles_check_failed = true; return; }
    error_at(token ? token.str : user_input, "cannot call method with incompatible const/immutable qualifier");
  }
}

Node*[32] dollar_target_stack;
int dollar_target_depth = 0;

/// Parses chained postfix operators (`[i]`, `[a..b]`, `.member`, `.method()`, `()`, `++`, `--`).
Node* parse_postfix(Node* node) {
  for (;;) {
    if (consume("[")) {
      if (consume("]")) {
        Node* sl_call = try_lower_struct_op("opSlice", null, node);
        if (sl_call) {
          node = sl_call;
        } else {
          Type sl_t;
          if (infer_expr_type(node, &sl_t) && sl_t.array_dims > 0) {
            Node* slice = new_node(NodeKind.NK_slice);
            slice.lhs = node;
            slice.rhs = new_node_num(0);
            slice.cond = new_node_num(sl_t.array_sizes[sl_t.array_dims - 1]);
            node = slice;
          }
        }
        continue;
      }
      if (dollar_target_depth < 32) {
        dollar_target_stack[dollar_target_depth] = node;
      }
      dollar_target_depth++;
      Node* start_expr = expr();
      if (consume("..")) {
        Node* end_expr = expr();
        dollar_target_depth--;
        expect("]");
        Node* sl_call = try_lower_struct_op("opSlice", null, node, start_expr, end_expr);
        if (sl_call) {
          node = sl_call;
        } else {
          Node* slice = new_node(NodeKind.NK_slice);
          slice.lhs = node;
          slice.rhs = start_expr;
          slice.cond = end_expr;
          node = slice;
        }
      } else {
        dollar_target_depth--;
        expect("]");
        Type idx_base_t;
        if (infer_expr_type(node, &idx_base_t) && idx_base_t.ptr_depth == 0 && idx_base_t.array_dims == 0 &&
            !idx_base_t.is_slice && idx_base_t.name != null) {
          StructType* idx_st = find_struct(idx_base_t.name);
          if (idx_st && idx_st.tuple_field_count > 0 && idx_st.alias_this_member != null &&
              idx_st.tuple_field_name != null && strcmp(idx_st.alias_this_member, idx_st.tuple_field_name) == 0) {
            int k = eval_const_expr(start_expr);
            if (k < 0 || k >= idx_st.tuple_field_count) error("tuple index out of bounds");
            char* fname = cast(char*) calloc(1, 32);
            snprintf(fname, 32, "_%d", k);
            Node* tdot = new_node(NodeKind.NK_dot);
            tdot.lhs = node;
            tdot.ident = make_synth_token(TokenKind.TK_identifier, fname);
            node = tdot;
            continue;
          }
        }
        bool is_assign_lhs = is_token("=");
        if (!is_assign_lhs && token && token.kind == TokenKind.TK_reserved) {
          char[16] tmp_op;
          int tlen = token.len < 15 ? token.len : 15;
          memcpy(&tmp_op[0], token.str, tlen);
          tmp_op[tlen] = 0;
          NodeKind dummy_k;
          if (is_compound_assign(&tmp_op[0], &dummy_k)) is_assign_lhs = true;
        }
        if (!is_assign_lhs) {
          Node* idx_call = try_lower_struct_op("opIndex", null, node, start_expr);
          if (idx_call) { node = idx_call; continue; }
        }
        Node* idx = new_node(NodeKind.NK_index);
        idx.lhs = node;
        idx.rhs = start_expr;
        node = idx;
      }
    } else if (consume(".")) {
      Token* mem_tok;
      if (consume("sizeof")) {
        mem_tok = alloc_one!Token();
        mem_tok.kind = TokenKind.TK_identifier;
        mem_tok.str = cast(char*) "sizeof";
        mem_tok.len = 6;
      } else {
        mem_tok = consume_ident();
        if (!mem_tok) error_at(token.str, "member name expected");
        if (mem_tok.len == 7 && strncmp(mem_tok.str, "tupleof", 7) == 0) {
          Type base_t;
          StructType* st = null;
          if (infer_expr_type(node, &base_t)) st = find_struct(base_t.name);
          if (consume("[")) {
            int tidx = eval_const_expr(expr());
            expect("]");
            if (!st || tidx < 0 || tidx >= st.members_count) {
              error_at(mem_tok.str, "tupleof index out of bounds");
            }
            mem_tok = make_synth_token(TokenKind.TK_identifier, st.members[tidx].name);
          } else if (consume(".")) {
            Token* prop = expect_ident();
            if (prop.len == 6 && strncmp(prop.str, "length", 6) == 0) {
              node = new_node_num(st ? st.members_count : 0);
              continue;
            }
            error_at(prop.str, "unsupported tupleof property");
          }
        }
      }
      if (is_token("[")) {
        Type exp_base_t;
        if (infer_expr_type(node, &exp_base_t) && exp_base_t.name != null) {
          StructType* exp_st = find_struct(exp_base_t.name);
          if (exp_st && exp_st.tuple_field_count > 0 && exp_st.tuple_field_name != null &&
              tok_eq(mem_tok, exp_st.tuple_field_name)) {
            expect("[");
            int k = eval_const_expr(expr());
            expect("]");
            if (k < 0 || k >= exp_st.tuple_field_count) error("tuple expand index out of bounds");
            char* fname = cast(char*) calloc(1, 32);
            snprintf(fname, 32, "_%d", k);
            Node* edot = new_node(NodeKind.NK_dot);
            edot.lhs = node;
            edot.ident = make_synth_token(TokenKind.TK_identifier, fname);
            node = edot;
            continue;
          }
        }
      }
      Node* dot_node = new_node(NodeKind.NK_dot);
      dot_node.lhs = node;
      dot_node.ident = mem_tok;
      // Forward through `alias this` or struct static `enum` constants
      if (!tok_eq(mem_tok, "sizeof") && !tok_eq(mem_tok, "alignof") && !tok_eq(mem_tok, "init")) {
        if (node.kind == NodeKind.NK_lvar && node.ident && !is_token("(") && !is_token("!")) {
          char[256] qconst;
          snprintf(&qconst[0], 256, "%.*s__%.*s", node.ident.len, node.ident.str, mem_tok.len, mem_tok.str);
          Token qtok;
          qtok.str = &qconst[0];
          qtok.len = cast(int) strlen(&qconst[0]);
          int scval = 0;
          if (lookup_constant(&qtok, &scval)) {
            node = new_node_num(scval);
            continue;
          }
        }
        Type at_rt;
        if (infer_expr_type(node, &at_rt) && at_rt.ptr_depth <= 1 && at_rt.array_dims == 0 && !at_rt.is_slice) {
          StructType* at_st = find_struct(at_rt.name);
          if (at_st && find_member(at_st, mem_tok) == null && !is_token("(") && !is_token("!")) {
            char[256] qconst;
            snprintf(&qconst[0], 256, "%s__%.*s", at_st.name, mem_tok.len, mem_tok.str);
            Token qtok;
            qtok.str = &qconst[0];
            qtok.len = cast(int) strlen(&qconst[0]);
            int scval = 0;
            if (lookup_constant(&qtok, &scval)) {
              node = new_node_num(scval);
              continue;
            }
          }
          if (at_st && at_st.alias_this_member != null && find_member(at_st, mem_tok) == null) {
            char[256] mk;
            snprintf(&mk[0], 256, "_D_struct_%s_%.*s", at_st.name, mem_tok.len, mem_tok.str);
            bool has_direct_fn = (find_template(&mk[0]) != null);
            if (!has_direct_fn) {
              for (int fi = 0; fi < registered_functions_count; fi++) {
                if (strcmp(registered_functions[fi].unmangled_name, &mk[0]) == 0) { has_direct_fn = true; break; }
              }
            }
            if (!has_direct_fn) {
              Node* inner_dot = new_node(NodeKind.NK_dot);
              inner_dot.lhs = node;
              inner_dot.ident = make_synth_token(TokenKind.TK_identifier, at_st.alias_this_member);
              dot_node.lhs = inner_dot;
            }
          }
        }
      }
      bool method_had_bang = false;
      TemplateArg[MAX_TEMPLATE_PARAMS] m_expl_args;
      int m_expl_count = 0;
      if (is_token("!")) {
        method_had_bang = true;
        expect("!");
        m_expl_count = parse_template_args(&m_expl_args[0]);
      }
      if (consume("(")) {
        Node* call = new_node(NodeKind.NK_funcall);
        call.lhs = dot_node;
        parse_call_args(call);
        Type recv_t;
        bool has_recv = infer_expr_type(node, &recv_t);
        bool resolved_member = false;
        if (has_recv && find_struct(recv_t.name) != null) {
          char* tmpl_key = cast(char*) calloc(1, strlen(recv_t.name) + mem_tok.len + 16);
          sprintf(tmpl_key, "_D_struct_%s_%.*s", recv_t.name, mem_tok.len, mem_tok.str);
          if (find_template(tmpl_key) != null) {
            char* mangled = null;
            if (method_had_bang) {
              TemplateSymbol* tmpl = match_template_overload(tmpl_key, &m_expl_args[0], m_expl_count);
              if (tmpl) mangled = instantiate_template_with_args(tmpl, &m_expl_args[0], m_expl_count);
              else mangled = try_instantiate_ifti(tmpl_key, call, &m_expl_args[0], m_expl_count);
            } else {
              mangled = try_instantiate_ifti(tmpl_key, call, null, 0);
            }
            if (mangled) {
              dot_node.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, recv_t.name));
              resolved_member = true;
            }
          }
          if (!resolved_member) {
            for (int fi = 0; fi < registered_functions_count; fi++) {
              if (strcmp(registered_functions[fi].unmangled_name, tmpl_key) == 0) {
                resolved_member = true;
                break;
              }
            }
          }
          check_const_receiver_method(node, recv_t.name, dot_node.ident);
        }
        if (!resolved_member && method_had_bang) {
          char* ukey = dup_tok_str(mem_tok);
          TemplateSymbol* utmpl = match_template_overload(ukey, &m_expl_args[0], m_expl_count);
          if (utmpl) {
            char* umangled = instantiate_template_with_args(utmpl, &m_expl_args[0], m_expl_count);
            if (find_template(umangled) != null) {
              Node* ucall = new_node(NodeKind.NK_funcall);
              NodeList* utail = push_back(&ucall.args, node);
              for (NodeList* ca = &call.args; ca && ca.value; ca = ca.next) {
                utail = push_back(utail, ca.value);
              }
              char* final_m = try_instantiate_ifti(umangled, ucall, null, 0);
              if (final_m) {
                ucall.ident = make_synth_token(TokenKind.TK_identifier, final_m);
                node = ucall;
                continue;
              }
            }
            dot_node.ident = make_synth_token(TokenKind.TK_identifier, umangled);
          } else if (find_template(ukey) != null) {
            Node* ucall = new_node(NodeKind.NK_funcall);
            NodeList* utail = push_back(&ucall.args, node);
            for (NodeList* ca = &call.args; ca && ca.value; ca = ca.next) {
              utail = push_back(utail, ca.value);
            }
            char* final_m = try_instantiate_ifti(ukey, ucall, &m_expl_args[0], m_expl_count);
            if (final_m) {
              ucall.ident = make_synth_token(TokenKind.TK_identifier, final_m);
              node = ucall;
              continue;
            }
          }
        } else if (!resolved_member && !method_had_bang) {
          char* ukey = dup_tok_str(mem_tok);
          if (find_template(ukey) != null) {
            Node* ucall = new_node(NodeKind.NK_funcall);
            NodeList* utail = push_back(&ucall.args, node);
            for (NodeList* ca = &call.args; ca && ca.value; ca = ca.next) {
              utail = push_back(utail, ca.value);
            }
            char* final_m = try_instantiate_ifti(ukey, ucall, null, 0);
            if (final_m) {
              ucall.ident = make_synth_token(TokenKind.TK_identifier, final_m);
              node = ucall;
              continue;
            }
          }
        }
        node = call;
      } else {
        if (method_had_bang) {
          char* ukey = dup_tok_str(mem_tok);
          TemplateSymbol* utmpl = match_template_overload(ukey, &m_expl_args[0], m_expl_count);
          if (utmpl) {
            char* umangled = instantiate_template_with_args(utmpl, &m_expl_args[0], m_expl_count);
            if (find_template(umangled) != null) {
              Node* ucall = new_node(NodeKind.NK_funcall);
              push_back(&ucall.args, node);
              char* final_m = try_instantiate_ifti(umangled, ucall, null, 0);
              if (final_m) {
                ucall.ident = make_synth_token(TokenKind.TK_identifier, final_m);
                node = ucall;
                continue;
              }
            } else if (find_fn_symbol_by_name(umangled) != null) {
              Node* ucall = new_node(NodeKind.NK_funcall);
              push_back(&ucall.args, node);
              ucall.ident = make_synth_token(TokenKind.TK_identifier, umangled);
              node = ucall;
              continue;
            }
          } else if (find_template(ukey) != null) {
            Node* ucall = new_node(NodeKind.NK_funcall);
            push_back(&ucall.args, node);
            char* final_m = try_instantiate_ifti(ukey, ucall, &m_expl_args[0], m_expl_count);
            if (final_m) {
              ucall.ident = make_synth_token(TokenKind.TK_identifier, final_m);
              node = ucall;
              continue;
            }
          }
        } else {
          Type recv_t;
          bool has_direct = false;
          if (infer_expr_type(node, &recv_t) && recv_t.ptr_depth == 0 && !recv_t.is_slice &&
              recv_t.array_dims == 0 && recv_t.name != null && find_struct(recv_t.name) != null) {
            StructType* st = find_struct(recv_t.name);
            if (find_member(st, mem_tok) != null || struct_has_member_name(recv_t.name, mem_tok.str, mem_tok.len)) {
              has_direct = true;
            }
          }
          if (!has_direct && !tok_eq(mem_tok, "length") && !tok_eq(mem_tok, "ptr") &&
              !tok_eq(mem_tok, "sizeof") && !tok_eq(mem_tok, "alignof") && !tok_eq(mem_tok, "init")) {
            char* ukey = dup_tok_str(mem_tok);
            if (find_template(ukey) != null) {
              Node* ucall = new_node(NodeKind.NK_funcall);
              push_back(&ucall.args, node);
              char* final_m = try_instantiate_ifti(ukey, ucall, null, 0);
              if (final_m) {
                ucall.ident = make_synth_token(TokenKind.TK_identifier, final_m);
                node = ucall;
                continue;
              }
            }
          }
        }
        node = dot_node;
      }
    } else if (consume("(")) {
      Node* call = new_node(NodeKind.NK_funcall);
      call.lhs = node;
      parse_call_args(call);
      Node* op_call = try_lower_struct_call(node, call);
      if (op_call) node = op_call;
      else node = call;
    } else if (consume("++")) {
      check_mutable_lvalue(node);
      Node* inc = new_node(NodeKind.NK_post_inc);
      inc.lhs = node;
      node = inc;
    } else if (consume("--")) {
      check_mutable_lvalue(node);
      Node* dec = new_node(NodeKind.NK_post_dec);
      dec.lhs = node;
      node = dec;
    } else {
      break;
    }
  }
  return node;
}

/// Returns true if `start` begins a lambda literal (`x => expr`, `(params) => expr`, or `(params) { stmts }`).
bool is_lambda_start(Token* start) {
  if (!start) return false;
  if (start.kind == TokenKind.TK_identifier && start.next && start.next.text() == "=>") return true;
  if (start.kind != TokenKind.TK_reserved || start.len != 1 || start.str[0] != '(') return false;
  Token* after = skip_balanced_tokens(start, '(', ')');
  if (!after) return false;
  if (after.len == 2 && strncmp(after.str, "=>", 2) == 0) return true;
  if (after.len == 1 && after.str[0] == '{') return true;
  return false;
}

/// Parses a lambda literal (`x => expr`, `(Params) => expr`, or `(Params) { stmts }`) into an `NK_lambda` node.
Node* parse_lambda() {
  Node* node = new_node(NodeKind.NK_lambda);
  if (token.kind == TokenKind.TK_identifier && token.next && token.next.text() == "=>") {
    node.params[0] = consume_ident();
    Type untyped;
    node.params_types[0] = untyped;
    node.val = 1;
    expect("=>");
    Node* ret = new_node(NodeKind.NK_return_);
    ret.lhs = expr();
    Node* blk = new_node(NodeKind.NK_block);
    push_back(&blk.statements, ret);
    node.then = blk;
    return node;
  }
  expect("(");
  int n = 0;
  while (!consume(")")) {
    assert(n < MAX_PARAM_SIZE, "too many lambda parameters");
    consume("scope");
    bool is_param_ref = consume("ref");
    bool is_untyped = token.kind == TokenKind.TK_identifier && token.next &&
                      (tok_eq(token.next, ",") || tok_eq(token.next, ")"));
    if (is_untyped) {
      Type untyped;
      untyped.is_ref = is_param_ref;
      node.params_types[n] = untyped;
      node.params[n] = consume_ident();
    } else {
      parse_type(&node.params_types[n]);
      node.params_types[n].is_ref = is_param_ref;
      node.params[n] = expect_ident();
    }
    n++;
    consume(",");
  }
  node.val = n;
  if (consume("=>")) {
    Node* ret = new_node(NodeKind.NK_return_);
    ret.lhs = expr();
    Node* blk = new_node(NodeKind.NK_block);
    push_back(&blk.statements, ret);
    node.then = blk;
  } else {
    node.then = stmt();
  }
  return node;
}

unittest {
  reset_ast_state();
  user_input = cast(char*) "int delegate(int) dg = (int x) => x + 1;";
  token = tokenize(user_input);
  Node* d = stmt();
  assert(d != null && d.kind == NodeKind.NK_var_decl);
  assert(is_delegate_type(&d.type));
  assert(get_type_size(&d.type) == target_pointer_size() * 2);
  assert(d.lhs != null && d.lhs.kind == NodeKind.NK_lambda && d.lhs.val == 1);
  reset_ast_state();
}

/**
 * Parses a primary expression followed by any postfix operators.
 * EBNF: primary = num | "true" | "false" | "cast" "(" Type ")" unary | ident ("(" expr* ")")? | "(" expr ")" | postfix_ops
 */
/// Evaluates `mixin(str_expr)` via CTFE or `mixin TemplateName!(Args)` and returns a `TK_eof`-terminated token list.
Token* eval_mixin_tokens() {
  if (consume("(")) {
    Node* arg = expr();
    expect(")");
    char* code_str = null;
    if (!ctfe_try_eval_str(arg, &code_str) || !code_str) {
      error("mixin argument must evaluate to a compile-time string");
    }
    return tokenize(code_str);
  }
  char* base_name = dup_tok_str(expect_ident());
  TemplateArg[MAX_TEMPLATE_PARAMS] args;
  int arg_count = 0;
  if (consume("!")) {
    arg_count = parse_template_args(&args[0]);
  }
  TemplateSymbol* tmpl = match_template_overload(base_name, &args[0], arg_count);
  if (!tmpl) error("no matching mixin template for instantiation");
  TemplateArg[MAX_TEMPLATE_PARAMS] subst_args;
  int subst_count = prepare_variadic_subst_args(tmpl, &args[0], arg_count, &subst_args[0]);
  Token* toks = copy_and_substitute_span(tmpl.body_start, tmpl.body_end, tmpl, &subst_args[0], subst_count, null);
  Token* eof_tok = make_eof_token();
  if (!toks) return eof_tok;
  Token* tail = toks;
  while (tail.next) tail = tail.next;
  tail.next = eof_tok;
  return toks;
}

/// Parses a `mixin(str_expr);` declaration or statement.
Node* parse_mixin_stmt(bool is_top_level) {
  expect("mixin");
  Token* mix_toks = eval_mixin_tokens();
  expect(";");
  NodeList* stmts = null;
  Node* block = init_static_foreach_block(is_top_level, &stmts);
  Token* saved = token;
  token = mix_toks;
  while (token && !at_eof()) {
    if (is_top_level) parse_top_level();
    else stmts = push_back(stmts, stmt());
  }
  token = saved;
  return block;
}

/// Parses a `mixin(str_expr)` expression inside `primary()`.
Node* parse_mixin_expr() {
  Token* mix_toks = eval_mixin_tokens();
  Token* saved = token;
  token = mix_toks;
  Node* res = expr();
  token = saved;
  return res;
}

Node* primary() {
  Node* node;
  if (is_lambda_start(token)) {
    node = parse_lambda();
  } else if (consume("(")) {
    node = expr();
    expect(")");
  } else if (consume("true")) {
    node = new_node_num(1);
    init_plain_type(&node.type, "bool");
  } else if (consume("false")) {
    node = new_node_num(0);
    init_plain_type(&node.type, "bool");
  } else if (consume("null")) {
    node = new_node_num(0);
  } else if (consume("$")) {
    if (dollar_target_depth <= 0) {
      error_at(token.str, "'$' is only valid inside indexing or slicing brackets");
    }
    Node* target = dollar_target_stack[dollar_target_depth - 1];
    Node* op_d = try_lower_struct_op("opDollar", null, target);
    if (op_d) {
      node = op_d;
    } else {
      Node* len_dot = new_node(NodeKind.NK_dot);
      len_dot.lhs = target;
      len_dot.ident = make_synth_token(TokenKind.TK_identifier, "length");
      node = len_dot;
    }
  } else if (is_token("this")) {
    Token* this_tok = token;
    consume("this");
    node = new_node(NodeKind.NK_lvar);
    node.ident = this_tok;
  } else if (consume("is")) {
    node = parse_is_expr();
  } else if (consume("__traits")) {
    node = parse_traits_expr();
  } else if (consume("mixin")) {
    node = parse_mixin_expr();
  } else if (consume("cast")) {
    expect("(");
    Type cast_type;
    parse_type(&cast_type);
    expect(")");
    Node* operand = unary();
    Node* op_cast = try_lower_struct_cast(&cast_type, operand);
    if (op_cast) {
      node = op_cast;
    } else {
      node = new_node(NodeKind.NK_cast_);
      node.type = cast_type;
      node.lhs = operand;
    }
  } else if (token.kind == TokenKind.TK_str_literal) {
    node = new_node(NodeKind.NK_str_literal);
    node.ident = token;
    token = token.next;
  } else if (token.kind == TokenKind.TK_float_literal) {
    node = new_node(NodeKind.NK_float_num);
    node.ident = token;
    token = token.next;
  } else if (is_type_expression_start(token)) {
    node = parse_type_expr();
  } else {
    Token* tok = consume_ident();
    if (tok) {
      node = parse_ident_primary(tok);
    } else {
      Token* ntok = token;
      node = new_node_num(expect_number());
      node.uval = ntok.uval;
      node.is_long = ntok.is_long;
      if (ntok.is_long && ntok.is_unsigned) node.type.name = "ulong";
      else if (ntok.is_long) node.type.name = "long";
      else if (ntok.is_unsigned) node.type.name = "uint";
    }
  }
  return parse_postfix(node);
}

unittest {
  init_types();
  user_input = cast(char*) "cast(char*) x;";
  token = tokenize(user_input);
  Node* cast_node = stmt();
  assert(cast_node != null);
  assert(cast_node.kind == NodeKind.NK_cast_);
  assert(strcmp(cast_node.type.name, "char") == 0);
  assert(cast_node.type.ptr_depth == 1);
  assert(cast_node.lhs.kind == NodeKind.NK_lvar);

  user_input = cast(char*) "y[0];";
  token = tokenize(user_input);
  Node* idx_node = stmt();
  assert(idx_node != null);
  assert(idx_node.kind == NodeKind.NK_index);
  assert(idx_node.lhs.kind == NodeKind.NK_lvar);
  assert(idx_node.rhs.kind == NodeKind.NK_num);
  assert(idx_node.rhs.val == 0);

  user_input = cast(char*) "int.sizeof;";
  token = tokenize(user_input);
  Node* sz_node = stmt();
  assert(sz_node != null);
  assert(sz_node.kind == NodeKind.NK_num);
  assert(sz_node.val == 4);

  user_input = cast(char*) "\"hello\";";
  token = tokenize(user_input);
  assert(token.kind == TokenKind.TK_str_literal);
  Node* str_node = stmt();
  assert(str_node != null);
  assert(str_node.kind == NodeKind.NK_str_literal);
  assert(strncmp(str_node.ident.str, "hello", str_node.ident.len) == 0);
}

unittest {
  init_types();
  user_input = cast(char*) "arr[1 .. $];";
  token = tokenize(user_input);
  Node* sl_node = stmt();
  assert(sl_node != null && sl_node.kind == NodeKind.NK_slice);
  assert(sl_node.cond != null && sl_node.cond.kind == NodeKind.NK_dot);
  assert(sl_node.cond.ident != null && strncmp(sl_node.cond.ident.str, "length", 6) == 0);

  user_input = cast(char*) "arr[$ - 1];";
  token = tokenize(user_input);
  Node* idx_node = stmt();
  assert(idx_node != null && idx_node.kind == NodeKind.NK_index);
  assert(idx_node.rhs != null && idx_node.rhs.kind == NodeKind.NK_sub);
  assert(idx_node.rhs.lhs != null && idx_node.rhs.lhs.kind == NodeKind.NK_dot);
  assert(strncmp(idx_node.rhs.lhs.ident.str, "length", 6) == 0);
}

unittest {
  init_types();
  registered_structs_count = 0;
  constants_count = 0;
}

unittest {
  init_types();
  user_input = cast(char*) "int.init;";
  token = tokenize(user_input);
  Node* init_node = stmt();
  assert(init_node != null && init_node.kind == NodeKind.NK_num && init_node.val == 0);

  user_input = cast(char*) "int*.alignof;";
  token = tokenize(user_input);
  Node* align_node = stmt();
  assert(align_node != null && align_node.kind == NodeKind.NK_num && align_node.val == 8);

}

unittest {
  init_types();
  user_input = cast(char*) "float a = 3.14f; double b = 0.5e-2;";
  token = tokenize(user_input);
  Node* fl1 = stmt();
  assert(fl1 != null && fl1.kind == NodeKind.NK_var_decl && strcmp(fl1.type.name, "float") == 0);
  assert(fl1.lhs != null && fl1.lhs.kind == NodeKind.NK_float_num);
  assert(strncmp(fl1.lhs.ident.str, "3.14f", 5) == 0);

  Node* fl2 = stmt();
  assert(fl2 != null && fl2.kind == NodeKind.NK_var_decl && strcmp(fl2.type.name, "double") == 0);
  assert(fl2.lhs != null && fl2.lhs.kind == NodeKind.NK_float_num);
  assert(strncmp(fl2.lhs.ident.str, "0.5e-2", 6) == 0);

}

unittest {
  init_types();
  user_input = cast(char*) "x.add(2);";
  token = tokenize(user_input);
  Node* ufcs1 = stmt();
  assert(ufcs1 != null && ufcs1.kind == NodeKind.NK_funcall);
  assert(ufcs1.lhs != null && ufcs1.lhs.kind == NodeKind.NK_dot);
  assert(ufcs1.lhs.lhs != null && ufcs1.lhs.lhs.kind == NodeKind.NK_lvar);
  assert(strncmp(ufcs1.lhs.ident.str, "add", 3) == 0);
  assert(ufcs1.args.value != null && ufcs1.args.value.kind == NodeKind.NK_num && ufcs1.args.value.val == 2);

  user_input = cast(char*) "x.inc().dbl();";
  token = tokenize(user_input);
  Node* ufcs2 = stmt();
  assert(ufcs2 != null && ufcs2.kind == NodeKind.NK_funcall);
  assert(ufcs2.lhs != null && ufcs2.lhs.kind == NodeKind.NK_dot);
  assert(strncmp(ufcs2.lhs.ident.str, "dbl", 3) == 0);
  assert(ufcs2.lhs.lhs != null && ufcs2.lhs.lhs.kind == NodeKind.NK_funcall);
  assert(ufcs2.lhs.lhs.lhs != null && ufcs2.lhs.lhs.lhs.kind == NodeKind.NK_dot);
  assert(strncmp(ufcs2.lhs.lhs.lhs.ident.str, "inc", 3) == 0);
  assert(ufcs2.lhs.lhs.lhs.lhs != null && ufcs2.lhs.lhs.lhs.lhs.kind == NodeKind.NK_lvar);
  assert(strncmp(ufcs2.lhs.lhs.lhs.lhs.ident.str, "x", 1) == 0);

}

/**
 * Parses a unary expression.
 * EBNF: unary = "+"? primary | "-"? unary | ("*" | "&") unary
 */
Node* unary() {
  if (consume("++")) {
    Node* node = new_node(NodeKind.NK_pre_inc);
    node.lhs = unary();
    check_mutable_lvalue(node.lhs);
    return node;
  }
  if (consume("--")) {
    Node* node = new_node(NodeKind.NK_pre_dec);
    node.lhs = unary();
    check_mutable_lvalue(node.lhs);
    return node;
  }
  if (consume("*")) {
    Node* node = new_node(NodeKind.NK_deref);
    node.lhs = unary();
    return node;
  }
  if (consume("&")) {
    Node* node = new_node(NodeKind.NK_addr);
    node.lhs = unary();
    return node;
  }
  if (consume("-")) {
    Node* operand = unary();
    Node* op_call = try_lower_struct_op("opUnary", "-", operand, null);
    if (op_call) return op_call;
    return new_node_binop(NodeKind.NK_sub, new_node_num(0), operand);
  }
  if (consume("+")) {
    Node* operand = unary();
    Node* op_call = try_lower_struct_op("opUnary", "+", operand, null);
    if (op_call) return op_call;
    return operand;
  }
  if (consume("!")) {
    Node* node = new_node(NodeKind.NK_logical_not);
    node.lhs = unary();
    return node;
  }
  if (consume("~")) {
    Node* operand = unary();
    Node* op_call = try_lower_struct_op("opUnary", "~", operand, null);
    if (op_call) return op_call;
    Node* node = new_node(NodeKind.NK_bitwise_not);
    node.lhs = operand;
    return node;
  }
  return primary();
}

/// Lowers a binary operator expression via struct `opBinary`/`opBinaryRight` if applicable, else builds `kind`.
Node* make_binop_or_struct_op(const(char)* op_str, NodeKind kind, Node* lhs, Node* rhs) {
  Node* op_call = try_lower_struct_op("opBinary", op_str, lhs, rhs);
  if (!op_call) op_call = try_lower_struct_op("opBinaryRight", op_str, rhs, lhs);
  return op_call ? op_call : new_node_binop(kind, lhs, rhs);
}

/**
 * Parses a multiplicative expression (*, /, %).
 * EBNF: mul = unary ("*" unary | "/" unary | "%" unary)*
 */
Node* parse_mul() {
  Node* node = unary();
  for (;;) {
    if (consume("*")) node = make_binop_or_struct_op("*", NodeKind.NK_mul, node, unary());
    else if (consume("/")) node = make_binop_or_struct_op("/", NodeKind.NK_div, node, unary());
    else if (consume("%")) node = make_binop_or_struct_op("%", NodeKind.NK_mod, node, unary());
    else return node;
  }
}

/**
 * Parses an additive expression (+, -, ~).
 * EBNF: add = mul ("+" mul | "-" mul | "~" mul)*
 */
Node* parse_add() {
  Node* node = parse_mul();
  for (;;) {
    if (consume("+")) node = make_binop_or_struct_op("+", NodeKind.NK_add, node, parse_mul());
    else if (consume("-")) node = make_binop_or_struct_op("-", NodeKind.NK_sub, node, parse_mul());
    else if (consume("~")) {
      Node* rhs = parse_mul();
      if (node.kind == NodeKind.NK_str_literal && rhs.kind == NodeKind.NK_str_literal &&
          node.ident && rhs.ident) {
        int llen = node.ident.len;
        int rlen = rhs.ident.len;
        char* sbuf = cast(char*) calloc(1, llen + rlen + 1);
        memcpy(sbuf, node.ident.str, llen);
        memcpy(sbuf + llen, rhs.ident.str, rlen);
        Node* folded = new_node(NodeKind.NK_str_literal);
        folded.ident = make_synth_token(TokenKind.TK_str_literal, sbuf);
        node = folded;
      } else {
        node = make_binop_or_struct_op("~", NodeKind.NK_cat, node, rhs);
      }
    } else {
      return node;
    }
  }
}

/**
 * Parses a shift expression (<<, >>).
 * EBNF: shift = add ("<<" add | ">>" add)*
 */
Node* parse_shift() {
  Node* node = parse_add();
  for (;;) {
    if (consume("<<")) {
      node = new_node_binop(NodeKind.NK_lshift, node, parse_add());
    }
    else if (consume(">>")) {
      node = new_node_binop(NodeKind.NK_rshift, node, parse_add());
    }
    else {
      return node;
    }
  }
}

/**
 * Parses a relational expression (<, <=, >, >=).
 * EBNF: relational = shift ("<" shift | "<=" shift | ">" shift | ">=" shift)*
 */
Node* relational() {
  Node* node = parse_shift();
  for (;;) {
    if (consume("<")) {
      Node* rhs = parse_shift();
      Node* cmp = try_lower_struct_op("opCmp", null, node, rhs);
      if (cmp) { node = new_node_binop(NodeKind.NK_lt_op, cmp, new_node_num(0)); continue; }
      node = new_node_binop(NodeKind.NK_lt_op, node, rhs);
    }
    else if (consume("<=")) {
      Node* rhs = parse_shift();
      Node* cmp = try_lower_struct_op("opCmp", null, node, rhs);
      if (cmp) { node = new_node_binop(NodeKind.NK_le, cmp, new_node_num(0)); continue; }
      node = new_node_binop(NodeKind.NK_le, node, rhs);
    }
    else if (consume(">")) {
      Node* rhs = parse_shift();
      Node* cmp = try_lower_struct_op("opCmp", null, node, rhs);
      if (cmp) { node = new_node_binop(NodeKind.NK_lt_op, new_node_num(0), cmp); continue; }
      node = new_node_binop(NodeKind.NK_lt_op, rhs, node);
    }
    else if (consume(">=")) {
      Node* rhs = parse_shift();
      Node* cmp = try_lower_struct_op("opCmp", null, node, rhs);
      if (cmp) { node = new_node_binop(NodeKind.NK_le, new_node_num(0), cmp); continue; }
      node = new_node_binop(NodeKind.NK_le, rhs, node);
    }
    else {
      return node;
    }
  }
}

/**
 * Parses an equality expression (==, !=).
 * EBNF: equality = relational ("==" relational | "!=" relational)*
 */
Node* equality() {
  Node* node = relational();
  for (;;) {
    if (consume("==")) {
      Node* rhs = relational();
      Node* eq = try_lower_struct_op("opEquals", null, node, rhs);
      if (eq) { node = eq; continue; }
      node = new_node_binop(NodeKind.NK_eq, node, rhs);
    }
    else if (consume("!=")) {
      Node* rhs = relational();
      Node* eq = try_lower_struct_op("opEquals", null, node, rhs);
      if (eq) {
        Node* n = new_node(NodeKind.NK_logical_not);
        n.lhs = eq;
        node = n;
        continue;
      }
      node = new_node_binop(NodeKind.NK_ne, node, rhs);
    }
    else {
      return node;
    }
  }
}

/**
 * Parses a bitwise AND expression (&).
 * EBNF: bitwise_and = equality ("&" equality)*
 */
Node* parse_bitwise_and() {
  Node* node = equality();
  for (;;) {
    if (consume("&")) {
      node = new_node_binop(NodeKind.NK_bitwise_and, node, equality());
    } else {
      return node;
    }
  }
}

/**
 * Parses a bitwise XOR expression (^).
 * EBNF: bitwise_xor = bitwise_and ("^" bitwise_and)*
 */
Node* parse_bitwise_xor() {
  Node* node = parse_bitwise_and();
  for (;;) {
    if (consume("^")) {
      node = new_node_binop(NodeKind.NK_bitwise_xor, node, parse_bitwise_and());
    } else {
      return node;
    }
  }
}

/**
 * Parses a bitwise OR expression (|).
 * EBNF: bitwise_or = bitwise_xor ("|" bitwise_xor)*
 */
Node* parse_bitwise_or() {
  Node* node = parse_bitwise_xor();
  for (;;) {
    if (consume("|")) {
      node = new_node_binop(NodeKind.NK_bitwise_or, node, parse_bitwise_xor());
    } else {
      return node;
    }
  }
}

unittest {
  init_types();
  user_input = cast(char*) "x % y;";
  token = tokenize(user_input);
  Node* mod_node = stmt();
  assert(mod_node != null);
  assert(mod_node.kind == NodeKind.NK_mod);

  user_input = cast(char*) "~x;";
  token = tokenize(user_input);
  Node* not_node = stmt();
  assert(not_node != null);
  assert(not_node.kind == NodeKind.NK_bitwise_not);

  user_input = cast(char*) "x << y;";
  token = tokenize(user_input);
  Node* shl_node = stmt();
  assert(shl_node != null);
  assert(shl_node.kind == NodeKind.NK_lshift);

  user_input = cast(char*) "x & y == z;";
  token = tokenize(user_input);
  Node* prec_node = stmt();
  assert(prec_node != null);
  assert(prec_node.kind == NodeKind.NK_bitwise_and);
  assert(prec_node.rhs.kind == NodeKind.NK_eq);

}

void check_not_assign(Node* node, const(char)* msg) {
  if (node && node.kind == NodeKind.NK_assign) {
    error_at(token.str, msg);
  }
}

/**
 * Parses a logical AND expression (&&).
 * EBNF: logical_and = bitwise_or ("&&" bitwise_or)*
 */
Node* parse_logical_and() {
  Node* node = parse_bitwise_or();
  for (;;) {
    if (consume("&&")) {
      Node* rhs = parse_bitwise_or();
      check_not_assign(node, "assignment cannot be used as a condition");
      check_not_assign(rhs, "assignment cannot be used as a condition");
      node = new_node_binop(NodeKind.NK_logical_and, node, rhs);
    } else {
      return node;
    }
  }
}

/**
 * Parses a logical OR expression (||).
 * EBNF: logical_or = logical_and ("||" logical_and)*
 */
Node* parse_logical_or() {
  Node* node = parse_logical_and();
  for (;;) {
    if (consume("||")) {
      Node* rhs = parse_logical_and();
      check_not_assign(node, "assignment cannot be used as a condition");
      check_not_assign(rhs, "assignment cannot be used as a condition");
      node = new_node_binop(NodeKind.NK_logical_or, node, rhs);
    } else {
      return node;
    }
  }
}

/**
 * Parses a ternary expression (cond ? then : else).
 * EBNF: ternary = logical_or ("?" expr ":" ternary)?
 */
Node* parse_ternary() {
  Node* cond = parse_logical_or();
  if (consume("?")) {
    Node* node = new_node(NodeKind.NK_ternary);
    node.cond = cond;
    node.then = expr();
    expect(":");
    node.else_ = parse_ternary();
    return node;
  }
  return cond;
}

unittest {
  init_types();
  user_input = cast(char*) "val = cond ? 10 : 20;";
  token = tokenize(user_input);
  Node* tern = stmt();
  assert(tern != null && tern.kind == NodeKind.NK_assign && tern.rhs.kind == NodeKind.NK_ternary);
  assert(strncmp(tern.rhs.cond.ident.str, "cond", 4) == 0);
  assert(tern.rhs.then.kind == NodeKind.NK_num && tern.rhs.then.val == 10);
  assert(tern.rhs.else_.kind == NodeKind.NK_num && tern.rhs.else_.val == 20);

}

bool is_compound_assign(const(char)* op, NodeKind* out_kind) {
  if (strcmp(op, "+=") == 0) { *out_kind = NodeKind.NK_add; return true; }
  if (strcmp(op, "-=") == 0) { *out_kind = NodeKind.NK_sub; return true; }
  if (strcmp(op, "*=") == 0) { *out_kind = NodeKind.NK_mul; return true; }
  if (strcmp(op, "/=") == 0) { *out_kind = NodeKind.NK_div; return true; }
  if (strcmp(op, "%=") == 0) { *out_kind = NodeKind.NK_mod; return true; }
  if (strcmp(op, "&=") == 0) { *out_kind = NodeKind.NK_bitwise_and; return true; }
  if (strcmp(op, "|=") == 0) { *out_kind = NodeKind.NK_bitwise_or; return true; }
  if (strcmp(op, "^=") == 0) { *out_kind = NodeKind.NK_bitwise_xor; return true; }
  if (strcmp(op, "<<=") == 0) { *out_kind = NodeKind.NK_lshift; return true; }
  if (strcmp(op, ">>=") == 0) { *out_kind = NodeKind.NK_rshift; return true; }
  if (strcmp(op, "~=") == 0) { *out_kind = NodeKind.NK_cat; return true; }
  return false;
}

Node* parse_assign() {
  Node* lhs = parse_ternary();
  NodeKind op_kind;
  if (token && token.kind == TokenKind.TK_reserved) {
    char[16] op_buf;
    int len = token.len < 15 ? token.len : 15;
    memcpy(&op_buf[0], token.str, len);
    op_buf[len] = 0;
    
    if (is_compound_assign(&op_buf[0], &op_kind)) {
      token = token.next;
      Node* rhs = parse_assign();
      check_mutable_lvalue(lhs);
      char[16] base_op;
      memcpy(&base_op[0], &op_buf[0], len - 1);
      base_op[len - 1] = 0;
      if (lhs.kind == NodeKind.NK_index) {
        Node* iop_call = try_lower_struct_op("opIndexOpAssign", &base_op[0], lhs.lhs, rhs, lhs.rhs);
        if (iop_call) return iop_call;
      }
      Node* op_call = try_lower_struct_op("opOpAssign", &base_op[0], lhs, rhs);
      if (op_call) return op_call;
      Node* binop = new_node_binop(op_kind, lhs, rhs);
      return new_node_binop(NodeKind.NK_assign, lhs, binop);
    }
  }
  
  if (consume("=")) {
    Node* rhs = parse_assign();
    check_mutable_lvalue(lhs);
    Type lhs_qt;
    if (infer_expr_type(lhs, &lhs_qt)) check_qualifier_compat(&lhs_qt, rhs);
    if (lhs.kind == NodeKind.NK_index) {
      Node* ia_call = try_lower_struct_op("opIndexAssign", null, lhs.lhs, rhs, lhs.rhs);
      if (ia_call) return ia_call;
      Node* idx_ref = try_lower_struct_op("opIndex", null, lhs.lhs, lhs.rhs);
      if (idx_ref) return new_node_binop(NodeKind.NK_assign, idx_ref, rhs);
    }
    Type lhs_at;
    Type rhs_at;
    bool same_struct = infer_expr_type(lhs, &lhs_at) && infer_expr_type(rhs, &rhs_at) &&
                       lhs_at.ptr_depth == 0 && rhs_at.ptr_depth == 0 &&
                       !lhs_at.is_slice && !rhs_at.is_slice &&
                       lhs_at.name != null && rhs_at.name != null &&
                       strcmp(lhs_at.name, rhs_at.name) == 0;
    if (!same_struct) {
      Node* oa_call = try_lower_struct_op("opAssign", null, lhs, rhs);
      if (oa_call) return oa_call;
    }
    lhs = new_node_binop(NodeKind.NK_assign, lhs, rhs);
  }
  return lhs;
}

unittest {
  init_types();
  user_input = cast(char*) "x += 42;";
  token = tokenize(user_input);
  Node* ca = stmt();
  assert(ca != null);
  assert(ca.kind == NodeKind.NK_assign);
  assert(ca.lhs.kind == NodeKind.NK_lvar);
  assert(strncmp(ca.lhs.ident.str, "x", 1) == 0);
  assert(ca.rhs.kind == NodeKind.NK_add);
  assert(ca.rhs.lhs.kind == NodeKind.NK_lvar);
  assert(strncmp(ca.rhs.lhs.ident.str, "x", 1) == 0);
  assert(ca.rhs.rhs.kind == NodeKind.NK_num && ca.rhs.rhs.val == 42);

}

/**
 * Parses an expression.
 * EBNF: expr = assign
 */
Node* expr() {
  return parse_assign();
}

// EBNF: stmt = expr ";"
//            | "{" stmt* "}"
//            | "if" "(" expr ")" stmt ("else" stmt)?
//            | "while" "(" expr ")" stmt
//            | "for" "(" expr? ";" expr? ";" expr? ")" stmt
//            | "return" expr ";"
//            | Type ident ( "=" expr )? ";"
Token* skip_balanced_tokens(Token* tok, char open, char close) {
  if (!tok || tok.len != 1 || tok.str[0] != open) return tok;
  int nest = 1;
  tok = tok.next;
  while (tok && tok.kind != TokenKind.TK_eof && nest > 0) {
    if (tok.len == 1 && tok.str[0] == open) nest++;
    else if (tok.len == 1 && tok.str[0] == close) nest--;
    tok = tok.next;
  }
  return tok;
}

Token* skip_ptr_stars(Token* tok) {
  while (tok && tok.len == 1 && tok.str[0] == '*') {
    tok = tok.next;
  }
  return tok;
}

/**
 * Checks if the upcoming tokens look like a variable declaration statement.
 * Returns: true if it is a declaration, false otherwise.
 */
bool is_decl_statement() {
  if (token && token.len == 4 && strncmp(token.str, "auto", 4) == 0) {
    Token* t = token.next;
    if (t && t.kind == TokenKind.TK_identifier && t.next && t.next.len == 1 && t.next.str[0] == '=') {
      return true;
    }
  }
  Token* tok = token;
  bool has_type_name = false;
  bool had_qual = false;
  while (tok && (is_type_qualifier(tok.str, tok.len) ||
                 (tok.len == 6 && strncmp(tok.str, "extern", 6) == 0))) {
    if (is_type_qualifier(tok.str, tok.len)) had_qual = true;
    if (tok.next && tok.next.len == 1 && tok.next.str[0] == '(') {
      Token* type_tok = tok.next.next;
      if (type_tok && is_type_name(type_tok.str, type_tok.len)) has_type_name = true;
      tok = skip_balanced_tokens(tok.next, '(', ')');
    } else {
      tok = tok.next;
    }
  }
  if (had_qual && !has_type_name && tok) {
    if (tok.len == 4 && strncmp(tok.str, "auto", 4) == 0 && tok.next &&
        tok.next.kind == TokenKind.TK_identifier && tok.next.next &&
        tok.next.next.len == 1 && tok.next.next.str[0] == '=') {
      return true;
    }
    if (tok.kind == TokenKind.TK_identifier && tok.next && tok.next.len == 1 && tok.next.str[0] == '=') {
      return true;
    }
  }
  if (!has_type_name) {
    if (!tok || !is_type_start(tok)) return false;
    if (tok.len == 6 && strncmp(tok.str, "typeof", 6) == 0 && tok.next && tok.next.len == 1 && tok.next.str[0] == '(') {
      tok = skip_balanced_tokens(tok.next, '(', ')');
    } else {
      tok = tok.next;
      if (tok && tok.len == 1 && tok.str[0] == '!') {
        tok = tok.next;
        if (tok && tok.len == 1 && tok.str[0] == '(') {
          tok = skip_balanced_tokens(tok, '(', ')');
        } else if (tok) {
          tok = skip_ptr_stars(tok.next);
        }
        while (tok && tok.len == 1 && tok.str[0] == '.' && tok.next && tok.next.kind == TokenKind.TK_identifier) {
          tok = tok.next.next;
        }
      }
    }
  }
  tok = skip_ptr_stars(tok);
  if (tok && ((tok.len == 8 && strncmp(tok.str, "function", 8) == 0) ||
              (tok.len == 8 && strncmp(tok.str, "delegate", 8) == 0))) {
    tok = skip_balanced_tokens(tok.next, '(', ')');
    while (tok && ((tok.len == 7 && strncmp(tok.str, "nothrow", 7) == 0) ||
                   (tok.len == 4 && strncmp(tok.str, "pure", 4) == 0) ||
                   (tok.len == 1 && tok.str[0] == '@'))) {
      if (tok.len == 1 && tok.str[0] == '@') {
        tok = tok.next;
        if (tok) tok = tok.next;
      } else {
        tok = tok.next;
      }
    }
    tok = skip_ptr_stars(tok);
  }
  while (tok && tok.len == 1 && tok.str[0] == '[') {
    tok = skip_balanced_tokens(tok, '[', ']');
  }
  return tok && tok.kind == TokenKind.TK_identifier;
}

unittest {
  init_types();
  user_input = cast(char*) "int x = 1;"; token = tokenize(user_input); assert(is_decl_statement());
  user_input = cast(char*) "auto y = 2;"; token = tokenize(user_input); assert(is_decl_statement());
  user_input = cast(char*) "const z = 3;"; token = tokenize(user_input); assert(is_decl_statement());
  user_input = cast(char*) "const auto w = 4;"; token = tokenize(user_input); assert(is_decl_statement());
  user_input = cast(char*) "const(int)*[4] arr;"; token = tokenize(user_input); assert(is_decl_statement());
  user_input = cast(char*) "int function(int) fp;"; token = tokenize(user_input); assert(is_decl_statement());
  user_input = cast(char*) "x = 1;"; token = tokenize(user_input); assert(!is_decl_statement());
}

int foreach_counter = 0;

char* make_unique_name(const(char)* base) {
  char[128] buf;
  sprintf(&buf[0], "%s_%d", base, foreach_counter++);
  char* res = cast(char*) calloc(1, strlen(&buf[0]) + 1);
  strcpy(res, &buf[0]);
  return res;
}

Token* make_fake_token(const(char)* name) {
  Token* t = alloc_one!Token();
  t.kind = TokenKind.TK_identifier;
  t.str = cast(char*) name;
  t.len = cast(int) strlen(name);
  return t;
}

struct UnpackPattern {
  bool is_nested = false;
  bool is_ref = false;
  Type explicit_type;
  Token* name_tok = null;
  UnpackPattern*[16] children;
  int child_count = 0;
}

/// Returns true if `token` begins a tuple/struct unpacking declaration:
/// `auto (a, b) = expr;` or `(int a, double b) = expr;` or `(auto a, b) = expr;`.
bool is_unpack_decl_start() {
  if (tok_eq(token, "auto") && token.next && token.next.kind == TokenKind.TK_reserved && tok_eq(token.next, "(")) {
    Token* after = skip_balanced_tokens(token.next, '(', ')');
    return after != null && after.kind == TokenKind.TK_reserved && tok_eq(after, "=");
  }
  if (token.kind == TokenKind.TK_reserved && tok_eq(token, "(")) {
    Token* after = skip_balanced_tokens(token, '(', ')');
    if (!after || after.kind != TokenKind.TK_reserved || !tok_eq(after, "=")) return false;
    // Distinguish `(int a, double b) = ...` / `(a, b) = ...` from `(x) = 1;`
    int depth = 0;
    for (Token* c = token.next; c && c != after; c = c.next) {
      if (c.kind == TokenKind.TK_reserved && c.len == 1 && c.str[0] == '(') depth++;
      else if (c.kind == TokenKind.TK_reserved && c.len == 1 && c.str[0] == ')') {
        if (depth == 0) break;
        depth--;
      } else if (depth == 0 && c.kind == TokenKind.TK_reserved && c.len == 1 && c.str[0] == ',') {
        return true;
      }
    }
    Token* inner = token.next;
    if (inner && (tok_eq(inner, "auto") || tok_eq(inner, "ref") ||
                  is_type_name(inner.str, inner.len) || is_type_qualifier(inner.str, inner.len))) {
      return true;
    }
  }
  return false;
}

/// Parses a recursive unpacking pattern `(a, (b, c), ref d)` into an `UnpackPattern` tree.
UnpackPattern* parse_unpack_pattern(bool default_auto) {
  UnpackPattern* pat = alloc_one!UnpackPattern();
  pat.is_nested = true;
  expect("(");
  while (!consume(")")) {
    assert(pat.child_count < 16, "too many unpacking bindings");
    if (is_token("(")) {
      pat.children[pat.child_count++] = parse_unpack_pattern(default_auto);
    } else {
      UnpackPattern* leaf = alloc_one!UnpackPattern();
      leaf.is_ref = consume("ref");
      if (consume("auto")) {
        leaf.explicit_type.name = null;
      } else if (is_type_name(token.str, token.len) || is_type_qualifier(token.str, token.len) || is_type_start(token)) {
        Token* cp = token;
        Type t;
        parse_type(&t);
        if (token.kind == TokenKind.TK_identifier && token.next &&
            (tok_eq(token.next, ",") || tok_eq(token.next, ")"))) {
          leaf.explicit_type = t;
        } else {
          token = cp;
        }
      }
      leaf.name_tok = expect_ident();
      pat.children[pat.child_count++] = leaf;
    }
    consume(",");
  }
  return pat;
}

bool unpack_has_ref(UnpackPattern* pat) {
  if (!pat) return false;
  if (!pat.is_nested) return pat.is_ref;
  for (int i = 0; i < pat.child_count; i++) {
    if (unpack_has_ref(pat.children[i])) return true;
  }
  return false;
}

/// Emits desugared `NK_var_decl` statements unpacking `src_expr` (of type `src_t`) into `pat`.
void emit_unpack_stmts(UnpackPattern* pat, Node* src_expr, Type* src_t, NodeList** stmts_tail) {
  Node* base_expr = src_expr;
  bool keep_direct = (src_expr.kind == NodeKind.NK_lvar || src_expr.kind == NodeKind.NK_dot ||
                      src_expr.kind == NodeKind.NK_index || src_expr.kind == NodeKind.NK_deref);
  if (!keep_direct) {
    char* tmp_name = make_unique_name("__unpack");
    Token* tmp_tok = make_fake_token(tmp_name);
    Node* tmp_decl = new_node(NodeKind.NK_var_decl);
    tmp_decl.type = *src_t;
    tmp_decl.ident = tmp_tok;
    tmp_decl.lhs = src_expr;
    *stmts_tail = push_back(*stmts_tail, tmp_decl);
    register_parse_local(tmp_name, src_t);
    base_expr = new_node(NodeKind.NK_lvar);
    base_expr.ident = tmp_tok;
  }

  if (src_t.array_dims > 0) {
    if (pat.child_count != src_t.array_sizes[0]) {
      error("unpacking element count does not match static array length");
    }
    Type elem_t = *src_t;
    elem_t.array_dims = src_t.array_dims - 1;
    for (int d = 0; d < elem_t.array_dims; d++) elem_t.array_sizes[d] = src_t.array_sizes[d + 1];
    for (int j = 0; j < pat.child_count; j++) {
      UnpackPattern* ch = pat.children[j];
      Node* idx = new_node(NodeKind.NK_index);
      idx.lhs = base_expr;
      idx.rhs = new_node_num(j);
      if (ch.is_nested) {
        emit_unpack_stmts(ch, idx, &elem_t, stmts_tail);
      } else if (!tok_eq(ch.name_tok, "_")) {
        Type bt = ch.explicit_type.name != null ? ch.explicit_type : elem_t;
        bt.is_ref = ch.is_ref;
        Node* decl = new_node(NodeKind.NK_var_decl);
        decl.type = bt;
        decl.ident = ch.name_tok;
        if (ch.is_ref) {
          Node* addr_n = new_node(NodeKind.NK_addr);
          addr_n.lhs = idx;
          decl.lhs = addr_n;
        } else {
          decl.lhs = idx;
        }
        *stmts_tail = push_back(*stmts_tail, decl);
        register_parse_local(dup_tok_str(ch.name_tok), &bt);
      }
    }
    return;
  }

  StructType* st = (src_t.ptr_depth == 0 && !src_t.is_slice && src_t.name != null) ? find_struct(src_t.name) : null;
  if (!st) error("unpacking requires a struct, Tuple, or static array");
  if (pat.child_count != st.members_count) {
    error("unpacking element count does not match struct/Tuple field count");
  }
  for (int j = 0; j < pat.child_count; j++) {
    UnpackPattern* ch = pat.children[j];
    Member* m = &st.members[j];
    Node* dot = new_node(NodeKind.NK_dot);
    dot.lhs = base_expr;
    dot.ident = make_fake_token(m.name);
    if (ch.is_nested) {
      emit_unpack_stmts(ch, dot, &m.type, stmts_tail);
    } else if (!tok_eq(ch.name_tok, "_")) {
      Type bt = ch.explicit_type.name != null ? ch.explicit_type : m.type;
      bt.is_ref = ch.is_ref;
      Node* decl = new_node(NodeKind.NK_var_decl);
      decl.type = bt;
      decl.ident = ch.name_tok;
      if (ch.is_ref) {
        Node* addr_n = new_node(NodeKind.NK_addr);
        addr_n.lhs = dot;
        decl.lhs = addr_n;
      } else {
        decl.lhs = dot;
      }
      *stmts_tail = push_back(*stmts_tail, decl);
      register_parse_local(dup_tok_str(ch.name_tok), &bt);
    }
  }
}

/// Parses a structured binding declaration `auto (a, b) = rhs;` or `(int a, double b) = rhs;`.
Node* parse_unpack_decl() {
  bool default_auto = consume("auto");
  UnpackPattern* pat = parse_unpack_pattern(default_auto);
  expect("=");
  Node* rhs = expr();
  expect(";");
  Type src_t;
  if (!infer_expr_type(rhs, &src_t)) {
    error("cannot infer type of right-hand side in unpacking declaration");
  }
  Node* blk = new_empty_block();
  NodeList* tail = &blk.statements;
  emit_unpack_stmts(pat, rhs, &src_t, &tail);
  return blk;
}

unittest {
  init_types();
  user_input = cast(char*) "struct UnpackP { int x; double y; } void unpack_ut() { UnpackP p; auto (a, b) = p; (int c, double d) = p; auto (ref rx, _) = p; }";
  token = tokenize(user_input);
  program();
  Node* fn = null;
  for (int i = 0; code[i] != null; i++) {
    if (code[i].kind == NodeKind.NK_defun && tok_eq(code[i].ident, "unpack_ut")) {
      fn = code[i];
      break;
    }
  }
  assert(fn != null);
  NodeList* st = &fn.then.statements;
  // stmt 0: UnpackP p;
  assert(st.value.kind == NodeKind.NK_var_decl);
  // stmt 1: auto (a, b) = p; -> block with 2 var decls
  st = st.next;
  assert(st.value.kind == NodeKind.NK_block);
  assert(st.value.statements.value.kind == NodeKind.NK_var_decl);
  assert(tok_eq(st.value.statements.value.ident, "a"));
  assert(tok_eq(st.value.statements.next.value.ident, "b"));
  // stmt 2: (int c, double d) = p; -> block with 2 typed var decls
  st = st.next;
  assert(st.value.kind == NodeKind.NK_block);
  assert(tok_eq(st.value.statements.value.ident, "c"));
  assert(strcmp(st.value.statements.value.type.name, "int") == 0);
  assert(tok_eq(st.value.statements.next.value.ident, "d"));
  assert(strcmp(st.value.statements.next.value.type.name, "double") == 0);
  // stmt 3: auto (ref rx, _) = p; -> block with 1 ref var decl (discard `_` skipped)
  st = st.next;
  assert(st.value.kind == NodeKind.NK_block);
  assert(tok_eq(st.value.statements.value.ident, "rx"));
  assert(st.value.statements.value.type.is_ref);
  assert(st.value.statements.value.lhs.kind == NodeKind.NK_addr);
  assert(st.value.statements.next == null || st.value.statements.next.value == null);
}

/// Infers the element type of a `foreach` aggregate (slice, static array, or range struct).
bool infer_foreach_elem_type(Node* start_expr, bool is_reverse, Type* out_elem_t) {
  Type agg_t;
  if (!infer_expr_type(start_expr, &agg_t)) return false;
  if (agg_t.is_slice) {
    *out_elem_t = agg_t;
    out_elem_t.is_slice = false;
    return true;
  }
  if (agg_t.array_dims > 0) {
    *out_elem_t = agg_t;
    out_elem_t.array_dims = agg_t.array_dims - 1;
    for (int d = 0; d < out_elem_t.array_dims; d++) out_elem_t.array_sizes[d] = agg_t.array_sizes[d + 1];
    return true;
  }
  if (agg_t.name != null && find_struct(agg_t.name) != null) {
    Token ftok;
    ftok.str = cast(char*) (is_reverse ? "back" : "front");
    ftok.len = is_reverse ? 4 : 5;
    if (find_method_return_type(agg_t.name, &ftok, out_elem_t)) return true;
    *out_elem_t = agg_t;
    return true;
  }
  return false;
}

Node* parse_foreach() {
  bool is_reverse = consume("foreach_reverse");
  if (!is_reverse) expect("foreach");
  expect("(");
  
  Type type1;
  type1.name = "auto";
  type1.ptr_depth = 0;
  type1.array_dims = 0;
  type1.is_slice = false;
  type1.is_ref = false;
  type1.fn_type_id = 0;
  
  bool is_ref1 = consume("ref");
  UnpackPattern* unpack_pat = null;
  
  Token* ident1 = null;
  if (is_token("(")) {
    unpack_pat = parse_unpack_pattern(true);
    if (unpack_has_ref(unpack_pat)) is_ref1 = true;
    ident1 = make_fake_token(make_unique_name("__fe_unpack"));
  } else if (is_type_name(token.str, token.len) || is_type_start(token)) {
    Token* checkpoint = token;
    Type t;
    parse_type(&t);
    Token* id = consume_ident();
    if (id && (is_token(",") || is_token(";"))) {
      type1 = t;
      ident1 = id;
    } else {
      token = checkpoint;
      ident1 = consume_ident();
      if (!ident1) error_at(token.str, "identifier expected in foreach");
    }
  } else {
    ident1 = consume_ident();
    if (!ident1) error_at(token.str, "identifier expected in foreach");
  }
  
  Token* ident2 = null;
  Type type2;
  type2.name = "auto";
  
  bool is_ref2 = false;
  if (consume(",")) {
    is_ref2 = consume("ref");
    if (is_token("(")) {
      unpack_pat = parse_unpack_pattern(true);
      if (unpack_has_ref(unpack_pat)) is_ref2 = true;
      ident2 = make_fake_token(make_unique_name("__fe_unpack"));
    } else if (is_type_name(token.str, token.len) || is_type_start(token)) {
      Token* checkpoint = token;
      Type t;
      parse_type(&t);
      Token* id = consume_ident();
      if (id && is_token(";")) {
        type2 = t;
        ident2 = id;
      } else {
        token = checkpoint;
        ident2 = consume_ident();
        if (!ident2) error_at(token.str, "identifier expected in foreach");
      }
    } else {
      ident2 = consume_ident();
      if (!ident2) error_at(token.str, "identifier expected in foreach");
    }
  }
  
  expect(";");
  Node* start_expr = expr();
  
  bool is_range = false;
  Node* end_expr = null;
  if (consume("..")) {
    is_range = true;
    end_expr = expr();
  }
  expect(")");
  Type elem_t;
  bool has_elem_t = !is_range && infer_foreach_elem_type(start_expr, is_reverse, &elem_t);
  int saved_fe_locals = parse_locals_count;
  Node* loop_body = null;
  if (unpack_pat != null) {
    Node* wrapped = new_empty_block();
    NodeList* wtail = &wrapped.statements;
    Node* fe_lvar = new_node(NodeKind.NK_lvar);
    fe_lvar.ident = ident2 ? ident2 : ident1;
    emit_unpack_stmts(unpack_pat, fe_lvar, &elem_t, &wtail);
    Node* raw_body = stmt();
    wtail = push_back(wtail, raw_body);
    loop_body = wrapped;
  } else {
    Token* elem_id = ident2 ? ident2 : ident1;
    if (elem_id != null) {
      Type* reg_tp = ident2 ? &type2 : &type1;
      if (reg_tp.name != null && strcmp(reg_tp.name, "auto") == 0 && has_elem_t) {
        reg_tp = &elem_t;
      }
      if (reg_tp.name != null && strcmp(reg_tp.name, "auto") != 0) {
        register_parse_local(dup_tok_str(elem_id), reg_tp);
      }
    }
    loop_body = stmt();
  }
  parse_locals_count = saved_fe_locals;
  
  if (is_range) {
    Node* idx_decl = new_node(NodeKind.NK_var_decl);
    idx_decl.type = type1;
    idx_decl.ident = ident1;
    
    if (!is_reverse) {
      idx_decl.lhs = start_expr;
    } else {
      Node* one_node = new_node(NodeKind.NK_num);
      one_node.val = 1;
      
      Node* init_sub = new_node(NodeKind.NK_sub);
      init_sub.lhs = end_expr;
      init_sub.rhs = one_node;
      idx_decl.lhs = init_sub;
    }
    
    Node* cond_node = null;
    if (!is_reverse) {
      Node* idx_var_cond = new_node(NodeKind.NK_lvar);
      idx_var_cond.ident = ident1;
      
      cond_node = new_node(NodeKind.NK_lt_op);
      cond_node.lhs = idx_var_cond;
      cond_node.rhs = end_expr;
    } else {
      Node* idx_var_cond = new_node(NodeKind.NK_lvar);
      idx_var_cond.ident = ident1;
      
      cond_node = new_node(NodeKind.NK_le);
      cond_node.lhs = start_expr;
      cond_node.rhs = idx_var_cond;
    }
    
    Node* idx_var_adv = new_node(NodeKind.NK_lvar);
    idx_var_adv.ident = ident1;
    
    Node* advance_node = new_node(!is_reverse ? NodeKind.NK_post_inc : NodeKind.NK_post_dec);
    advance_node.lhs = idx_var_adv;
    
    Node* for_node = new_node(NodeKind.NK_for_);
    for_node.begin = null;
    for_node.cond = cond_node;
    for_node.advance = advance_node;
    for_node.then = loop_body;
    
    Node* outer_block = new_node(NodeKind.NK_block);
    NodeList* outer_stmts = &outer_block.statements;
    outer_stmts = push_back(outer_stmts, idx_decl);
    outer_stmts = push_back(outer_stmts, for_node);
    
    return outer_block;
  }
  
  Node* node = new_node(NodeKind.NK_foreach);
  node.lhs = start_expr;
  node.then = loop_body;
  node.val = is_reverse ? 1 : 0;
  node.ident = ident2 ? ident2 : ident1;
  node.type = ident2 ? type2 : type1;
  node.type.is_ref = ident2 ? is_ref2 : is_ref1;
  if (ident2) {
    node.params[0] = ident1;
    node.params_types[0] = type1;
    node.params_types[0].is_ref = is_ref1;
  } else {
    node.params[0] = null;
  }
  node.params[1] = make_fake_token(make_unique_name("__foreach_agg"));
  node.params[2] = make_fake_token(make_unique_name("__foreach_len"));
  node.params[3] = make_fake_token(make_unique_name("__foreach_i"));
  return node;
}

unittest {
  init_types();
  user_input = cast(char*) "foreach (ref x; arr) { x = 1; }";
  token = tokenize(user_input);
  Node* fe_ref = stmt();
  assert(fe_ref != null && fe_ref.kind == NodeKind.NK_foreach);
  assert(fe_ref.val == 0);
  assert(fe_ref.params[0] == null);
  assert(fe_ref.type.is_ref);
  assert(fe_ref.ident != null && fe_ref.ident.len == 1 && strncmp(fe_ref.ident.str, "x", 1) == 0);
  assert(fe_ref.lhs != null && fe_ref.lhs.kind == NodeKind.NK_lvar);

  user_input = cast(char*) "struct RefPt { int x; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "foreach (i, ref RefPt p; arr) { p.x = 2; }";
  token = tokenize(user_input);
  Node* fe_ref2 = stmt();
  assert(fe_ref2 != null && fe_ref2.kind == NodeKind.NK_foreach);
  assert(fe_ref2.val == 0);
  assert(fe_ref2.params[0] != null && !fe_ref2.params_types[0].is_ref);
  assert(fe_ref2.type.is_ref);
  assert(strcmp(fe_ref2.type.name, "RefPt") == 0);

  // Test foreach_reverse parsing (NK_foreach)
  user_input = cast(char*) "foreach_reverse (v; rng) { v = 3; }";
  token = tokenize(user_input);
  Node* fe_rev = stmt();
  assert(fe_rev != null && fe_rev.kind == NodeKind.NK_foreach);
  assert(fe_rev.val == 1);
  assert(!fe_rev.type.is_ref);
  assert(fe_rev.params[0] == null);

}

/**
 * Parses a statement.
 * EBNF: stmt = expr ";" | "{" stmt* "}" | "if" "(" expr ")" stmt ("else" stmt)? | "while" "(" expr ")" stmt | "for" "(" expr? ";" expr? ";" expr? ")" stmt | "return" expr ";" | Type ident ( "=" expr )? ";"
 */
Node* new_empty_block() {
  Node* dummy = alloc_one!Node();
  dummy.kind = NodeKind.NK_block;
  return dummy;
}

Node* parse_scope_stmt() {
  if (!is_token("(")) {
    if (token.kind == TokenKind.TK_identifier && !is_type_name(token.str, token.len) &&
        token.next && token.next.len == 1 && token.next.str[0] == '=') {
      Token* ident = consume_ident();
      Node* node = new_node(NodeKind.NK_var_decl);
      node.type.name = "auto";
      node.ident = ident;
      expect("=");
      node.lhs = expr();
      expect(";");
      return node;
    }
    return parse_var_decl_stmt(false);
  }
  expect("(");
  Token* tok = consume_ident();
  if (!tok) error_at(token.str, "expected exit, success, or failure in scope(...)");
  if (!(tok.len == 4 && strncmp(tok.str, "exit", 4) == 0)) {
    error_at(tok.str, "only scope(exit) is supported under betterC");
  }
  expect(")");
  Node* node = new_node(NodeKind.NK_scope_exit);
  node.lhs = stmt();
  return node;
}

Node* parse_var_decl_stmt(bool is_static_local) {
  Type t;
  int leading_quals = 0;
  Token* saved_q = token;
  while (token && is_type_qualifier(token.str, token.len) &&
         !(token.next && token.next.len == 1 && token.next.str[0] == '(')) {
    leading_quals |= consume_qualifier_bit();
  }
  bool is_inferred_decl = consume("auto") ||
    (leading_quals != 0 && token && token.kind == TokenKind.TK_identifier &&
     token.next && token.next.len == 1 && token.next.str[0] == '=');
  if (is_inferred_decl) {
    t.name = "auto";
    t.ptr_depth = 0;
    t.array_dims = 0;
    t.is_slice = false;
    t.is_ref = false;
    t.fn_type_id = 0;
    t.qualifiers = leading_quals;
    t.elem_qualifiers = leading_quals;
  } else {
    token = saved_q;
    parse_type(&t);
  }
  Token* ident = consume_ident();
  if (!ident) {
    error_at(token.str, is_static_local ? "variable name expected after static" : "variable name expected");
  }
  Node* node = new_node(NodeKind.NK_var_decl);
  node.type = t;
  node.ident = ident;
  node.is_static = is_static_local;
  if (consume("=")) {
    node.lhs = expr();
    if (strcmp(node.type.name, "auto") != 0) {
      check_qualifier_compat(&node.type, node.lhs);
    }
  }
  expect(";");
  char* vname = cast(char*) calloc(1, ident.len + 1);
  memcpy(vname, ident.str, ident.len);
  if (strcmp(node.type.name, "auto") == 0 && node.lhs != null) {
    Type inf_t;
    if (infer_expr_type(node.lhs, &inf_t)) {
      inf_t.qualifiers |= node.type.qualifiers;
      if (inf_t.ptr_depth > 0 || inf_t.is_slice || inf_t.array_dims > 0) {
        inf_t.elem_qualifiers |= node.type.qualifiers;
      }
      register_parse_local(vname, &inf_t);
    } else {
      register_parse_local(vname, &node.type);
    }
  } else {
    register_parse_local(vname, &node.type);
  }
  return node;
}

unittest {
  init_types();
  user_input = cast(char*) "int x = 42;";
  token = tokenize(user_input);
  Node* node = stmt();
  assert(node != null);
  assert(node.kind == NodeKind.NK_var_decl);
  assert(strncmp(node.ident.str, "x", node.ident.len) == 0);
  assert(strcmp(node.type.name, "int") == 0);
  assert(node.lhs.kind == NodeKind.NK_num);
  assert(node.lhs.val == 42);

}

unittest {
  init_types();
  user_input = cast(char*) "auto val = 123;";
  token = tokenize(user_input);
  Node* auto_node = stmt();
  assert(auto_node != null && auto_node.kind == NodeKind.NK_var_decl);
  assert(strcmp(auto_node.type.name, "auto") == 0);

}

Node* parse_static_stmt() {
  if (token.next && token.next.len == 6 && strncmp(token.next.str, "assert", 6) == 0) {
    parse_static_assert();
    return new_empty_block();
  }
  if (token.next && token.next.len == 2 && strncmp(token.next.str, "if", 2) == 0) {
    return parse_static_if(false);
  }
  if (token.next && token.next.len == 7 && strncmp(token.next.str, "foreach", 7) == 0) {
    return parse_static_foreach(false);
  }
  expect("static");
  return parse_var_decl_stmt(true);
}

unittest {
  init_types();
  user_input = cast(char*) "static int counter = 10;";
  token = tokenize(user_input);
  Node* sl = stmt();
  assert(sl != null && sl.kind == NodeKind.NK_var_decl);
  assert(sl.is_static);
  assert(strcmp(sl.type.name, "int") == 0);
  assert(sl.lhs != null && sl.lhs.kind == NodeKind.NK_num && sl.lhs.val == 10);

}

Node* parse_block_stmt() {
  Node* block_node = new_empty_block();
  NodeList* stmts = &block_node.statements;
  while (!consume("}")) {
    stmts = push_back(stmts, stmt());
  }
  return block_node;
}

Node* parse_switch_stmt() {
  Node* node = new_node(NodeKind.NK_switch_);
  expect("(");
  node.lhs = expr();
  expect(")");
  node.rhs = stmt();
  if (node.rhs && node.rhs.kind == NodeKind.NK_block) {
    bool in_case = false;
    bool has_stmt = false;
    for (NodeList* curr = &node.rhs.statements; curr; curr = curr.next) {
      if (!curr.value) continue;
      if (curr.value.kind == NodeKind.NK_case_ || curr.value.kind == NodeKind.NK_default_) {
        if (in_case && has_stmt) {
          error_at(token.str, "switch case fallthrough is disallowed; case must end with break, return, or continue");
        }
        in_case = true;
        has_stmt = false;
      } else if (curr.value.kind == NodeKind.NK_break_ || curr.value.kind == NodeKind.NK_return_ ||
                 curr.value.kind == NodeKind.NK_continue_ || curr.value.kind == NodeKind.NK_goto) {
        in_case = false;
        has_stmt = false;
      } else if (in_case) {
        has_stmt = true;
      }
    }
    if (in_case && has_stmt) {
      error_at(token.str, "switch case fallthrough is disallowed; last case must end with break, return, or continue");
    }
  }
  return node;
}

unittest {
  init_types();
  user_input = cast(char*) "switch (x) { case 1: break; default: break; }";
  token = tokenize(user_input);
  Node* sw_node = stmt();
  assert(sw_node != null);
  assert(sw_node.kind == NodeKind.NK_switch_);

}

Node* parse_if_stmt() {
  Node* node = new_node(NodeKind.NK_if_);
  expect("(");
  node.cond = expr();
  check_not_assign(node.cond, "assignment cannot be used as a condition");
  expect(")");
  node.then = stmt();
  if (consume("else")) {
    node.else_ = stmt();
  }
  return node;
}

Node* parse_while_stmt() {
  Node* node = new_node(NodeKind.NK_while_);
  expect("(");
  node.cond = expr();
  check_not_assign(node.cond, "assignment cannot be used as a condition");
  expect(")");
  node.then = stmt();
  return node;
}

Node* parse_do_while_stmt() {
  Node* node = new_node(NodeKind.NK_do_while);
  node.then = stmt();
  expect("while");
  expect("(");
  node.cond = expr();
  check_not_assign(node.cond, "assignment cannot be used as a condition");
  expect(")");
  expect(";");
  return node;
}

unittest {
  init_types();
  user_input = cast(char*) "do { x = x + 1; } while (x < 5);";
  token = tokenize(user_input);
  Node* dw = stmt();
  assert(dw != null && dw.kind == NodeKind.NK_do_while);
  assert(dw.then != null && dw.then.kind == NodeKind.NK_block);
  assert(dw.cond != null && dw.cond.kind == NodeKind.NK_lt_op);

}

Node* parse_for_stmt() {
  Node* node = new_node(NodeKind.NK_for_);
  expect("(");
  if (!consume(";")) {
    if (is_decl_statement()) {
      Type t;
      parse_type(&t);
      Token* ident = consume_ident();
      Node* decl = new_node(NodeKind.NK_var_decl);
      decl.type = t;
      decl.ident = ident;
      if (consume("=")) decl.lhs = expr();
      node.begin = decl;
    } else {
      node.begin = expr();
    }
    expect(";");
  }
  if (!consume(";")) {
    node.cond = expr();
    expect(";");
  }
  if (!consume(")")) {
    node.advance = expr();
    expect(")");
  }
  node.then = stmt();
  return node;
}

Node* stmt() {
  if (consume("scope")) return parse_scope_stmt();
  if (is_token("alias")) { parse_alias(); return new_empty_block(); }
  if (is_token("enum")) { parse_enum(); return new_empty_block(); }
  if (is_token("static")) return parse_static_stmt();
  if (is_token("version")) return parse_version(false);
  if (is_token("debug")) return parse_debug(false);
  if (consume("{")) return parse_block_stmt();
  if (is_unpack_decl_start()) return parse_unpack_decl();
  if (is_decl_statement()) return parse_var_decl_stmt(false);
  if (consume("assert")) {
    Node* node = new_node(NodeKind.NK_assert_);
    expect("(");
    node.cond = expr();
    if (consume(",")) expr();
    expect(")");
    expect(";");
    return node;
  }
  if (consume("continue")) { expect(";"); return new_node(NodeKind.NK_continue_); }
  if (consume("break")) { expect(";"); return new_node(NodeKind.NK_break_); }
  if (consume("goto")) {
    Token* lbl = consume_ident();
    if (!lbl) error_at(token.str, "label name expected after goto");
    expect(";");
    Node* node = new_node(NodeKind.NK_goto);
    node.ident = lbl;
    return node;
  }
  if (token.kind == TokenKind.TK_identifier && token.next &&
      token.next.kind == TokenKind.TK_reserved && token.next.len == 1 && token.next.str[0] == ':') {
    Token* lbl = consume_ident();
    expect(":");
    Node* node = new_node(NodeKind.NK_label);
    node.ident = lbl;
    return node;
  }
  if (consume("return")) {
    Node* node = new_node(NodeKind.NK_return_);
    if (!consume(";")) { node.lhs = expr(); expect(";"); }
    return node;
  }
  if (tok_eq(token, "final") && token.next && tok_eq(token.next, "switch")) {
    token = token.next.next;
    return parse_switch_stmt();
  }
  if (tok_eq(token, "with") && token.next && tok_eq(token.next, "(")) {
    token = token.next;
    expect("(");
    bool pushed_enum = false;
    bool pushed_struct = false;
    if (token.kind == TokenKind.TK_identifier && token.next && tok_eq(token.next, ")")) {
      Token* wtok = consume_ident();
      EnumInfo* wei = find_enum(dup_tok_str(wtok));
      if (wei && active_with_enums_count < 16) {
        active_with_enums[active_with_enums_count++] = wei;
        pushed_enum = true;
      } else {
        Type wvt;
        if (find_parse_var(wtok, &wvt)) {
          StructType* wst = find_struct(wvt.name);
          if (wst && active_with_structs_count < 16) {
            active_with_structs[active_with_structs_count].var_tok = wtok;
            active_with_structs[active_with_structs_count].st = wst;
            active_with_structs_count++;
            pushed_struct = true;
          }
        }
      }
    } else {
      expr();
    }
    expect(")");
    scope(exit) {
      if (pushed_enum) active_with_enums_count--;
      if (pushed_struct) active_with_structs_count--;
    }
    return stmt();
  }
  if (consume("switch")) return parse_switch_stmt();
  if (consume("case")) {
    Node* node = new_node(NodeKind.NK_case_);
    if (token.kind == TokenKind.TK_str_literal) {
      node.ident = token;
      token = token.next;
    } else {
      node.val = eval_const_expr(expr());
    }
    expect(":");
    return node;
  }
  if (consume("default")) { expect(":"); return new_node(NodeKind.NK_default_); }
  if (consume("if")) return parse_if_stmt();
  if (consume("while")) return parse_while_stmt();
  if (consume("do")) return parse_do_while_stmt();
  if (is_token("foreach") || is_token("foreach_reverse")) return parse_foreach();
  if (is_token("mixin")) return parse_mixin_stmt(false);
  if (consume("for")) return parse_for_stmt();
  Node* node = expr();
  expect(";");
  return node;
}

unittest {
  init_types();
  user_input = cast(char*) "goto end; end: x = 1;";
  token = tokenize(user_input);
  Node* gt = stmt();
  assert(gt != null && gt.kind == NodeKind.NK_goto);
  assert(gt.ident != null && gt.ident.len == 3 && strncmp(gt.ident.str, "end", 3) == 0);
  Node* lb = stmt();
  assert(lb != null && lb.kind == NodeKind.NK_label);
  assert(lb.ident != null && lb.ident.len == 3 && strncmp(lb.ident.str, "end", 3) == 0);

}

/**
 * Parses a struct declaration and registers its type and layout.
 * EBNF: struct_decl = "struct" ident "{" (Type ident ";")* "}"
 */
/// Clones a token range `[start, end)` into a fresh linked list, returning head and setting `*out_tail`.
Token* clone_token_range(Token* start, Token* end, Token** out_tail) {
  Token* head = null;
  Token* prev = null;
  for (Token* c = start; c && c != end; c = c.next) {
    Token* t = alloc_one!Token();
    t.kind = c.kind;
    t.str = c.str;
    t.len = c.len;
    t.val = c.val;
    if (!head) head = t;
    if (prev) prev.next = t;
    prev = t;
  }
  *out_tail = prev;
  return head;
}

/// Allocates a single synthetic token with the given kind and text.
Token* make_synth_token(TokenKind kind, const(char)* text) {
  Token* t = alloc_one!Token();
  t.kind = kind;
  t.str = cast(char*) text;
  t.len = cast(int) strlen(text);
  return t;
}

void parse_struct_or_union(bool is_union) {
  if (is_union) {
    expect("union");
  } else {
    expect("struct");
  }
  Token* name_tok = consume_ident();
  if (!name_tok) error_at(token.str, is_union ? "union name expected" : "struct name expected");
  char* name = cast(char*) calloc(1, name_tok.len + 1);
  memcpy(name, name_tok.str, name_tok.len);
  flush_pending_udas(name);

  if (is_token("(")) {
    assert(registered_templates_count < MAX_TEMPLATES, "registered_templates overflow");
    TemplateSymbol* tmpl = &registered_templates[registered_templates_count];
    tmpl.name = name;
    parse_template_params(tmpl);
    parse_template_constraint(tmpl);
    Token* bstart = null;
    Token* bend = null;
    capture_brace_body(&bstart, &bend);

    const(char)* kw = "struct";
    if (is_union) kw = "union";
    Token* kw_tok = make_synth_token(TokenKind.TK_reserved, kw);
    Token* nm_tok = make_synth_token(TokenKind.TK_identifier, name);
    Token* lb_tok = make_synth_token(TokenKind.TK_reserved, "{");
    Token* rb_tok = make_synth_token(TokenKind.TK_reserved, "}");
    Token* body_tail = null;
    Token* body_head = clone_token_range(bstart, bend, &body_tail);
    kw_tok.next = nm_tok;
    nm_tok.next = lb_tok;
    if (body_head) {
      lb_tok.next = body_head;
      body_tail.next = rb_tok;
    } else {
      lb_tok.next = rb_tok;
    }
    tmpl.body_start = kw_tok;
    tmpl.body_end = null;
    registered_templates_count++;
    return;
  }

  register_type(name);
  
  assert(registered_structs_count < MAX_STRUCTS, "registered_structs overflow");
  int st_idx = registered_structs_count++;
  StructType* st = &registered_structs[st_idx];
  st.name = name;
  st.members_count = 0;
  st.size = 0;
  st.alignment = 1;
  st.is_union = is_union;
  st.alias_this_member = null;
  st.tuple_field_name = null;
  st.tuple_field_count = 0;
  
  expect("{");
  while (!consume("}")) {
    while (consume_attr()) {}
    if (consume("enum")) {
      if ((is_type_name(token.str, token.len) || is_type_qualifier(token.str, token.len)) &&
          token.next && token.next.kind == TokenKind.TK_identifier) {
        Type dummy_et;
        parse_type(&dummy_et);
      }
      Token* ename = expect_ident();
      expect("=");
      int eval = eval_const_expr(expr());
      expect(";");
      int qsz = cast(int) strlen(name) + ename.len + 4;
      char* qname = cast(char*) calloc(1, qsz);
      snprintf(qname, qsz, "%s__%.*s", name, ename.len, ename.str);
      set_constant(qname, eval);
      continue;
    }
    if (consume("mixin")) {
      Token* mix_toks = eval_mixin_tokens();
      expect(";");
      if (mix_toks && mix_toks.kind != TokenKind.TK_eof) {
        Token* tail = mix_toks;
        while (tail.next && tail.next.kind != TokenKind.TK_eof) tail = tail.next;
        tail.next = token;
        token = mix_toks;
      }
      continue;
    }
    if (is_token("static") && token.next && tok_eq(token.next, "if")) {
      expect("static");
      expect("if");
      expect("(");
      int cond = eval_const_expr(expr());
      expect(")");
      Token* tstart = null;
      Token* tend = null;
      capture_static_foreach_body(&tstart, &tend);
      Token* fstart = null;
      Token* fend = null;
      if (consume("else")) {
        capture_static_foreach_body(&fstart, &fend);
      }
      TokenBuf chosen;
      if (cond != 0) chosen.push_clone_list(tstart, tend);
      else if (fstart) chosen.push_clone_list(fstart, fend);
      if (chosen.head) {
        chosen.tail.next = token;
        token = chosen.head;
      }
      continue;
    }
    if (is_token("static") && token.next && tok_eq(token.next, "foreach")) {
      expect("static");
      expect("foreach");
      expect("(");
      Token* idx_tok = null;
      Token* var_tok = parse_static_foreach_var(true);
      if (consume(",")) {
        idx_tok = var_tok;
        consume("alias");
        var_tok = parse_static_foreach_var(false);
      }
      expect(";");
      TokenBuf expanded;
      bool matched_seq = false;
      if (token.kind == TokenKind.TK_identifier) {
        Token* seq_cp = token;
        Token* seq_tok = consume_ident();
        char* seq_name = dup_tok_str(seq_tok);
        if (is_token("!")) seq_name = resolve_template_instantiation(seq_name);
        TypeSeq* seq = find_type_seq(seq_name);
        if (seq && consume(")")) {
          matched_seq = true;
          Token* body_start = null;
          Token* body_end = null;
          capture_static_foreach_body(&body_start, &body_end);
          for (int k = 0; k < seq.count; k++) {
            Token* item_toks = seq.has_arg_items ? template_arg_to_tokens(&seq.arg_items[k]) : type_to_tokens(&seq.items[k]);
            expanded.push_list(copy_tokens_subst_var(body_start, body_end, idx_tok, k, var_tok, item_toks));
          }
        } else {
          token = seq_cp;
        }
      }
      if (!matched_seq) {
        int lo = eval_const_expr(expr());
        expect("..");
        int hi = eval_const_expr(expr());
        expect(")");
        Token* body_start = null;
        Token* body_end = null;
        capture_static_foreach_body(&body_start, &body_end);
        for (int k = lo; k < hi; k++) {
          expanded.push_list(copy_tokens_subst_int(body_start, body_end, var_tok, k));
        }
      }
      if (expanded.head) {
        expanded.tail.next = token;
        token = expanded.head;
      }
      continue;
    }
    if (is_token("alias")) {
      if (token.next && tok_eq(token.next, "this")) {
        consume("alias");
        consume("this");
        expect("=");
        Token* at_mem = expect_ident();
        expect(";");
        st.alias_this_member = dup_tok_str(at_mem);
        continue;
      }
      if (token.next && token.next.next && tok_eq(token.next.next, "this")) {
        consume("alias");
        Token* at_mem = expect_ident();
        expect("this");
        expect(";");
        st.alias_this_member = dup_tok_str(at_mem);
        continue;
      }
      if (token.next && token.next.next && tok_eq(token.next.next, "=")) {
        consume("alias");
        Token* aname = expect_ident();
        expect("=");
        Token* tname = expect_ident();
        expect(";");
        TypeSeq* src_seq = find_type_seq(dup_tok_str(tname));
        if (src_seq) {
          int qsz = cast(int) strlen(name) + aname.len + 4;
          char* qname = cast(char*) calloc(1, qsz);
          snprintf(qname, qsz, "%s__%.*s", name, aname.len, aname.str);
          if (src_seq.has_arg_items) {
            register_arg_seq(qname, &src_seq.arg_items[0], src_seq.count);
          } else {
            register_type_seq(qname, &src_seq.items[0], src_seq.count);
          }
        }
        continue;
      }
    }
    if (is_token("this")) {
      consume("this");
      Token* after_ctor_first = skip_balanced_tokens(token, '(', ')');
      if (after_ctor_first && tok_eq(after_ctor_first, "(")) {
        parse_template_ctor(name);
        continue;
      }
      Type ret_type;
      ret_type.name = "void";
      ret_type.ptr_depth = 0;
      ret_type.array_dims = 0;
      ret_type.is_slice = false;
      ret_type.is_ref = false;
      ret_type.fn_type_id = 0;
      
      char[256] mangled;
      snprintf(&mangled[0], 256, "_D_struct_%s___ctor", name);
      char* mangled_name = cast(char*) calloc(1, strlen(&mangled[0]) + 1);
      strcpy(mangled_name, &mangled[0]);
      
      Token* fn_tok = alloc_one!Token();
      fn_tok.kind = TokenKind.TK_identifier;
      fn_tok.str = mangled_name;
      fn_tok.len = cast(int) strlen(mangled_name);
      
      Node* fn = parse_function(&ret_type, fn_tok, name, false);
      add_to_code(fn);
      continue;
    }
    if (consume("~")) {
      expect("this");
      Type ret_type;
      ret_type.name = "void";
      ret_type.ptr_depth = 0;
      ret_type.array_dims = 0;
      ret_type.is_slice = false;
      ret_type.is_ref = false;
      ret_type.fn_type_id = 0;
      
      char[256] mangled;
      snprintf(&mangled[0], 256, "_D_struct_%s___dtor", name);
      char* mangled_name = cast(char*) calloc(1, strlen(&mangled[0]) + 1);
      strcpy(mangled_name, &mangled[0]);
      
      Token* fn_tok = alloc_one!Token();
      fn_tok.kind = TokenKind.TK_identifier;
      fn_tok.str = mangled_name;
      fn_tok.len = cast(int) strlen(mangled_name);
      
      Node* fn = parse_function(&ret_type, fn_tok, name, false);
      add_to_code(fn);
      continue;
    }
    
    if (is_shorthand_fn_template(token)) {
      parse_shorthand_fn_template(name);
      continue;
    }

    bool is_ret_ref = consume("ref");
    Type t;
    if (consume("auto")) {
      t.name = "auto";
    } else {
      parse_type(&t);
    }
    t.is_ref = is_ret_ref;
    Token* mem_ident = consume_ident();
    if (!mem_ident) error_at(token.str, "member name expected");
    
    if (is_token("(")) {
      char[256] mangled;
      snprintf(&mangled[0], 256, "_D_struct_%s_%.*s", name, mem_ident.len, mem_ident.str);
      char* mangled_name = cast(char*) calloc(1, strlen(&mangled[0]) + 1);
      strcpy(mangled_name, &mangled[0]);
      
      Token* fn_tok = alloc_one!Token();
      fn_tok.kind = TokenKind.TK_identifier;
      fn_tok.str = mangled_name;
      fn_tok.len = cast(int) strlen(mangled_name);
      
      Node* fn = parse_function(&t, fn_tok, name, false);
      add_to_code(fn);
      continue;
    }
    if (is_ret_ref) error_at(token.str, "struct fields cannot be ref");
    
    Node* field_default = null;
    if (consume("=")) {
      field_default = expr();
    }
    expect(";");
    
    char* mem_name = cast(char*) calloc(1, mem_ident.len + 1);
    memcpy(mem_name, mem_ident.str, mem_ident.len);

    TypeSeq* field_seq = (t.ptr_depth == 0 && t.array_dims == 0 && !t.is_slice && t.name != null)
                         ? find_type_seq(t.name) : null;
    if (field_seq) {
      st.tuple_field_name = mem_name;
      st.tuple_field_count = field_seq.count;
      for (int fk = 0; fk < field_seq.count; fk++) {
        char* ename = cast(char*) calloc(1, 32);
        snprintf(ename, 32, "_%d", fk);
        Type ft = field_seq.items[fk];
        int fsz = get_type_size(&ft);
        int fal = get_type_alignment(&ft);
        Member fm;
        fm.name = ename;
        fm.type = ft;
        fm.default_init = null;
        if (is_union) {
          fm.offset = 0;
          if (fsz > st.size) st.size = fsz;
        } else {
          st.size = ((st.size + fal - 1) / fal) * fal;
          fm.offset = st.size;
          st.size = st.size + fsz;
        }
        assert(st.members_count < MAX_STRUCT_MEMBERS, "struct members overflow");
        st.members[st.members_count++] = fm;
        if (fal > st.alignment) st.alignment = fal;
      }
      continue;
    }
    
    int mem_size = get_type_size(&t);
    int mem_align = get_type_alignment(&t);
    
    Member m;
    m.name = mem_name;
    m.type = t;
    m.default_init = field_default;
    if (is_union) {
      m.offset = 0;
      if (mem_size > st.size) {
        st.size = mem_size;
      }
    } else {
      st.size = ((st.size + mem_align - 1) / mem_align) * mem_align;
      m.offset = st.size;
      st.size = st.size + mem_size;
    }
    
    assert(st.members_count < MAX_STRUCT_MEMBERS, "struct members overflow");
    st.members[st.members_count++] = m;
    if (mem_align > st.alignment) {
      st.alignment = mem_align;
    }
  }
  
  st.size = ((st.size + st.alignment - 1) / st.alignment) * st.alignment;
  if (st.size == 0) st.size = 1;
}

void parse_struct() {
  parse_struct_or_union(false);
}

unittest {
  init_types();
  registered_structs_count = 0;
  // Test Stage 4: Struct parsing and layout
  user_input = cast(char*) "struct S { char a; int b; char c; }";
  token = tokenize(user_input);
  program();

  StructType* st = find_struct("S");
  assert(st != null);
  assert(strcmp(st.name, "S") == 0);
  assert(st.members_count == 3);
  
  assert(strcmp(st.members[0].name, "a") == 0);
  assert(strcmp(st.members[0].type.name, "char") == 0);
  assert(st.members[0].offset == 0);
  
  assert(strcmp(st.members[1].name, "b") == 0);
  assert(strcmp(st.members[1].type.name, "int") == 0);
  assert(st.members[1].offset == 4);
  
  assert(strcmp(st.members[2].name, "c") == 0);
  assert(strcmp(st.members[2].type.name, "char") == 0);
  assert(st.members[2].offset == 8);
  
  assert(st.size == 12);
  assert(st.alignment == 4);

  user_input = cast(char*) "struct EmptySt {}";
  token = tokenize(user_input);
  parse_struct();
  StructType* est = find_struct("EmptySt");
  assert(est != null && est.size == 1 && est.alignment == 1);

  // Test Stage 4: Member access parsing
  user_input = cast(char*) "s.b;";
  token = tokenize(user_input);
  Node* dot_node = stmt();
  assert(dot_node != null);
  assert(dot_node.kind == NodeKind.NK_dot);
  assert(dot_node.lhs.kind == NodeKind.NK_lvar);
  assert(strncmp(dot_node.lhs.ident.str, "s", dot_node.lhs.ident.len) == 0);
  assert(strncmp(dot_node.ident.str, "b", dot_node.ident.len) == 0);

}

unittest {
  init_types();
  registered_functions_count = 0;
  user_input = cast(char*) "struct MyStruct { int val; int get_val() { return val; } }";
  token = tokenize(user_input);
  program();
  assert(registered_functions_count == 1);
  assert(strcmp(registered_functions[0].name, "_D_struct_MyStruct_get_val") == 0);
  assert(registered_functions[0].num_params == 1);

}

unittest {
  init_types();
  registered_functions_count = 0;
  user_input = cast(char*) "struct MyRaii { int value; this(int v) { this.value = v; } ~this() { this.value = 0; } }";
  token = tokenize(user_input);
  program();
  
  // MyRaii struct constructor should be registered as _D_struct_MyRaii___ctor_i
  FunctionSymbol* ctor = find_function("_D_struct_MyRaii___ctor_i");
  assert(ctor != null);
  assert(ctor.is_member);
  assert(strcmp(ctor.unmangled_name, "_D_struct_MyRaii___ctor") == 0);
  assert(ctor.num_params == 2); // 'this' (MyRaii*) and 'v' (int)
  assert(strcmp(ctor.params_types[0].name, "MyRaii") == 0 && ctor.params_types[0].ptr_depth == 1);
  assert(strcmp(ctor.params_types[1].name, "int") == 0 && ctor.params_types[1].ptr_depth == 0);

  // MyRaii struct destructor should be registered as _D_struct_MyRaii___dtor
  FunctionSymbol* dtor = find_function("_D_struct_MyRaii___dtor");
  assert(dtor != null);
  assert(dtor.is_member);
  assert(strcmp(dtor.unmangled_name, "_D_struct_MyRaii___dtor") == 0);
  assert(dtor.num_params == 1); // 'this' (MyRaii*)
  assert(strcmp(dtor.params_types[0].name, "MyRaii") == 0 && dtor.params_types[0].ptr_depth == 1);

}

void parse_union() {
  parse_struct_or_union(true);
}

unittest {
  init_types();
  registered_structs_count = 0;
  user_input = cast(char*) "union U { char c; int i; long l; }";
  token = tokenize(user_input);
  program();
  StructType* ut = find_struct("U");
  assert(ut != null);
  assert(ut.is_union);
  assert(ut.members_count == 3);
  assert(ut.members[0].offset == 0);
  assert(ut.members[1].offset == 0);
  assert(ut.members[2].offset == 0);
  assert(ut.size == 8);
  assert(ut.alignment == 8);

}

/**
 * Parses a template block declaration.
 */

/**
 * Parses an enum declaration (manifest constants, anonymous, or named).
 * EBNF: enum_decl = "enum" "{" (ident ("=" num)? ",")* "}"
 *                 | "enum" ident "=" num ";"
 *                 | "enum" ident "{" (ident ("=" num)? ",")* "}"
 */
void parse_enum() {
  expect("enum");
  if (consume("{")) {
    int next_val = 0;
    while (!consume("}")) {
      Token* mem_tok = consume_ident();
      if (!mem_tok) error_at(token.str, "member name expected");
      if (consume("=")) {
        next_val = eval_const_expr(expr());
      }
      char* mem_name = cast(char*) calloc(1, mem_tok.len + 1);
      memcpy(mem_name, mem_tok.str, mem_tok.len);
      add_constant(mem_name, next_val);
      next_val++;
      consume(",");
    }
    return;
  }

  // Optional explicit type for manifest constant or enum template: enum bool X = ...; / enum bool X(T) = ...;
  if (is_type_name(token.str, token.len) && token.next && token.next.kind == TokenKind.TK_identifier &&
      token.next.next && token.next.next.len == 1 &&
      (token.next.next.str[0] == '=' || token.next.next.str[0] == '(')) {
    Type ignored_t;
    parse_type(&ignored_t);
  }
  
  Token* name_tok = consume_ident();
  if (!name_tok) error_at(token.str, "enum name or '{' expected");

  if (is_token("(")) {
    assert(registered_templates_count < MAX_TEMPLATES, "registered_templates overflow");
    TemplateSymbol* tmpl = &registered_templates[registered_templates_count];
    char* ename = cast(char*) calloc(1, name_tok.len + 1);
    memcpy(ename, name_tok.str, name_tok.len);
    tmpl.name = ename;
    parse_template_params(tmpl);
    parse_template_constraint(tmpl);
    expect("=");
    Token* estart = token;
    int pnest = 0;
    while (token && token.kind != TokenKind.TK_eof) {
      if (token.len == 1 && token.str[0] == '(') pnest++;
      else if (token.len == 1 && token.str[0] == ')') pnest--;
      else if (pnest == 0 && token.len == 1 && token.str[0] == ';') break;
      token = token.next;
    }
    Token* eend = token;
    expect(";");
    Token* kw_tok = make_synth_token(TokenKind.TK_reserved, "enum");
    Token* nm_tok = make_synth_token(TokenKind.TK_identifier, ename);
    Token* eq_tok = make_synth_token(TokenKind.TK_reserved, "=");
    Token* semi_tok = make_synth_token(TokenKind.TK_reserved, ";");
    Token* expr_tail = null;
    Token* expr_head = clone_token_range(estart, eend, &expr_tail);
    kw_tok.next = nm_tok;
    nm_tok.next = eq_tok;
    if (expr_head) {
      eq_tok.next = expr_head;
      expr_tail.next = semi_tok;
    } else {
      eq_tok.next = semi_tok;
    }
    tmpl.body_start = kw_tok;
    tmpl.body_end = null;
    registered_templates_count++;
    return;
  }
  
  if (consume("=")) {
    int val = eval_const_expr(expr());
    expect(";");
    char* name = cast(char*) calloc(1, name_tok.len + 1);
    memcpy(name, name_tok.str, name_tok.len);
    add_constant(name, val);
    return;
  }
  
  char* name = cast(char*) calloc(1, name_tok.len + 1);
  memcpy(name, name_tok.str, name_tok.len);
  flush_pending_udas(name);
  bool has_base = false;
  Type base_t;
  if (consume(":")) {
    parse_type(&base_t);
    has_base = true;
  }
  register_type(name);
  Type* base_ptr = null;
  if (has_base) base_ptr = &base_t;
  register_enum(name, base_ptr);
  
  expect("{");
  int next_val = 0;
  while (!consume("}")) {
    Token* mem_tok = consume_ident();
    if (!mem_tok) error_at(token.str, "member name expected");
    if (consume("=")) {
      next_val = eval_const_expr(expr());
    }
    char* mem_name = cast(char*) calloc(1, mem_tok.len + 1);
    memcpy(mem_name, mem_tok.str, mem_tok.len);
    add_constant(mem_name, next_val);
    add_enum_member(name, mem_name, next_val);
    next_val++;
    consume(",");
  }
}

unittest {
  init_types();
  registered_structs_count = 0;
  registered_aliases_count = 0;
  constants_count = 0;
  user_input = cast(char*) "enum X = 42;";
  token = tokenize(user_input);
  program();
  int val;
  Token tX; tX.str = cast(char*)"X"; tX.len = 1;
  assert(lookup_constant(&tX, &val));
  assert(val == 42);

  // Test Stage 4: Enum parsing (anonymous enum)
  user_input = cast(char*) "enum { A, B = 10, C }";
  token = tokenize(user_input);
  program();
  Token tA; tA.str = cast(char*)"A"; tA.len = 1;
  Token tB; tB.str = cast(char*)"B"; tB.len = 1;
  Token tC; tC.str = cast(char*)"C"; tC.len = 1;
  assert(lookup_constant(&tA, &val)); assert(val == 0);
  assert(lookup_constant(&tB, &val)); assert(val == 10);
  assert(lookup_constant(&tC, &val)); assert(val == 11);

  // Test Stage 4: Constant resolution in parser
  user_input = cast(char*) "A;";
  token = tokenize(user_input);
  Node* num_node = stmt();
  assert(num_node != null);
  assert(num_node.kind == NodeKind.NK_num);
  assert(num_node.val == 0);

}

/**
 * Parses a function declaration or definition.
 * EBNF: defun = Type ident "(" parameters? ")" (stmt | ";")
 */
/// Walks a function body AST to infer the return type of an `auto` function.
void collect_return_type(Node* n, Type* out_t, bool* found) {
  if (!n || n.kind == NodeKind.NK_lambda || n.kind == NodeKind.NK_defun) return;
  if (n.kind == NodeKind.NK_return_) {
    if (n.lhs != null) {
      Type rt;
      if (infer_expr_type(n.lhs, &rt) && rt.name != null &&
          !(rt.ptr_depth == 0 && !rt.is_slice && rt.array_dims == 0 && strcmp(rt.name, "void") == 0)) {
        if (!*found) {
          *out_t = rt;
          *found = true;
        } else if (out_t.ptr_depth == 0 && !out_t.is_slice && rt.ptr_depth == 0 && !rt.is_slice) {
          if (strcmp(rt.name, "double") == 0 && strcmp(out_t.name, "double") != 0) {
            *out_t = rt;
          } else if (strcmp(rt.name, "float") == 0 && strcmp(out_t.name, "double") != 0 && strcmp(out_t.name, "float") != 0) {
            *out_t = rt;
          } else if (strcmp(rt.name, "long") == 0 && strcmp(out_t.name, "int") == 0) {
            *out_t = rt;
          }
        }
      }
    }
    return;
  }
  if (n.kind == NodeKind.NK_block) {
    for (NodeList* st = &n.statements; st && st.value; st = st.next) {
      collect_return_type(st.value, out_t, found);
    }
    return;
  }
  collect_return_type(n.then, out_t, found);
  collect_return_type(n.else_, out_t, found);
}

Node* parse_function(Type* ret_type, Token* func_name, const(char)* struct_name, bool is_extern_c) {
  Node* node = new_node(NodeKind.NK_defun);
  node.ident = func_name;
  node.return_type = *ret_type;
  node.is_extern_c = is_extern_c;
  
  expect("(");
  int i = 0;
  if (struct_name) {
    Token* this_tok = alloc_one!Token();
    this_tok.kind = TokenKind.TK_identifier;
    this_tok.str = cast(char*) "this";
    this_tok.len = 4;
    node.params[0] = this_tok;
    node.params_types[0].name = struct_name;
    node.params_types[0].ptr_depth = 1;
    node.params_types[0].array_dims = 0;
    i = 1;
  }
  
  TupleParam[4] pending_tuples;
  int pending_tuples_count = 0;
  Node*[MAX_PARAM_SIZE] param_defaults;
  for (int d = 0; d < MAX_PARAM_SIZE; d++) param_defaults[d] = null;

  while (!consume(")")) {
    if (consume("...")) {
      node.is_variadic = true;
      expect(")");
      break;
    }
    assert(i < MAX_PARAM_SIZE);
    consume("scope");
    bool is_param_ref = consume("ref");
    Type pt;
    parse_type(&pt);
    TypeSeq* pseq = null;
    if (pt.ptr_depth == 0 && pt.array_dims == 0 && !pt.is_slice) {
      pseq = find_type_seq(pt.name);
    }
    if (pseq) {
      Token* tup_ident = consume_ident();
      const(char)* tname = "__vargs";
      if (tup_ident) tname = dup_tok_str(tup_ident);
      TupleParam tp;
      tp.name = tname;
      tp.count = pseq.count;
      for (int k = 0; k < pseq.count; k++) {
        assert(i < MAX_PARAM_SIZE);
        char* ename = cast(char*) calloc(1, 64);
        snprintf(ename, 64, "__varg_%s_%d", tname, k);
        node.params_types[i] = pseq.items[k];
        node.params_types[i].is_ref = is_param_ref;
        node.params[i] = make_synth_token(TokenKind.TK_identifier, ename);
        tp.elem_names[k] = ename;
        tp.elem_types[k] = node.params_types[i];
        i++;
      }
      if (tup_ident && pending_tuples_count < 4) {
        pending_tuples[pending_tuples_count++] = tp;
      }
      consume(",");
      continue;
    }
    node.params_types[i] = pt;
    node.params_types[i].is_ref = is_param_ref;
    node.params[i] = consume_ident();
    if (consume("=")) {
      param_defaults[i] = parse_ternary();
    }
    i++;
    consume(",");
  }
  
  char* original_name = cast(char*) calloc(1, func_name.len + 1);
  memcpy(original_name, func_name.str, func_name.len);
  
  char* mangled;
  if (is_extern_c || strcmp(original_name, "main") == 0) {
    mangled = original_name;
  } else {
    int start_param = (struct_name != null) ? 1 : 0;
    mangled = mangle_function_name(original_name, &node.params_types[start_param], i - start_param, false);
  }
  node.mangled_name = mangled;
  
  register_function(mangled, original_name, is_extern_c, (struct_name != null), node.is_variadic, i, ret_type, &node.params_types[0]);
  flush_pending_udas(original_name);

  bool fn_nothrow = pending_fn_nothrow;
  bool fn_pure = pending_fn_pure;
  bool fn_nogc = pending_fn_nogc;
  bool fn_ctfe_only = pending_fn_ctfe_only;
  bool fn_const = false;
  bool fn_immutable = false;
  bool fn_inout = false;
  pending_fn_nothrow = false;
  pending_fn_pure = false;
  pending_fn_nogc = false;
  pending_fn_ctfe_only = false;
  while (true) {
    if (consume("nothrow")) { fn_nothrow = true; }
    else if (consume("pure")) { fn_pure = true; }
    else if (consume("const")) { fn_const = true; }
    else if (consume("immutable")) { fn_immutable = true; }
    else if (consume("inout")) { fn_inout = true; }
    else if (is_token("@") && token.next && token.next.len == 4 && strncmp(token.next.str, "nogc", 4) == 0) {
      expect("@");
      consume_ident();
      fn_nogc = true;
    } else if (is_token("@") && token.next && token.next.len == 6 && strncmp(token.next.str, "__ctfe", 6) == 0) {
      expect("@");
      consume_ident();
      fn_ctfe_only = true;
    } else if (consume_attr() || consume_type_qualifier()) {
    } else {
      break;
    }
  }
  node.is_ctfe_only = fn_ctfe_only;
  int this_q = 0;
  if (fn_const) this_q |= QUAL_CONST;
  if (fn_immutable) this_q |= QUAL_IMMUTABLE;
  if (fn_inout) this_q |= QUAL_INOUT;
  if (this_q != 0 && struct_name != null && i > 0) {
    node.params_types[0].elem_qualifiers |= this_q;
  }
  FunctionSymbol* fs_reg = find_fn_symbol_by_name(mangled);
  if (fs_reg) {
    fs_reg.is_nothrow = fn_nothrow;
    fs_reg.is_pure = fn_pure;
    fs_reg.is_nogc = fn_nogc;
    fs_reg.is_const = fn_const;
    fs_reg.is_immutable = fn_immutable;
    fs_reg.is_inout = fn_inout;
    fs_reg.is_ctfe_only = fn_ctfe_only;
    if (this_q != 0 && struct_name != null && i > 0) {
      fs_reg.params_types[0].elem_qualifiers |= this_q;
    }
    int min_p = i;
    for (int dp = 0; dp < i; dp++) {
      fs_reg.default_args[dp] = param_defaults[dp];
      if (param_defaults[dp] != null && dp < min_p) min_p = dp;
    }
    fs_reg.min_params = min_p;
  }

  if (consume(";")) {
    node.is_decl_only = true;
  } else {
    reset_parse_locals();
    for (int tpi = 0; tpi < pending_tuples_count; tpi++) {
      register_tuple_param(pending_tuples[tpi].name, pending_tuples[tpi].count,
                           &pending_tuples[tpi].elem_names[0], &pending_tuples[tpi].elem_types[0]);
    }
    for (int p = 0; p < i; p++) {
      if (node.params[p]) {
        char* pname = cast(char*) calloc(1, node.params[p].len + 1);
        memcpy(pname, node.params[p].str, node.params[p].len);
        register_parse_local(pname, &node.params_types[p]);
      }
    }
    const(char)* saved_fn_name = current_function_name;
    current_function_name = original_name;
    scope(exit) current_function_name = saved_fn_name;
    node.then = stmt();
    node.is_decl_only = false;
    if (node.return_type.name != null && strcmp(node.return_type.name, "auto") == 0) {
      Type inferred;
      bool found_ret = false;
      collect_return_type(node.then, &inferred, &found_ret);
      if (!found_ret) inferred.name = "void";
      inferred.is_ref = node.return_type.is_ref;
      node.return_type = inferred;
      if (fs_reg) fs_reg.return_type = inferred;
    }
  }
  return node;
}

unittest {
  init_types();
  code_count = 0;
  user_input = cast(char*) "int main() { return 0; }";
  token = tokenize(user_input);
  program();
  assert(code[0] != null);
  assert(code[0].kind == NodeKind.NK_defun);
  assert(strncmp(code[0].ident.str, "main", code[0].ident.len) == 0);
  assert(strcmp(code[0].return_type.name, "int") == 0);
}

unittest {
  init_types();
  registered_functions_count = 0;
  user_input = cast(char*) "void my_print(int x) {} void my_print(double y) {} extern (C) void printf(char* f, ...);";
  token = tokenize(user_input);
  program();
  assert(registered_functions_count == 3);
  
  FunctionSymbol* fs_printf = find_function("printf");
  assert(fs_printf != null && fs_printf.is_extern_c);
  assert(strcmp(fs_printf.name, "printf") == 0);
  
  FunctionSymbol* fs1 = find_function("_D_my_print_i");
  assert(fs1 != null && !fs1.is_extern_c);
  assert(strcmp(fs1.unmangled_name, "my_print") == 0);
  
  FunctionSymbol* fs2 = find_function("_D_my_print_d");
  assert(fs2 != null && !fs2.is_extern_c);
  assert(strcmp(fs2.unmangled_name, "my_print") == 0);

}

unittest {
  init_types();
  registered_functions_count = 0;
  registered_structs_count = 0;
  init_types();
  user_input = cast(char*) "struct RefPt { int x; int y; } void inc(ref int x) { x = x + 1; } void move(ref RefPt p, int dx) { p.x = p.x + dx; }";
  token = tokenize(user_input);
  program();
  FunctionSymbol* fs_inc = find_function("_D_inc_refi");
  assert(fs_inc != null);
  assert(fs_inc.num_params == 1);
  assert(fs_inc.params_types[0].is_ref);
  assert(strcmp(fs_inc.params_types[0].name, "int") == 0);

  FunctionSymbol* fs_move = find_function("_D_move_refRefPt_i");
  assert(fs_move != null);
  assert(fs_move.num_params == 2);
  assert(fs_move.params_types[0].is_ref);
  assert(!fs_move.params_types[1].is_ref);
  assert(strcmp(fs_move.params_types[0].name, "RefPt") == 0);

}

unittest {
  init_types();
  registered_functions_count = 0;
  registered_structs_count = 0;
  init_types();
  user_input = cast(char*) "struct RefRng { int* p; ref int front() { return p[0]; } } ref int get_ref(ref int x) { return x; }";
  token = tokenize(user_input);
  program();
  FunctionSymbol* fs_front = find_function("_D_struct_RefRng_front");
  assert(fs_front != null && fs_front.return_type.is_ref && strcmp(fs_front.return_type.name, "int") == 0);
  FunctionSymbol* fs_getref = find_function("_D_get_ref_refi");
  assert(fs_getref != null && fs_getref.return_type.is_ref && strcmp(fs_getref.return_type.name, "int") == 0);
}


/**
 * Parses the entire program.
 * EBNF: program = (struct_decl | enum_decl | global_decl | defun | untyped_defun)*
 */
void parse_top_level() {
  if (consume(";")) {
    return;
  }
  pending_fn_nothrow = false;
  pending_fn_pure = false;
  pending_fn_nogc = false;
  pending_fn_ctfe_only = false;
  while (true) {
    consume_leading_udas();
    if (consume("nothrow")) { pending_fn_nothrow = true; }
    else if (consume("pure")) { pending_fn_pure = true; }
    else if (is_token("@") && token.next && token.next.len == 4 && strncmp(token.next.str, "nogc", 4) == 0) {
      expect("@");
      consume_ident();
      pending_fn_nogc = true;
    } else if (is_token("@") && token.next && token.next.len == 6 && strncmp(token.next.str, "__ctfe", 6) == 0) {
      expect("@");
      consume_ident();
      pending_fn_ctfe_only = true;
    } else if (consume_attr()) {
    } else {
      break;
    }
  }
  if (consume("unittest")) {
    if (!enable_unittest) {
      skip_statement();
      return;
    }
    reset_parse_locals();
    Node* body_node = stmt();
    char* uname = cast(char*) calloc(1, 32);
    snprintf(uname, 32, "__unittest_%d", unittest_count++);
    Node* fn = new_node(NodeKind.NK_defun);
    fn.ident = make_synth_token(TokenKind.TK_identifier, uname);
    fn.mangled_name = uname;
    fn.return_type.name = "void";
    fn.val = 0;
    fn.then = body_node;
    fn.is_extern_c = true;
    register_function(uname, uname, true, false, false, 0, &fn.return_type, null);
    add_to_code(fn);
    return;
  }
  if (is_token("struct")) {
    parse_struct();
    return;
  }
  if (is_token("union")) {
    parse_union();
    return;
  }
  if (is_token("enum")) {
    parse_enum();
    return;
  }
  if (is_token("template")) {
    parse_template();
    return;
  }
  if (is_token("alias")) {
    parse_alias();
    return;
  }
  if (is_token("mixin")) {
    if (token.next && tok_eq(token.next, "template")) {
      expect("mixin");
      parse_template();
      return;
    }
    parse_mixin_stmt(true);
    return;
  }
  if (is_token("static")) {
    if (token.next && token.next.len == 6 && strncmp(token.next.str, "assert", 6) == 0) {
      parse_static_assert();
      return;
    }
    if (token.next && token.next.len == 2 && strncmp(token.next.str, "if", 2) == 0) {
      parse_static_if(true);
      return;
    }
    if (token.next && token.next.len == 7 && strncmp(token.next.str, "foreach", 7) == 0) {
      parse_static_foreach(true);
      return;
    }
    error_at(token.str, "static assert, static if, or static foreach expected");
  }
  if (is_token("version")) {
    parse_version(true);
    return;
  }
  if (is_token("debug")) {
    parse_debug(true);
    return;
  }
  if (is_shorthand_fn_template(token)) {
    parse_shorthand_fn_template();
    return;
  }
  
  if (is_token("auto")) {
    expect("auto");
    Token* ident = consume_ident();
    if (!ident) {
      error_at(token.str, "identifier expected at top level");
    }
    if (is_token("(")) {
      Type auto_t;
      auto_t.name = "auto";
      add_to_code(parse_function(&auto_t, ident, null, false));
      return;
    }
    Node* gvar = new_node(NodeKind.NK_gvar_decl);
    gvar.type.name = "auto";
    gvar.type.ptr_depth = 0;
    gvar.type.array_dims = 0;
    gvar.ident = ident;
    expect("=");
    gvar.lhs = expr();
    expect(";");
    add_to_code(gvar);
    return;
  }
  
  bool is_extern_c = false;
  while (true) {
    if (consume("extern")) {
      if (consume("(")) {
        Token* tok = consume_ident();
        if (!tok || tok.len != 1 || tok.str[0] != 'C') {
          error_at(token.str, "Expected 'C'");
        }
        expect(")");
      }
      is_extern_c = true;
    } else if (consume("__gshared")) {
      // Ignore __gshared keyword
    } else if (consume("nothrow")) {
      pending_fn_nothrow = true;
    } else if (consume("pure")) {
      pending_fn_pure = true;
    } else if (is_token("@") && token.next && token.next.len == 4 && strncmp(token.next.str, "nogc", 4) == 0) {
      expect("@");
      consume_ident();
      pending_fn_nogc = true;
    } else if (is_token("@") && token.next && token.next.len == 6 && strncmp(token.next.str, "__ctfe", 6) == 0) {
      expect("@");
      consume_ident();
      pending_fn_ctfe_only = true;
    } else if (consume_attr()) {
      // Ignore function/declaration attributes
    } else {
      break;
    }
  }
  
  bool is_ret_ref = consume("ref");
  if (is_type_name(token.str, token.len) || is_type_start(token)) {
    Type t;
    parse_type(&t);
    t.is_ref = is_ret_ref;
    Token* ident = consume_ident();
    if (!ident) {
      error_at(token.str, "identifier expected at top level");
    }
    if (is_token("(")) {
      add_to_code(parse_function(&t, ident, null, is_extern_c));
    } else {
      if (is_ret_ref) {
        error_at(token.str, "global variables cannot be ref");
      }
      Node* gvar = new_node(NodeKind.NK_gvar_decl);
      gvar.type = t;
      gvar.ident = ident;
      gvar.is_extern_c = is_extern_c;
      if (consume("=")) {
        gvar.lhs = expr();
      }
      expect(";");
      register_parse_global(dup_tok_str(ident), &t);
      add_to_code(gvar);
    }
  } else {
    error_at(token.str, "type name expected at top level");
  }
}

void parse_import_decl() {
  expect("import");
  Token* start_tok = token;
  Token* last_tok = token;
  expect_ident();
  while (consume(".")) {
    last_tok = token;
    expect_ident();
  }
  expect(";");
  
  int name_len = cast(int) (last_tok.str + last_tok.len - start_tok.str);
  char* mod_name = cast(char*) calloc(1, name_len + 1);
  memcpy(mod_name, start_tok.str, name_len);
  
  if (has_parsed_module(mod_name)) {
    return;
  }
  register_parsed_module(mod_name);
  
  if (strncmp(mod_name, "core.stdc.", 10) == 0) {
    const(char)* builtin_decls = null;
    if (strcmp(mod_name, "core.stdc.stdlib") == 0) {
      builtin_decls =
        "extern(C) void* malloc(size_t size);" ~
        "extern(C) void* calloc(size_t nmemb, size_t size);" ~
        "extern(C) void* realloc(void* ptr, size_t size);" ~
        "extern(C) void free(void* ptr);" ~
        "extern(C) void exit(int status);" ~
        "extern(C) void abort();" ~
        "extern(C) int atoi(const(char)* nptr);" ~
        "extern(C) long strtol(const(char)* nptr, char** endptr, int base);" ~
        "extern(C) double strtod(const(char)* nptr, char** endptr);";
    } else if (strcmp(mod_name, "core.stdc.string") == 0) {
      builtin_decls =
        "extern(C) void* memcpy(void* dest, const(void)* src, size_t n);" ~
        "extern(C) void* memmove(void* dest, const(void)* src, size_t n);" ~
        "extern(C) void* memset(void* s, int c, size_t n);" ~
        "extern(C) int memcmp(const(void)* s1, const(void)* s2, size_t n);" ~
        "extern(C) size_t strlen(const(char)* s);" ~
        "extern(C) int strcmp(const(char)* s1, const(char)* s2);" ~
        "extern(C) int strncmp(const(char)* s1, const(char)* s2, size_t n);" ~
        "extern(C) char* strcpy(char* dest, const(char)* src);" ~
        "extern(C) char* strcat(char* dest, const(char)* src);" ~
        "extern(C) char* strchr(const(char)* s, int c);";
    } else if (strcmp(mod_name, "core.stdc.stdio") == 0) {
      builtin_decls =
        "extern(C) int printf(const(char)* fmt, ...);" ~
        "extern(C) int fprintf(void* stream, const(char)* fmt, ...);" ~
        "extern(C) int sprintf(char* str, const(char)* fmt, ...);" ~
        "extern(C) int snprintf(char* str, size_t size, const(char)* fmt, ...);" ~
        "extern(C) int puts(const(char)* s);" ~
        "extern(C) int putchar(int c);";
    }
    if (builtin_decls != null) {
      Token* saved_tok = token;
      char* saved_inp = user_input;
      scope(exit) {
        token = saved_tok;
        user_input = saved_inp;
      }
      user_input = cast(char*) builtin_decls;
      token = tokenize(user_input);
      while (token && token.kind != TokenKind.TK_eof) {
        parse_top_level();
      }
    }
    return;
  }
  
  char* path = resolve_import_filepath(mod_name);
  char* content = read_file_to_string(path);
  if (!content) {
    char[256] buf;
    snprintf(&buf[0], 256, "imported module file not found: '%s' (tried '%s')", mod_name, path);
    error(&buf[0]);
  }
  
  Token* saved_token = token;
  char* saved_user_input = user_input;
  const(char)* saved_file = current_source_file;
  const(char)* saved_mod = current_module_name;
  scope(exit) {
    token = saved_token;
    user_input = saved_user_input;
    current_source_file = saved_file;
    current_module_name = saved_mod;
  }
  current_source_file = path;
  user_input = content;
  token = tokenize(content);
  
  parse_module_decl();
  while (token && token.kind != TokenKind.TK_eof) {
    if (is_token("import")) {
      parse_import_decl();
    } else {
      parse_top_level();
    }
  }
}

unittest {
  init_types();
  void* tmp_f = fopen("test_import_module.d", "w");
  assert(tmp_f != null);
  fputs("module test_import_module; void imported_func() {}", tmp_f);
  fclose(tmp_f);
  
  registered_functions_count = 0;
  parsed_modules_set.clear();
  user_input = cast(char*) "import test_import_module;";
  token = tokenize(user_input);
  program();
  
  FunctionSymbol* imp_fs = find_function("_D_imported_func");
  assert(imp_fs != null);
  
  remove("test_import_module.d");

}

unittest {
  reset_ast_state();
  code_count = 0;
  void* fa = fopen("tmp_circ_a.d", "w");
  assert(fa != null);
  fputs("module tmp_circ_a; import tmp_circ_b; int fn_a() { return 1; }", fa);
  fclose(fa);
  void* fb = fopen("tmp_circ_b.d", "w");
  assert(fb != null);
  fputs("module tmp_circ_b; import tmp_circ_a; int fn_b() { return 2; }", fb);
  fclose(fb);

  user_input = cast(char*) "module tmp_circ_a; import tmp_circ_b; int fn_a() { return 1; }";
  token = tokenize(user_input);
  program();
  assert(find_function("_D_fn_a") != null);
  assert(find_function("_D_fn_b") != null);

  remove("tmp_circ_a.d");
  remove("tmp_circ_b.d");
  reset_ast_state();
  code_count = 0;
}

void program() {
  init_types();
  parse_module_decl();
  while (!at_eof()) {
    if (is_token("import")) {
      parse_import_decl();
    } else {
      parse_top_level();
    }
  }
  code[code_count] = null;
}


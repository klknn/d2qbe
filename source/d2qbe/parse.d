/**
 * Recursive-descent parser for the d2qbe `-betterC` D subset.
 * Parses declarations, types, expressions, statements, templates, and
 * compile-time conditionals (`version`, `debug`, `static if`, `static foreach`)
 * into AST nodes stored in `code[]`.
 */
module d2qbe.parse;

import d2qbe.ast;
import d2qbe.ctfe;
import d2qbe.tokenize;
import d2qbe.c_declarations;
import d2qbe.config;


const(char)*[MAX_SYM_UDAS] pending_udas;
int pending_uda_count = 0;
bool pending_fn_nothrow = false;
bool pending_fn_pure = false;
bool pending_fn_nogc = false;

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
         (tok.len == 8 && strncmp(tok.str, "property", 8) == 0);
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
    char* rhs_base = cast(char*) calloc(1, rhs_tok.len + 1);
    memcpy(rhs_base, rhs_tok.str, rhs_tok.len);
    char* rhs_name = rhs_base;
    if (is_token("!")) {
      rhs_name = resolve_template_instantiation(rhs_base);
    }
    TypeSeq* seq = find_type_seq(rhs_name);
    if (seq && is_token(";")) {
      register_type_seq(alias_name, &seq.items[0], seq.count);
      expect(";");
      return;
    }
    token = saved_rhs;
  }
  Type target_type;
  parse_type(&target_type);
  expect(";");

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
  t.name = null;
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  t.qualifiers = 0;
  for (int i = 0; i < 5; i++) {
    t.array_sizes[i] = 0;
  }
  int outer_quals = 0;
  bool is_const_paren = false;
  while (is_type_qualifier(token.str, token.len)) {
    if (consume("const")) outer_quals |= QUAL_CONST;
    else if (consume("immutable")) outer_quals |= QUAL_IMMUTABLE;
    else if (consume("shared")) outer_quals |= QUAL_SHARED;
    else if (consume("inout")) outer_quals |= QUAL_INOUT;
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
      char* base_name = cast(char*) calloc(1, base_tok.len + 1);
      memcpy(base_name, base_tok.str, base_tok.len);

      char* name;
      if (is_token("!")) {
        name = resolve_template_instantiation(base_name);
      } else {
        name = base_name;
      }

      TypeSeq* seq = find_type_seq(name);
      if (seq && consume("[")) {
        int sidx = eval_const_expr(expr());
        expect("]");
        if (sidx < 0 || sidx >= seq.count) {
          error_at(token.str, "type sequence index out of bounds");
        }
        t = seq.items[sidx];
        t.qualifiers |= outer_quals;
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
    if (is_const_paren) t.qualifiers = 0;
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
    if (is_const_paren) t.qualifiers = 0;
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
    block = cast(Node*) calloc(1, Node.sizeof);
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
  Token* head = null;
  Token* prev = null;
  for (Token* curr = start; curr && curr != end; curr = curr.next) {
    if (curr.kind == TokenKind.TK_identifier && curr.len == var_tok.len &&
        strncmp(curr.str, var_tok.str, var_tok.len) == 0) {
      if (val < 0) {
        Token* neg = cast(Token*) calloc(1, Token.sizeof);
        neg.kind = TokenKind.TK_reserved;
        neg.str = cast(char*) "-";
        neg.len = 1;
        if (!head) head = neg;
        if (prev) prev.next = neg;
        prev = neg;
      }
      int abs_val = val < 0 ? -val : val;
      char[32] buf;
      snprintf(&buf[0], 32, "%d", abs_val);
      char* num_str = cast(char*) calloc(1, strlen(&buf[0]) + 1);
      strcpy(num_str, &buf[0]);
      Token* nt = cast(Token*) calloc(1, Token.sizeof);
      nt.kind = TokenKind.TK_num;
      nt.val = abs_val;
      nt.str = num_str;
      nt.len = cast(int) strlen(num_str);
      if (!head) head = nt;
      if (prev) prev.next = nt;
      prev = nt;
    } else {
      Token* cp = cast(Token*) calloc(1, Token.sizeof);
      cp.kind = curr.kind;
      cp.str = curr.str;
      cp.len = curr.len;
      cp.val = curr.val;
      if (!head) head = cp;
      if (prev) prev.next = cp;
      prev = cp;
    }
  }
  return head;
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

/// Copies `[start, end)` substituting optional `idx_tok` with `idx_val` and `var_tok` with `val_tokens`.
Token* copy_tokens_subst_var(Token* start, Token* end, Token* idx_tok, int idx_val, Token* var_tok, Token* val_tokens) {
  Token* head = null;
  Token* prev = null;
  for (Token* curr = start; curr && curr != end; curr = curr.next) {
    if (idx_tok && curr.kind == TokenKind.TK_identifier && curr.len == idx_tok.len &&
        strncmp(curr.str, idx_tok.str, idx_tok.len) == 0) {
      char[32] buf;
      snprintf(&buf[0], 32, "%d", idx_val);
      char* nstr = cast(char*) calloc(1, strlen(&buf[0]) + 1);
      strcpy(nstr, &buf[0]);
      Token* nt = cast(Token*) calloc(1, Token.sizeof);
      nt.kind = TokenKind.TK_num;
      nt.str = nstr;
      nt.len = cast(int) strlen(nstr);
      nt.val = idx_val;
      if (!head) head = nt;
      if (prev) prev.next = nt;
      prev = nt;
      continue;
    }
    if (var_tok && curr.kind == TokenKind.TK_identifier && curr.len == var_tok.len &&
        strncmp(curr.str, var_tok.str, var_tok.len) == 0) {
      for (Token* vt = val_tokens; vt; vt = vt.next) {
        Token* ct = cast(Token*) calloc(1, Token.sizeof);
        ct.kind = vt.kind;
        ct.str = vt.str;
        ct.len = vt.len;
        ct.val = vt.val;
        if (!head) head = ct;
        if (prev) prev.next = ct;
        prev = ct;
      }
      continue;
    }
    Token* nt = cast(Token*) calloc(1, Token.sizeof);
    nt.kind = curr.kind;
    nt.str = curr.str;
    nt.len = curr.len;
    nt.val = curr.val;
    if (!head) head = nt;
    if (prev) prev.next = nt;
    prev = nt;
  }
  return head;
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

Node* parse_static_foreach(bool is_top_level) {
  expect("static");
  expect("foreach");
  expect("(");

  Token* idx_tok = null;
  Token* var_tok = null;
  if (is_type_name(token.str, token.len) || is_type_start(token)) {
    Token* checkpoint = token;
    Type t;
    parse_type(&t);
    Token* id = consume_ident();
    if (id && (is_token(";") || is_token(","))) {
      var_tok = id;
    } else {
      token = checkpoint;
      var_tok = expect_ident();
    }
  } else {
    var_tok = expect_ident();
  }
  if (consume(",")) {
    idx_tok = var_tok;
    consume("alias");
    if (is_type_name(token.str, token.len) || is_type_start(token)) {
      Token* cp2 = token;
      Type t2;
      parse_type(&t2);
      Token* id2 = consume_ident();
      if (id2 && is_token(";")) {
        var_tok = id2;
      } else {
        token = cp2;
        var_tok = expect_ident();
      }
    } else {
      var_tok = expect_ident();
    }
  }

  expect(";");

  // Mode 1: static foreach ([i,] m; __traits(allMembers/derivedMembers/getAttributes/getFunctionAttributes, Sym))
  if (consume("__traits")) {
    expect("(");
    Token* kind = expect_ident();
    expect(",");
    const(char)* target_name = null;
    if ((kind.len == 13 && strncmp(kind.str, "getAttributes", 13) == 0) ||
        (kind.len == 21 && strncmp(kind.str, "getFunctionAttributes", 21) == 0)) {
      Token* sym_tok = expect_ident();
      char* sname = cast(char*) calloc(1, sym_tok.len + 1);
      memcpy(sname, sym_tok.str, sym_tok.len);
      target_name = sname;
    } else {
      Type target_t;
      parse_type(&target_t);
      target_name = target_t.name;
    }
    expect(")");
    expect(")");
    Token* body_start = null;
    Token* body_end = null;
    capture_static_foreach_body(&body_start, &body_end);

    Node* block = null;
    NodeList* stmts = null;
    if (!is_top_level) {
      block = cast(Node*) calloc(1, Node.sizeof);
      block.kind = NodeKind.NK_block;
      stmts = &block.statements;
    }
    const(char)*[64] mnames;
    int mcount = 0;
    if ((kind.len == 10 && strncmp(kind.str, "allMembers", 10) == 0) ||
        (kind.len == 14 && strncmp(kind.str, "derivedMembers", 14) == 0)) {
      mcount = collect_struct_member_names(target_name, &mnames[0], 64);
    } else if (kind.len == 13 && strncmp(kind.str, "getAttributes", 13) == 0) {
      UDAEntry* u = find_uda(target_name);
      if (u) {
        for (int ui = 0; ui < u.count; ui++) mnames[mcount++] = u.attrs[ui];
      }
    } else if (kind.len == 21 && strncmp(kind.str, "getFunctionAttributes", 21) == 0) {
      mcount = collect_fn_attr_names(target_name, &mnames[0], 64);
    }
    Token* saved_token = token;
    for (int k = 0; k < mcount; k++) {
      Token* str_tok = cast(Token*) calloc(1, Token.sizeof);
      str_tok.kind = TokenKind.TK_str_literal;
      str_tok.str = cast(char*) mnames[k];
      str_tok.len = cast(int) strlen(mnames[k]);
      Token* iter_tokens = copy_tokens_subst_var(body_start, body_end, idx_tok, k, var_tok, str_tok);
      run_static_foreach_iter(is_top_level, iter_tokens, saved_token, &stmts);
    }
    return block;
  }

  // Mode 2b: static foreach ([i,] T; AliasSeq!(...) / TypeSeq)
  if (token.kind == TokenKind.TK_identifier) {
    Token* seq_cp = token;
    Token* seq_tok = consume_ident();
    char* seq_base = cast(char*) calloc(1, seq_tok.len + 1);
    memcpy(seq_base, seq_tok.str, seq_tok.len);
    char* seq_name = seq_base;
    if (is_token("!")) {
      seq_name = resolve_template_instantiation(seq_base);
    }
    TypeSeq* seq = find_type_seq(seq_name);
    if (seq && consume(")")) {
      Token* body_start = null;
      Token* body_end = null;
      capture_static_foreach_body(&body_start, &body_end);
      Node* block = null;
      NodeList* stmts = null;
      if (!is_top_level) {
        block = cast(Node*) calloc(1, Node.sizeof);
        block.kind = NodeKind.NK_block;
        stmts = &block.statements;
      }
      Token* saved_token = token;
      for (int k = 0; k < seq.count; k++) {
        Token* t_toks = type_to_tokens(&seq.items[k]);
        Token* iter_tokens = copy_tokens_subst_var(body_start, body_end, idx_tok, k, var_tok, t_toks);
        run_static_foreach_iter(is_top_level, iter_tokens, saved_token, &stmts);
      }
      return block;
    }
    token = seq_cp;
  }

  // Mode 2: static foreach ([i,] f; obj.tupleof)
  if (token.kind == TokenKind.TK_identifier && token.next && token.next.len == 1 && token.next.str[0] == '.' &&
      token.next.next && token.next.next.len == 7 && strncmp(token.next.next.str, "tupleof", 7) == 0) {
    Token* obj_tok = consume_ident();
    expect(".");
    consume_ident(); // tupleof
    expect(")");
    Token* body_start = null;
    Token* body_end = null;
    capture_static_foreach_body(&body_start, &body_end);

    Node* block = null;
    NodeList* stmts = null;
    if (!is_top_level) {
      block = cast(Node*) calloc(1, Node.sizeof);
      block.kind = NodeKind.NK_block;
      stmts = &block.statements;
    }
    Type vt;
    StructType* st = null;
    if (find_parse_var(obj_tok, &vt)) st = find_struct(vt.name);
    Token* saved_token = token;
    if (st) {
      for (int k = 0; k < st.members_count; k++) {
        Token* ot = cast(Token*) calloc(1, Token.sizeof);
        ot.kind = TokenKind.TK_identifier;
        ot.str = obj_tok.str;
        ot.len = obj_tok.len;
        Token* dot_t = make_synth_token(TokenKind.TK_reserved, ".");
        Token* mt = make_synth_token(TokenKind.TK_identifier, st.members[k].name);
        ot.next = dot_t;
        dot_t.next = mt;
        Token* iter_tokens = copy_tokens_subst_var(body_start, body_end, idx_tok, k, var_tok, ot);
        run_static_foreach_iter(is_top_level, iter_tokens, saved_token, &stmts);
      }
    }
    return block;
  }

  // Mode 3: numeric range static foreach (i; start .. end)
  Node* start_node = expr();
  int start_val = eval_const_expr(start_node);
  expect("..");
  Node* end_node = expr();
  int end_val = eval_const_expr(end_node);
  expect(")");

  Token* body_start = null;
  Token* body_end = null;
  capture_static_foreach_body(&body_start, &body_end);

  Node* block = null;
  NodeList* stmts = null;
  if (!is_top_level) {
    block = cast(Node*) calloc(1, Node.sizeof);
    block.kind = NodeKind.NK_block;
    stmts = &block.statements;
  }

  Token* saved_token = token;
  for (int idx = start_val; idx < end_val; idx++) {
    Token* iter_tokens = copy_tokens_subst_int(body_start, body_end, var_tok, idx);
    run_static_foreach_iter(is_top_level, iter_tokens, saved_token, &stmts);
  }

  return block;
}

/**
 * Creates a new AST node of the given kind.
 */
Node* new_node(NodeKind kind) {
  Node* node = cast(Node*) calloc(1, Node.sizeof);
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
      return new_node_num(seq ? seq.count : 0);
    }
    error_at(token.str, "unknown type property");
  }
  Type t;
  parse_type(&t);
  if (!is_token("(")) {
    expect(".");
    return primary();
  }
  Node* node = new_node(NodeKind.NK_funcall);
  Token* fn_tok = cast(Token*) calloc(1, Token.sizeof);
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
  return node;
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
  reset_ast_state();
}

/// Parses an identifier-led primary expression (constant, template call, function call, or variable).
Node* parse_ident_primary(Token* tok) {
  int const_val;
  if (lookup_constant(tok, &const_val)) return new_node_num(const_val);

  Token* final_tok = tok;
  if (is_token("!")) {
    char* base_name = cast(char*) calloc(1, tok.len + 1);
    memcpy(base_name, tok.str, tok.len);
    char* tmpl_mangled = resolve_template_instantiation(base_name);
    final_tok = cast(Token*) calloc(1, Token.sizeof);
    final_tok.kind = TokenKind.TK_identifier;
    final_tok.str = tmpl_mangled;
    final_tok.len = cast(int) strlen(tmpl_mangled);
    if (lookup_constant(final_tok, &const_val)) return new_node_num(const_val);
  }
  Node* node = new_node(NodeKind.NK_lvar);
  if (consume("(")) {
    node.kind = NodeKind.NK_funcall;
    parse_call_args(node);
  }
  node.ident = final_tok;
  return node;
}

/// Parses chained postfix operators (`[i]`, `[a..b]`, `.member`, `.method()`, `()`, `++`, `--`).
Node* parse_postfix(Node* node) {
  for (;;) {
    if (consume("[")) {
      Node* start_expr = expr();
      if (consume("..")) {
        Node* slice = new_node(NodeKind.NK_slice);
        slice.lhs = node;
        slice.rhs = start_expr;
        slice.cond = expr();
        expect("]");
        node = slice;
      } else {
        Node* idx = new_node(NodeKind.NK_index);
        idx.lhs = node;
        idx.rhs = start_expr;
        expect("]");
        node = idx;
      }
    } else if (consume(".")) {
      Token* mem_tok;
      if (consume("sizeof")) {
        mem_tok = cast(Token*) calloc(1, Token.sizeof);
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
      Node* dot_node = new_node(NodeKind.NK_dot);
      dot_node.lhs = node;
      dot_node.ident = mem_tok;
      if (consume("(")) {
        Node* call = new_node(NodeKind.NK_funcall);
        call.lhs = dot_node;
        parse_call_args(call);
        node = call;
      } else {
        node = dot_node;
      }
    } else if (consume("(")) {
      Node* call = new_node(NodeKind.NK_funcall);
      call.lhs = node;
      parse_call_args(call);
      node = call;
    } else if (consume("++")) {
      Node* inc = new_node(NodeKind.NK_post_inc);
      inc.lhs = node;
      node = inc;
    } else if (consume("--")) {
      Node* dec = new_node(NodeKind.NK_post_dec);
      dec.lhs = node;
      node = dec;
    } else {
      break;
    }
  }
  return node;
}

/// Returns true if `start` begins a lambda literal `(params) => expr` or `(params) { stmts }`.
bool is_lambda_start(Token* start) {
  if (!start || start.len != 1 || start.str[0] != '(') return false;
  Token* after = skip_balanced_tokens(start, '(', ')');
  if (!after) return false;
  if (after.len == 2 && strncmp(after.str, "=>", 2) == 0) return true;
  if (after.len == 1 && after.str[0] == '{') return true;
  return false;
}

/// Parses a lambda literal `(Params) => expr` or `(Params) { stmts }` into an `NK_lambda` node.
Node* parse_lambda() {
  Node* node = new_node(NodeKind.NK_lambda);
  expect("(");
  int n = 0;
  while (!consume(")")) {
    assert(n < MAX_PARAM_SIZE, "too many lambda parameters");
    consume("scope");
    bool is_param_ref = consume("ref");
    parse_type(&node.params_types[n]);
    node.params_types[n].is_ref = is_param_ref;
    node.params[n] = expect_ident();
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
Node* primary() {
  Node* node;
  if (is_lambda_start(token)) {
    node = parse_lambda();
  } else if (consume("(")) {
    node = expr();
    expect(")");
  } else if (consume("true")) {
    node = new_node_num(1);
  } else if (consume("false") || consume("null")) {
    node = new_node_num(0);
  } else if (is_token("this")) {
    Token* this_tok = token;
    consume("this");
    node = new_node(NodeKind.NK_lvar);
    node.ident = this_tok;
  } else if (consume("is")) {
    node = parse_is_expr();
  } else if (consume("__traits")) {
    node = parse_traits_expr();
  } else if (consume("cast")) {
    expect("(");
    Type cast_type;
    parse_type(&cast_type);
    expect(")");
    node = new_node(NodeKind.NK_cast_);
    node.type = cast_type;
    node.lhs = unary();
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
      node = new_node_num(expect_number());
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
    return node;
  }
  if (consume("--")) {
    Node* node = new_node(NodeKind.NK_pre_dec);
    node.lhs = unary();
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
    return new_node_binop(NodeKind.NK_sub, new_node_num(0), unary());
  }
  if (consume("+")) {
    return primary();
  }
  if (consume("!")) {
    Node* node = new_node(NodeKind.NK_logical_not);
    node.lhs = unary();
    return node;
  }
  if (consume("~")) {
    Node* node = new_node(NodeKind.NK_bitwise_not);
    node.lhs = unary();
    return node;
  }
  return primary();
}

/**
 * Parses a multiplicative expression (*, /).
 * EBNF: mul = unary ("*" unary | "/" unary)*
 */
Node* parse_mul() {
  Node* node = unary();
  for (;;) {
    if (consume("*")) {
      printf("# DEBUG: parse_mul matched '*'\n");
      node = new_node_binop(NodeKind.NK_mul, node, unary());
      printf("# DEBUG: parse_mul created NodeKind.NK_mul=%d node.kind=%d\n", NodeKind.NK_mul, node.kind);
    }
    else if (consume("/")) {
      node = new_node_binop(NodeKind.NK_div, node, unary());
    }
    else if (consume("%")) {
      node = new_node_binop(NodeKind.NK_mod, node, unary());
    }
    else {
      return node;
    }
  }
}

/**
 * Parses an additive expression (+, -).
 * EBNF: add = mul ("+" mul | "-" mul)*
 */
Node* parse_add() {
  Node* node = parse_mul();
  for (;;) {
    if (consume("+")) {
      node = new_node_binop(NodeKind.NK_add, node, parse_mul());
    }
    else if (consume("-")) {
      node = new_node_binop(NodeKind.NK_sub, node, parse_mul());
    }
    else {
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
      node = new_node_binop(NodeKind.NK_lt_op, node, parse_shift());
    }
    else if (consume("<=")) {
      node = new_node_binop(NodeKind.NK_le, node, parse_shift());
    }
    else if (consume(">")) {
      node = new_node_binop(NodeKind.NK_lt_op, parse_shift(), node);
    }
    else if (consume(">=")) {
      node = new_node_binop(NodeKind.NK_le, parse_shift(), node);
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
      node = new_node_binop(NodeKind.NK_eq, node, relational());
    }
    else if (consume("!=")) {
      node = new_node_binop(NodeKind.NK_ne, node, relational());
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
      Node* binop = new_node_binop(op_kind, lhs, rhs);
      return new_node_binop(NodeKind.NK_assign, lhs, binop);
    }
  }
  
  if (consume("=")) {
    lhs = new_node_binop(NodeKind.NK_assign, lhs, parse_assign());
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
  while (tok && (is_type_qualifier(tok.str, tok.len) ||
                 (tok.len == 6 && strncmp(tok.str, "extern", 6) == 0))) {
    if (tok.next && tok.next.len == 1 && tok.next.str[0] == '(') {
      Token* type_tok = tok.next.next;
      if (type_tok && is_type_name(type_tok.str, type_tok.len)) has_type_name = true;
      tok = skip_balanced_tokens(tok.next, '(', ')');
    } else {
      tok = tok.next;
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
  Token* t = cast(Token*) calloc(1, Token.sizeof);
  t.kind = TokenKind.TK_identifier;
  t.str = cast(char*) name;
  t.len = cast(int) strlen(name);
  return t;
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
  
  Token* ident1 = null;
  if (is_type_name(token.str, token.len) || is_type_start(token)) {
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
  type2.ptr_depth = 0;
  type2.array_dims = 0;
  type2.is_slice = false;
  type2.is_ref = false;
  type2.fn_type_id = 0;
  
  bool is_ref2 = false;
  if (consume(",")) {
    is_ref2 = consume("ref");
    if (is_type_name(token.str, token.len) || is_type_start(token)) {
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
  Node* loop_body = stmt();
  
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
  Node* dummy = cast(Node*) calloc(1, Node.sizeof);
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
  if (consume("auto")) {
    t.name = "auto";
    t.ptr_depth = 0;
    t.array_dims = 0;
    t.is_slice = false;
    t.is_ref = false;
    t.fn_type_id = 0;
  } else {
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
  }
  expect(";");
  char* vname = cast(char*) calloc(1, ident.len + 1);
  memcpy(vname, ident.str, ident.len);
  if (strcmp(node.type.name, "auto") == 0 && node.lhs != null) {
    Type inf_t;
    if (infer_expr_type(node.lhs, &inf_t)) {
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
    bool check_terminator = false;
    for (NodeList* curr = &node.rhs.statements; curr; curr = curr.next) {
      if (!curr.value) continue;
      if (curr.value.kind == NodeKind.NK_case_ || curr.value.kind == NodeKind.NK_default_) {
        if (check_terminator) {
          error_at(token.str, "switch case fallthrough is disallowed; case must end with break, return, or continue");
        }
        check_terminator = true;
      } else if (curr.value.kind == NodeKind.NK_break_ || curr.value.kind == NodeKind.NK_return_ ||
                 curr.value.kind == NodeKind.NK_continue_ || curr.value.kind == NodeKind.NK_goto) {
        check_terminator = false;
      }
    }
    if (check_terminator) {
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
  if (consume("switch")) return parse_switch_stmt();
  if (consume("case")) {
    Node* node = new_node(NodeKind.NK_case_);
    int val;
    Token* tok = consume_ident();
    if (tok) {
      if (!lookup_constant(tok, &val)) error_at(tok.str, "unknown case constant");
    } else {
      val = expect_number();
    }
    node.val = val;
    expect(":");
    return node;
  }
  if (consume("default")) { expect(":"); return new_node(NodeKind.NK_default_); }
  if (consume("if")) return parse_if_stmt();
  if (consume("while")) return parse_while_stmt();
  if (consume("do")) return parse_do_while_stmt();
  if (is_token("foreach") || is_token("foreach_reverse")) return parse_foreach();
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
    Token* t = cast(Token*) calloc(1, Token.sizeof);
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
  Token* t = cast(Token*) calloc(1, Token.sizeof);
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
  
  StructType st;
  st.name = name;
  st.members_count = 0;
  st.size = 0;
  st.alignment = 1;
  st.is_union = is_union;
  
  expect("{");
  while (!consume("}")) {
    while (consume_attr()) {}
    if (is_token("this")) {
      consume("this");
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
      
      Token* fn_tok = cast(Token*) calloc(1, Token.sizeof);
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
      
      Token* fn_tok = cast(Token*) calloc(1, Token.sizeof);
      fn_tok.kind = TokenKind.TK_identifier;
      fn_tok.str = mangled_name;
      fn_tok.len = cast(int) strlen(mangled_name);
      
      Node* fn = parse_function(&ret_type, fn_tok, name, false);
      add_to_code(fn);
      continue;
    }
    
    bool is_ret_ref = consume("ref");
    Type t;
    parse_type(&t);
    t.is_ref = is_ret_ref;
    Token* mem_ident = consume_ident();
    if (!mem_ident) error_at(token.str, "member name expected");
    
    if (is_token("(")) {
      char[256] mangled;
      snprintf(&mangled[0], 256, "_D_struct_%s_%.*s", name, mem_ident.len, mem_ident.str);
      char* mangled_name = cast(char*) calloc(1, strlen(&mangled[0]) + 1);
      strcpy(mangled_name, &mangled[0]);
      
      Token* fn_tok = cast(Token*) calloc(1, Token.sizeof);
      fn_tok.kind = TokenKind.TK_identifier;
      fn_tok.str = mangled_name;
      fn_tok.len = cast(int) strlen(mangled_name);
      
      Node* fn = parse_function(&t, fn_tok, name, false);
      add_to_code(fn);
      continue;
    }
    if (is_ret_ref) error_at(token.str, "struct fields cannot be ref");
    
    expect(";");
    
    char* mem_name = cast(char*) calloc(1, mem_ident.len + 1);
    memcpy(mem_name, mem_ident.str, mem_ident.len);
    
    int mem_size = get_type_size(&t);
    int mem_align = get_type_alignment(&t);
    
    Member m;
    m.name = mem_name;
    m.type = t;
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
  
  assert(registered_structs_count < MAX_STRUCTS, "registered_structs overflow");
  registered_structs[registered_structs_count++] = st;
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
/// Parses a parenthesized template parameter list `(T, int N, ...)` into `tmpl`.
void parse_template_params(TemplateSymbol* tmpl) {
  expect("(");
  tmpl.param_count = 0;
  tmpl.param_name = null;
  tmpl.is_variadic_param = false;
  while (!consume(")")) {
    assert(tmpl.param_count < MAX_TEMPLATE_PARAMS, "too many template parameters");
    bool is_val = false;
    if ((is_type_name(token.str, token.len) || is_type_qualifier(token.str, token.len)) &&
        token.next && token.next.kind == TokenKind.TK_identifier) {
      Type dummy_t;
      parse_type(&dummy_t);
      is_val = true;
    }
    Token* param_tok = consume_ident();
    if (!param_tok) error_at(token.str, "template parameter name expected");
    char* pname = cast(char*) calloc(1, param_tok.len + 1);
    memcpy(pname, param_tok.str, param_tok.len);
    tmpl.param_names[tmpl.param_count] = pname;
    tmpl.param_is_value[tmpl.param_count] = is_val;
    if (tmpl.param_count == 0) tmpl.param_name = pname;
    tmpl.param_count++;
    if (consume("...")) {
      tmpl.is_variadic_param = true;
    }
    consume(",");
  }
}

/// Parses an optional template `if (...)` constraint clause into `tmpl`.
void parse_template_constraint(TemplateSymbol* tmpl) {
  tmpl.constraint_start = null;
  tmpl.constraint_end = null;
  if (!consume("if")) return;
  expect("(");
  tmpl.constraint_start = token;
  int nest = 1;
  while (token && token.kind != TokenKind.TK_eof) {
    if (token.len == 1 && token.str[0] == '(') nest++;
    else if (token.len == 1 && token.str[0] == ')') {
      nest--;
      if (nest == 0) {
        tmpl.constraint_end = token;
        token = token.next;
        return;
      }
    }
    token = token.next;
  }
  error_at(tmpl.constraint_start.str, "unclosed template constraint");
}

/// Captures a `{ ... }` token span up to its matching closing brace.
void capture_brace_body(Token** out_start, Token** out_end) {
  expect("{");
  Token* start = token;
  Token* end = null;
  int nest = 1;
  while (token && token.kind != TokenKind.TK_eof) {
    if (token.len == 1 && token.str[0] == '{') {
      nest++;
    } else if (token.len == 1 && token.str[0] == '}') {
      nest--;
      if (nest == 0) {
        end = token;
        token = token.next;
        break;
      }
    }
    token = token.next;
  }
  if (nest != 0) error_at(start.str, "unclosed template body");
  *out_start = start;
  *out_end = end;
}

/// Parses a `template Name(Params...) [if (...)] { ... }` declaration.
void parse_template() {
  expect("template");
  Token* name_tok = consume_ident();
  if (!name_tok) error_at(token.str, "template name expected");
  assert(registered_templates_count < MAX_TEMPLATES, "registered_templates overflow");
  TemplateSymbol* tmpl = &registered_templates[registered_templates_count];
  char* name = cast(char*) calloc(1, name_tok.len + 1);
  memcpy(name, name_tok.str, name_tok.len);
  flush_pending_udas(name);
  tmpl.name = name;
  parse_template_params(tmpl);
  parse_template_constraint(tmpl);
  capture_brace_body(&tmpl.body_start, &tmpl.body_end);
  registered_templates_count++;
}

TemplateSymbol* find_template(const(char)* name) {
  for (int i = 0; i < registered_templates_count; i++) {
    if (strcmp(registered_templates[i].name, name) == 0) {
      return &registered_templates[i];
    }
  }
  return null;
}

bool is_type_start(Token* tok) {
  if (!tok) return false;
  if (tok.len == 6 && strncmp(tok.str, "typeof", 6) == 0) return true;
  if (is_type_name(tok.str, tok.len)) return true;
  Token* next = tok.next;
  if (next && next.len == 1 && next.str[0] == '!') {
    char* name = cast(char*) calloc(1, tok.len + 1);
    memcpy(name, tok.str, tok.len);
    if (find_template(name)) {
      return true;
    }
  }
  return false;
}

bool is_type_expression_start(Token* tok) {
  if (!is_type_start(tok)) return false;
  Token* t = tok;
  t = t.next;
  if (t && t.len == 1 && t.str[0] == '!') {
    t = t.next;
    if (t && t.len == 1 && t.str[0] == '(') {
      int nest = 1;
      t = t.next;
      while (t && t.kind != TokenKind.TK_eof) {
        if (t.len == 1 && t.str[0] == '(') nest++;
        else if (t.len == 1 && t.str[0] == ')') {
          nest--;
          if (nest == 0) {
            t = t.next;
            break;
          }
        }
        t = t.next;
      }
    } else {
      if (t) t = t.next;
      while (t && t.len == 1 && t.str[0] == '*') {
        t = t.next;
      }
    }
  }
  while (t && t.len == 1 && t.str[0] == '*') {
    t = t.next;
  }
  while (t && t.len == 1 && t.str[0] == '[') {
    int bnest = 1;
    t = t.next;
    while (t && t.kind != TokenKind.TK_eof && bnest > 0) {
      if (t.len == 1 && t.str[0] == '[') bnest++;
      else if (t.len == 1 && t.str[0] == ']') bnest--;
      t = t.next;
    }
  }
  return t && t.len == 1 && (t.str[0] == '.' || t.str[0] == '(');
}

bool is_type_property_expression(Token* tok) {
  if (!is_type_start(tok)) return false;
  Token* t = tok;
  t = t.next;
  if (t && t.len == 1 && t.str[0] == '!') {
    t = t.next;
    if (t && t.len == 1 && t.str[0] == '(') {
      int nest = 1;
      t = t.next;
      while (t && t.kind != TokenKind.TK_eof) {
        if (t.len == 1 && t.str[0] == '(') nest++;
        else if (t.len == 1 && t.str[0] == ')') {
          nest--;
          if (nest == 0) {
            t = t.next;
            break;
          }
        }
        t = t.next;
      }
    } else {
      if (t) t = t.next;
      while (t && t.len == 1 && t.str[0] == '*') {
        t = t.next;
      }
    }
  }
  while (t && t.len == 1 && t.str[0] == '*') {
    t = t.next;
  }
  if (t && t.len == 1 && t.str[0] == '.') {
    t = t.next;
    if (t && (t.len == 6 && strncmp(t.str, "sizeof", 6) == 0 ||
              t.len == 4 && strncmp(t.str, "init", 4) == 0 ||
              t.len == 7 && strncmp(t.str, "alignof", 7) == 0 ||
              t.len == 7 && strncmp(t.str, "tupleof", 7) == 0 ||
              t.len == 6 && strncmp(t.str, "length", 6) == 0)) {
      return true;
    }
  }
  return false;
}

/// Appends `toks` to the linked list `tail` and returns the new tail.
Token* append_token_chain(Token* tail, Token* toks) {
  if (!toks) return tail;
  if (tail) tail.next = toks;
  Token* c = toks;
  while (c.next) c = c.next;
  return c;
}

/// Wraps a token list in `qual( ... )`.
Token* wrap_tokens_qualifier(Token* inner, const(char)* qual) {
  Token* qt = make_synth_token(TokenKind.TK_reserved, qual);
  Token* lp = make_synth_token(TokenKind.TK_reserved, "(");
  Token* rp = make_synth_token(TokenKind.TK_reserved, ")");
  qt.next = lp;
  Token* tail = append_token_chain(lp, inner);
  tail.next = rp;
  return qt;
}

Token* type_to_tokens(Type* t) {
  Token* head = null;
  Token* curr = null;

  if (t.fn_type_id > 0) {
    FnType* ft = get_fn_type(t.fn_type_id);
    if (ft) {
      head = type_to_tokens(&ft.return_type);
      curr = head;
      while (curr.next) curr = curr.next;
      const(char)* kw_str = "function";
      if (ft.is_delegate) kw_str = "delegate";
      Token* kw = make_synth_token(TokenKind.TK_reserved, kw_str);
      Token* lp = make_synth_token(TokenKind.TK_reserved, "(");
      curr.next = kw;
      kw.next = lp;
      curr = lp;
      for (int i = 0; i < ft.num_params; i++) {
        if (i > 0) {
          Token* cm = make_synth_token(TokenKind.TK_reserved, ",");
          curr.next = cm;
          curr = cm;
        }
        curr = append_token_chain(curr, type_to_tokens(&ft.param_types[i]));
      }
      Token* rp = make_synth_token(TokenKind.TK_reserved, ")");
      curr.next = rp;
      curr = rp;
    }
  }
  if (!head) {
    head = cast(Token*) calloc(1, Token.sizeof);
    head.kind = TokenKind.TK_identifier;
    head.str = cast(char*) t.name;
    head.len = cast(int) strlen(t.name);
    curr = head;
  }

  for (int i = 0; i < t.ptr_depth; i++) {
    Token* p = make_synth_token(TokenKind.TK_reserved, "*");
    curr.next = p;
    curr = p;
  }
  for (int i = t.array_dims - 1; i >= 0; i--) {
    Token* ob = make_synth_token(TokenKind.TK_reserved, "[");
    curr.next = ob;
    curr = ob;

    char[20] buf;
    sprintf(&buf[0], "%d", t.array_sizes[i]);
    char* size_str = cast(char*) calloc(1, strlen(&buf[0]) + 1);
    strcpy(size_str, &buf[0]);

    Token* sz = cast(Token*) calloc(1, Token.sizeof);
    sz.kind = TokenKind.TK_num;
    sz.str = size_str;
    sz.len = cast(int) strlen(size_str);
    sz.val = t.array_sizes[i];
    curr.next = sz;
    curr = sz;

    Token* cb = make_synth_token(TokenKind.TK_reserved, "]");
    curr.next = cb;
    curr = cb;
  }
  if (t.is_slice) {
    Token* ob = make_synth_token(TokenKind.TK_reserved, "[");
    Token* cb = make_synth_token(TokenKind.TK_reserved, "]");
    curr.next = ob;
    ob.next = cb;
    curr = cb;
  }
  if ((t.qualifiers & QUAL_CONST) != 0) head = wrap_tokens_qualifier(head, "const");
  if ((t.qualifiers & QUAL_IMMUTABLE) != 0) head = wrap_tokens_qualifier(head, "immutable");
  if ((t.qualifiers & QUAL_SHARED) != 0) head = wrap_tokens_qualifier(head, "shared");
  if ((t.qualifiers & QUAL_INOUT) != 0) head = wrap_tokens_qualifier(head, "inout");
  return head;
}

/// Appends the mangled representation of a single `TemplateArg` onto `dst` starting at `pos`.
int append_mangled_arg(char* dst, int pos, TemplateArg* arg) {
  if (arg.is_value) {
    char[32] vbuf;
    if (arg.int_val < 0) sprintf(&vbuf[0], "vn%d", -arg.int_val);
    else sprintf(&vbuf[0], "v%d", arg.int_val);
    for (int i = 0; vbuf[i]; i++) dst[pos++] = vbuf[i];
    return pos;
  }
  Type* arg_type = &arg.type_val;
  for (int i = 0; arg_type.name[i]; i++) {
    char c = arg_type.name[i];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
      dst[pos++] = c;
    } else {
      dst[pos++] = '_';
    }
  }
  if (arg_type.fn_type_id > 0) {
    char[20] fbuf;
    sprintf(&fbuf[0], "_f%d", arg_type.fn_type_id);
    for (int i = 0; fbuf[i]; i++) dst[pos++] = fbuf[i];
  }
  for (int i = 0; i < arg_type.ptr_depth; i++) dst[pos++] = 'p';
  if (arg_type.is_slice) dst[pos++] = 's';
  for (int i = 0; i < arg_type.array_dims; i++) {
    dst[pos++] = 'a';
    char[20] sz_buf;
    sprintf(&sz_buf[0], "%d", arg_type.array_sizes[i]);
    for (int j = 0; sz_buf[j]; j++) dst[pos++] = sz_buf[j];
  }
  if (arg_type.qualifiers != 0) {
    dst[pos++] = '_';
    dst[pos++] = 'q';
    if ((arg_type.qualifiers & QUAL_CONST) != 0) dst[pos++] = 'c';
    if ((arg_type.qualifiers & QUAL_IMMUTABLE) != 0) dst[pos++] = 'm';
    if ((arg_type.qualifiers & QUAL_SHARED) != 0) dst[pos++] = 'h';
    if ((arg_type.qualifiers & QUAL_INOUT) != 0) dst[pos++] = 'o';
  }
  return pos;
}

/// Mangles a template name together with its instantiation arguments.
char* mangle_template_name_args(const(char)* tmpl_name, TemplateArg* args, int arg_count) {
  char[256] buf;
  int pos = 0;
  for (int i = 0; tmpl_name[i]; i++) buf[pos++] = tmpl_name[i];
  for (int k = 0; k < arg_count; k++) {
    buf[pos++] = '_';
    pos = append_mangled_arg(&buf[0], pos, &args[k]);
  }
  buf[pos] = '\0';
  char* res = cast(char*) calloc(1, pos + 1);
  strcpy(res, &buf[0]);
  return res;
}

/// Substitutes template parameters and self-name across token span `[start, end)`.
Token* copy_and_substitute_span(Token* start, Token* end, TemplateSymbol* tmpl, TemplateArg* args, int arg_count, char* mangled_name) {
  int mangled_len = mangled_name ? cast(int) strlen(mangled_name) : 0;
  Token* new_head = null;
  Token* prev = null;
  Token* prev_prev = null;

  for (Token* curr = start; curr && curr != end; curr = curr.next) {
    int matched = -1;
    if (curr.kind == TokenKind.TK_identifier) {
      for (int k = 0; k < tmpl.param_count && k < arg_count; k++) {
        if (curr.len == strlen(tmpl.param_names[k]) && strncmp(curr.str, tmpl.param_names[k], curr.len) == 0) {
          matched = k;
          break;
        }
      }
    }
    if (matched >= 0) {
      if (args[matched].is_value) {
        Token* nt = cast(Token*) calloc(1, Token.sizeof);
        char* nstr = cast(char*) calloc(1, 24);
        sprintf(nstr, "%d", args[matched].int_val);
        nt.kind = TokenKind.TK_num;
        nt.str = nstr;
        nt.len = cast(int) strlen(nstr);
        nt.val = args[matched].int_val;
        if (!new_head) new_head = nt;
        if (prev) prev.next = nt;
        prev_prev = prev;
        prev = nt;
      } else {
        Token* arg_tokens = type_to_tokens(&args[matched].type_val);
        bool wrap_parens = prev != null && prev.len == 1 && prev.str[0] == '!' && arg_tokens && arg_tokens.next != null;
        if (wrap_parens) {
          Token* lp = make_synth_token(TokenKind.TK_reserved, "(");
          prev.next = lp;
          prev_prev = prev;
          prev = lp;
        }
        for (Token* ac = arg_tokens; ac; ac = ac.next) {
          Token* at = cast(Token*) calloc(1, Token.sizeof);
          at.kind = ac.kind;
          at.str = ac.str;
          at.len = ac.len;
          at.val = ac.val;
          if (!new_head) new_head = at;
          if (prev) prev.next = at;
          prev_prev = prev;
          prev = at;
        }
        if (wrap_parens) {
          Token* rp = make_synth_token(TokenKind.TK_reserved, ")");
          prev.next = rp;
          prev_prev = prev;
          prev = rp;
        }
      }
      continue;
    }
    Token* p = cast(Token*) calloc(1, Token.sizeof);
    bool is_traits_kind = prev_prev != null && prev_prev.len == 8 && strncmp(prev_prev.str, "__traits", 8) == 0 &&
                          prev != null && prev.len == 1 && prev.str[0] == '(';
    bool is_self_inst = curr.next != null && curr.next.len == 1 && curr.next.str[0] == '!';
    if (!is_traits_kind && !is_self_inst && mangled_name && curr.kind == TokenKind.TK_identifier &&
        curr.len == strlen(tmpl.name) && strncmp(curr.str, tmpl.name, curr.len) == 0) {
      p.kind = TokenKind.TK_identifier;
      p.str = mangled_name;
      p.len = mangled_len;
      p.val = curr.val;
    } else {
      p.kind = curr.kind;
      p.str = curr.str;
      p.len = curr.len;
      p.val = curr.val;
    }
    if (!new_head) new_head = p;
    if (prev) prev.next = p;
    prev_prev = prev;
    prev = p;
  }
  return new_head;
}

/// Evaluates a template's optional `if (...)` constraint under substituted arguments.
bool eval_template_constraint(TemplateSymbol* tmpl, TemplateArg* args, int arg_count) {
  if (!tmpl.constraint_start) return true;
  Token* subst = copy_and_substitute_span(tmpl.constraint_start, tmpl.constraint_end, tmpl, args, arg_count, null);
  Token* eof_tok = cast(Token*) calloc(1, Token.sizeof);
  eof_tok.kind = TokenKind.TK_eof;
  eof_tok.str = cast(char*) "";
  if (subst) {
    Token* tail = subst;
    while (tail.next) tail = tail.next;
    tail.next = eof_tok;
  } else {
    subst = eof_tok;
  }
  Token* saved = token;
  token = subst;
  Node* cond = expr();
  int ok = eval_const_expr(cond);
  token = saved;
  return ok != 0;
}

/// Parses template instantiation arguments after `!` (`!int` or `!(int, 4)`).
int parse_template_args(TemplateArg* args) {
  int count = 0;
  if (consume("(")) {
    while (!consume(")")) {
      assert(count < MAX_TEMPLATE_PARAMS, "too many template arguments");
      if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
        args[count].is_value = false;
        parse_type(&args[count].type_val);
      } else {
        args[count].is_value = true;
        args[count].int_val = eval_const_expr(expr());
      }
      count++;
      consume(",");
    }
    return count;
  }
  if (token.kind == TokenKind.TK_num) {
    args[0].is_value = true;
    args[0].int_val = expect_number();
    return 1;
  }
  Token* tok = consume_ident();
  if (!tok) error_at(token.str, "template argument expected");
  args[0].is_value = false;
  char* aname = cast(char*) calloc(1, tok.len + 1);
  memcpy(aname, tok.str, tok.len);
  TypeAlias* al = find_alias(aname);
  if (al) {
    args[0].type_val = al.target_type;
  } else {
    args[0].type_val.name = aname;
    args[0].type_val.ptr_depth = 0;
    args[0].type_val.array_dims = 0;
    args[0].type_val.is_slice = false;
    args[0].type_val.is_ref = false;
    args[0].type_val.fn_type_id = 0;
    args[0].type_val.qualifiers = 0;
  }
  while (consume("*")) args[0].type_val.ptr_depth++;
  return 1;
}

/// Finds a registered template overload matching `base_name`, arity, and `if (...)` constraint.
TemplateSymbol* match_template_overload(const(char)* base_name, TemplateArg* args, int arg_count) {
  for (int i = 0; i < registered_templates_count; i++) {
    TemplateSymbol* cand = &registered_templates[i];
    if (strcmp(cand.name, base_name) != 0) continue;
    if (!cand.is_variadic_param && cand.param_count != arg_count) continue;
    if (eval_template_constraint(cand, args, arg_count)) return cand;
  }
  return null;
}

void parse_template_body_decl() {
  if (consume(";")) return;
  consume_leading_udas();
  if (is_token("struct")) { parse_struct(); return; }
  if (is_token("union")) { parse_union(); return; }
  if (is_token("enum")) { parse_enum(); return; }
  if (is_token("alias")) { parse_alias(); return; }
  if (is_token("static")) {
    if (token.next && token.next.len == 2 && strncmp(token.next.str, "if", 2) == 0) {
      parse_static_if(true);
      return;
    }
    if (token.next && token.next.len == 6 && strncmp(token.next.str, "assert", 6) == 0) {
      parse_static_assert();
      return;
    }
    if (token.next && token.next.len == 7 && strncmp(token.next.str, "foreach", 7) == 0) {
      parse_static_foreach(true);
      return;
    }
  }
  if (!is_type_name(token.str, token.len)) {
    error_at(token.str, "invalid declaration in template body");
  }
  Type decl_type;
  parse_type(&decl_type);
  Token* decl_ident = consume_ident();
  if (!decl_ident) error_at(token.str, "identifier expected in template body");
  if (is_token("(")) {
    add_to_code(parse_function(&decl_type, decl_ident, null, false));
    return;
  }
  Node* gvar = new_node(NodeKind.NK_gvar_decl);
  gvar.type = decl_type;
  gvar.ident = decl_ident;
  if (consume("=")) gvar.lhs = expr();
  expect(";");
  add_to_code(gvar);
}

char* resolve_template_instantiation(const(char)* base_name) {
  if (!find_template(base_name)) return cast(char*) base_name;

  expect("!");
  TemplateArg[MAX_TEMPLATE_PARAMS] args;
  int arg_count = parse_template_args(&args[0]);

  TemplateSymbol* tmpl = match_template_overload(base_name, &args[0], arg_count);
  if (!tmpl) error("no matching template overload for instantiation");

  char* name = mangle_template_name_args(tmpl.name, &args[0], arg_count);
  if (find_type_seq(name) != null) return name;
  if (tmpl.is_variadic_param) {
    Type[MAX_SEQ_ITEMS] seq_items;
    int sc = arg_count < MAX_SEQ_ITEMS ? arg_count : MAX_SEQ_ITEMS;
    for (int k = 0; k < sc; k++) {
      seq_items[k] = args[k].type_val;
    }
    register_type_seq(name, &seq_items[0], sc);
    return name;
  }
  if (find_alias(name) != null) return name;
  if (is_type_name(name, cast(int) strlen(name))) return name;
  if (find_function(name) != null) return name;
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, name) == 0) return name;
  }
  int dummy_const;
  Token tmp_tok;
  tmp_tok.str = name;
  tmp_tok.len = cast(int) strlen(name);
  if (lookup_constant(&tmp_tok, &dummy_const)) return name;

  Token* inst_tokens = copy_and_substitute_span(tmpl.body_start, tmpl.body_end, tmpl, &args[0], arg_count, name);
  if (!inst_tokens) return name;
  Token* tail = inst_tokens;
  while (tail.next) tail = tail.next;
  tail.next = token;
  token = inst_tokens;
  while (token && token != tail.next) {
    parse_template_body_decl();
  }
  return name;
}

unittest {
  init_types();
  registered_templates_count = 0;
  registered_structs_count = 0;
  registered_functions_count = 0;
  user_input = cast(char*) "template Stack(T) { struct Stack { T[10] data; } }";
  token = tokenize(user_input);
  program();
  assert(registered_templates_count == 1);
  assert(strcmp(registered_templates[0].name, "Stack") == 0);
  assert(strcmp(registered_templates[0].param_name, "T") == 0);

  // Test type instantiation
  user_input = cast(char*) "Stack!int s;";
  token = tokenize(user_input);
  Node* var_decl = stmt();
  assert(var_decl != null);
  assert(var_decl.kind == NodeKind.NK_var_decl);
  assert(strcmp(var_decl.type.name, "Stack_int") == 0);
  assert(registered_structs_count == 1);
  assert(strcmp(registered_structs[0].name, "Stack_int") == 0);

  // Test template function instantiation
  user_input = cast(char*) "template swap(T) { void swap(T* a, T* b) {} }";
  token = tokenize(user_input);
  program();
  assert(registered_templates_count == 2);
  
  user_input = cast(char*) "swap!char(x, y);";
  token = tokenize(user_input);
  Node* call_node = stmt();
  assert(call_node != null);
  assert(call_node.kind == NodeKind.NK_funcall);
  assert(strncmp(call_node.ident.str, "swap_char", call_node.ident.len) == 0);
  assert(registered_functions_count == 1);
  assert(strcmp(registered_functions[0].unmangled_name, "swap_char") == 0);
}

unittest {
  reset_ast_state();
  user_input = cast(char*) "struct Pair(K, V) { K a; V b; } struct Vec(T, int N) { T[N] data; } enum bool isInt(T) = is(T == int); int pick(T)() if (is(T == int)) { return 1; } int pick(T)() if (is(T == double)) { return 2; } static assert(isInt!int); static assert(!isInt!double);";
  token = tokenize(user_input);
  program();

  user_input = cast(char*) "Pair!(int, double) p;";
  token = tokenize(user_input);
  Node* pd = stmt();
  assert(pd != null && strcmp(pd.type.name, "Pair_int_double") == 0);
  assert(find_struct("Pair_int_double") != null);

  user_input = cast(char*) "Vec!(int, 4) v;";
  token = tokenize(user_input);
  Node* vd = stmt();
  assert(vd != null && strcmp(vd.type.name, "Vec_int_v4") == 0);
  StructType* vst = find_struct("Vec_int_v4");
  assert(vst != null && vst.size == 16);

  user_input = cast(char*) "pick!int();";
  token = tokenize(user_input);
  Node* c1 = stmt();
  assert(c1 != null && strncmp(c1.ident.str, "pick_int", c1.ident.len) == 0);
  user_input = cast(char*) "pick!double();";
  token = tokenize(user_input);
  Node* c2 = stmt();
  assert(c2 != null && strncmp(c2.ident.str, "pick_double", c2.ident.len) == 0);
  reset_ast_state();
}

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
Node* parse_function(Type* ret_type, Token* func_name, const(char)* struct_name, bool is_extern_c) {
  Node* node = new_node(NodeKind.NK_defun);
  node.ident = func_name;
  node.return_type = *ret_type;
  node.is_extern_c = is_extern_c;
  
  expect("(");
  int i = 0;
  if (struct_name) {
    Token* this_tok = cast(Token*) calloc(1, Token.sizeof);
    this_tok.kind = TokenKind.TK_identifier;
    this_tok.str = cast(char*) "this";
    this_tok.len = 4;
    node.params[0] = this_tok;
    node.params_types[0].name = struct_name;
    node.params_types[0].ptr_depth = 1;
    node.params_types[0].array_dims = 0;
    i = 1;
  }
  
  while (!consume(")")) {
    if (consume("...")) {
      node.is_variadic = true;
      expect(")");
      break;
    }
    assert(i < MAX_PARAM_SIZE);
    consume("scope");
    bool is_param_ref = consume("ref");
    parse_type(&node.params_types[i]);
    node.params_types[i].is_ref = is_param_ref;
    node.params[i] = consume_ident();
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
  pending_fn_nothrow = false;
  pending_fn_pure = false;
  pending_fn_nogc = false;
  while (true) {
    if (consume("nothrow")) { fn_nothrow = true; }
    else if (consume("pure")) { fn_pure = true; }
    else if (is_token("@") && token.next && token.next.len == 4 && strncmp(token.next.str, "nogc", 4) == 0) {
      expect("@");
      consume_ident();
      fn_nogc = true;
    } else if (consume_attr() || consume_type_qualifier()) {
    } else {
      break;
    }
  }
  FunctionSymbol* fs_reg = find_fn_symbol_by_name(mangled);
  if (fs_reg) {
    fs_reg.is_nothrow = fn_nothrow;
    fs_reg.is_pure = fn_pure;
    fs_reg.is_nogc = fn_nogc;
  }

  if (consume(";")) {
    node.is_decl_only = true;
  } else {
    reset_parse_locals();
    for (int p = 0; p < i; p++) {
      if (node.params[p]) {
        char* pname = cast(char*) calloc(1, node.params[p].len + 1);
        memcpy(pname, node.params[p].str, node.params[p].len);
        register_parse_local(pname, &node.params_types[p]);
      }
    }
    node.then = stmt();
    node.is_decl_only = false;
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

/// Returns true if `start` begins a shorthand function template `Ret name(TParams)(Params) [if (...)] { ... }`.
bool is_shorthand_fn_template(Token* start) {
  Token* t = start;
  if (t && t.len == 3 && strncmp(t.str, "ref", 3) == 0) t = t.next;
  if (!t || t.kind != TokenKind.TK_identifier) return false;
  t = t.next;
  t = skip_ptr_stars(t);
  while (t && t.len == 1 && t.str[0] == '[') t = skip_balanced_tokens(t, '[', ']');
  if (!t || t.kind != TokenKind.TK_identifier) return false;
  t = t.next;
  if (!t || t.len != 1 || t.str[0] != '(') return false;
  t = skip_balanced_tokens(t, '(', ')');
  return t && t.len == 1 && t.str[0] == '(';
}

/// Parses a shorthand function template `Ret name(TParams)(Params) [if (...)] { ... }`.
void parse_shorthand_fn_template() {
  Token* ret_start = token;
  if (token && token.len == 3 && strncmp(token.str, "ref", 3) == 0) token = token.next;
  token = token.next; // return type ident
  token = skip_ptr_stars(token);
  while (token && token.len == 1 && token.str[0] == '[') token = skip_balanced_tokens(token, '[', ']');
  Token* ret_end = token;
  Token* name_tok = expect_ident();

  assert(registered_templates_count < MAX_TEMPLATES, "registered_templates overflow");
  TemplateSymbol* tmpl = &registered_templates[registered_templates_count];
  char* name = cast(char*) calloc(1, name_tok.len + 1);
  memcpy(name, name_tok.str, name_tok.len);
  flush_pending_udas(name);
  tmpl.name = name;

  parse_template_params(tmpl);
  Token* fn_params_start = token;
  token = skip_balanced_tokens(token, '(', ')');
  Token* fn_params_end = token;
  parse_template_constraint(tmpl);

  Token* bstart = null;
  Token* bend = null;
  capture_brace_body(&bstart, &bend);

  Token* ret_tail = null;
  Token* ret_head = clone_token_range(ret_start, ret_end, &ret_tail);
  Token* nm_tok = make_synth_token(TokenKind.TK_identifier, name);
  Token* fp_tail = null;
  Token* fp_head = clone_token_range(fn_params_start, fn_params_end, &fp_tail);
  Token* lb_tok = make_synth_token(TokenKind.TK_reserved, "{");
  Token* rb_tok = make_synth_token(TokenKind.TK_reserved, "}");
  Token* body_tail = null;
  Token* body_head = clone_token_range(bstart, bend, &body_tail);

  ret_tail.next = nm_tok;
  nm_tok.next = fp_head;
  fp_tail.next = lb_tok;
  if (body_head) {
    lb_tok.next = body_head;
    body_tail.next = rb_tok;
  } else {
    lb_tok.next = rb_tok;
  }
  tmpl.body_start = ret_head;
  tmpl.body_end = null;
  registered_templates_count++;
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
  while (true) {
    consume_leading_udas();
    if (consume("nothrow")) { pending_fn_nothrow = true; }
    else if (consume("pure")) { pending_fn_pure = true; }
    else if (is_token("@") && token.next && token.next.len == 4 && strncmp(token.next.str, "nogc", 4) == 0) {
      expect("@");
      consume_ident();
      pending_fn_nogc = true;
    } else if (consume_attr()) {
    } else {
      break;
    }
  }
  if (consume("unittest")) {
    stmt();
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
  
  token = saved_token;
  user_input = saved_user_input;
}

unittest {
  init_types();
  void* tmp_f = fopen("test_import_module.d", "w");
  assert(tmp_f != null);
  fputs("module test_import_module; void imported_func() {}", tmp_f);
  fclose(tmp_f);
  
  registered_functions_count = 0;
  parsed_modules_count = 0;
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


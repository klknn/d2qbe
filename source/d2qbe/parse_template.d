/**
 * Template parameter/constraint parsing, mangling, token substitution,
 * instantiation, and shorthand function/alias templates for d2qbe.
 */
module d2qbe.parse_template;

import d2qbe.ast;
import d2qbe.ctfe;
import d2qbe.ctfe_mem;
import d2qbe.parse;
import d2qbe.parse_traits;
import d2qbe.tokenize;
import d2qbe.c_declarations;
import d2qbe.config;

/// Scans forward from `token` until a top-level `,` or `)` (tracking `()`, `[]`, `{}`).
Token* scan_template_item_end() {
  int pnest = 0;
  int bnest = 0;
  int cnest = 0;
  while (token && token.kind != TokenKind.TK_eof) {
    if (token.len == 1) {
      char c = token.str[0];
      if (c == '(') pnest++;
      else if (c == ')') { if (pnest == 0 && bnest == 0 && cnest == 0) break; pnest--; }
      else if (c == '[') bnest++;
      else if (c == ']') bnest--;
      else if (c == '{') cnest++;
      else if (c == '}') cnest--;
      else if (c == ',' && pnest == 0 && bnest == 0 && cnest == 0) break;
    }
    token = token.next;
  }
  return token;
}

/// Parses a parenthesized template parameter list `(T, alias F, double K = 2.0, ...)` into `tmpl`.
void parse_template_params(TemplateSymbol* tmpl) {
  expect("(");
  tmpl.param_count = 0;
  tmpl.param_name = null;
  tmpl.is_variadic_param = false;
  while (!consume(")")) {
    assert(tmpl.param_count < MAX_TEMPLATE_PARAMS, "too many template parameters");
    int idx = tmpl.param_count;
    bool is_val = false;
    bool is_alias = false;
    if (consume("alias")) {
      is_alias = true;
    } else if (is_type_name(token.str, token.len) || is_type_qualifier(token.str, token.len)) {
      Token* cp = token;
      Type dummy_t;
      parse_type(&dummy_t);
      if (token.kind == TokenKind.TK_identifier && token.next &&
          (tok_eq(token.next, ",") || tok_eq(token.next, ")") || tok_eq(token.next, "=") || tok_eq(token.next, "..."))) {
        is_val = true;
      } else {
        token = cp;
      }
    }
    Token* param_tok = consume_ident();
    if (!param_tok) error_at(token.str, "template parameter name expected");
    char* pname = dup_tok_str(param_tok);
    tmpl.param_names[idx] = pname;
    tmpl.param_is_value[idx] = is_val;
    tmpl.param_is_alias[idx] = is_alias;
    tmpl.has_default[idx] = false;
    tmpl.default_starts[idx] = null;
    tmpl.default_ends[idx] = null;
    if (idx == 0) tmpl.param_name = pname;
    tmpl.param_count++;
    if (consume("...")) {
      tmpl.is_variadic_param = true;
    }
    if (consume("=")) {
      tmpl.has_default[idx] = true;
      tmpl.default_starts[idx] = token;
      tmpl.default_ends[idx] = scan_template_item_end();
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

/// Appends sanitized alphanumeric chars from `s[0..len]` into `dst[pos..]`.
int append_sanitized(char* dst, int pos, const(char)* s, int len) {
  for (int i = 0; i < len && pos < 240; i++) {
    char c = s[i];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) dst[pos++] = c;
    else dst[pos++] = '_';
  }
  return pos;
}

/// Appends the mangled representation of a single `TemplateArg` onto `dst` starting at `pos`.
int append_mangled_arg(char* dst, int pos, TemplateArg* arg) {
  if (arg.kind == TemplateArgKind.TA_int) {
    char[32] vbuf;
    if (arg.int_val < 0) sprintf(&vbuf[0], "vn%d", cast(int)(-arg.int_val));
    else sprintf(&vbuf[0], "v%d", cast(int) arg.int_val);
    for (int i = 0; vbuf[i]; i++) dst[pos++] = vbuf[i];
    return pos;
  }
  if (arg.kind == TemplateArgKind.TA_float) {
    dst[pos++] = 'f';
    dst[pos++] = 'l';
    if (arg.str_val) return append_sanitized(dst, pos, arg.str_val, cast(int) strlen(arg.str_val));
    char[32] fbuf;
    snprintf(&fbuf[0], 32, "%.6g", arg.float_val);
    return append_sanitized(dst, pos, &fbuf[0], cast(int) strlen(&fbuf[0]));
  }
  if (arg.kind == TemplateArgKind.TA_string) {
    dst[pos++] = 's';
    dst[pos++] = 't';
    if (arg.str_val) return append_sanitized(dst, pos, arg.str_val, cast(int) strlen(arg.str_val));
    return pos;
  }
  if (arg.kind == TemplateArgKind.TA_alias) {
    dst[pos++] = 'a';
    dst[pos++] = 'l';
    for (Token* c = arg.tok_start; c && c != arg.tok_end && pos < 230; c = c.next) {
      dst[pos++] = '_';
      pos = append_sanitized(dst, pos, c.str, c.len);
    }
    return pos;
  }
  Type* arg_type = &arg.type_val;
  pos = append_sanitized(dst, pos, arg_type.name, cast(int) strlen(arg_type.name));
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
  if (arg_count == 0) {
    buf[pos++] = '_';
    buf[pos++] = '_';
    buf[pos++] = '0';
  }
  for (int k = 0; k < arg_count; k++) {
    buf[pos++] = '_';
    pos = append_mangled_arg(&buf[0], pos, &args[k]);
  }
  buf[pos] = '\0';
  char* res = cast(char*) calloc(1, pos + 1);
  strcpy(res, &buf[0]);
  return res;
}

/// Converts a single `TemplateArg` (type, int, float, string, or alias token span) into a fresh token list.
Token* template_arg_to_tokens(TemplateArg* ma) {
  if (ma.kind == TemplateArgKind.TA_int) {
    Token* head = null;
    Token* tail = null;
    long v = ma.int_val;
    if (v < 0) {
      head = make_synth_token(TokenKind.TK_reserved, "-");
      tail = head;
      v = -v;
    }
    Token* nt = cast(Token*) calloc(1, Token.sizeof);
    char* nstr = cast(char*) calloc(1, 32);
    snprintf(nstr, 32, "%d", cast(int) v);
    nt.kind = TokenKind.TK_num;
    nt.str = nstr;
    nt.len = cast(int) strlen(nstr);
    nt.val = cast(int) v;
    if (!head) head = nt;
    else tail.next = nt;
    return head;
  }
  if (ma.kind == TemplateArgKind.TA_float) {
    Token* head = null;
    Token* tail = null;
    double fv = ma.float_val;
    if (fv < 0.0) {
      head = make_synth_token(TokenKind.TK_reserved, "-");
      tail = head;
      fv = -fv;
    }
    char* fbuf = cast(char*) calloc(1, 32);
    snprintf(fbuf, 32, "%.17g", fv);
    Token* ft = make_synth_token(TokenKind.TK_float_literal, fbuf);
    if (!head) head = ft;
    else tail.next = ft;
    return head;
  }
  if (ma.kind == TemplateArgKind.TA_string) {
    const(char)* sstr = ma.str_val;
    if (!sstr) sstr = "";
    return make_synth_token(TokenKind.TK_str_literal, sstr);
  }
  if (ma.kind == TemplateArgKind.TA_alias) {
    Token* tail = null;
    return clone_token_range(ma.tok_start, ma.tok_end, &tail);
  }
  return type_to_tokens(&ma.type_val);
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
      TemplateArg* ma = &args[matched];
      if (ma.kind == TemplateArgKind.TA_int) {
        if (ma.int_val < 0) {
          Token* neg = make_synth_token(TokenKind.TK_reserved, "-");
          if (!new_head) new_head = neg;
          if (prev) prev.next = neg;
          prev_prev = prev;
          prev = neg;
        }
        long abs_v = ma.int_val < 0 ? -ma.int_val : ma.int_val;
        Token* nt = cast(Token*) calloc(1, Token.sizeof);
        char* nstr = cast(char*) calloc(1, 32);
        snprintf(nstr, 32, "%d", cast(int) abs_v);
        nt.kind = TokenKind.TK_num;
        nt.str = nstr;
        nt.len = cast(int) strlen(nstr);
        nt.val = cast(int) abs_v;
        if (!new_head) new_head = nt;
        if (prev) prev.next = nt;
        prev_prev = prev;
        prev = nt;
      } else if (ma.kind == TemplateArgKind.TA_float) {
        double fv = ma.float_val;
        if (fv < 0.0) {
          Token* neg = make_synth_token(TokenKind.TK_reserved, "-");
          if (!new_head) new_head = neg;
          if (prev) prev.next = neg;
          prev_prev = prev;
          prev = neg;
          fv = -fv;
        }
        char* fbuf = cast(char*) calloc(1, 32);
        snprintf(fbuf, 32, "%.17g", fv);
        Token* ft = make_synth_token(TokenKind.TK_float_literal, fbuf);
        if (!new_head) new_head = ft;
        if (prev) prev.next = ft;
        prev_prev = prev;
        prev = ft;
      } else if (ma.kind == TemplateArgKind.TA_string) {
        const(char)* sstr = ma.str_val;
        if (!sstr) sstr = "";
        Token* st = make_synth_token(TokenKind.TK_str_literal, sstr);
        if (!new_head) new_head = st;
        if (prev) prev.next = st;
        prev_prev = prev;
        prev = st;
      } else if (ma.kind == TemplateArgKind.TA_alias) {
        bool multi = ma.tok_start && ma.tok_start.next && ma.tok_start.next != ma.tok_end;
        bool wrap_al = multi && (curr.next && curr.next.len == 1 && curr.next.str[0] == '(');
        if (wrap_al) {
          Token* lp = make_synth_token(TokenKind.TK_reserved, "(");
          if (!new_head) new_head = lp;
          if (prev) prev.next = lp;
          prev_prev = prev;
          prev = lp;
        }
        for (Token* ac = ma.tok_start; ac && ac != ma.tok_end; ac = ac.next) {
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
        if (wrap_al) {
          Token* rp = make_synth_token(TokenKind.TK_reserved, ")");
          if (prev) prev.next = rp;
          prev_prev = prev;
          prev = rp;
        }
      } else {
        Token* arg_tokens = type_to_tokens(&ma.type_val);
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

/// Initializes all fields of a `TemplateArg` to safe defaults.
void init_template_arg(TemplateArg* dst) {
  dst.kind = TemplateArgKind.TA_type;
  dst.is_value = false;
  init_plain_type(&dst.type_val, "");
  dst.int_val = 0;
  dst.float_val = 0.0;
  dst.str_val = null;
  dst.tok_start = null;
  dst.tok_end = null;
}

/// Parses a single template argument inside `!(...)` or a default argument span.
void parse_single_template_arg(TemplateArg* dst) {
  init_template_arg(dst);
  Token* arg_start = token;

  // 1. Lambda expression (e.g. `x => x * 2` or `(int x) => x + 1`)
  if (is_lambda_start(token)) {
    dst.kind = TemplateArgKind.TA_alias;
    dst.tok_start = arg_start;
    dst.tok_end = scan_template_item_end();
    return;
  }

  // 2. Plain string or float literal
  if (token.kind == TokenKind.TK_str_literal && token.next &&
      (tok_eq(token.next, ",") || tok_eq(token.next, ")") || token.next.kind == TokenKind.TK_eof)) {
    dst.kind = TemplateArgKind.TA_string;
    dst.is_value = true;
    dst.str_val = dup_tok_str(token);
    token = token.next;
    return;
  }
  if (token.kind == TokenKind.TK_float_literal && token.next &&
      (tok_eq(token.next, ",") || tok_eq(token.next, ")") || token.next.kind == TokenKind.TK_eof)) {
    dst.kind = TemplateArgKind.TA_float;
    dst.is_value = true;
    dst.str_val = dup_tok_str(token);
    dst.float_val = strtod(dst.str_val, null);
    token = token.next;
    return;
  }

  // 3. Type argument (only if parsing a type consumes the entire argument up to `,`, `)`, or EOF)
  if (is_type_start(token) || is_type_qualifier(token.str, token.len)) {
    Token* cp = token;
    Type cand_t;
    parse_type(&cand_t);
    if (is_token(",") || is_token(")") || at_eof()) {
      dst.kind = TemplateArgKind.TA_type;
      dst.is_value = false;
      dst.type_val = cand_t;
      return;
    }
    token = cp;
  }

  // 4. Bare non-constant identifier symbol (e.g. function name `myFunc` for `alias` parameter)
  if (token.kind == TokenKind.TK_identifier && token.next &&
      (tok_eq(token.next, ",") || tok_eq(token.next, ")") || token.next.kind == TokenKind.TK_eof)) {
    int cval = 0;
    if (!lookup_constant(token, &cval)) {
      dst.kind = TemplateArgKind.TA_alias;
      dst.tok_start = token;
      dst.tok_end = token.next;
      token = token.next;
      return;
    }
  }

  // 5. General compile-time value expression (int, long, bool, float/double, string, struct, etc.)
  Token* arg_end = scan_template_item_end();
  Token* saved_after = token;
  Token* expr_tail = null;
  Token* expr_toks = clone_token_range(arg_start, arg_end, &expr_tail);
  Token* eof_tok = cast(Token*) calloc(1, Token.sizeof);
  eof_tok.kind = TokenKind.TK_eof;
  eof_tok.str = cast(char*) "";
  if (expr_tail) expr_tail.next = eof_tok;
  else expr_toks = eof_tok;
  token = expr_toks;
  Node* e = expr();
  token = saved_after;

  CtfeValue cv;
  if (ctfe_try_eval_value(e, &cv)) {
    if (cv.kind == CtfeValKind.CV_int) {
      dst.kind = TemplateArgKind.TA_int;
      dst.is_value = true;
      dst.int_val = cv.int_val;
      return;
    }
    if (cv.kind == CtfeValKind.CV_float) {
      dst.kind = TemplateArgKind.TA_float;
      dst.is_value = true;
      dst.float_val = cv.float_val;
      char* fbuf = cast(char*) calloc(1, 32);
      snprintf(fbuf, 32, "%.17g", cv.float_val);
      dst.str_val = fbuf;
      return;
    }
    if (cv.kind == CtfeValKind.CV_slice && cv.ptr_val) {
      dst.kind = TemplateArgKind.TA_string;
      dst.is_value = true;
      char* sbuf = cast(char*) calloc(1, cv.slice_len + 1);
      memcpy(sbuf, cv.ptr_val, cv.slice_len);
      dst.str_val = sbuf;
      return;
    }
  }
  // Fallback: struct literal / constructor / arbitrary expression passed as token span
  dst.kind = TemplateArgKind.TA_alias;
  dst.is_value = true;
  dst.tok_start = arg_start;
  dst.tok_end = arg_end;
}

/// Appends `parsed` to `args[count..]`, auto-expanding any bare `TypeSeq` argument.
int append_expanded_template_arg(TemplateArg* args, int count, TemplateArg* parsed) {
  if (parsed.kind == TemplateArgKind.TA_type && parsed.type_val.ptr_depth == 0 &&
      parsed.type_val.array_dims == 0 && !parsed.type_val.is_slice && parsed.type_val.qualifiers == 0) {
    TypeSeq* seq = find_type_seq(parsed.type_val.name);
    if (seq) {
      for (int k = 0; k < seq.count && count < MAX_TEMPLATE_PARAMS; k++) {
        if (seq.has_arg_items) {
          args[count++] = seq.arg_items[k];
        } else {
          init_template_arg(&args[count]);
          args[count].kind = TemplateArgKind.TA_type;
          args[count].type_val = seq.items[k];
          count++;
        }
      }
      return count;
    }
  }
  assert(count < MAX_TEMPLATE_PARAMS, "too many template arguments");
  args[count++] = *parsed;
  return count;
}

/// Parses template instantiation arguments after `!` (`!int`, `!myFunc`, `!(int, 2.5, "hi")`).
int parse_template_args(TemplateArg* args) {
  int count = 0;
  if (consume("(")) {
    while (!consume(")")) {
      TemplateArg parsed;
      parse_single_template_arg(&parsed);
      count = append_expanded_template_arg(args, count, &parsed);
      consume(",");
    }
    return count;
  }
  TemplateArg single;
  init_template_arg(&single);
  if (token.kind == TokenKind.TK_num) {
    single.kind = TemplateArgKind.TA_int;
    single.is_value = true;
    single.int_val = expect_number();
    return append_expanded_template_arg(args, 0, &single);
  }
  if (consume("true")) {
    single.kind = TemplateArgKind.TA_int;
    single.is_value = true;
    single.int_val = 1;
    return append_expanded_template_arg(args, 0, &single);
  }
  if (consume("false")) {
    single.kind = TemplateArgKind.TA_int;
    single.is_value = true;
    single.int_val = 0;
    return append_expanded_template_arg(args, 0, &single);
  }
  if (token.kind == TokenKind.TK_float_literal) {
    single.kind = TemplateArgKind.TA_float;
    single.is_value = true;
    single.str_val = dup_tok_str(token);
    single.float_val = strtod(single.str_val, null);
    token = token.next;
    return append_expanded_template_arg(args, 0, &single);
  }
  if (token.kind == TokenKind.TK_str_literal) {
    single.kind = TemplateArgKind.TA_string;
    single.is_value = true;
    single.str_val = dup_tok_str(token);
    token = token.next;
    return append_expanded_template_arg(args, 0, &single);
  }
  Token* tok = consume_ident();
  if (!tok) error_at(token.str, "template argument expected");
  int cval = 0;
  if (lookup_constant(tok, &cval)) {
    single.kind = TemplateArgKind.TA_int;
    single.is_value = true;
    single.int_val = cval;
    return append_expanded_template_arg(args, 0, &single);
  }
  char* aname = dup_tok_str(tok);
  TypeAlias* al = find_alias(aname);
  if (al) {
    single.kind = TemplateArgKind.TA_type;
    single.type_val = al.target_type;
    while (consume("*")) single.type_val.ptr_depth++;
    return append_expanded_template_arg(args, 0, &single);
  }
  if (is_type_name(tok.str, tok.len)) {
    single.kind = TemplateArgKind.TA_type;
    init_plain_type(&single.type_val, aname);
    while (consume("*")) single.type_val.ptr_depth++;
    return append_expanded_template_arg(args, 0, &single);
  }
  // Non-type identifier (e.g. function symbol `apply!myFunc`)
  single.kind = TemplateArgKind.TA_alias;
  single.tok_start = tok;
  single.tok_end = tok.next;
  return append_expanded_template_arg(args, 0, &single);
}

/// Fills missing trailing template arguments from `tmpl`'s default parameter expressions.
int fill_default_template_args(TemplateSymbol* tmpl, TemplateArg* args, int arg_count) {
  int total = arg_count;
  while (total < tmpl.param_count && tmpl.has_default[total]) {
    Token* d_tail = null;
    Token* d_toks = clone_token_range(tmpl.default_starts[total], tmpl.default_ends[total], &d_tail);
    Token* eof_tok = cast(Token*) calloc(1, Token.sizeof);
    eof_tok.kind = TokenKind.TK_eof;
    eof_tok.str = cast(char*) "";
    if (d_tail) d_tail.next = eof_tok;
    else d_toks = eof_tok;
    Token* saved = token;
    token = d_toks;
    parse_single_template_arg(&args[total]);
    token = saved;
    total++;
  }
  return total;
}

int vseq_counter = 0;

/// Prepares substitution arguments for `tmpl`, bundling trailing variadic args into a synthetic `TypeSeq`.
int prepare_variadic_subst_args(TemplateSymbol* tmpl, TemplateArg* args, int arg_count, TemplateArg* out_subst) {
  if (!tmpl.is_variadic_param) {
    for (int k = 0; k < arg_count; k++) out_subst[k] = args[k];
    return arg_count;
  }
  int vidx = tmpl.param_count - 1;
  for (int k = 0; k < vidx; k++) out_subst[k] = args[k];
  char* vseq_name = cast(char*) calloc(1, 64);
  snprintf(vseq_name, 64, "__vseq_%d_%s", vseq_counter++, tmpl.param_names[vidx]);
  int vcount = arg_count - vidx;
  if (vcount > 0) register_arg_seq(vseq_name, &args[vidx], vcount);
  else register_arg_seq(vseq_name, null, 0);
  init_template_arg(&out_subst[vidx]);
  out_subst[vidx].kind = TemplateArgKind.TA_type;
  init_plain_type(&out_subst[vidx].type_val, vseq_name);
  return tmpl.param_count;
}

/// Finds a registered template overload matching `base_name`, arity/defaults, and `if (...)` constraint.
TemplateSymbol* match_template_overload(const(char)* base_name, TemplateArg* args, int arg_count) {
  for (int pass = 0; pass < 2; pass++) {
    bool want_var = (pass == 1);
    for (int i = 0; i < registered_templates_count; i++) {
      TemplateSymbol* cand = &registered_templates[i];
      if (strcmp(cand.name, base_name) != 0) continue;
      if (cand.is_variadic_param != want_var) continue;
      int fixed_count = cand.is_variadic_param ? (cand.param_count - 1) : cand.param_count;
      int min_args = 0;
      while (min_args < fixed_count && !cand.has_default[min_args]) min_args++;
      if (!cand.is_variadic_param && (arg_count < min_args || arg_count > cand.param_count)) continue;
      if (cand.is_variadic_param && arg_count < min_args) continue;
      TemplateArg[MAX_TEMPLATE_PARAMS] eff_args;
      for (int k = 0; k < arg_count; k++) eff_args[k] = args[k];
      int eff_count = arg_count;
      if (!cand.is_variadic_param && eff_count < cand.param_count) {
        eff_count = fill_default_template_args(cand, &eff_args[0], eff_count);
      }
      TemplateArg[MAX_TEMPLATE_PARAMS] subst_args;
      int subst_count = prepare_variadic_subst_args(cand, &eff_args[0], eff_count, &subst_args[0]);
      if (eval_template_constraint(cand, &subst_args[0], subst_count)) return cand;
    }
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
  if (!is_type_name(token.str, token.len) && !is_type_qualifier(token.str, token.len) && !is_token("ref")) {
    error_at(token.str, "invalid declaration in template body");
  }
  bool is_ref_ret = consume("ref");
  Type decl_type;
  parse_type(&decl_type);
  if (is_ref_ret) decl_type.is_ref = true;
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
  if (!tmpl.is_variadic_param && arg_count < tmpl.param_count) {
    arg_count = fill_default_template_args(tmpl, &args[0], arg_count);
  }

  char* name = mangle_template_name_args(tmpl.name, &args[0], arg_count);
  if (find_type_seq(name) != null) return name;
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

  TemplateArg[MAX_TEMPLATE_PARAMS] subst_args;
  int subst_count = prepare_variadic_subst_args(tmpl, &args[0], arg_count, &subst_args[0]);
  Token* inst_tokens = copy_and_substitute_span(tmpl.body_start, tmpl.body_end, tmpl, &subst_args[0], subst_count, name);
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

  // AliasSeq, Parameters, Unqual, shorthand alias template, and mixin template unit tests
  user_input = cast(char*) "template AliasSeq(TList...) { alias AliasSeq = TList; } template Parameters(T) { static if (is(T P == function)) alias Parameters = P; else static if (is(T P == delegate)) alias Parameters = Parameters!P; else alias Parameters = AliasSeq!(); } alias ConstOf(T) = const(T); mixin template MixFields(T) { T a; T b; } struct MixS { mixin MixFields!int; } static assert(AliasSeq!(int, double, long).length == 3); static assert(is(AliasSeq!(int, double, long)[1] == double)); static assert(Parameters!(int function(double, long)).length == 2); static assert(Parameters!(void delegate(int)).length == 1); static assert(is(ConstOf!int == const(int))); static assert(MixS.tupleof.length == 2);";
  token = tokenize(user_input);
  program();
  assert(find_struct("MixS") != null && find_struct("MixS").members_count == 2);
  reset_ast_state();
}

/// Skips a shorthand function template return type starting at `t`, returning the token after it or null.
Token* skip_shorthand_ret_type(Token* t) {
  if (t && t.len == 3 && strncmp(t.str, "ref", 3) == 0) t = t.next;
  while (t && is_type_qualifier(t.str, t.len)) {
    t = t.next;
    if (t && t.len == 1 && t.str[0] == '(') {
      t = skip_balanced_tokens(t, '(', ')');
      while (t && ((t.len == 1 && t.str[0] == '*') || (t.len == 1 && t.str[0] == '['))) {
        if (t.str[0] == '*') t = t.next;
        else t = skip_balanced_tokens(t, '[', ']');
      }
      return t;
    }
  }
  if (!t || t.kind != TokenKind.TK_identifier) return null;
  t = t.next;
  while (t && ((t.len == 1 && t.str[0] == '*') || (t.len == 1 && t.str[0] == '['))) {
    if (t.str[0] == '*') t = t.next;
    else t = skip_balanced_tokens(t, '[', ']');
  }
  return t;
}

/// Returns true if `start` begins a shorthand function template `Ret name(TParams)(Params) [if (...)] { ... }`.
bool is_shorthand_fn_template(Token* start) {
  Token* t = skip_shorthand_ret_type(start);
  if (!t || t.kind != TokenKind.TK_identifier) return false;
  t = t.next;
  if (!t || t.len != 1 || t.str[0] != '(') return false;
  t = skip_balanced_tokens(t, '(', ')');
  return t && t.len == 1 && t.str[0] == '(';
}

/// Parses a shorthand function template `Ret name(TParams)(Params) [if (...)] { ... }`.
void parse_shorthand_fn_template() {
  Token* ret_start = token;
  token = skip_shorthand_ret_type(token);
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

unittest {
  reset_ast_state();
  user_input = cast(char*) "int inc(int x) { return x + 1; } int apply(alias fn)(int x) { return fn(x); } double scale(double K)(double x) { return x * K; } const(char)* tag(string S)() { return S; } struct Buf(T, int N = 4) { T[N] data; } int test() { Buf!int b; return apply!inc(1) + cast(int)scale!(2.5)(2.0); }";
  token = tokenize(user_input);
  program();
  assert(find_template("apply") != null && find_template("apply").param_is_alias[0]);
  assert(find_template("scale") != null && find_template("scale").param_is_value[0]);
  assert(find_template("tag") != null && find_template("tag").param_is_value[0]);
  assert(find_template("Buf") != null && find_template("Buf").has_default[1]);
  assert(find_struct("Buf_int_v4") != null);
  reset_ast_state();
}

unittest {
  reset_ast_state();
  user_input = cast(char*) "template SumSz() { enum int SumSz = 0; } template SumSz(T, Rest...) { enum int SumSz = T.sizeof + SumSz!Rest; } template HeadT(T, Rest...) { alias HeadT = T; } int sumV(T...)(T args) { int s = 0; static foreach (a; args) s += a; return s; } static assert(SumSz!(int, double, byte) == 13); static assert(is(HeadT!(double, int) == double)); int testV() { return sumV!(int, int)(20, 22); }";
  token = tokenize(user_input);
  program();
  assert(find_function("_D_sumV_int_int_i_i") != null);
  reset_ast_state();
}

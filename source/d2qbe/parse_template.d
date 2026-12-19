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

/// Scans forward from `token` until a top-level `,` or `)` (or `=` when `stop_at_eq` is true).
Token* scan_template_item_end(bool stop_at_eq) {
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
      else if (stop_at_eq && c == '=' && pnest == 0 && bnest == 0 && cnest == 0) break;
    }
    token = token.next;
  }
  return token;
}

/// Parses a parenthesized template parameter list `(T, alias F, T : U*, double K = 2.0, ...)` into `tmpl`.
void parse_template_params(TemplateSymbol* tmpl) {
  expect("(");
  tmpl.param_count = 0;
  tmpl.param_name = null;
  tmpl.is_variadic_param = false;
  tmpl.is_fn_template = false;
  tmpl.struct_name = null;
  tmpl.fn_params_start = null;
  tmpl.fn_params_end = null;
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
          (tok_eq(token.next, ",") || tok_eq(token.next, ")") || tok_eq(token.next, "=") ||
           tok_eq(token.next, ":") || tok_eq(token.next, "..."))) {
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
    tmpl.has_spec[idx] = false;
    tmpl.spec_starts[idx] = null;
    tmpl.spec_ends[idx] = null;
    if (idx == 0) tmpl.param_name = pname;
    tmpl.param_count++;
    if (consume("...")) {
      tmpl.is_variadic_param = true;
    }
    if (consume(":")) {
      tmpl.has_spec[idx] = true;
      tmpl.spec_starts[idx] = token;
      tmpl.spec_ends[idx] = scan_template_item_end(true);
    }
    if (consume("=")) {
      tmpl.has_default[idx] = true;
      tmpl.default_starts[idx] = token;
      tmpl.default_ends[idx] = scan_template_item_end(false);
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

/// Appends sanitized identifier chars from `s[0..len]` into `dst[pos..]` (hex-encoding punctuation).
int append_sanitized(char* dst, int pos, const(char)* s, int len) {
  for (int i = 0; i < len && pos < 232; i++) {
    char c = s[i];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
      dst[pos++] = c;
    } else {
      char[8] hbuf;
      snprintf(&hbuf[0], 8, "x%02x", cast(int)(cast(ubyte) c));
      dst[pos++] = '_';
      dst[pos++] = hbuf[0];
      dst[pos++] = hbuf[1];
      dst[pos++] = hbuf[2];
    }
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
    dst.tok_end = scan_template_item_end(false);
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
  Token* arg_end = scan_template_item_end(false);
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

/// Returns true if `tmpl` declares any parameter specialization (`T : Spec`).
bool template_has_any_spec(TemplateSymbol* tmpl) {
  for (int k = 0; k < tmpl.param_count; k++) {
    if (tmpl.has_spec[k]) return true;
  }
  return false;
}

/// Finds the parameter index of `tok` in `tmpl`, or -1 if not found.
int find_template_param_index(TemplateSymbol* tmpl, Token* tok) {
  if (!tok || tok.kind != TokenKind.TK_identifier) return -1;
  for (int k = 0; k < tmpl.param_count; k++) {
    if (tok.len == strlen(tmpl.param_names[k]) && strncmp(tok.str, tmpl.param_names[k], tok.len) == 0) {
      return k;
    }
  }
  return -1;
}

/// Matches all `T : Spec` specializations on `tmpl`, binding any deduced pattern params (`U`) into `args`.
bool match_template_specializations(TemplateSymbol* tmpl, TemplateArg* args, int* io_arg_count) {
  for (int k = 0; k < tmpl.param_count; k++) {
    if (!tmpl.has_spec[k]) continue;
    if (k >= *io_arg_count) return false;
    Token* s_tail = null;
    Token* s_toks = clone_token_range(tmpl.spec_starts[k], tmpl.spec_ends[k], &s_tail);
    Token* eof_tok = cast(Token*) calloc(1, Token.sizeof);
    eof_tok.kind = TokenKind.TK_eof;
    eof_tok.str = cast(char*) "";
    if (s_tail) s_tail.next = eof_tok;
    else s_toks = eof_tok;

    if (tmpl.param_is_value[k]) {
      if (args[k].kind != TemplateArgKind.TA_int) return false;
      Token* saved = token;
      token = s_toks;
      int sval = eval_const_expr(expr());
      token = saved;
      if (args[k].int_val != sval) return false;
      continue;
    }
    if (args[k].kind != TemplateArgKind.TA_type) return false;
    Type actual = args[k].type_val;

    // Pattern specialization: `const(U)`, `immutable(U)`, `U*`, `U[]`
    if (s_toks && (tok_eq(s_toks, "const") || tok_eq(s_toks, "immutable")) &&
        s_toks.next && tok_eq(s_toks.next, "(") && s_toks.next.next) {
      int qbit = tok_eq(s_toks, "const") ? QUAL_CONST : QUAL_IMMUTABLE;
      int pidx = find_template_param_index(tmpl, s_toks.next.next);
      if (pidx >= 0 && s_toks.next.next.next && tok_eq(s_toks.next.next.next, ")")) {
        if ((actual.qualifiers & qbit) == 0) return false;
        Type inner = actual;
        inner.qualifiers &= ~qbit;
        init_template_arg(&args[pidx]);
        args[pidx].kind = TemplateArgKind.TA_type;
        args[pidx].type_val = inner;
        if (pidx >= *io_arg_count) *io_arg_count = pidx + 1;
        continue;
      }
    }
    int pidx = find_template_param_index(tmpl, s_toks);
    if (pidx >= 0) {
      Token* rest = s_toks.next;
      int stars = 0;
      while (rest && tok_eq(rest, "*")) { stars++; rest = rest.next; }
      bool want_slice = false;
      if (rest && tok_eq(rest, "[") && rest.next && tok_eq(rest.next, "]")) {
        want_slice = true;
        rest = rest.next.next;
      }
      if (rest && rest.kind == TokenKind.TK_eof && (stars > 0 || want_slice)) {
        if (want_slice) {
          if (!actual.is_slice) return false;
          actual.is_slice = false;
        }
        if (actual.ptr_depth < stars) return false;
        actual.ptr_depth -= stars;
        init_template_arg(&args[pidx]);
        args[pidx].kind = TemplateArgKind.TA_type;
        args[pidx].type_val = actual;
        if (pidx >= *io_arg_count) *io_arg_count = pidx + 1;
        continue;
      }
    }

    // Concrete type specialization: `T : int`, `T : char*`, etc.
    Token* saved = token;
    token = s_toks;
    Type spec_t;
    parse_type(&spec_t);
    token = saved;
    if (!types_equal(&actual, &spec_t)) return false;
    if (spec_t.qualifiers != 0 && actual.qualifiers != spec_t.qualifiers) return false;
  }
  return true;
}

/// Counts trailing template parameters deduced solely by specialization patterns (e.g. `U` in `T : U*, U`).
int count_spec_deduced_params(TemplateSymbol* tmpl) {
  int cnt = 0;
  for (int p = tmpl.param_count - 1; p >= 0; p--) {
    if (tmpl.has_spec[p] || tmpl.has_default[p]) break;
    bool used_in_spec = false;
    for (int k = 0; k < p; k++) {
      if (!tmpl.has_spec[k]) continue;
      for (Token* c = tmpl.spec_starts[k]; c && c != tmpl.spec_ends[k]; c = c.next) {
        if (find_template_param_index(tmpl, c) == p) { used_in_spec = true; break; }
      }
      if (used_in_spec) break;
    }
    if (used_in_spec) cnt++;
    else break;
  }
  return cnt;
}

/// Finds a registered template overload matching `base_name`, arity/specializations/defaults, and `if (...)` constraint.
TemplateSymbol* match_template_overload(const(char)* base_name, TemplateArg* args, int arg_count) {
  for (int pass = 0; pass < 3; pass++) {
    bool want_var = (pass == 2);
    bool want_spec = (pass == 0);
    for (int i = 0; i < registered_templates_count; i++) {
      TemplateSymbol* cand = &registered_templates[i];
      if (strcmp(cand.name, base_name) != 0) continue;
      if (cand.is_variadic_param != want_var) continue;
      if (!want_var && template_has_any_spec(cand) != want_spec) continue;
      int spec_ded = count_spec_deduced_params(cand);
      int fixed_count = cand.is_variadic_param ? (cand.param_count - 1) : (cand.param_count - spec_ded);
      int min_args = 0;
      while (min_args < fixed_count && !cand.has_default[min_args]) min_args++;
      if (!cand.is_variadic_param && (arg_count < min_args || arg_count > cand.param_count)) continue;
      if (cand.is_variadic_param && arg_count < min_args) continue;
      TemplateArg[MAX_TEMPLATE_PARAMS] eff_args;
      for (int k = 0; k < arg_count; k++) eff_args[k] = args[k];
      int eff_count = arg_count;
      if (!cand.is_variadic_param && eff_count < fixed_count) {
        eff_count = fill_default_template_args(cand, &eff_args[0], eff_count);
      }
      if (!match_template_specializations(cand, &eff_args[0], &eff_count)) continue;
      if (!cand.is_variadic_param && eff_count < cand.param_count) continue;
      TemplateArg[MAX_TEMPLATE_PARAMS] subst_args;
      int subst_count = prepare_variadic_subst_args(cand, &eff_args[0], eff_count, &subst_args[0]);
      if (eval_template_constraint(cand, &subst_args[0], subst_count)) return cand;
    }
  }
  return null;
}

/// Prefixes a non-eponymous member token name with `ns_prefix__` when inside a template body.
void qualify_member_tok(Token* tok, const(char)* ns_prefix) {
  if (!tok || !ns_prefix || tok.kind != TokenKind.TK_identifier) return;
  if (tok.len == strlen(ns_prefix) && strncmp(tok.str, ns_prefix, tok.len) == 0) return;
  char* q = cast(char*) calloc(1, strlen(ns_prefix) + tok.len + 4);
  sprintf(q, "%s__%.*s", ns_prefix, tok.len, tok.str);
  tok.str = q;
  tok.len = cast(int) strlen(q);
}

void parse_template_body_decl(const(char)* ns_prefix, const(char)* struct_name) {
  if (consume(";")) return;
  consume_leading_udas();
  if (is_token("struct")) {
    if (ns_prefix && token.next) qualify_member_tok(token.next, ns_prefix);
    parse_struct();
    return;
  }
  if (is_token("union")) {
    if (ns_prefix && token.next) qualify_member_tok(token.next, ns_prefix);
    parse_union();
    return;
  }
  if (is_token("enum")) {
    if (ns_prefix && token.next) {
      Token* nt = token.next;
      while (nt && nt.next && !tok_eq(nt.next, "=") && !tok_eq(nt.next, "{") && !tok_eq(nt.next, ";")) {
        nt = nt.next;
      }
      if (nt && nt.next && (tok_eq(nt.next, "=") || tok_eq(nt.next, "{"))) {
        qualify_member_tok(nt, ns_prefix);
      }
    }
    parse_enum();
    return;
  }
  if (is_token("alias")) {
    if (ns_prefix && token.next) qualify_member_tok(token.next, ns_prefix);
    parse_alias();
    return;
  }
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
  if (ns_prefix) qualify_member_tok(decl_ident, ns_prefix);
  if (is_token("(")) {
    add_to_code(parse_function(&decl_type, decl_ident, struct_name, false));
    return;
  }
  Node* gvar = new_node(NodeKind.NK_gvar_decl);
  gvar.type = decl_type;
  gvar.ident = decl_ident;
  if (consume("=")) gvar.lhs = expr();
  expect(";");
  add_to_code(gvar);
}

/// Returns true if `qname` names a registered struct, alias, type_seq, function, or constant.
bool is_registered_template_member(const(char)* qname) {
  if (find_type_seq(qname) != null) return true;
  if (find_alias(qname) != null) return true;
  if (is_type_name(qname, cast(int) strlen(qname))) return true;
  if (find_function(qname) != null) return true;
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, qname) == 0) return true;
  }
  int dummy_const;
  Token tmp_tok;
  tmp_tok.str = cast(char*) qname;
  tmp_tok.len = cast(int) strlen(qname);
  return lookup_constant(&tmp_tok, &dummy_const);
}

/// Instantiates `tmpl` with `args[0..arg_count]` (idempotent), returning its mangled name.
char* instantiate_template_with_args(TemplateSymbol* tmpl, TemplateArg* args, int arg_count) {
  TemplateArg[MAX_TEMPLATE_PARAMS] eff_args;
  for (int k = 0; k < arg_count; k++) eff_args[k] = args[k];
  int eff_count = arg_count;
  int spec_ded = count_spec_deduced_params(tmpl);
  int fixed_count = tmpl.is_variadic_param ? (tmpl.param_count - 1) : (tmpl.param_count - spec_ded);
  if (!tmpl.is_variadic_param && eff_count < fixed_count) {
    eff_count = fill_default_template_args(tmpl, &eff_args[0], eff_count);
  }
  char* name = mangle_template_name_args(tmpl.name, &eff_args[0], eff_count);
  match_template_specializations(tmpl, &eff_args[0], &eff_count);
  if (is_template_instantiated(name) || is_registered_template_member(name)) return name;
  mark_template_instantiated(name);

  TemplateArg[MAX_TEMPLATE_PARAMS] subst_args;
  int subst_count = prepare_variadic_subst_args(tmpl, &eff_args[0], eff_count, &subst_args[0]);
  Token* inst_tokens = copy_and_substitute_span(tmpl.body_start, tmpl.body_end, tmpl, &subst_args[0], subst_count, name);
  if (!inst_tokens) return name;
  // Preserve caller's local parse scope while instantiating template body declarations
  int saved_locals_count = parse_locals_count;
  ParseVar* saved_locals = null;
  if (saved_locals_count > 0) {
    saved_locals = cast(ParseVar*) calloc(saved_locals_count, ParseVar.sizeof);
    memcpy(saved_locals, &parse_locals[0], saved_locals_count * ParseVar.sizeof);
  }
  int saved_tuples_count = parse_tuple_params_count;
  TupleParam* saved_tuples = null;
  if (saved_tuples_count > 0) {
    saved_tuples = cast(TupleParam*) calloc(saved_tuples_count, TupleParam.sizeof);
    memcpy(saved_tuples, &parse_tuple_params[0], saved_tuples_count * TupleParam.sizeof);
  }

  Token* tail = inst_tokens;
  while (tail.next) tail = tail.next;
  tail.next = token;
  token = inst_tokens;
  while (token && token != tail.next) {
    parse_template_body_decl(name, tmpl.struct_name);
  }

  parse_locals_count = saved_locals_count;
  if (saved_locals) {
    memcpy(&parse_locals[0], saved_locals, saved_locals_count * ParseVar.sizeof);
  }
  parse_tuple_params_count = saved_tuples_count;
  if (saved_tuples) {
    memcpy(&parse_tuple_params[0], saved_tuples, saved_tuples_count * TupleParam.sizeof);
  }
  return name;
}

/// If `token` is `.member` naming a non-eponymous member of `mangled_name`, consumes it and returns `mangled_name__member`.
char* resolve_template_member_if_present(char* mangled_name) {
  if (!is_token(".") || !token.next || token.next.kind != TokenKind.TK_identifier) return mangled_name;
  Token* mem = token.next;
  if ((mem.len == 6 && strncmp(mem.str, "sizeof", 6) == 0) ||
      (mem.len == 7 && strncmp(mem.str, "alignof", 7) == 0) ||
      (mem.len == 4 && strncmp(mem.str, "init", 4) == 0) ||
      (mem.len == 7 && strncmp(mem.str, "tupleof", 7) == 0) ||
      (mem.len == 6 && strncmp(mem.str, "length", 6) == 0)) {
    return mangled_name;
  }
  char* qname = cast(char*) calloc(1, strlen(mangled_name) + mem.len + 4);
  sprintf(qname, "%s__%.*s", mangled_name, mem.len, mem.str);
  if (is_registered_template_member(qname)) {
    token = mem.next;
    return qname;
  }
  return mangled_name;
}

char* resolve_template_instantiation(const(char)* base_name) {
  if (!find_template(base_name)) return cast(char*) base_name;

  expect("!");
  TemplateArg[MAX_TEMPLATE_PARAMS] args;
  int arg_count = parse_template_args(&args[0]);

  TemplateSymbol* tmpl = match_template_overload(base_name, &args[0], arg_count);
  if (!tmpl) error("no matching template overload for instantiation");
  char* name = instantiate_template_with_args(tmpl, &args[0], arg_count);
  return resolve_template_member_if_present(name);
}

/// Tries to deduce template arguments for a single function template candidate `cand` via IFTI.
char* try_match_ifti_candidate(TemplateSymbol* cand, Type* call_types, int num_call_args,
                               TemplateArg* explicit_args, int explicit_count) {
  TemplateArg[MAX_TEMPLATE_PARAMS] deduced;
  bool[MAX_TEMPLATE_PARAMS] bound;
  for (int k = 0; k < MAX_TEMPLATE_PARAMS; k++) {
    init_template_arg(&deduced[k]);
    bound[k] = false;
  }
  for (int k = 0; k < explicit_count && k < MAX_TEMPLATE_PARAMS; k++) {
    deduced[k] = explicit_args[k];
    bound[k] = true;
  }
  int deduced_count = explicit_count;

  Token* fp = cand.fn_params_start;
  if (fp && tok_eq(fp, "(")) fp = fp.next;
  int fi = 0;
  while (fp && fp != cand.fn_params_end && !tok_eq(fp, ")")) {
    if (tok_eq(fp, "scope") || tok_eq(fp, "ref")) { fp = fp.next; continue; }
    bool formal_const = false;
    if (fp && is_type_qualifier(fp.str, fp.len)) {
      if (tok_eq(fp, "const")) formal_const = true;
      fp = fp.next;
      if (fp && tok_eq(fp, "(")) fp = fp.next;
    }
    Token* ptype_tok = fp;
    int pidx = find_template_param_index(cand, ptype_tok);
    if (fp) fp = fp.next;
    if (formal_const && fp && tok_eq(fp, ")")) fp = fp.next;
    int fstars = 0;
    while (fp && tok_eq(fp, "*")) { fstars++; fp = fp.next; }
    bool fslice = false;
    if (fp && tok_eq(fp, "[") && fp.next && tok_eq(fp.next, "]")) {
      fslice = true;
      fp = fp.next.next;
    }
    while (fp && fp != cand.fn_params_end && !tok_eq(fp, ",") && !tok_eq(fp, ")")) fp = fp.next;
    if (fp && tok_eq(fp, ",")) fp = fp.next;

    if (pidx >= 0 && cand.is_variadic_param && pidx == cand.param_count - 1) {
      for (int a = fi; a < num_call_args && deduced_count < MAX_TEMPLATE_PARAMS; a++) {
        init_template_arg(&deduced[deduced_count]);
        deduced[deduced_count].kind = TemplateArgKind.TA_type;
        deduced[deduced_count].type_val = call_types[a];
        bound[deduced_count] = true;
        deduced_count++;
      }
      fi = num_call_args;
      break;
    }
    if (fi >= num_call_args) return null;
    if (pidx >= 0 && !cand.param_is_value[pidx] && !cand.param_is_alias[pidx]) {
      Type ct = call_types[fi];
      if (fslice) {
        if (!ct.is_slice) return null;
        ct.is_slice = false;
      }
      if (ct.ptr_depth < fstars) return null;
      ct.ptr_depth -= fstars;
      if (!bound[pidx]) {
        deduced[pidx].kind = TemplateArgKind.TA_type;
        deduced[pidx].type_val = ct;
        bound[pidx] = true;
        if (pidx + 1 > deduced_count) deduced_count = pidx + 1;
      }
    }
    fi++;
  }
  if (fi != num_call_args) return null;
  if (!cand.is_variadic_param && deduced_count < cand.param_count) {
    deduced_count = fill_default_template_args(cand, &deduced[0], deduced_count);
  }
  int req = cand.is_variadic_param ? (cand.param_count - 1) : cand.param_count;
  for (int k = 0; k < req; k++) {
    if (!bound[k] && k >= deduced_count) return null;
  }
  if (!match_template_specializations(cand, &deduced[0], &deduced_count)) return null;
  TemplateArg[MAX_TEMPLATE_PARAMS] subst_args;
  int subst_count = prepare_variadic_subst_args(cand, &deduced[0], deduced_count, &subst_args[0]);
  if (!eval_template_constraint(cand, &subst_args[0], subst_count)) return null;
  return instantiate_template_with_args(cand, &deduced[0], deduced_count);
}

/// Attempts IFTI (implicit function template instantiation) for `base_name` called with `call_node.args`.
char* try_instantiate_ifti(const(char)* base_name, Node* call_node, TemplateArg* explicit_args, int explicit_count) {
  Type[MAX_TEMPLATE_PARAMS] call_types;
  int num_call_args = 0;
  for (NodeList* nl = &call_node.args; nl && nl.value && num_call_args < MAX_TEMPLATE_PARAMS; nl = nl.next) {
    init_plain_type(&call_types[num_call_args], "int");
    infer_expr_type(nl.value, &call_types[num_call_args]);
    num_call_args++;
  }
  for (int pass = 0; pass < 2; pass++) {
    bool want_var = (pass == 1);
    for (int i = 0; i < registered_templates_count; i++) {
      TemplateSymbol* cand = &registered_templates[i];
      if (strcmp(cand.name, base_name) != 0 || !cand.is_fn_template) continue;
      if (cand.is_variadic_param != want_var) continue;
      char* res = try_match_ifti_candidate(cand, &call_types[0], num_call_args, explicit_args, explicit_count);
      if (res) return res;
    }
  }
  return null;
}

/// Strips the `_D_struct_<struct_name>_` prefix from a mangled member function name.
const(char)* strip_struct_method_prefix(const(char)* mangled, const(char)* struct_name) {
  char[256] pref;
  snprintf(&pref[0], 256, "_D_struct_%s_", struct_name);
  int plen = cast(int) strlen(&pref[0]);
  if (strncmp(mangled, &pref[0], plen) == 0) return mangled + plen;
  return mangled;
}

/// Lowers a struct operator (`opBinary`, `opUnary`, `opOpAssign`, `opEquals`, `opCmp`) to a method call AST node, or returns `null`.
Node* try_lower_struct_op(const(char)* op_method, const(char)* op_str, Node* lhs, Node* rhs) {
  Type lt;
  if (!infer_expr_type(lhs, &lt)) return null;
  if (lt.ptr_depth != 0 || lt.array_dims != 0 || lt.is_slice) return null;
  if (find_struct(lt.name) == null) return null;

  char* tmpl_key = cast(char*) calloc(1, strlen(lt.name) + strlen(op_method) + 16);
  sprintf(tmpl_key, "_D_struct_%s_%s", lt.name, op_method);

  Node* dot = new_node(NodeKind.NK_dot);
  dot.lhs = lhs;
  Node* call = new_node(NodeKind.NK_funcall);
  call.lhs = dot;
  if (rhs) push_back(&call.args, rhs);

  if (op_str) {
    if (find_template(tmpl_key) == null) return null;
    TemplateArg op_arg;
    init_template_arg(&op_arg);
    op_arg.kind = TemplateArgKind.TA_string;
    op_arg.is_value = true;
    op_arg.str_val = op_str;
    char* mangled = null;
    TemplateSymbol* tmpl = match_template_overload(tmpl_key, &op_arg, 1);
    if (tmpl) mangled = instantiate_template_with_args(tmpl, &op_arg, 1);
    else mangled = try_instantiate_ifti(tmpl_key, call, &op_arg, 1);
    if (!mangled) return null;
    dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, lt.name));
    return call;
  }

  if (find_template(tmpl_key) != null) {
    char* mangled = try_instantiate_ifti(tmpl_key, call, null, 0);
    if (!mangled) return null;
    dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, lt.name));
    return call;
  }
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, tmpl_key) == 0) {
      dot.ident = make_synth_token(TokenKind.TK_identifier, op_method);
      return call;
    }
  }
  return null;
}

/// Lowers a 2-argument struct operator (`opIndexAssign`, `opIndexOpAssign`) to a method call, or returns `null`.
Node* try_lower_struct_op2(const(char)* op_method, const(char)* op_str, Node* recv, Node* arg1, Node* arg2) {
  Type lt;
  if (!infer_expr_type(recv, &lt)) return null;
  if (lt.ptr_depth != 0 || lt.array_dims != 0 || lt.is_slice) return null;
  if (find_struct(lt.name) == null) return null;

  char* tmpl_key = cast(char*) calloc(1, strlen(lt.name) + strlen(op_method) + 16);
  sprintf(tmpl_key, "_D_struct_%s_%s", lt.name, op_method);

  Node* dot = new_node(NodeKind.NK_dot);
  dot.lhs = recv;
  Node* call = new_node(NodeKind.NK_funcall);
  call.lhs = dot;
  NodeList* tail = &call.args;
  tail = push_back(tail, arg1);
  push_back(tail, arg2);

  if (op_str) {
    if (find_template(tmpl_key) == null) return null;
    TemplateArg op_arg;
    init_template_arg(&op_arg);
    op_arg.kind = TemplateArgKind.TA_string;
    op_arg.is_value = true;
    op_arg.str_val = op_str;
    char* mangled = null;
    TemplateSymbol* tmpl = match_template_overload(tmpl_key, &op_arg, 1);
    if (tmpl) mangled = instantiate_template_with_args(tmpl, &op_arg, 1);
    else mangled = try_instantiate_ifti(tmpl_key, call, &op_arg, 1);
    if (!mangled) return null;
    dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, lt.name));
    return call;
  }

  if (find_template(tmpl_key) != null) {
    char* mangled = try_instantiate_ifti(tmpl_key, call, null, 0);
    if (!mangled) return null;
    dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, lt.name));
    return call;
  }
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, tmpl_key) == 0) {
      dot.ident = make_synth_token(TokenKind.TK_identifier, op_method);
      return call;
    }
  }
  return null;
}

/// Lowers `cast(T) operand` to `operand.opCast!T()` when `operand` is a struct defining `opCast`.
Node* try_lower_struct_cast(Type* cast_type, Node* operand) {
  Type lt;
  if (!infer_expr_type(operand, &lt)) return null;
  if (lt.ptr_depth != 0 || lt.array_dims != 0 || lt.is_slice) return null;
  if (find_struct(lt.name) == null) return null;

  char* tmpl_key = cast(char*) calloc(1, strlen(lt.name) + 24);
  sprintf(tmpl_key, "_D_struct_%s_opCast", lt.name);
  if (find_template(tmpl_key) == null) return null;

  TemplateArg targ;
  init_template_arg(&targ);
  targ.kind = TemplateArgKind.TA_type;
  targ.type_val = *cast_type;
  TemplateSymbol* tmpl = match_template_overload(tmpl_key, &targ, 1);
  if (!tmpl) return null;
  char* mangled = instantiate_template_with_args(tmpl, &targ, 1);
  Node* dot = new_node(NodeKind.NK_dot);
  dot.lhs = operand;
  dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, lt.name));
  Node* call = new_node(NodeKind.NK_funcall);
  call.lhs = dot;
  return call;
}

/// Lowers `obj(args...)` to `obj.opCall(args...)` when `obj` is a struct defining `opCall`.
Node* try_lower_struct_call(Node* recv, Node* call_node) {
  Type lt;
  if (!infer_expr_type(recv, &lt)) return null;
  if (lt.ptr_depth != 0 || lt.array_dims != 0 || lt.is_slice) return null;
  if (find_struct(lt.name) == null) return null;

  char* tmpl_key = cast(char*) calloc(1, strlen(lt.name) + 24);
  sprintf(tmpl_key, "_D_struct_%s_opCall", lt.name);
  if (find_template(tmpl_key) != null) {
    char* mangled = try_instantiate_ifti(tmpl_key, call_node, null, 0);
    if (!mangled) return null;
    Node* dot = new_node(NodeKind.NK_dot);
    dot.lhs = recv;
    dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, lt.name));
    call_node.lhs = dot;
    return call_node;
  }
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, tmpl_key) == 0) {
      Node* dot = new_node(NodeKind.NK_dot);
      dot.lhs = recv;
      dot.ident = make_synth_token(TokenKind.TK_identifier, "opCall");
      call_node.lhs = dot;
      return call_node;
    }
  }
  return null;
}

/// Parses a struct template constructor `this(TParams)(Params) [if (...)] { ... }`.
void parse_template_ctor(const(char)* struct_name) {
  assert(registered_templates_count < MAX_TEMPLATES, "registered_templates overflow");
  TemplateSymbol* tmpl = &registered_templates[registered_templates_count];
  char* name = cast(char*) calloc(1, strlen(struct_name) + 24);
  sprintf(name, "_D_struct_%s___ctor", struct_name);
  tmpl.name = name;

  parse_template_params(tmpl);
  tmpl.struct_name = struct_name;
  Token* fn_params_start = token;
  token = skip_balanced_tokens(token, '(', ')');
  Token* fn_params_end = token;
  tmpl.is_fn_template = true;
  tmpl.fn_params_start = fn_params_start;
  tmpl.fn_params_end = fn_params_end;
  parse_template_constraint(tmpl);

  Token* bstart = null;
  Token* bend = null;
  capture_brace_body(&bstart, &bend);

  Token* void_tok = make_synth_token(TokenKind.TK_identifier, "void");
  Token* nm_tok = make_synth_token(TokenKind.TK_identifier, name);
  Token* fp_tail = null;
  Token* fp_head = clone_token_range(fn_params_start, fn_params_end, &fp_tail);
  Token* lb_tok = make_synth_token(TokenKind.TK_reserved, "{");
  Token* rb_tok = make_synth_token(TokenKind.TK_reserved, "}");
  Token* body_tail = null;
  Token* body_head = clone_token_range(bstart, bend, &body_tail);

  void_tok.next = nm_tok;
  nm_tok.next = fp_head;
  fp_tail.next = lb_tok;
  if (body_head) {
    lb_tok.next = body_head;
    body_tail.next = rb_tok;
  } else {
    lb_tok.next = rb_tok;
  }
  tmpl.body_start = void_tok;
  tmpl.body_end = null;
  registered_templates_count++;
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

/// Parses a shorthand function template `Ret name(TParams)(Params) [if (...)] { ... }` (free or struct member).
void parse_shorthand_fn_template(const(char)* struct_name) {
  Token* ret_start = token;
  token = skip_shorthand_ret_type(token);
  Token* ret_end = token;
  Token* name_tok = expect_ident();

  assert(registered_templates_count < MAX_TEMPLATES, "registered_templates overflow");
  TemplateSymbol* tmpl = &registered_templates[registered_templates_count];
  char* name;
  if (struct_name) {
    name = cast(char*) calloc(1, strlen(struct_name) + name_tok.len + 16);
    sprintf(name, "_D_struct_%s_%.*s", struct_name, name_tok.len, name_tok.str);
  } else {
    name = cast(char*) calloc(1, name_tok.len + 1);
    memcpy(name, name_tok.str, name_tok.len);
  }
  flush_pending_udas(name);
  tmpl.name = name;

  parse_template_params(tmpl);
  tmpl.struct_name = struct_name;
  Token* fn_params_start = token;
  token = skip_balanced_tokens(token, '(', ')');
  Token* fn_params_end = token;
  tmpl.is_fn_template = true;
  tmpl.fn_params_start = fn_params_start;
  tmpl.fn_params_end = fn_params_end;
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

unittest {
  reset_ast_state();
  user_input = cast(char*) "T addI(T)(T a, T b) { return a + b; } template SpecK(T) { enum int SpecK = 0; } template SpecK(T : int) { enum int SpecK = 1; } template SpecK(T : U*, U) { enum int SpecK = 2; } template Ns(T) { enum int k = 7; T dbl(T x) { return x + x; } struct B { T v; } } static assert(SpecK!double == 0); static assert(SpecK!int == 1); static assert(SpecK!(int*) == 2); static assert(Ns!int.k == 7); int t3() { Ns!int.B b; return addI(1, 2) + Ns!int.dbl(3); }";
  token = tokenize(user_input);
  program();
  assert(find_function("_D_addI_int_i_i") != null);
  assert(find_struct("Ns_int__B") != null);
  reset_ast_state();
}

unittest {
  reset_ast_state();
  user_input = cast(char*) "struct V { int x; this(int a) { x = a; } T addM(T)(T y) { return cast(T)x + y; } V opBinary(string op)(V r) { static if (op == \"+\") return V(x + r.x); else return V(x - r.x); } } int t4() { V a = V(10); V b = V(32); V c = a + b; return c.addM(0); }";
  token = tokenize(user_input);
  program();
  assert(find_template("_D_struct_V_addM") != null);
  assert(find_template("_D_struct_V_opBinary") != null);
  reset_ast_state();
}

unittest {
  reset_ast_state();
  user_input = cast(char*) "struct F { int v; this(T)(T x) { v = cast(int)x; } T opCall(T)(T y) { return y + cast(T)v; } T opCast(T)() { return cast(T)v; } } int t5() { F f = F(20); return f(22) + cast(int)f; }";
  token = tokenize(user_input);
  program();
  assert(find_template("_D_struct_F___ctor") != null);
  assert(find_template("_D_struct_F_opCall") != null);
  assert(find_template("_D_struct_F_opCast") != null);
  reset_ast_state();
}

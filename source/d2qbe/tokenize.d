/**
 * Lexical analyzer (tokenizer) for the d2qbe `-betterC` D subset.
 * Converts raw source text into a singly linked list of `Token`s and provides
 * lookahead/consumption helpers (`consume`, `expect`, `consume_ident`).
 */
module d2qbe.tokenize;

import d2qbe.c_declarations;
import d2std.algorithm;

extern (C) void* get_stderr();

enum TokenKind {
  TK_reserved,
  TK_identifier,
  TK_num,
  TK_float_literal,
  TK_str_literal,
  TK_eof,
}

struct Token {
  TokenKind kind;
  Token* next;
  int val;
  ulong uval;
  bool is_long;
  bool is_unsigned;
  char* str;
  int len;

  const(char)[] text() {
    return str[0 .. len];
  }
}

/// Returns a `const(char)[]` view of a token's source text (empty if null).
const(char)[] tok_text(const(Token)* tok) {
  if (!tok || !tok.str || tok.len <= 0) return "";
  return tok.str[0 .. tok.len];
}

/// Returns true if C-string `name` equals the text of `tok`.
bool cstr_eq_tok(const(char)* name, const(Token)* tok) {
  if (!name || !tok || !tok.str) return false;
  return tok.str[0 .. tok.len] == name[0 .. strlen(name)];
}

/// Allocates a null-terminated heap copy of `tok`'s text.
char* dup_tok_str(const(Token)* tok) {
  char* s = cast(char*) calloc(1, tok.len + 1);
  if (tok.len > 0) memcpy(s, tok.str, tok.len);
  return s;
}

/// Singly-linked `Token` list builder with 2-token lookback (`tail`, `prev`).
struct TokenBuf {
  Token* head = null;
  Token* tail = null;
  Token* prev = null;

  void push(Token* t) {
    if (!t) return;
    t.next = null;
    if (!head) head = t;
    else tail.next = t;
    prev = tail;
    tail = t;
  }

  void push_list(Token* list) {
    for (Token* c = list; c; ) {
      Token* nxt = c.next;
      this.push(c);
      c = nxt;
    }
  }

  void push_clone(const(Token)* src) {
    Token* t = cast(Token*) calloc(1, Token.sizeof);
    t.kind = src.kind;
    t.str = cast(char*) src.str;
    t.len = src.len;
    t.val = src.val;
    t.uval = src.uval;
    t.is_long = src.is_long;
    t.is_unsigned = src.is_unsigned;
    this.push(t);
  }

  void push_clone_list(const(Token)* list, const(Token)* end = null) {
    for (const(Token)* c = list; c && c != end; c = c.next) {
      this.push_clone(c);
    }
  }

  void push_synth(TokenKind kind, const(char)* s, int val = 0) {
    Token* t = cast(Token*) calloc(1, Token.sizeof);
    t.kind = kind;
    t.str = cast(char*) s;
    t.len = cast(int) strlen(s);
    t.val = val;
    this.push(t);
  }

  void push_int(long v) {
    if (v < 0) {
      this.push_synth(TokenKind.TK_reserved, "-");
      v = -v;
    }
    char* nstr = cast(char*) calloc(1, 32);
    snprintf(nstr, 32, "%d", cast(int) v);
    this.push_synth(TokenKind.TK_num, nstr, cast(int) v);
  }
}

Token* token;

/**
 * Reports an error to stderr and exits the program.
 * Params:
 *   fmt = format string
 */
extern (C) void error(const char* msg) {
  fprintf(get_stderr(), "%s\n", msg);
  exit(1);
}

char* user_input;

void print_error_line(const char* loc) {
  if (!user_input || !loc) return;
  int input_len = cast(int) strlen(user_input);
  int pos = cast(int)(loc - user_input);
  if (pos < 0 || pos > input_len) {
    fprintf(get_stderr(), "Error near '%s': ", loc);
    return;
  }
  fprintf(get_stderr(), "Error at offset: %d\n", pos);
  fprintf(get_stderr(), "%s\n", user_input);
  fprintf(get_stderr(), "%*s", pos, cast(const char*) " ");
  fprintf(get_stderr(), "^ ");
}

extern (C) void error_at(const char* loc, const char* msg) {
  print_error_line(loc);
  fprintf(get_stderr(), "%s\n", msg);
  exit(1);
}

/**
 * Checks if the current token matches the given reserved token string.
 * Params:
 *   op = operator or keyword string to match
 * Returns: true if the current token matches, false otherwise.
 */
bool is_token(const char* op) {
  return token.kind == TokenKind.TK_reserved &&
    strlen(op) == token.len &&
    memcmp(token.str, op, token.len) == 0;
}

/**
 * Consumes the current token if it matches the given reserved token string.
 * Params:
 *   op = operator or keyword string to match
 * Returns: true if the token was consumed, false otherwise.
 */
bool consume(const char* op) {
  if (is_token(op)) {
    token = token.next;
    return true;
  }
  return false;
}

/**
 * Consumes the current token if it is an identifier.
 * Returns: the consumed token if it was an identifier, null otherwise.
 */
Token* consume_ident() {
  if (token.kind != TokenKind.TK_identifier) {
    return null;
  }
  Token* ret = token;
  token = token.next;
  return ret;
}

/**
 * Expects the current token to match the given reserved token string and consumes it.
 * If it doesn't match, reports an error and exits.
 * Params:
 *   op = expected operator or keyword string
 */
void expect(const char* op) {
  if (!consume(op)) {
    print_error_line(token.str);
    fprintf(get_stderr(), "Expected token: %s\n", op);
    exit(1);
  }
}

/**
 * Expects the current token to be a number, consumes it, and returns its value.
 * If it is not a number, reports an error and exits.
 * Returns: the value of the expected number.
 */
int expect_number() {
  if (token.kind != TokenKind.TK_num) {
    error_at(token.str, "Expected a number");
  }
  int val = token.val;
  token = token.next;
  return val;
}

/**
 * Checks if we have reached the end of the input (EOF token).
 * Returns: true if at EOF, false otherwise.
 */
bool at_eof() {
  return token.kind == TokenKind.TK_eof;
}

/**
 * Creates a new token and appends it to the current token list.
 * Params:
 *   kind = kind of the new token
 *   cur = current token node (new token will be appended to cur.next)
 *   str = pointer to token string in source
 *   len = length of token string
 * Returns: the newly created token.
 */
Token* new_token(TokenKind kind, Token* cur, char* str, int len) {
  Token* tok = cast(Token*) calloc(1, Token.sizeof);
  tok.kind = kind;
  tok.str = str;
  tok.len = len;
  cur.next = tok;
  return tok;
}

/**
 * Helper function to check if string `a` starts with string `b`.
 */
bool startswith(const char* a, const char* b) {
  return startsWith(a[0 .. strlen(a)], b[0 .. strlen(b)]);
}

/**
 * Computes the length of the identifier starting at `p`.
 * An identifier must start with a letter or underscore, followed by letters, digits, or underscores.
 * Returns: length of the identifier in bytes, or 0 if not a valid identifier start.
 */
int identifier_length(const(char)* p) {
  int i = 0;
  if (isalpha(p[i]) || p[i] == '_') {
    i++;
  }
  else {
    return 0;
  }
  while (isalnum(p[i]) || p[i] == '_') {
    i++;
  }
  return i;
}

unittest {
  assert(identifier_length("a") == 1);
  assert(identifier_length("f") == 1);
  assert(identifier_length("_") == 1);
  assert(identifier_length("") == 0);
  assert(identifier_length("0") == 0);
  assert(identifier_length("a ") == 1);
  assert(identifier_length("a0 ") == 2);
  assert(identifier_length("a0=1") == 2);
}

/// Returns true if the leading identifier at `p` is a reserved D keyword.
bool is_keyword(const char* p) {
  int len = identifier_length(p);
  if (len == 0) return false;
  const(char)* kw = "scope foreach foreach_reverse return if else while do goto for ref struct union function delegate enum cast sizeof is __traits typeof mixin const immutable inout shared private public package export nothrow pure extern unittest continue break true false assert switch case default template alias static init alignof version debug auto this null module import __gshared";
  int i = 0;
  while (kw[i] != 0) {
    int start = i;
    while (kw[i] != 0 && kw[i] != ' ') i++;
    if (i - start == len && strncmp(p, kw + start, len) == 0) return true;
    if (kw[i] == ' ') i++;
  }
  return false;
}

unittest {
  assert(is_keyword("scope (exit)"));
  assert(is_keyword("foreach (x; arr)"));
  assert(is_keyword("foreach_reverse (x; arr)"));
  assert(is_keyword("return a;"));
  assert(!is_keyword("returna;"));
  assert(is_keyword("for (;;)"));
  assert(!is_keyword(""));
  assert(!is_keyword("a"));
  assert(!is_keyword("f"));
  // assert(!is_keyword("f(){}"));
}

/**
 * Tokenizes the input source string `p` and returns the head of the token list.
 * Params:
 *   p = null-terminated source code string
 * Returns: pointer to the first token in the tokenized list.
 */
Token* tokenize(char* p) {
  Token head;
  head.next = null;
  Token* cur = &head;
  while (*p) {
    if (isspace(*p)) {
      p++;
      continue;
    }
    // line comment.
    if (p[0] == '/' && p[1] == '/') {
      p = p + 2;
      while (*p && *p != '\n') {
        p++;
      }
      continue;
    }
    // block comment.
    if (p[0] == '/' && p[1] == '*') {
      p = p + 2;
      while (*p && !(p[0] == '*' && p[1] == '/')) {
        p++;
      }
      if (*p) {
        p = p + 2;
      }
      continue;
    }
    // multi-punct reserved.
    if (startswith(p, "...") ||
      startswith(p, "..") ||
      startswith(p, "<<=") || startswith(p, ">>=") ||
      startswith(p, "==") || startswith(p, "!=") ||
      startswith(p, "=>") ||
      startswith(p, "<=") || startswith(p, ">=") ||
      startswith(p, "&&") || startswith(p, "||") ||
      startswith(p, "++") || startswith(p, "--") ||
      startswith(p, "<<") || startswith(p, ">>") ||
      startswith(p, "+=") || startswith(p, "-=") ||
      startswith(p, "*=") || startswith(p, "/=") ||
      startswith(p, "%=") || startswith(p, "&=") ||
      startswith(p, "|=") || startswith(p, "^=") ||
      startswith(p, "~=")) {
      int len = 2;
      if (startswith(p, "...")) {
        len = 3;
      } else if (startswith(p, "<<=") || startswith(p, ">>=")) {
        len = 3;
      } else if (startswith(p, "..")) {
        len = 2;
      }
      cur = new_token(TokenKind.TK_reserved, cur, p, len);
      p = p + len;
      continue;
    }
    // single-punct reserved.
    if (strchr("+-*/()<>=;{},&.|[]!^~%:?@$", *p)) {
      cur = new_token(TokenKind.TK_reserved, cur, p++, 1);
      continue;
    }

    // identifier or ident-like reserved.
    int ident_len = identifier_length(p);
    if (ident_len) {
      TokenKind kind = TokenKind.TK_identifier;
      if (is_keyword(p)) {
        kind = TokenKind.TK_reserved;
      }
      cur = new_token(kind, cur, p, ident_len);
      p = p + ident_len;
      continue;
    }

    if (*p == '\'') {
      char* start = p;
      p++;
      int val = 0;
      if (*p == '\\') {
        p++;
        if (*p == 'n') val = 10;
        else if (*p == 'r') val = 13;
        else if (*p == 't') val = 9;
        else if (*p == '0') val = 0;
        else if (*p == '\'') val = 39;
        else if (*p == '\\') val = 92;
        else error_at(p, "unknown escape sequence");
        p++;
      } else {
        val = *p;
        p++;
      }
      if (*p != '\'') {
        error_at(p, "unclosed character literal");
      }
      p++;
      cur = new_token(TokenKind.TK_num, cur, start, cast(int)(p - start));
      cur.val = val;
      continue;
    }

    if (*p == '"') {
      char* start = ++p;
      while (*p && *p != '"') {
        if (*p == '\\') p++;
        p++;
      }
      if (!*p) error_at(start, "unclosed string literal");
      cur = new_token(TokenKind.TK_str_literal, cur, start, cast(int)(p - start));
      p++;
      continue;
    }

    if (isdigit(*p)) {
      int fl_len = parse_float_literal_length(p);
      if (fl_len > 0) {
        cur = new_token(TokenKind.TK_float_literal, cur, p, fl_len);
        p = p + fl_len;
        continue;
      }
      cur = new_token(TokenKind.TK_num, cur, p, 0);
      ulong v = 0;
      if (*p == '0' && (p[1] == 'x' || p[1] == 'X')) {
        p += 2;
        while ((*p >= '0' && *p <= '9') || (*p >= 'a' && *p <= 'f') || (*p >= 'A' && *p <= 'F') || *p == '_') {
          if (*p != '_') {
            ulong d = (*p >= '0' && *p <= '9') ? (*p - '0') : ((*p >= 'a' && *p <= 'f') ? (*p - 'a' + 10) : (*p - 'A' + 10));
            v = (v << 4) | d;
          }
          p++;
        }
      } else if (*p == '0' && (p[1] == 'b' || p[1] == 'B')) {
        p += 2;
        while (*p == '0' || *p == '1' || *p == '_') {
          if (*p != '_') v = (v << 1) | cast(ulong)(*p - '0');
          p++;
        }
      } else {
        while ((*p >= '0' && *p <= '9') || *p == '_') {
          if (*p != '_') v = v * 10 + cast(ulong)(*p - '0');
          p++;
        }
      }
      bool is_u = false;
      bool is_l = false;
      while (*p == 'u' || *p == 'U' || *p == 'L') {
        if (*p == 'u' || *p == 'U') is_u = true;
        if (*p == 'L') is_l = true;
        p++;
      }
      if (v > 0x7fffffffUL && !is_u && !is_l) {
        if (v <= 0xffffffffUL) is_u = true;
        else is_l = true;
      } else if (v > 0xffffffffUL) {
        is_l = true;
      }
      cur.val = cast(int) v;
      cur.uval = v;
      cur.is_long = is_l;
      cur.is_unsigned = is_u;
      cur.len = cast(int)(p - cur.str);
      continue;
    }

    fprintf(get_stderr(), "Failed at char code: %d\n", cast(int)*p);
    fflush(get_stderr());
    error_at(p, "Cannot tokenize.");
  }

  Token* _ = new_token(TokenKind.TK_eof, cur, p, 1);
  return head.next;
}

int parse_float_literal_length(const(char)* p) {
  const(char)* s = p;
  if (!isdigit(*s)) return 0;
  
  while (isdigit(*s)) {
    s++;
  }
  
  bool is_float = false;
  
  if (*s == '.') {
    if (*(s + 1) == '.' || isalpha(*(s + 1)) || *(s + 1) == '_') {
      return 0;
    }
    is_float = true;
    s++;
    while (isdigit(*s)) {
      s++;
    }
  }
  
  if (*s == 'e' || *s == 'E') {
    is_float = true;
    s++;
    if (*s == '+' || *s == '-') {
      s++;
    }
    if (!isdigit(*s)) {
      return 0;
    }
    while (isdigit(*s)) {
      s++;
    }
  }
  
  if (*s == 'f' || *s == 'F') {
    is_float = true;
    s++;
  }
  
  if (is_float) {
    return cast(int)(s - p);
  }
  return 0;
}

unittest {
  Token* tok = tokenize(cast(char*) "+= <<=");
  assert(tok != null && tok.kind == TokenKind.TK_reserved && tok.len == 2 && strncmp(tok.str, "+=", 2) == 0);
  tok = tok.next;
  assert(tok != null && tok.kind == TokenKind.TK_reserved && tok.len == 3 && strncmp(tok.str, "<<=", 3) == 0);
  tok = tok.next;
  assert(tok != null && tok.kind == TokenKind.TK_eof);

  // UFCS on integer literal: 5.add(2) must tokenize as 5, ., add, (, 2, )
  tok = tokenize(cast(char*) "5.add(2)");
  assert(tok != null && tok.kind == TokenKind.TK_num && tok.val == 5);
  tok = tok.next;
  assert(tok != null && tok.kind == TokenKind.TK_reserved && tok.len == 1 && tok.str[0] == '.');
  tok = tok.next;
  assert(tok != null && tok.kind == TokenKind.TK_identifier && tok.len == 3 && strncmp(tok.str, "add", 3) == 0);

  // UFCS on float literal: 1.5.add(2.5) must tokenize as 1.5, ., add, (, 2.5, )
  tok = tokenize(cast(char*) "1.5.add(2.5)");
  assert(tok != null && tok.kind == TokenKind.TK_float_literal && tok.len == 3 && strncmp(tok.str, "1.5", 3) == 0);
  tok = tok.next;
  assert(tok != null && tok.kind == TokenKind.TK_reserved && tok.len == 1 && tok.str[0] == '.');
  tok = tok.next;
  assert(tok != null && tok.kind == TokenKind.TK_identifier && tok.len == 3 && strncmp(tok.str, "add", 3) == 0);
}

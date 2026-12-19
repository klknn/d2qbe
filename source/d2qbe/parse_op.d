/**
 * Struct operator overloading (`opBinary`, `opBinaryRight`, `opUnary`,
 * `opOpAssign`, `opEquals`, `opCmp`, `opIndex*`, `opCast`, `opCall`)
 * and template constructor lowering for d2qbe.
 */
module d2qbe.parse_op;

import d2qbe.ast;
import d2qbe.parse;
import d2qbe.parse_template;
import d2qbe.parse_traits;
import d2qbe.tokenize;
import d2qbe.c_declarations;
import d2qbe.config;

/// Strips the `_D_struct_<struct_name>_` prefix from a mangled member function name.
const(char)* strip_struct_method_prefix(const(char)* mangled, const(char)* struct_name) {
  char[256] pref;
  snprintf(&pref[0], 256, "_D_struct_%s_", struct_name);
  int plen = cast(int) strlen(&pref[0]);
  if (strncmp(mangled, &pref[0], plen) == 0) return mangled + plen;
  return mangled;
}

/// Returns the struct type name if `e` evaluates to a by-value struct, or `null`.
const(char)* infer_value_struct_name(Node* e) {
  Type lt;
  if (!infer_expr_type(e, &lt)) return null;
  if (lt.ptr_depth != 0 || lt.array_dims != 0 || lt.is_slice) return null;
  return find_struct(lt.name) != null ? lt.name : null;
}

/// Lowers a 0-, 1-, or 2-argument struct operator (`opBinary`, `opUnary`, `opOpAssign`, `opEquals`, `opCmp`, `opIndex*`) to a method call.
Node* try_lower_struct_op(const(char)* op_method, const(char)* op_str, Node* recv, Node* arg1 = null, Node* arg2 = null) {
  const(char)* sname = infer_value_struct_name(recv);
  if (!sname) return null;

  char* tmpl_key = cast(char*) calloc(1, strlen(sname) + strlen(op_method) + 16);
  sprintf(tmpl_key, "_D_struct_%s_%s", sname, op_method);

  Node* dot = new_node(NodeKind.NK_dot);
  dot.lhs = recv;
  Node* call = new_node(NodeKind.NK_funcall);
  call.lhs = dot;
  NodeList* tail = &call.args;
  if (arg1) tail = push_back(tail, arg1);
  if (arg2) push_back(tail, arg2);

  if (op_str) {
    if (find_template(tmpl_key) == null) return null;
    TemplateArg op_arg;
    init_template_arg(&op_arg);
    op_arg.kind = TemplateArgKind.TA_string;
    op_arg.is_value = true;
    op_arg.str_val = op_str;
    TemplateSymbol* tmpl = match_template_overload(tmpl_key, &op_arg, 1);
    char* mangled = tmpl ? instantiate_template_with_args(tmpl, &op_arg, 1) : try_instantiate_ifti(tmpl_key, call, &op_arg, 1);
    if (!mangled) return null;
    dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, sname));
    return call;
  }

  if (find_template(tmpl_key) != null) {
    char* mangled = try_instantiate_ifti(tmpl_key, call, null, 0);
    if (!mangled) return null;
    dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, sname));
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
  const(char)* sname = infer_value_struct_name(operand);
  if (!sname) return null;

  char* tmpl_key = cast(char*) calloc(1, strlen(sname) + 24);
  sprintf(tmpl_key, "_D_struct_%s_opCast", sname);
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
  dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, sname));
  Node* call = new_node(NodeKind.NK_funcall);
  call.lhs = dot;
  return call;
}

/// Lowers `obj(args...)` to `obj.opCall(args...)` when `obj` is a struct defining `opCall`.
Node* try_lower_struct_call(Node* recv, Node* call_node) {
  const(char)* sname = infer_value_struct_name(recv);
  if (!sname) return null;

  char* tmpl_key = cast(char*) calloc(1, strlen(sname) + 24);
  sprintf(tmpl_key, "_D_struct_%s_opCall", sname);
  if (find_template(tmpl_key) != null) {
    char* mangled = try_instantiate_ifti(tmpl_key, call_node, null, 0);
    if (!mangled) return null;
    Node* dot = new_node(NodeKind.NK_dot);
    dot.lhs = recv;
    dot.ident = make_synth_token(TokenKind.TK_identifier, strip_struct_method_prefix(mangled, sname));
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

/**
 * Type inference, local variable collection, overload resolution, and UFCS
 * symbol resolution for the d2qbe code generator.
 */
module d2qbe.codegen_type;

import d2qbe.ast;
import d2qbe.c_declarations;
import d2qbe.codegen_state;
import d2qbe.config;
import d2qbe.parse;
import d2qbe.tokenize;

/**
 * Infers the type of an expression node (limited to address-of and dereference).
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
    FunctionSymbol* md_fs = find_member_delegate_fn(node);
    if (md_fs) {
      t.name = "__delegate";
      t.fn_type_id = fn_type_from_member_delegate(md_fs);
      *out_type = t;
      return;
    }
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
  if (node.kind == NodeKind.NK_lambda) {
    t.name = "__delegate";
    t.fn_type_id = get_lambda_fn_type_id(node);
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

unittest {
  init_types();
  locals_count = 0;
  Token tx; tx.str = cast(char*) "x"; tx.len = 1;
  Type ti; ti.name = "int";
  add_local(&tx, &ti);

  user_input = cast(char*) "&x;";
  token = tokenize(user_input);
  Type out_t;
  infer_type(stmt(), &out_t);
  assert(strcmp(out_t.name, "int") == 0 && out_t.ptr_depth == 1);

  user_input = cast(char*) "3.14;";
  token = tokenize(user_input);
  infer_type(stmt(), &out_t);
  assert(strcmp(out_t.name, "double") == 0 && out_t.ptr_depth == 0);
  locals_count = 0;
}

/// Returns true if `rng_lvar` exposes a range primitive (`empty`/`front`/`back`/`popFront`/`popBack`) via member or UFCS.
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

/// Looks up a struct's `opApply` or `opApplyReverse` method matching `expected_arity` loop vars.
FunctionSymbol* find_opapply_fn(Type* agg_t, bool is_reverse, int expected_arity) {
  if (!agg_t || !agg_t.name || agg_t.is_slice || agg_t.array_dims > 0) return null;
  StructType* st = find_struct(agg_t.name);
  if (!st) return null;
  const(char)* method = "opApply";
  if (is_reverse) method = "opApplyReverse";
  char[256] target;
  snprintf(&target[0], 256, "_D_struct_%s_%s", agg_t.name, method);
  FunctionSymbol* fallback = null;
  for (int i = 0; i < registered_functions_count; i++) {
    FunctionSymbol* fs = &registered_functions[i];
    if (strcmp(fs.unmangled_name, &target[0]) != 0) continue;
    if (fs.num_params != 2) continue;
    if (!is_delegate_type(&fs.params_types[1])) continue;
    FnType* dg_ft = get_fn_type(fs.params_types[1].fn_type_id);
    if (!dg_ft) continue;
    if (dg_ft.num_params == expected_arity) return fs;
    if (!fallback) fallback = fs;
  }
  return fallback;
}

/**
 * Recursively collects all local variables declared in a function AST.
 */
void collect_locals(Node* node) {
  if (!node || node.kind == NodeKind.NK_lambda) return;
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

    bool is_rev = (node.val != 0);
    int arity = (node.params[0] != null) ? 2 : 1;
    if (find_opapply_fn(&agg_t, is_rev, arity) != null) {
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

  Node* var2 = new_node(NodeKind.NK_lvar);
  var2.ident = &t1;

  Node* addr = new_node(NodeKind.NK_addr);
  addr.lhs = var2;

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
  assert(b_type.ptr_depth == 1);

  Token t_auto;
  t_auto.str = cast(char*) "auto_var";
  t_auto.len = 8;

  Node* auto_decl = new_node(NodeKind.NK_var_decl);
  auto_decl.ident = &t_auto;
  auto_decl.type.name = "auto";
  auto_decl.lhs = new_node_num(42);

  collect_locals(auto_decl);
  Type auto_type;
  get_local_type(&t_auto, &auto_type);
  assert(strcmp(auto_type.name, "int") == 0);
  assert(auto_type.ptr_depth == 0);
  locals_count = 0;
}

unittest {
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
  assert(se_type.is_ref && strcmp(se_type.name, "int") == 0 && se_type.ptr_depth == 0);

  Token t_pe;
  t_pe.str = cast(char*) "pe";
  t_pe.len = 2;
  Type pe_type;
  get_local_type(&t_pe, &pe_type);
  assert(pe_type.is_ref && strcmp(pe_type.name, "int") == 0 && pe_type.ptr_depth == 1);

  Token t_rp;
  t_rp.str = cast(char*) "rp";
  t_rp.len = 2;
  Type rp_type;
  get_local_type(&t_rp, &rp_type);
  assert(rp_type.is_ref && strcmp(rp_type.name, "URefPt") == 0 && rp_type.ptr_depth == 0);

  code_count = 0;
  registered_structs_count = 0;
  locals_count = 0;
}

unittest {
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
  assert(!ty_v2.is_ref && strcmp(ty_v2.name, "double") == 0);

  Token tv3; tv3.str = cast(char*) "v3"; tv3.len = 2;
  Type ty_v3; get_local_type(&tv3, &ty_v3);
  assert(!ty_v3.is_ref && strcmp(ty_v3.name, "double") == 0);

  Token tr1; tr1.str = cast(char*) "r1"; tr1.len = 2;
  Type ty_r1; get_local_type(&tr1, &ty_r1);
  assert(!ty_r1.is_ref && strcmp(ty_r1.name, "int") == 0);

  Token tr2; tr2.str = cast(char*) "r2"; tr2.len = 2;
  Type ty_r2; get_local_type(&tr2, &ty_r2);
  assert(ty_r2.is_ref && strcmp(ty_r2.name, "int") == 0);

  Token tu1; tu1.str = cast(char*) "u1"; tu1.len = 2;
  Type ty_u1; get_local_type(&tu1, &ty_u1);
  assert(!ty_u1.is_ref && strcmp(ty_u1.name, "int") == 0);

  code_count = 0;
  registered_functions_count = 0;
  registered_structs_count = 0;
  locals_count = 0;
}

/// Returns true if `node` denotes an addressable lvalue expression.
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

/// Selects the best-matching function overload for `base_name` given AST argument nodes.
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
    int fs_min_params = fs.min_params;
    int start_param = 0;
    if (fs.is_member) {
      fs_num_params = fs_num_params - 1;
      fs_min_params = fs_min_params - 1;
      start_param = 1;
    }

    if (fs.is_variadic) {
      if (num_args < fs_min_params) continue;
    } else {
      if (num_args < fs_min_params || num_args > fs_num_params) continue;
    }

    int total_score = (fs_num_params - num_args > 0) ? (fs_num_params - num_args) : 0;
    bool compatible = true;
    int check_count = num_args < fs_num_params ? num_args : fs_num_params;
    for (int j = 0; j < check_count; j++) {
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

unittest {
  registered_functions_count = 0;
  code_count = 0;
  user_input = cast(char*) "void ov(int x) {} void ov(ref int x) {} void ov(ref double d) {} void caller() { int iv = 1; double dv = 2.0; ov(iv); ov(5); ov(dv); }";
  token = tokenize(user_input);
  program();
  assert(code_count == 4);
  locals_count = 0;
  collect_locals(code[3].then);
  NodeList* st = &code[3].then.statements;
  st = st.next;
  st = st.next;
  FunctionSymbol* ov_lval = resolve_overload_by_nodes("ov", &st.value.args, 1);
  assert(ov_lval != null && strcmp(ov_lval.name, "_D_ov_refi") == 0);
  st = st.next;
  FunctionSymbol* ov_rval = resolve_overload_by_nodes("ov", &st.value.args, 1);
  assert(ov_rval != null && strcmp(ov_rval.name, "_D_ov_i") == 0);
  st = st.next;
  FunctionSymbol* ov_dbl = resolve_overload_by_nodes("ov", &st.value.args, 1);
  assert(ov_dbl != null && strcmp(ov_dbl.name, "_D_ov_refd") == 0);

  code_count = 0;
  registered_functions_count = 0;
  locals_count = 0;
}

/// Selects the best-matching function overload for `base_name` given evaluated argument registers.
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

/// Scores how well an argument `Type` matches a parameter `Type` for overload resolution.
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
    if (arg_t.ptr_depth == 1 && arg_t.name && param_t.name &&
        strcmp(arg_t.name, "char") == 0 && strcmp(param_t.name, "char") == 0) {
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

/// Selects the best-matching function overload for `base_name` given explicit argument `Type`s.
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
    int fs_min_params = fs.min_params;
    int start_param = 0;
    if (fs.is_member) {
      fs_num_params = fs_num_params - 1;
      fs_min_params = fs_min_params - 1;
      start_param = 1;
    }

    if (fs.is_variadic) {
      if (num_args < fs_min_params) continue;
    } else {
      if (num_args < fs_min_params || num_args > fs_num_params) continue;
    }

    int total_score = (fs_num_params - num_args > 0) ? (fs_num_params - num_args) : 0;
    bool compatible = true;
    int check_count = num_args < fs_num_params ? num_args : fs_num_params;
    for (int j = 0; j < check_count; j++) {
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

/// Resolves the target `FunctionSymbol` for an `NK_funcall` (member call, UFCS, or free function).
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

unittest {
  init_types();
  code_count = 0;
  registered_functions_count = 0;
  registered_structs_count = 0;
  locals_count = 0;
  user_input = cast(char*) "struct Box { int v; int get() { return v; } } int get(Box b) { return b.v + 100; } int add(int a, int b) { return a + b; } double to_d(int a) { return 1.0; } int main() { int x = 3; Box b; auto y = x.add(2); auto d = x.to_d(); int g = b.get(); return 0; }";
  token = tokenize(user_input);
  program();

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

  user_input = cast(char*) "x.add(2).to_d();";
  token = tokenize(user_input);
  Node* ufcs_chain = stmt();
  Type ufcs_chain_type;
  get_expr_type(ufcs_chain, &ufcs_chain_type);
  assert(strcmp(ufcs_chain_type.name, "double") == 0 && ufcs_chain_type.ptr_depth == 0);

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

  user_input = cast(char*) "x.add(2);";
  token = tokenize(user_input);
  Node* ufcs_add = stmt();
  bool is_ufcs_mem = true;
  FunctionSymbol* resolved_ufcs = resolve_funcall_symbol(ufcs_add, false, &is_ufcs_mem);
  assert(resolved_ufcs != null && !is_ufcs_mem && !resolved_ufcs.is_member);
  assert(strcmp(resolved_ufcs.unmangled_name, "add") == 0);

  code_count = 0;
  registered_functions_count = 0;
  registered_structs_count = 0;
  locals_count = 0;
}

/// Resolves a paren-less `a.prop` expression to a 0-arg member function or 1-arg UFCS function.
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
 * Resolves the type of an expression node.
 */
bool try_get_fnptr_return_type(int fn_type_id, Type* out_type) {
  if (fn_type_id <= 0) return false;
  FnType* ft = get_fn_type(fn_type_id);
  if (!ft) return false;
  *out_type = ft.return_type;
  return true;
}

/// Computes the result `Type` of an `NK_funcall` expression (constructor, fnptr, member, or free call).
void get_funcall_expr_type(Node* node, Type* out_type) {
  if (node.type.name != null) {
    *out_type = node.type;
    out_type.ptr_depth = 0;
    out_type.is_slice = false;
    out_type.array_dims = 0;
    return;
  }
  if (node.lhs != null && node.lhs.kind == NodeKind.NK_dot && node.lhs.ident != null) {
    Type lt;
    get_expr_type(node.lhs.lhs, &lt);
    StructType* st = null;
    if (lt.name) st = find_struct(lt.name);
    Member* m = null;
    if (st) m = find_member_by_token(st, node.lhs.ident);
    if (m && try_get_fnptr_return_type(m.type.fn_type_id, out_type)) return;
  } else if (node.lhs != null) {
    Type callee_t;
    get_expr_type(node.lhs, &callee_t);
    if (try_get_fnptr_return_type(callee_t.fn_type_id, out_type)) return;
  } else if (node.ident != null && (is_local(node.ident) || is_global(node.ident))) {
    Type var_t;
    get_local_type(node.ident, &var_t);
    if (try_get_fnptr_return_type(var_t.fn_type_id, out_type)) return;
  }
  bool is_mem = false;
  FunctionSymbol* fs = resolve_funcall_symbol(node, false, &is_mem);
  if (fs) {
    *out_type = fs.return_type;
  }
}

/// Computes the result `Type` of an `NK_index` or `NK_slice` expression.
void get_index_or_slice_type(Node* node, bool is_slice, Type* out_type) {
  Type base;
  get_expr_type(node.lhs, &base);
  Type t;
  t.name = base.name;
  t.fn_type_id = is_slice ? 0 : base.fn_type_id;
  t.is_slice = is_slice;
  t.is_ref = false;
  if (base.is_slice) {
    t.ptr_depth = base.ptr_depth;
    t.array_dims = base.array_dims;
    if (!is_slice) {
      for (int i = 0; i < t.array_dims; i++) {
        t.array_sizes[i] = base.array_sizes[i];
      }
    }
  } else if (base.array_dims > 0) {
    t.ptr_depth = base.ptr_depth;
    t.array_dims = base.array_dims - 1;
    for (int i = 0; i < t.array_dims; i++) {
      t.array_sizes[i] = base.array_sizes[i + 1];
    }
  } else {
    t.ptr_depth = 0;
    if (base.ptr_depth > 0) t.ptr_depth = base.ptr_depth - 1;
    t.array_dims = 0;
  }
  *out_type = t;
}

/// Computes the result `Type` of an `NK_dot` expression (`.sizeof`, `.length`, `.ptr`, member, or UFCS).
void get_dot_expr_type(Node* node, Type* out_type) {
  Type t;
  t.name = "int";
  if (node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
    *out_type = t;
    return;
  }
  Type lt;
  get_expr_type(node.lhs, &lt);
  if (lt.is_slice || lt.array_dims > 0) {
    if (node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) {
      t.ptr_depth = 1;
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
}

/// Computes the promoted result `Type` of a binary arithmetic or bitwise expression.
void get_binop_expr_type(Node* node, Type* out_type) {
  Type t;
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  t.qualifiers = 0;
  Type lt;
  get_expr_type(node.lhs, &lt);
  Type rt;
  get_expr_type(node.rhs, &rt);
  if (lt.ptr_depth > 0) { *out_type = lt; return; }
  if (rt.ptr_depth > 0) { *out_type = rt; return; }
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
}

unittest {
  init_types();
  locals_count = 0;
  Token tarr; tarr.str = cast(char*) "arr"; tarr.len = 3;
  Type t; t.name = "int"; t.array_dims = 1; t.array_sizes[0] = 4;
  add_local(&tarr, &t);

  Type out_t;
  user_input = cast(char*) "arr[0];"; token = tokenize(user_input);
  get_expr_type(stmt(), &out_t);
  assert(strcmp(out_t.name, "int") == 0 && out_t.array_dims == 0 && !out_t.is_slice);

  user_input = cast(char*) "arr[1 .. 3];"; token = tokenize(user_input);
  get_expr_type(stmt(), &out_t);
  assert(strcmp(out_t.name, "int") == 0 && out_t.is_slice);

  user_input = cast(char*) "arr.ptr;"; token = tokenize(user_input);
  get_expr_type(stmt(), &out_t);
  assert(strcmp(out_t.name, "int") == 0 && out_t.ptr_depth == 1);
  locals_count = 0;
}

/// Returns the `FunctionSymbol` for a bound member delegate `&obj.method`, or null if `&obj.field`.
FunctionSymbol* find_member_delegate_fn(Node* addr_node) {
  if (!addr_node || addr_node.kind != NodeKind.NK_addr) return null;
  Node* dot = addr_node.lhs;
  if (!dot || dot.kind != NodeKind.NK_dot || !dot.ident) return null;
  Type lt;
  get_expr_type(dot.lhs, &lt);
  if (!lt.name || lt.is_slice) return null;
  StructType* st = find_struct(lt.name);
  if (!st) return null;
  if (find_member_by_token(st, dot.ident) != null) return null;
  char[256] prefix;
  snprintf(&prefix[0], 256, "_D_struct_%s_%.*s", lt.name, dot.ident.len, dot.ident.str);
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, &prefix[0]) == 0) {
      if (registered_functions[i].return_type.is_ref && registered_functions[i].num_params == 1) {
        return null;
      }
      return &registered_functions[i];
    }
  }
  return null;
}

/// Registers a delegate `FnType` for a struct member function (stripping param 0 `this`).
int fn_type_from_member_delegate(FunctionSymbol* fs) {
  FnType ft;
  ft.return_type = fs.return_type;
  ft.num_params = 0;
  ft.is_variadic = fs.is_variadic;
  ft.is_delegate = true;
  for (int i = 1; i < fs.num_params && ft.num_params < MAX_PARAM_SIZE; i++) {
    ft.param_types[ft.num_params++] = fs.params_types[i];
  }
  return register_fn_type(&ft);
}

/// Finds the first `NK_return_` node inside a statement subtree, or null.
Node* find_first_return(Node* n) {
  if (!n) return null;
  if (n.kind == NodeKind.NK_return_) return n;
  if (n.kind == NodeKind.NK_block) {
    for (NodeList* st = &n.statements; st && st.value; st = st.next) {
      Node* r = find_first_return(st.value);
      if (r) return r;
    }
  }
  Node* r = find_first_return(n.then);
  if (r) return r;
  return find_first_return(n.else_);
}

/// Infers and registers the delegate `FnType` for an `NK_lambda` node.
int get_lambda_fn_type_id(Node* lam) {
  FnType ft;
  ft.num_params = lam.val;
  ft.is_variadic = false;
  ft.is_delegate = true;
  for (int i = 0; i < lam.val; i++) {
    ft.param_types[i] = lam.params_types[i];
  }
  ft.return_type.name = "void";
  ft.return_type.ptr_depth = 0;
  ft.return_type.array_dims = 0;
  ft.return_type.is_slice = false;
  ft.return_type.is_ref = false;
  ft.return_type.fn_type_id = 0;

  Node* ret = find_first_return(lam.then);
  if (ret && ret.lhs) {
    int saved_locals = locals_count;
    for (int i = 0; i < lam.val; i++) {
      if (lam.params[i]) add_local(lam.params[i], &lam.params_types[i]);
    }
    get_expr_type(ret.lhs, &ft.return_type);
    locals_count = saved_locals;
  }
  return register_fn_type(&ft);
}

/// Computes the full `Type` of any expression AST node during code generation.
void get_expr_type(Node* node, Type* out_type) {
  Type t;
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  *out_type = t;
  if (!node || node.kind == NodeKind.NK_num) return;
  if (node.kind == NodeKind.NK_lambda) {
    t.name = "__delegate";
    t.fn_type_id = get_lambda_fn_type_id(node);
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_str_literal) {
    t.name = "char";
    t.ptr_depth = 1;
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_lambda) {
    t.name = "__delegate";
    t.fn_type_id = get_lambda_fn_type_id(node);
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_float_num) {
    t.name = "double";
    if (node.ident.len > 0) {
      char last = node.ident.str[node.ident.len - 1];
      if (last == 'f' || last == 'F') t.name = "float";
    }
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_funcall) { get_funcall_expr_type(node, out_type); return; }
  if (node.kind == NodeKind.NK_lvar) { get_local_type(node.ident, out_type); return; }
  if (node.kind == NodeKind.NK_addr) {
    FunctionSymbol* md_fs = find_member_delegate_fn(node);
    if (md_fs) {
      t.name = "__delegate";
      t.fn_type_id = fn_type_from_member_delegate(md_fs);
      *out_type = t;
      return;
    }
    if (node.lhs && node.lhs.kind == NodeKind.NK_lvar &&
        !has_local(node.lhs.ident) && !is_global(node.lhs.ident)) {
      FunctionSymbol* fs = find_function_by_token(node.lhs.ident);
      if (fs) {
        t.name = "__fnptr";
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
    if (base.ptr_depth > 0) t.ptr_depth = base.ptr_depth - 1;
    *out_type = t;
    return;
  }
  if (node.kind == NodeKind.NK_cast_) { *out_type = node.type; return; }
  if (node.kind == NodeKind.NK_index) { get_index_or_slice_type(node, false, out_type); return; }
  if (node.kind == NodeKind.NK_slice) { get_index_or_slice_type(node, true, out_type); return; }
  if (node.kind == NodeKind.NK_ternary) {
    get_expr_type(node.then, out_type);
    if (node.then && node.then.kind == NodeKind.NK_num && node.then.val == 0 && node.else_) {
      Type et;
      get_expr_type(node.else_, &et);
      if (et.ptr_depth > 0 || et.fn_type_id > 0 || et.is_slice || is_64bit_int_type(&et)) {
        *out_type = et;
      }
    }
    return;
  }
  if (node.kind == NodeKind.NK_assign) { get_expr_type(node.lhs, out_type); return; }
  if (node.kind == NodeKind.NK_dot) { get_dot_expr_type(node, out_type); return; }
  if (node.kind == NodeKind.NK_add || node.kind == NodeKind.NK_sub ||
      node.kind == NodeKind.NK_mul || node.kind == NodeKind.NK_div ||
      node.kind == NodeKind.NK_mod || node.kind == NodeKind.NK_bitwise_and ||
      node.kind == NodeKind.NK_bitwise_or || node.kind == NodeKind.NK_bitwise_xor ||
      node.kind == NodeKind.NK_lshift || node.kind == NodeKind.NK_rshift) {
    get_binop_expr_type(node, out_type);
  }
}

unittest {
  init_types();
  locals_count = 0;
  Token ta; ta.str = cast(char*) "a"; ta.len = 1;
  Token tb; tb.str = cast(char*) "b"; tb.len = 1;
  Type ti; ti.name = "int";
  Type td; td.name = "double";
  add_local(&ta, &ti);
  add_local(&tb, &td);

  user_input = cast(char*) "a + b;";
  token = tokenize(user_input);
  Type out_t;
  get_expr_type(stmt(), &out_t);
  assert(strcmp(out_t.name, "double") == 0 && out_t.ptr_depth == 0);

  user_input = cast(char*) "a < b;";
  token = tokenize(user_input);
  get_expr_type(stmt(), &out_t);
  assert(strcmp(out_t.name, "int") == 0 && out_t.ptr_depth == 0);
  locals_count = 0;
}


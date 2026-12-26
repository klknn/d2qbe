/**
 * QBE Intermediate Representation (IR) code generator for d2qbe.
 * Walks parsed AST nodes to emit target-aware (`Native64` / `Wasm32`) QBE IR
 * functions, globals, expressions, control flow, and RAII/`scope(exit)` cleanups.
 */
module d2qbe.codegen;

import d2qbe.ast;
import d2qbe.c_declarations;
import d2qbe.codegen_state;
import d2qbe.codegen_type;
import d2qbe.config;
import d2qbe.parse;
import d2qbe.tokenize;
import d2std.algorithm;


Node*[MAX_ACTIVE_RAII] active_raii_stack;
int active_raii_stack_count = 0;

/// Looks up the registered `_D_struct_<Name>___dtor` destructor symbol for `type_name`.
FunctionSymbol* find_destructor(const(char)* type_name) {
  if (!type_name) return null;
  char[256] mangled;
  snprintf(&mangled[0], 256, "_D_struct_%s___dtor", type_name);
  return find_function(&mangled[0]);
}

/// Emits a QBE call to the struct destructor for a local variable `var_node`.
void emit_destructor_call(Node* var_node) {
  Type t;
  get_local_type(var_node.ident, &t);
  FunctionSymbol* dtor = find_destructor(t.name);
  if (!dtor) return;
  
  int addr_reg = gen_addr(var_node);
  int dummy_res = next_reg();
  printf("  %%t%d =w call $%.*s(l %%t%d)\n", dummy_res, cast(int) strlen(dtor.name), dtor.name, addr_reg);
  set_reg_type(dummy_res, 'w');
}


/**
 * Checks if a node (or any statement inside it) is a return statement.
 */
bool is_returned(Node* node) {
  if (!node) {
    return false;
  }
  if (node.kind == NodeKind.NK_return_) {
    return true;
  }
  if (node.kind == NodeKind.NK_block) {
    for (NodeList* stmts = &node.statements; stmts; stmts = stmts.next) {
      if (is_returned(stmts.value)) {
        return true;
      }
    }
  }
  return false;
}

/**
 * Checks if a node (or block) ends with a return statement.
 */
bool ends_with_return(Node* node) {
  if (!node) {
    return false;
  }
  if (node.kind == NodeKind.NK_return_ || node.kind == NodeKind.NK_break_ ||
      node.kind == NodeKind.NK_continue_ || node.kind == NodeKind.NK_goto) {
    return true;
  }
  if (node.kind == NodeKind.NK_block) {
    bool terminated = false;
    for (NodeList* stmts = &node.statements; stmts; stmts = stmts.next) {
      if (!stmts.value) continue;
      if (stmts.value.kind == NodeKind.NK_case_ || stmts.value.kind == NodeKind.NK_default_ ||
          stmts.value.kind == NodeKind.NK_label) {
        terminated = false;
      } else if (!terminated && ends_with_return(stmts.value)) {
        terminated = true;
      }
    }
    return terminated;
  }
  if (node.kind == NodeKind.NK_if_) {
    return ends_with_return(node.then) && ends_with_return(node.else_);
  }
  return false;
}

unittest {
  reset_ast_state();
  user_input = cast(char*) "{ return 1; }";
  token = tokenize(user_input);
  Node* blk = stmt();
  assert(is_returned(blk) && ends_with_return(blk));

  user_input = cast(char*) "if (1) return 1; else return 2;";
  token = tokenize(user_input);
  Node* ifn = stmt();
  assert(ends_with_return(ifn));

  user_input = cast(char*) "if (1) return 1;";
  token = tokenize(user_input);
  Node* if1 = stmt();
  assert(!ends_with_return(if1));
}

/**
 * Generates QBE IR for a binary operator node.
 * Returns: the register index holding the result.
 */
int gen_binop(Node* node, const char* binop) {
  int l = gen(node.lhs);
  int r = gen(node.rhs);
  
  char l_type = get_reg_type(l);
  char r_type = get_reg_type(r);
  
  char qbe_type = 'w';
  if (l_type == 'd' || r_type == 'd') qbe_type = 'd';
  else if (l_type == 's' || r_type == 's') qbe_type = 's';
  else if (l_type == 'l' || r_type == 'l') qbe_type = 'l';
  
  if (qbe_type == 'd') {
    if (l_type != 'd') {
      int cast_res = next_reg();
      if (l_type == 'l') {
        printf("  %%t%d =d sltof %%t%d\n", cast_res, l);
      } else {
        printf("  %%t%d =d swtof %%t%d\n", cast_res, l);
      }
      set_reg_type(cast_res, 'd');
      l = cast_res;
    }
    if (r_type != 'd') {
      int cast_res = next_reg();
      if (r_type == 'l') {
        printf("  %%t%d =d sltof %%t%d\n", cast_res, r);
      } else {
        printf("  %%t%d =d swtof %%t%d\n", cast_res, r);
      }
      set_reg_type(cast_res, 'd');
      r = cast_res;
    }
  } else if (qbe_type == 's') {
    if (l_type != 's') {
      int cast_res = next_reg();
      if (l_type == 'l') {
        printf("  %%t%d =s sltof %%t%d\n", cast_res, l);
      } else {
        printf("  %%t%d =s swtof %%t%d\n", cast_res, l);
      }
      set_reg_type(cast_res, 's');
      l = cast_res;
    }
    if (r_type != 's') {
      int cast_res = next_reg();
      if (r_type == 'l') {
        printf("  %%t%d =s sltof %%t%d\n", cast_res, r);
      } else {
        printf("  %%t%d =s swtof %%t%d\n", cast_res, r);
      }
      set_reg_type(cast_res, 's');
      r = cast_res;
    }
  } else if (qbe_type == 'l') {
    Type lt_d; get_expr_type(node.lhs, &lt_d);
    Type rt_d; get_expr_type(node.rhs, &rt_d);
    if (l_type == 'w') {
      int cast_res = next_reg();
      if (is_unsigned_arith_type(&lt_d)) {
        printf("  %%t%d =l extuw %%t%d\n", cast_res, l);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", cast_res, l);
      }
      set_reg_type(cast_res, 'l');
      l = cast_res;
    }
    if (r_type == 'w') {
      int cast_res = next_reg();
      if (is_unsigned_arith_type(&rt_d)) {
        printf("  %%t%d =l extuw %%t%d\n", cast_res, r);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", cast_res, r);
      }
      set_reg_type(cast_res, 'l');
      r = cast_res;
    }
  }
  
  const(char)* actual_op = binop;
  if (qbe_type == 'w' || qbe_type == 'l') {
    Type lt_u; get_expr_type(node.lhs, &lt_u);
    Type rt_u; get_expr_type(node.rhs, &rt_u);
    if (is_unsigned_arith_type(&lt_u) || is_unsigned_arith_type(&rt_u)) {
      if (strcmp(binop, "div") == 0) actual_op = "udiv";
      else if (strcmp(binop, "rem") == 0) actual_op = "urem";
      else if (strcmp(binop, "sar") == 0) actual_op = "shr";
    }
  }
  
  int res = next_reg();
  printf("  %%t%d =%c %s %%t%d, %%t%d\n", res, qbe_type, actual_op, l, r);
  set_reg_type(res, qbe_type);
  return res;
}

/// Returns a QBE register holding the address of a `{len, ptr}` D slice value.
int gen_slice_addr(Node* node) {
  if (node.kind == NodeKind.NK_num && node.val == 0) {
    char at = qbe_address_type();
    int psz = target_pointer_size();
    int s = next_reg();
    printf("  %%t%d =%c alloc%d %d\n", s, at, psz, psz * 2);
    set_reg_type(s, at);
    printf("  store%c 0, %%t%d\n", at, s);
    int sp = next_reg();
    printf("  %%t%d =%c add %%t%d, %d\n", sp, at, s, psz);
    set_reg_type(sp, at);
    printf("  store%c 0, %%t%d\n", at, sp);
    return s;
  }
  if (node.kind == NodeKind.NK_str_literal) {
    return emit_str_literal_slice(node);
  }
  if (node.kind == NodeKind.NK_slice || node.kind == NodeKind.NK_funcall ||
      node.kind == NodeKind.NK_ternary || node.kind == NodeKind.NK_cat) {
    return gen(node);
  }
  return gen_addr(node);
}

/// Emits QBE IR for runtime slice equality (`==` / `!=`) via length check + `memcmp`.
int gen_slice_comparison(Node* lhs, Node* rhs, Type* slice_t, bool is_ne) {
  char at = qbe_address_type();
  int psz = target_pointer_size();
  int id = next_reg();

  // Handle `slice == null` / `slice != null` (null is represented as NK_num with val 0).
  bool lhs_null = (lhs.kind == NodeKind.NK_num && lhs.val == 0);
  bool rhs_null = (rhs.kind == NodeKind.NK_num && rhs.val == 0);
  if (lhs_null || rhs_null) {
    int s_addr = gen_slice_addr(lhs_null ? rhs : lhs);
    int s_len = next_reg();
    printf("  %%t%d =%c load%c %%t%d\n", s_len, at, at, s_addr);
    set_reg_type(s_len, at);
    int res = next_reg();
    const char* cmp_op = is_ne ? "cne" : "ceq";
    printf("  %%t%d =w %s%c %%t%d, 0\n", res, cmp_op, at, s_len);
    set_reg_type(res, 'w');
    return res;
  }

  int res_slot = next_reg();
  printf("  %%t%d =%c alloc4 4\n", res_slot, at);
  set_reg_type(res_slot, at);
  printf("  storew %d, %%t%d\n", is_ne ? 1 : 0, res_slot);

  int l_addr = gen_slice_addr(lhs);
  // Load lhs {len, ptr} into SSA registers before evaluating rhs so a function call
  // in rhs cannot clobber a stack-returned slice slot from lhs.
  int l_len = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", l_len, at, at, l_addr);
  set_reg_type(l_len, at);
  int l_ptr_off = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", l_ptr_off, at, l_addr, psz);
  set_reg_type(l_ptr_off, at);
  int l_ptr = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", l_ptr, at, at, l_ptr_off);
  set_reg_type(l_ptr, at);

  int r_addr = gen_slice_addr(rhs);
  int r_len = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", r_len, at, at, r_addr);
  set_reg_type(r_len, at);
  int r_ptr_off = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", r_ptr_off, at, r_addr, psz);
  set_reg_type(r_ptr_off, at);
  int r_ptr = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", r_ptr, at, at, r_ptr_off);
  set_reg_type(r_ptr, at);

  int len_eq = next_reg();
  printf("  %%t%d =w ceq%c %%t%d, %%t%d\n", len_eq, at, l_len, r_len);
  set_reg_type(len_eq, 'w');
  printf("  jnz %%t%d, @seq_len_ok_%d, @seq_done_%d\n", len_eq, id, id);

  printf("@seq_len_ok_%d\n", id);
  int is_zero = next_reg();
  printf("  %%t%d =w ceq%c %%t%d, 0\n", is_zero, at, l_len);
  set_reg_type(is_zero, 'w');
  printf("  jnz %%t%d, @seq_eq_%d, @seq_cmp_%d\n", is_zero, id, id);

  printf("@seq_cmp_%d\n", id);

  Type elem_t = *slice_t;
  elem_t.is_slice = false;
  int elem_sz = get_type_size(&elem_t);
  if (elem_sz <= 0) elem_sz = 1;
  int byte_len = l_len;
  if (elem_sz > 1) {
    byte_len = next_reg();
    printf("  %%t%d =%c mul %%t%d, %d\n", byte_len, at, l_len, elem_sz);
    set_reg_type(byte_len, at);
  }

  int mc = next_reg();
  printf("  %%t%d =w call $memcmp(%c %%t%d, %c %%t%d, %c %%t%d)\n",
         mc, at, l_ptr, at, r_ptr, at, byte_len);
  set_reg_type(mc, 'w');
  int mc_eq = next_reg();
  printf("  %%t%d =w ceqw %%t%d, 0\n", mc_eq, mc);
  set_reg_type(mc_eq, 'w');
  printf("  jnz %%t%d, @seq_eq_%d, @seq_done_%d\n", mc_eq, id, id);

  printf("@seq_eq_%d\n", id);
  printf("  storew %d, %%t%d\n", is_ne ? 0 : 1, res_slot);

  printf("@seq_done_%d\n", id);
  int res = next_reg();
  printf("  %%t%d =w loadw %%t%d\n", res, res_slot);
  set_reg_type(res, 'w');
  return res;
}

/// Emits QBE IR comparing two `{len, ptr}` D slices already stored at `l_addr` and `r_addr`.
int gen_slice_eq_by_addrs(int l_addr, int r_addr, Type* slice_t) {
  char at = qbe_address_type();
  int psz = target_pointer_size();
  int id = next_reg();

  int res_slot = next_reg();
  printf("  %%t%d =%c alloc4 4\n", res_slot, at);
  set_reg_type(res_slot, at);
  printf("  storew 0, %%t%d\n", res_slot);

  int l_len = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", l_len, at, at, l_addr);
  set_reg_type(l_len, at);
  int r_len = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", r_len, at, at, r_addr);
  set_reg_type(r_len, at);

  int len_eq = next_reg();
  printf("  %%t%d =w ceq%c %%t%d, %%t%d\n", len_eq, at, l_len, r_len);
  set_reg_type(len_eq, 'w');
  printf("  jnz %%t%d, @sfeq_len_ok_%d, @sfeq_done_%d\n", len_eq, id, id);

  printf("@sfeq_len_ok_%d\n", id);
  int is_zero = next_reg();
  printf("  %%t%d =w ceq%c %%t%d, 0\n", is_zero, at, l_len);
  set_reg_type(is_zero, 'w');
  printf("  jnz %%t%d, @sfeq_eq_%d, @sfeq_cmp_%d\n", is_zero, id, id);

  printf("@sfeq_cmp_%d\n", id);
  int l_ptr_off = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", l_ptr_off, at, l_addr, psz);
  set_reg_type(l_ptr_off, at);
  int l_ptr = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", l_ptr, at, at, l_ptr_off);
  set_reg_type(l_ptr, at);

  int r_ptr_off = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", r_ptr_off, at, r_addr, psz);
  set_reg_type(r_ptr_off, at);
  int r_ptr = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", r_ptr, at, at, r_ptr_off);
  set_reg_type(r_ptr, at);

  Type elem_t = *slice_t;
  elem_t.is_slice = false;
  int elem_sz = get_type_size(&elem_t);
  if (elem_sz <= 0) elem_sz = 1;
  int byte_len = l_len;
  if (elem_sz > 1) {
    byte_len = next_reg();
    printf("  %%t%d =%c mul %%t%d, %d\n", byte_len, at, l_len, elem_sz);
    set_reg_type(byte_len, at);
  }

  int mc = next_reg();
  printf("  %%t%d =w call $memcmp(%c %%t%d, %c %%t%d, %c %%t%d)\n",
         mc, at, l_ptr, at, r_ptr, at, byte_len);
  set_reg_type(mc, 'w');
  int mc_eq = next_reg();
  printf("  %%t%d =w ceqw %%t%d, 0\n", mc_eq, mc);
  set_reg_type(mc_eq, 'w');
  printf("  jnz %%t%d, @sfeq_eq_%d, @sfeq_done_%d\n", mc_eq, id, id);

  printf("@sfeq_eq_%d\n", id);
  printf("  storew 1, %%t%d\n", res_slot);

  printf("@sfeq_done_%d\n", id);
  int res = next_reg();
  printf("  %%t%d =w loadw %%t%d\n", res, res_slot);
  set_reg_type(res, 'w');
  return res;
}

/// Emits QBE IR comparing two values of type `ft` at addresses `lf_addr` and `rf_addr`.
int gen_field_eq_by_addrs(int lf_addr, int rf_addr, Type* ft) {
  char at = qbe_address_type();
  int psz = target_pointer_size();

  if (ft.array_dims > 0) {
    Type elem_t = *ft;
    elem_t.array_dims = ft.array_dims - 1;
    for (int d = 0; d < elem_t.array_dims; d++) elem_t.array_sizes[d] = ft.array_sizes[d + 1];
    int count = ft.array_sizes[0];
    int elem_sz = get_type_size(&elem_t);
    int id = next_reg();

    int res_slot = next_reg();
    printf("  %%t%d =%c alloc4 4\n", res_slot, at);
    set_reg_type(res_slot, at);
    printf("  storew 0, %%t%d\n", res_slot);

    int idx_slot = next_reg();
    printf("  %%t%d =%c alloc4 4\n", idx_slot, at);
    set_reg_type(idx_slot, at);
    printf("  storew 0, %%t%d\n", idx_slot);

    printf("@aeq_cond_%d\n", id);
    int idx = next_reg();
    printf("  %%t%d =w loadw %%t%d\n", idx, idx_slot);
    set_reg_type(idx, 'w');
    int in_bounds = next_reg();
    printf("  %%t%d =w csltw %%t%d, %d\n", in_bounds, idx, count);
    set_reg_type(in_bounds, 'w');
    printf("  jnz %%t%d, @aeq_body_%d, @aeq_eq_%d\n", in_bounds, id, id);

    printf("@aeq_body_%d\n", id);
    int off_w = next_reg();
    printf("  %%t%d =w mul %%t%d, %d\n", off_w, idx, elem_sz);
    set_reg_type(off_w, 'w');
    int off = off_w;
    if (at == 'l') {
      off = next_reg();
      printf("  %%t%d =l extsw %%t%d\n", off, off_w);
      set_reg_type(off, 'l');
    }
    int le_addr = next_reg();
    printf("  %%t%d =%c add %%t%d, %%t%d\n", le_addr, at, lf_addr, off);
    set_reg_type(le_addr, at);
    int re_addr = next_reg();
    printf("  %%t%d =%c add %%t%d, %%t%d\n", re_addr, at, rf_addr, off);
    set_reg_type(re_addr, at);

    int elem_eq = gen_field_eq_by_addrs(le_addr, re_addr, &elem_t);
    printf("  jnz %%t%d, @aeq_step_%d, @aeq_done_%d\n", elem_eq, id, id);

    printf("@aeq_step_%d\n", id);
    int next_idx = next_reg();
    printf("  %%t%d =w add %%t%d, 1\n", next_idx, idx);
    set_reg_type(next_idx, 'w');
    printf("  storew %%t%d, %%t%d\n", next_idx, idx_slot);
    printf("  jmp @aeq_cond_%d\n", id);

    printf("@aeq_eq_%d\n", id);
    printf("  storew 1, %%t%d\n", res_slot);

    printf("@aeq_done_%d\n", id);
    int res = next_reg();
    printf("  %%t%d =w loadw %%t%d\n", res, res_slot);
    set_reg_type(res, 'w');
    return res;
  }

  if (ft.is_slice) {
    return gen_slice_eq_by_addrs(lf_addr, rf_addr, ft);
  }

  if (is_delegate_type(ft)) {
    int l_ctx = next_reg();
    printf("  %%t%d =%c load%c %%t%d\n", l_ctx, at, at, lf_addr);
    set_reg_type(l_ctx, at);
    int r_ctx = next_reg();
    printf("  %%t%d =%c load%c %%t%d\n", r_ctx, at, at, rf_addr);
    set_reg_type(r_ctx, at);
    int ctx_eq = next_reg();
    printf("  %%t%d =w ceq%c %%t%d, %%t%d\n", ctx_eq, at, l_ctx, r_ctx);
    set_reg_type(ctx_eq, 'w');

    int l_fn_off = next_reg();
    printf("  %%t%d =%c add %%t%d, %d\n", l_fn_off, at, lf_addr, psz);
    set_reg_type(l_fn_off, at);
    int r_fn_off = next_reg();
    printf("  %%t%d =%c add %%t%d, %d\n", r_fn_off, at, rf_addr, psz);
    set_reg_type(r_fn_off, at);
    int l_fn = next_reg();
    printf("  %%t%d =%c load%c %%t%d\n", l_fn, at, at, l_fn_off);
    set_reg_type(l_fn, at);
    int r_fn = next_reg();
    printf("  %%t%d =%c load%c %%t%d\n", r_fn, at, at, r_fn_off);
    set_reg_type(r_fn, at);
    int fn_eq = next_reg();
    printf("  %%t%d =w ceq%c %%t%d, %%t%d\n", fn_eq, at, l_fn, r_fn);
    set_reg_type(fn_eq, 'w');

    int both = next_reg();
    printf("  %%t%d =w and %%t%d, %%t%d\n", both, ctx_eq, fn_eq);
    set_reg_type(both, 'w');
    return both;
  }

  if (ft.ptr_depth == 0 && ft.name != null) {
    StructType* nested = find_struct(ft.name);
    if (nested) {
      return gen_struct_eq_by_addrs(lf_addr, rf_addr, nested);
    }
  }

  int lv = emit_load(lf_addr, ft);
  int rv = emit_load(rf_addr, ft);
  char qt = get_reg_type(lv);
  int res = next_reg();
  printf("  %%t%d =w ceq%c %%t%d, %%t%d\n", res, qt, lv, rv);
  set_reg_type(res, 'w');
  return res;
}

/// Finds a registered `opEquals` member function for struct `name`, or returns `null`.
FunctionSymbol* find_struct_op_equals(const(char)* name) {
  char[256] op_key;
  snprintf(&op_key[0], 256, "_D_struct_%s_opEquals", name);
  for (int i = 0; i < registered_functions_count; i++) {
    if (strcmp(registered_functions[i].unmangled_name, &op_key[0]) == 0) {
      return &registered_functions[i];
    }
  }
  return null;
}

/// Emits QBE IR comparing two structs/unions at `l_addr` and `r_addr` (`opEquals` -> `union` `memcmp` -> memberwise).
int gen_struct_eq_by_addrs(int l_addr, int r_addr, StructType* st) {
  char at = qbe_address_type();

  FunctionSymbol* eq_fn = find_struct_op_equals(st.name);
  if (eq_fn != null) {
    int op_res = next_reg();
    printf("  %%t%d =w call $%s(%c %%t%d, %c %%t%d)\n",
           op_res, eq_fn.name, at, l_addr, at, r_addr);
    set_reg_type(op_res, 'w');
    return op_res;
  }

  if (st.is_union) {
    int mc = next_reg();
    printf("  %%t%d =w call $memcmp(%c %%t%d, %c %%t%d, %c %d)\n",
           mc, at, l_addr, at, r_addr, at, st.size);
    set_reg_type(mc, 'w');
    int eq = next_reg();
    printf("  %%t%d =w ceqw %%t%d, 0\n", eq, mc);
    set_reg_type(eq, 'w');
    return eq;
  }

  if (st.members_count == 0) {
    int one = next_reg();
    printf("  %%t%d =w copy 1\n", one);
    set_reg_type(one, 'w');
    return one;
  }

  int id = next_reg();
  int res_slot = next_reg();
  printf("  %%t%d =%c alloc4 4\n", res_slot, at);
  set_reg_type(res_slot, at);
  printf("  storew 0, %%t%d\n", res_slot);

  for (int j = 0; j < st.members_count; j++) {
    Member* m = &st.members[j];
    int lf_addr = l_addr;
    int rf_addr = r_addr;
    if (m.offset != 0) {
      lf_addr = next_reg();
      printf("  %%t%d =%c add %%t%d, %d\n", lf_addr, at, l_addr, m.offset);
      set_reg_type(lf_addr, at);
      rf_addr = next_reg();
      printf("  %%t%d =%c add %%t%d, %d\n", rf_addr, at, r_addr, m.offset);
      set_reg_type(rf_addr, at);
    }
    int feq = gen_field_eq_by_addrs(lf_addr, rf_addr, &m.type);
    printf("  jnz %%t%d, @streq_next_%d_%d, @streq_done_%d\n", feq, id, j, id);
    printf("@streq_next_%d_%d\n", id, j);
  }
  printf("  storew 1, %%t%d\n", res_slot);

  printf("@streq_done_%d\n", id);
  int res = next_reg();
  printf("  %%t%d =w loadw %%t%d\n", res, res_slot);
  set_reg_type(res, 'w');
  return res;
}

/// Evaluates a struct operand to an address, spilling rvalue returns to a caller-stack temp so RHS evaluation cannot clobber it.
int gen_struct_addr_safe(Node* node, StructType* st) {
  if (node.kind == NodeKind.NK_funcall || node.kind == NodeKind.NK_ternary) {
    char at = qbe_address_type();
    int tmp = next_reg();
    int sz = st.size > 0 ? st.size : 4;
    printf("  %%t%d =%c alloc8 %d\n", tmp, at, sz);
    set_reg_type(tmp, at);
    int src = gen(node);
    copy_struct_members(st.name, tmp, src);
    return tmp;
  }
  return gen_addr(node);
}

/// Emits QBE IR for default memberwise struct/union `==` / `!=`.
int gen_struct_comparison(Node* lhs, Node* rhs, StructType* st, bool is_ne) {
  int l_addr = gen_struct_addr_safe(lhs, st);
  int r_addr = gen_struct_addr_safe(rhs, st);
  int eq = gen_struct_eq_by_addrs(l_addr, r_addr, st);
  if (is_ne) {
    int neq = next_reg();
    printf("  %%t%d =w ceqw %%t%d, 0\n", neq, eq);
    set_reg_type(neq, 'w');
    return neq;
  }
  return eq;
}

/// Emits QBE IR for comparison operators (`<`, `<=`, `==`, `!=`) across signed, unsigned, and float types.
int gen_comparison(Node* node, const char* op) {
  Type lt_cmp; get_expr_type(node.lhs, &lt_cmp);
  Type rt_cmp; get_expr_type(node.rhs, &rt_cmp);
  bool lhs_ok = lt_cmp.is_slice || node.lhs.kind == NodeKind.NK_str_literal ||
                (node.lhs.kind == NodeKind.NK_num && node.lhs.val == 0);
  bool rhs_ok = rt_cmp.is_slice || node.rhs.kind == NodeKind.NK_str_literal ||
                (node.rhs.kind == NodeKind.NK_num && node.rhs.val == 0);
  if ((lt_cmp.is_slice || rt_cmp.is_slice) && lhs_ok && rhs_ok &&
      (strcmp(op, "eq") == 0 || strcmp(op, "ne") == 0)) {
    Type* st = lt_cmp.is_slice ? &lt_cmp : &rt_cmp;
    return gen_slice_comparison(node.lhs, node.rhs, st, strcmp(op, "ne") == 0);
  }
  if ((strcmp(op, "eq") == 0 || strcmp(op, "ne") == 0) &&
      lt_cmp.ptr_depth == 0 && lt_cmp.array_dims == 0 && !lt_cmp.is_slice &&
      rt_cmp.ptr_depth == 0 && rt_cmp.array_dims == 0 && !rt_cmp.is_slice &&
      lt_cmp.name != null && rt_cmp.name != null && strcmp(lt_cmp.name, rt_cmp.name) == 0) {
    StructType* st_cmp = find_struct(lt_cmp.name);
    if (st_cmp) {
      return gen_struct_comparison(node.lhs, node.rhs, st_cmp, strcmp(op, "ne") == 0);
    }
  }

  int l = gen(node.lhs);
  int r = gen(node.rhs);
  int res = next_reg();
  
  char l_type = get_reg_type(l);
  char r_type = get_reg_type(r);
  
  char comp_type = 'w';
  if (l_type == 'd' || r_type == 'd') comp_type = 'd';
  else if (l_type == 's' || r_type == 's') comp_type = 's';
  else if (l_type == 'l' || r_type == 'l') comp_type = 'l';
  
  bool is_unsigned_cmp = is_unsigned_arith_type(&lt_cmp) || is_unsigned_arith_type(&rt_cmp);

  if (comp_type == 'l') {
    if (l_type == 'w') {
      int ext_res = next_reg();
      if (is_unsigned_arith_type(&lt_cmp)) {
        printf("  %%t%d =l extuw %%t%d\n", ext_res, l);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", ext_res, l);
      }
      set_reg_type(ext_res, 'l');
      l = ext_res;
    }
    if (r_type == 'w') {
      int ext_res = next_reg();
      if (is_unsigned_arith_type(&rt_cmp)) {
        printf("  %%t%d =l extuw %%t%d\n", ext_res, r);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", ext_res, r);
      }
      set_reg_type(ext_res, 'l');
      r = ext_res;
    }
  } else if (comp_type == 'd') {
    if (l_type == 's') {
      int ext_res = next_reg();
      printf("  %%t%d =d exts %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 'd');
      l = ext_res;
    } else if (l_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =d swtof %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 'd');
      l = ext_res;
    } else if (l_type == 'l') {
      int ext_res = next_reg();
      printf("  %%t%d =d sltof %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 'd');
      l = ext_res;
    }
    if (r_type == 's') {
      int ext_res = next_reg();
      printf("  %%t%d =d exts %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 'd');
      r = ext_res;
    } else if (r_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =d swtof %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 'd');
      r = ext_res;
    } else if (r_type == 'l') {
      int ext_res = next_reg();
      printf("  %%t%d =d sltof %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 'd');
      r = ext_res;
    }
  } else if (comp_type == 's') {
    if (l_type == 'd') {
      int ext_res = next_reg();
      printf("  %%t%d =s truncd %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 's');
      l = ext_res;
    } else if (l_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =s swtof %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 's');
      l = ext_res;
    } else if (l_type == 'l') {
      int ext_res = next_reg();
      printf("  %%t%d =s sltof %%t%d\n", ext_res, l);
      set_reg_type(ext_res, 's');
      l = ext_res;
    }
    if (r_type == 'd') {
      int ext_res = next_reg();
      printf("  %%t%d =s truncd %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 's');
      r = ext_res;
    } else if (r_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =s swtof %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 's');
      r = ext_res;
    } else if (r_type == 'l') {
      int ext_res = next_reg();
      printf("  %%t%d =s sltof %%t%d\n", ext_res, r);
      set_reg_type(ext_res, 's');
      r = ext_res;
    }
  }
  
  if (comp_type == 's' || comp_type == 'd') {
    printf("  %%t%d =w c%s%c %%t%d, %%t%d\n", res, op, comp_type, l, r);
  } else if (comp_type == 'l') {
    if (strcmp(op, "eq") == 0 || strcmp(op, "ne") == 0) {
      printf("  %%t%d =w c%sl %%t%d, %%t%d\n", res, op, l, r);
    } else if (is_unsigned_cmp) {
      printf("  %%t%d =w cu%sl %%t%d, %%t%d\n", res, op, l, r);
    } else {
      printf("  %%t%d =w cs%sl %%t%d, %%t%d\n", res, op, l, r);
    }
  } else {
    if (strcmp(op, "eq") == 0 || strcmp(op, "ne") == 0) {
      printf("  %%t%d =w c%sw %%t%d, %%t%d\n", res, op, l, r);
    } else if (is_unsigned_cmp) {
      printf("  %%t%d =w cu%sw %%t%d, %%t%d\n", res, op, l, r);
    } else {
      printf("  %%t%d =w cs%sw %%t%d, %%t%d\n", res, op, l, r);
    }
  }
  set_reg_type(res, 'w');
  return res;
}


/// Computes the address of an implicit `this.member` inside a struct method, or returns -1.
int gen_addr_this_member(const(Token)* ident) {
  Type this_type;
  if (!get_local_type_silent("this", &this_type)) return -1;
  StructType* st = find_struct(this_type.name);
  if (!st) return -1;
  Member* m = find_member_by_token(st, ident);
  if (!m) return -1;
  int this_reg = next_reg();
  printf("  %%t%d =l loadl %%this_addr\n", this_reg);
  set_reg_type(this_reg, 'l');
  if (m.offset == 0) return this_reg;
  int res = next_reg();
  printf("  %%t%d =l add %%t%d, %d\n", res, this_reg, m.offset);
  set_reg_type(res, 'l');
  return res;
}

/// Computes the address register of a local, static local, global, `ref`, or function symbol.
int gen_addr_lvar(Node* node) {
  char address_type = qbe_address_type();
  if (!has_local(node.ident) && !is_global(node.ident)) {
    int this_mem = gen_addr_this_member(node.ident);
    if (this_mem >= 0) return this_mem;
  }
  int res = next_reg();
  if (!is_local(node.ident) && !is_global(node.ident)) {
    FunctionSymbol* fs = find_function_by_token(node.ident);
    if (fs) {
      printf("  %%t%d =%c copy $%s\n", res, address_type, fs.name);
      set_reg_type(res, address_type);
      return res;
    }
  }
  if (!is_local(node.ident) && is_global(node.ident)) {
    printf("  %%t%d =%c copy $%.*s\n", res, address_type, node.ident.len, node.ident.str);
    set_reg_type(res, address_type);
    return res;
  }
  const(char)* slabel = get_local_static_label(node.ident);
  if (slabel != null) {
    printf("  %%t%d =%c copy $%s\n", res, address_type, slabel);
    set_reg_type(res, address_type);
    return res;
  }
  Type t;
  get_local_type(node.ident, &t);
  if (t.is_ref) {
    if (target_layout == TargetLayout.Wasm32) {
      printf("  %%t%d =w loadw %%%.*s_addr\n", res, node.ident.len, node.ident.str);
    } else {
      printf("  %%t%d =l loadl %%%.*s_addr\n", res, node.ident.len, node.ident.str);
    }
  } else {
    printf("  %%t%d =%c copy %%%.*s_addr\n", res, address_type, node.ident.len, node.ident.str);
  }
  set_reg_type(res, address_type);
  return res;
}

/// Computes the element address register for an `arr[i]` / `slice[i]` / `ptr[i]` expression.
int gen_addr_index(Node* node) {
  Type lt;
  get_expr_type(node.lhs, &lt);
  int l;
  Type tmp_type;
  tmp_type.name = lt.name;
  tmp_type.is_slice = false;
  tmp_type.fn_type_id = lt.fn_type_id;
  if (lt.is_slice) {
    int slice_addr = gen_addr(node.lhs);
    int ptr_addr = next_reg();
    printf("  %%t%d =l add %%t%d, 8\n", ptr_addr, slice_addr);
    set_reg_type(ptr_addr, 'l');
    l = next_reg();
    printf("  %%t%d =l loadl %%t%d\n", l, ptr_addr);
    set_reg_type(l, 'l');
    tmp_type.ptr_depth = lt.ptr_depth;
    tmp_type.array_dims = lt.array_dims;
  } else if (lt.array_dims > 0) {
    l = gen_addr(node.lhs);
    tmp_type.ptr_depth = lt.ptr_depth;
    tmp_type.array_dims = lt.array_dims - 1;
    for (int i = 0; i < tmp_type.array_dims; i++) {
      tmp_type.array_sizes[i] = lt.array_sizes[i + 1];
    }
  } else {
    l = gen(node.lhs);
    tmp_type.ptr_depth = lt.ptr_depth - 1;
    tmp_type.array_dims = 0;
  }
  int r = gen(node.rhs);
  int scale = get_type_size(&tmp_type);
  int offset_reg = r;
  if (scale > 1) {
    int mul_res = next_reg();
    printf("  %%t%d =w mul %%t%d, %d\n", mul_res, r, scale);
    offset_reg = mul_res;
  }
  int add_res = next_reg();
  if (target_layout == TargetLayout.Wasm32) {
    printf("  %%t%d =w add %%t%d, %%t%d\n", add_res, l, offset_reg);
    set_reg_type(add_res, 'w');
  } else {
    int ext_res = next_reg();
    printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
    printf("  %%t%d =l add %%t%d, %%t%d\n", add_res, l, ext_res);
    set_reg_type(add_res, 'l');
  }
  return add_res;
}

/// Computes the address register of a struct/union member or slice `.length`/`.ptr` field.
int gen_addr_dot(Node* node) {
  if (node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
    error("sizeof property has no address");
  }
  Type lt;
  get_expr_type(node.lhs, &lt);
  if (lt.is_slice) {
    int struct_addr = gen_slice_addr(node.lhs);
    if (node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) return struct_addr;
    if (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0) {
      int res = next_reg();
      printf("  %%t%d =%c add %%t%d, %d\n", res, qbe_address_type(), struct_addr, target_pointer_size());
      set_reg_type(res, qbe_address_type());
      return res;
    }
  }
  StructType* st = null;
  if (lt.name != null && !lt.is_slice) st = find_struct(lt.name);
  Member* m = null;
  if (st) m = find_member(st, node.ident);
  if (!m) {
    bool is_mem = false;
    FunctionSymbol* ufcs_fs = find_dot_ufcs(node, false, &is_mem);
    if (ufcs_fs && ufcs_fs.return_type.is_ref) {
      Node* call_node = new_node(NodeKind.NK_funcall);
      call_node.lhs = node;
      return gen_funcall_impl(call_node, false);
    }
    char[100] buf;
    if (!st) {
      const(char)* name = lt.name;
      if (!name) name = "null";
      snprintf(&buf[0], 100, "struct type expected for member access, got '%s'", name);
    } else {
      snprintf(&buf[0], 100, "member '%.*s' not found in struct '%s'",
               node.ident.len, node.ident.str, st.name);
    }
    error(&buf[0]);
  }
  int struct_addr = (lt.ptr_depth > 0 || node.lhs.kind == NodeKind.NK_funcall || node.lhs.kind == NodeKind.NK_ternary)
      ? gen(node.lhs) : gen_addr(node.lhs);
  if (m.offset == 0) return struct_addr;
  int res = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", res, qbe_address_type(), struct_addr, m.offset);
  set_reg_type(res, qbe_address_type());
  return res;
}

/**
 * Generates QBE IR to calculate the address of an lvalue expression.
 * Returns: the register index holding the calculated address.
 */
int gen_addr(Node* node) {
  if (node.kind == NodeKind.NK_lvar) return gen_addr_lvar(node);
  if (node.kind == NodeKind.NK_deref) return gen(node.lhs);
  if (node.kind == NodeKind.NK_index) return gen_addr_index(node);
  if (node.kind == NodeKind.NK_dot) return gen_addr_dot(node);
  if (node.kind == NodeKind.NK_slice) {
    return gen(node);
  }
  if (node.kind == NodeKind.NK_funcall) {
    bool is_mem = false;
    FunctionSymbol* fs = resolve_funcall_symbol(node, false, &is_mem);
    if (fs && fs.return_type.is_ref) return gen_funcall_impl(node, false);
  }
  error("lvalue expected");
  return 0;
}

/**
 * Emits QBE IR to load a value of type `t` from the address in `addr_reg`.
 * Returns: the register index holding the loaded value.
 */
int emit_load(int addr_reg, Type* t) {
  int size = get_type_size(t);
  int ret = next_reg();
  if (t.ptr_depth > 0 || t.fn_type_id > 0) {
    if (target_layout == TargetLayout.Wasm32) {
      printf("  %%t%d =w loadw %%t%d\n", ret, addr_reg);
      set_reg_type(ret, 'w');
    } else {
      printf("  %%t%d =l loadl %%t%d\n", ret, addr_reg);
      set_reg_type(ret, 'l');
    }
  } else if (strcmp(t.name, "float") == 0) {
    printf("  %%t%d =s loads %%t%d\n", ret, addr_reg);
    set_reg_type(ret, 's');
  } else if (strcmp(t.name, "double") == 0) {
    printf("  %%t%d =d loadd %%t%d\n", ret, addr_reg);
    set_reg_type(ret, 'd');
  } else if (is_64bit_int_type(t)) {
    printf("  %%t%d =l loadl %%t%d\n", ret, addr_reg);
    set_reg_type(ret, 'l');
  } else if (size == 1) {
    if (strcmp(t.name, "byte") == 0) {
      printf("  %%t%d =w loadsb %%t%d\n", ret, addr_reg);
    } else {
      printf("  %%t%d =w loadub %%t%d\n", ret, addr_reg);
    }
    set_reg_type(ret, 'w');
  } else if (size == 2) {
    if (strcmp(t.name, "short") == 0) {
      printf("  %%t%d =w loadsh %%t%d\n", ret, addr_reg);
    } else {
      printf("  %%t%d =w loaduh %%t%d\n", ret, addr_reg);
    }
    set_reg_type(ret, 'w');
  } else if (size == 4) {
    printf("  %%t%d =w loadw %%t%d\n", ret, addr_reg);
    set_reg_type(ret, 'w');
  } else {
    char[100] buf;
    const(char)* tname = t.name;
    if (!tname) tname = "null";
    snprintf(&buf[0], 100, "cannot load struct value directly: '%s' ptr_depth=%d", tname, t.ptr_depth);
    error(&buf[0]);
  }
  return ret;
}

/**
 * Emits QBE IR to store a value from `val_reg` to the address in `addr_reg`.
 */
void emit_store(int val_reg, int addr_reg, Type* t) {
  int size = get_type_size(t);
  if (t.ptr_depth > 0 || t.fn_type_id > 0) {
    if (target_layout == TargetLayout.Wasm32) {
      printf("  storew %%t%d, %%t%d\n", val_reg, addr_reg);
      return;
    }
    char val_type = get_reg_type(val_reg);
    if (val_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =l extsw %%t%d\n", ext_res, val_reg);
      set_reg_type(ext_res, 'l');
      val_reg = ext_res;
    }
    printf("  storel %%t%d, %%t%d\n", val_reg, addr_reg);
  } else if (strcmp(t.name, "float") == 0) {
    printf("  stores %%t%d, %%t%d\n", val_reg, addr_reg);
  } else if (strcmp(t.name, "double") == 0) {
    printf("  stored %%t%d, %%t%d\n", val_reg, addr_reg);
  } else if (is_64bit_int_type(t)) {
    char val_type = get_reg_type(val_reg);
    if (val_type == 'w') {
      int ext_res = next_reg();
      printf("  %%t%d =l extsw %%t%d\n", ext_res, val_reg);
      set_reg_type(ext_res, 'l');
      val_reg = ext_res;
    }
    printf("  storel %%t%d, %%t%d\n", val_reg, addr_reg);
  } else if (size == 1 || size == 2 || size == 4) {
    char val_type = get_reg_type(val_reg);
    if (val_type == 'l') {
      int trunc_res = next_reg();
      printf("  %%t%d =w copy %%t%d\n", trunc_res, val_reg);
      set_reg_type(trunc_res, 'w');
      val_reg = trunc_res;
    }
    if (size == 1) {
      printf("  storeb %%t%d, %%t%d\n", val_reg, addr_reg);
    } else if (size == 2) {
      printf("  storeh %%t%d, %%t%d\n", val_reg, addr_reg);
    } else {
      printf("  storew %%t%d, %%t%d\n", val_reg, addr_reg);
    }
  } else {
    error("cannot store struct value directly");
  }
}

/**
 * Generates QBE IR to copy struct members recursively (for struct assignment).
 */
void copy_struct_members(const(char)* struct_name, int lhs_addr_reg, int rhs_addr_reg) {
  StructType* st = find_struct(struct_name);
  if (st.is_union) {
    char addr_t = qbe_address_type();
    int off = 0;
    while (off < st.size) {
      int dst = lhs_addr_reg;
      int src = rhs_addr_reg;
      if (off > 0) {
        dst = next_reg();
        printf("  %%t%d =%c add %%t%d, %d\n", dst, addr_t, lhs_addr_reg, off);
        set_reg_type(dst, addr_t);
        src = next_reg();
        printf("  %%t%d =%c add %%t%d, %d\n", src, addr_t, rhs_addr_reg, off);
        set_reg_type(src, addr_t);
      }
      int rem = st.size - off;
      if (rem >= 8) {
        int v = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", v, src);
        set_reg_type(v, 'l');
        printf("  storel %%t%d, %%t%d\n", v, dst);
        off = off + 8;
      } else if (rem >= 4) {
        int v = next_reg();
        printf("  %%t%d =w loadw %%t%d\n", v, src);
        set_reg_type(v, 'w');
        printf("  storew %%t%d, %%t%d\n", v, dst);
        off = off + 4;
      } else {
        int v = next_reg();
        printf("  %%t%d =w loadub %%t%d\n", v, src);
        set_reg_type(v, 'w');
        printf("  storeb %%t%d, %%t%d\n", v, dst);
        off = off + 1;
      }
    }
    return;
  }
  for (int i = 0; i < st.members_count; i++) {
    Member* m = &st.members[i];
    
    int mem_lhs_addr = next_reg();
    printf("  %%t%d =l add %%t%d, %d\n", mem_lhs_addr, lhs_addr_reg, m.offset);
    set_reg_type(mem_lhs_addr, 'l');
    
    int mem_rhs_addr = next_reg();
    printf("  %%t%d =l add %%t%d, %d\n", mem_rhs_addr, rhs_addr_reg, m.offset);
    set_reg_type(mem_rhs_addr, 'l');
    
    int array_len = 1;
    if (m.type.array_dims > 0) {
      for (int j = 0; j < m.type.array_dims; j++) {
        array_len = array_len * m.type.array_sizes[j];
      }
    }
    Type elem_type = m.type;
    elem_type.array_dims = 0;
    int elem_size = get_type_size(&elem_type);
    
    for (int j = 0; j < array_len; j++) {
      int elem_lhs_addr = mem_lhs_addr;
      int elem_rhs_addr = mem_rhs_addr;
      if (m.type.array_dims > 0 && j > 0) {
        elem_lhs_addr = next_reg();
        printf("  %%t%d =l add %%t%d, %d\n", elem_lhs_addr, mem_lhs_addr, j * elem_size);
        set_reg_type(elem_lhs_addr, 'l');
        
        elem_rhs_addr = next_reg();
        printf("  %%t%d =l add %%t%d, %d\n", elem_rhs_addr, mem_rhs_addr, j * elem_size);
        set_reg_type(elem_rhs_addr, 'l');
      }
      
      if (elem_type.is_slice || is_delegate_type(&elem_type)) {
        emit_copy_two_words(elem_lhs_addr, elem_rhs_addr);
      } else if (elem_type.ptr_depth == 0 && find_struct(elem_type.name)) {
        copy_struct_members(elem_type.name, elem_lhs_addr, elem_rhs_addr);
      } else {
        int val = emit_load(elem_rhs_addr, &elem_type);
        emit_store(val, elem_lhs_addr, &elem_type);
      }
    }
  }
}

/// Emits QBE IR for prefix/postfix `++` and `--` on scalars and pointers.
int gen_inc_dec(Node* node, bool is_inc, bool is_prefix) {
  int addr = gen_addr(node.lhs);
  Type t;
  get_expr_type(node.lhs, &t);
  int val = emit_load(addr, &t);
  
  int scale = 1;
  if (t.ptr_depth > 0) {
    Type tmp_type;
    tmp_type.name = t.name;
    tmp_type.ptr_depth = t.ptr_depth - 1;
    tmp_type.array_dims = 0;
    tmp_type.is_slice = false;
    tmp_type.is_ref = false;
    tmp_type.fn_type_id = t.fn_type_id;
    scale = get_type_size(&tmp_type);
  }
  
  char qbe_type = get_reg_type(val);
  if (qbe_type != 'w' && qbe_type != 'l') qbe_type = 'w';
  
  int new_val = next_reg();
  if (is_inc) {
    printf("  %%t%d =%c add %%t%d, %d\n", new_val, qbe_type, val, scale);
  } else {
    printf("  %%t%d =%c sub %%t%d, %d\n", new_val, qbe_type, val, scale);
  }
  set_reg_type(new_val, qbe_type);
  
  emit_store(new_val, addr, &t);
  
  if (is_prefix) {
    return new_val;
  } else {
    return val;
  }
}


/// Deferred lambda descriptor flushed as a top-level QBE function after its enclosing function.
struct DeferredLambda {
  int id;
  Node* lam;
  Type ret_type;
  const(char)*[16] cap_names;
  Type[16] cap_types;
  int cap_count;
}

DeferredLambda[MAX_TEMPLATES] deferred_lambdas;
int deferred_lambdas_count = 0;
int lambda_counter = 0;

/// Returns true if `ident` is declared as a parameter of `lam`.
bool is_lambda_param(Node* lam, const(Token)* ident) {
  for (int i = 0; i < lam.val; i++) {
    if (lam.params[i] && lam.params[i].len == ident.len &&
        strncmp(lam.params[i].str, ident.str, ident.len) == 0) {
      return true;
    }
  }
  return false;
}

/// Returns true if `ident` is declared as a local variable inside `n`.
bool is_declared_in_subtree(Node* n, const(Token)* ident) {
  if (!n) return false;
  if (n.kind == NodeKind.NK_var_decl && n.ident && n.ident.len == ident.len &&
      strncmp(n.ident.str, ident.str, ident.len) == 0) {
    return true;
  }
  if (n.kind == NodeKind.NK_block) {
    for (NodeList* st = &n.statements; st && st.value; st = st.next) {
      if (is_declared_in_subtree(st.value, ident)) return true;
    }
  }
  if (is_declared_in_subtree(n.lhs, ident)) return true;
  if (is_declared_in_subtree(n.rhs, ident)) return true;
  if (is_declared_in_subtree(n.then, ident)) return true;
  if (is_declared_in_subtree(n.else_, ident)) return true;
  if (is_declared_in_subtree(n.begin, ident)) return true;
  return false;
}

/// Walks a lambda body to collect free outer local variables that must be captured by reference.
void collect_lambda_captures(Node* n, Node* lam, DeferredLambda* dl) {
  if (!n) return;
  if (n.kind == NodeKind.NK_lvar && n.ident) {
    if (!is_lambda_param(lam, n.ident) && !is_declared_in_subtree(lam.then, n.ident) && has_local(n.ident)) {
      bool already = false;
      for (int i = 0; i < dl.cap_count; i++) {
        if (strlen(dl.cap_names[i]) == n.ident.len && strncmp(dl.cap_names[i], n.ident.str, n.ident.len) == 0) {
          already = true;
          break;
        }
      }
      if (!already && dl.cap_count < 16) {
        char* cname = cast(char*) calloc(1, n.ident.len + 1);
        memcpy(cname, n.ident.str, n.ident.len);
        dl.cap_names[dl.cap_count] = cname;
        get_local_type(n.ident, &dl.cap_types[dl.cap_count]);
        dl.cap_count++;
      }
    }
    return;
  }
  if (n.kind == NodeKind.NK_block) {
    for (NodeList* st = &n.statements; st && st.value; st = st.next) {
      collect_lambda_captures(st.value, lam, dl);
    }
  }
  if (n.kind == NodeKind.NK_funcall) {
    for (NodeList* a = &n.args; a && a.value; a = a.next) {
      collect_lambda_captures(a.value, lam, dl);
    }
  }
  collect_lambda_captures(n.lhs, lam, dl);
  collect_lambda_captures(n.rhs, lam, dl);
  collect_lambda_captures(n.cond, lam, dl);
  collect_lambda_captures(n.then, lam, dl);
  collect_lambda_captures(n.else_, lam, dl);
  collect_lambda_captures(n.begin, lam, dl);
  collect_lambda_captures(n.advance, lam, dl);
}

/// Copies a 2-word aggregate (`{ ptr, funcptr }` delegate or slice) in a target-aware way.
void emit_copy_two_words(int dst_addr, int src_addr) {
  char at = qbe_address_type();
  int psz = target_pointer_size();
  int w0 = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", w0, at, at, src_addr);
  set_reg_type(w0, at);
  printf("  store%c %%t%d, %%t%d\n", at, w0, dst_addr);

  int src1 = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", src1, at, src_addr, psz);
  set_reg_type(src1, at);
  int w1 = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", w1, at, at, src1);
  set_reg_type(w1, at);
  int dst1 = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", dst1, at, dst_addr, psz);
  set_reg_type(dst1, at);
  printf("  store%c %%t%d, %%t%d\n", at, w1, dst1);
}

/// Initializes a 2-word delegate slot at `slot_addr` from a lambda, `&obj.method`, or delegate expr.
void emit_delegate_into_slot(int slot_addr, Node* expr_node) {
  char at = qbe_address_type();
  int psz = target_pointer_size();
  if (expr_node.kind == NodeKind.NK_lambda) {
    assert(deferred_lambdas_count < MAX_TEMPLATES, "deferred_lambdas overflow");
    DeferredLambda* dl = &deferred_lambdas[deferred_lambdas_count++];
    dl.id = ++lambda_counter;
    dl.lam = expr_node;
    dl.cap_count = 0;
    Type lam_t;
    get_expr_type(expr_node, &lam_t);
    FnType* ft = get_fn_type(lam_t.fn_type_id);
    if (ft) dl.ret_type = ft.return_type;
    else dl.ret_type.name = "void";
    collect_lambda_captures(expr_node.then, expr_node, dl);

    int ctx_reg = next_reg();
    if (dl.cap_count > 0) {
      printf("  %%t%d =%c alloc%d %d\n", ctx_reg, at, psz, dl.cap_count * psz);
      set_reg_type(ctx_reg, at);
      for (int i = 0; i < dl.cap_count; i++) {
        Token ctok;
        ctok.str = cast(char*) dl.cap_names[i];
        ctok.len = cast(int) strlen(dl.cap_names[i]);
        Node* lvar_n = new_node(NodeKind.NK_lvar);
        lvar_n.ident = &ctok;
        int var_addr = gen_addr(lvar_n);
        int env_slot = ctx_reg;
        if (i > 0) {
          env_slot = next_reg();
          printf("  %%t%d =%c add %%t%d, %d\n", env_slot, at, ctx_reg, i * psz);
          set_reg_type(env_slot, at);
        }
        printf("  store%c %%t%d, %%t%d\n", at, var_addr, env_slot);
      }
    } else {
      printf("  %%t%d =%c copy 0\n", ctx_reg, at);
      set_reg_type(ctx_reg, at);
    }
    printf("  store%c %%t%d, %%t%d\n", at, ctx_reg, slot_addr);
    int fn_reg = next_reg();
    printf("  %%t%d =%c copy $__lambda_%d\n", fn_reg, at, dl.id);
    set_reg_type(fn_reg, at);
    int dst1 = next_reg();
    printf("  %%t%d =%c add %%t%d, %d\n", dst1, at, slot_addr, psz);
    set_reg_type(dst1, at);
    printf("  store%c %%t%d, %%t%d\n", at, fn_reg, dst1);
    return;
  }
  FunctionSymbol* md_fs = find_member_delegate_fn(expr_node);
  if (md_fs) {
    Node* obj = expr_node.lhs.lhs;
    Type obj_t;
    get_expr_type(obj, &obj_t);
    int ctx_reg = (obj_t.ptr_depth > 0) ? gen(obj) : gen_addr(obj);
    printf("  store%c %%t%d, %%t%d\n", at, ctx_reg, slot_addr);
    int fn_reg = next_reg();
    printf("  %%t%d =%c copy $%s\n", fn_reg, at, md_fs.name);
    set_reg_type(fn_reg, at);
    int dst1 = next_reg();
    printf("  %%t%d =%c add %%t%d, %d\n", dst1, at, slot_addr, psz);
    set_reg_type(dst1, at);
    printf("  store%c %%t%d, %%t%d\n", at, fn_reg, dst1);
    return;
  }
  int src_addr = (expr_node.kind == NodeKind.NK_funcall || expr_node.kind == NodeKind.NK_ternary)
      ? gen(expr_node) : gen_addr(expr_node);
  emit_copy_two_words(slot_addr, src_addr);
}

/// Emits all deferred hoisted lambda functions queued during the enclosing function.
void flush_deferred_lambdas() {
  char at = qbe_address_type();
  int psz = target_pointer_size();
  int idx = 0;
  while (idx < deferred_lambdas_count) {
    DeferredLambda dl = deferred_lambdas[idx++];
    Node* lam = dl.lam;

    // Save enclosing codegen state
    LocalVar[MAX_LOCALS] saved_locals;
    int saved_locals_count = locals_count;
    for (int i = 0; i < locals_count; i++) saved_locals[i] = locals[i];
    int saved_reg = reg_counter;
    int saved_raii = active_raii_stack_count;
    Type saved_ret_type = current_fn.return_type;

    locals_count = 0;
    reg_counter = 0;
    active_raii_stack_count = 0;
    current_fn.return_type = dl.ret_type;

    bool is_void = dl.ret_type.ptr_depth == 0 && !dl.ret_type.is_ref &&
                   dl.ret_type.fn_type_id == 0 && strcmp(dl.ret_type.name, "void") == 0;
    char ret_c = qbe_type_for_type(&dl.ret_type);
    if (is_void) {
      printf("function $__lambda_%d(%c %%__ctx", dl.id, at);
    } else {
      printf("function %c $__lambda_%d(%c %%__ctx", ret_c, dl.id, at);
    }
    for (int i = 0; i < lam.val; i++) {
      Type* pt = &lam.params_types[i];
      char pc = qbe_type_for_type(pt);
      if (pt.is_slice || is_delegate_type(pt) || (pt.ptr_depth == 0 && pt.name && find_struct(pt.name) != null)) {
        pc = at;
      }
      printf(", %c %%%.*s", pc, lam.params[i].len, lam.params[i].str);
    }
    printf(") {\n@start\n");

    // Register captured outer locals as ref locals backed by %__ctx slots
    for (int i = 0; i < dl.cap_count; i++) {
      Token ctok;
      ctok.str = cast(char*) dl.cap_names[i];
      ctok.len = cast(int) strlen(dl.cap_names[i]);
      Type ct = dl.cap_types[i];
      ct.is_ref = true;
      add_local(&ctok, &ct);
      printf("  %%%s_addr =%c alloc%d %d\n", dl.cap_names[i], at, psz, psz);
      int slot_r = next_reg();
      if (i == 0) {
        printf("  %%t%d =%c load%c %%__ctx\n", slot_r, at, at);
      } else {
        int off_r = next_reg();
        printf("  %%t%d =%c add %%__ctx, %d\n", off_r, at, i * psz);
        printf("  %%t%d =%c load%c %%t%d\n", slot_r, at, at, off_r);
      }
      set_reg_type(slot_r, at);
      printf("  store%c %%t%d, %%%s_addr\n", at, slot_r, dl.cap_names[i]);
    }

    // Register lambda parameters and collect inner locals
    for (int i = 0; i < lam.val; i++) {
      add_local(lam.params[i], &lam.params_types[i]);
    }
    collect_locals(lam.then);

    // Allocate non-captured locals (params + inner locals)
    for (int i = dl.cap_count; i < locals_count; i++) {
      int sz = get_type_size(&locals[i].type);
      int al = get_type_alignment(&locals[i].type);
      if (locals[i].type.is_ref) { sz = psz; al = psz; }
      al = max(al, 4);
      printf("  %%%s_addr =%c alloc%d %d\n", locals[i].name, at, al, sz);
    }

    // Store parameter values into parameter slots
    for (int i = 0; i < lam.val; i++) {
      const(Token)* p = lam.params[i];
      Type t = lam.params_types[i];
      if (t.is_ref || t.ptr_depth > 0) {
        printf("  store%c %%%.*s, %%%.*s_addr\n", at, p.len, p.str, p.len, p.str);
      } else if (is_delegate_type(&t) || t.is_slice) {
        int dst_a = next_reg();
        printf("  %%t%d =%c copy %%%.*s_addr\n", dst_a, at, p.len, p.str);
        set_reg_type(dst_a, at);
        int src_a = next_reg();
        printf("  %%t%d =%c copy %%%.*s\n", src_a, at, p.len, p.str);
        set_reg_type(src_a, at);
        emit_copy_two_words(dst_a, src_a);
      } else if (t.name != null && find_struct(t.name) != null) {
        int dst_a = next_reg();
        printf("  %%t%d =%c copy %%%.*s_addr\n", dst_a, at, p.len, p.str);
        set_reg_type(dst_a, at);
        int src_a = next_reg();
        printf("  %%t%d =%c copy %%%.*s\n", src_a, at, p.len, p.str);
        set_reg_type(src_a, at);
        copy_struct_members(t.name, dst_a, src_a);
      } else {
        char tc = qbe_type_for_type(&t);
        if (get_type_size(&t) == 1) printf("  storeb %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        else if (get_type_size(&t) == 2) printf("  storeh %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
        else printf("  store%c %%%.*s, %%%.*s_addr\n", tc, p.len, p.str, p.len, p.str);
      }
    }

    gen(lam.then);
    if (!ends_with_return(lam.then)) printf("  ret\n");
    printf("}\n");

    // Restore enclosing state
    locals_count = saved_locals_count;
    for (int i = 0; i < locals_count; i++) locals[i] = saved_locals[i];
    reg_counter = saved_reg;
    active_raii_stack_count = saved_raii;
    current_fn.return_type = saved_ret_type;
  }
  deferred_lambdas_count = 0;
}

/// Emits an indirect QBE `call` through a function pointer or delegate expression.
int gen_indirect_funcall(Node* node, bool* out_handled) {
  *out_handled = false;
  if (node.type.name != null) return 0;

  bool is_indirect_call = false;
  int indirect_fn_reg = 0;
  int dg_ctx_reg = 0;
  FnType* indirect_ft = null;
  char at = qbe_address_type();
  int psz = target_pointer_size();

  if (node.lhs == null && node.ident != null && (is_local(node.ident) || is_global(node.ident))) {
    Type var_t;
    get_local_type(node.ident, &var_t);
    if (var_t.fn_type_id > 0) {
      is_indirect_call = true;
      indirect_ft = get_fn_type(var_t.fn_type_id);
      Node* lvar_n = new_node(NodeKind.NK_lvar);
      lvar_n.ident = node.ident;
      int addr = gen_addr(lvar_n);
      if (indirect_ft && indirect_ft.is_delegate) {
        dg_ctx_reg = next_reg();
        printf("  %%t%d =%c load%c %%t%d\n", dg_ctx_reg, at, at, addr);
        set_reg_type(dg_ctx_reg, at);
        int fn_slot = next_reg();
        printf("  %%t%d =%c add %%t%d, %d\n", fn_slot, at, addr, psz);
        set_reg_type(fn_slot, at);
        indirect_fn_reg = next_reg();
        printf("  %%t%d =%c load%c %%t%d\n", indirect_fn_reg, at, at, fn_slot);
        set_reg_type(indirect_fn_reg, at);
      } else {
        indirect_fn_reg = emit_load(addr, &var_t);
      }
    }
  } else if (node.lhs != null && node.lhs.kind == NodeKind.NK_dot && node.lhs.ident != null) {
    Type lt;
    get_expr_type(node.lhs.lhs, &lt);
    StructType* st = find_struct(lt.name);
    if (st) {
      Member* m = find_member_by_token(st, node.lhs.ident);
      if (m && m.type.fn_type_id > 0) {
        is_indirect_call = true;
        indirect_ft = get_fn_type(m.type.fn_type_id);
        if (indirect_ft && indirect_ft.is_delegate) {
          int addr = gen_addr(node.lhs);
          dg_ctx_reg = next_reg();
          printf("  %%t%d =%c load%c %%t%d\n", dg_ctx_reg, at, at, addr);
          set_reg_type(dg_ctx_reg, at);
          int fn_slot = next_reg();
          printf("  %%t%d =%c add %%t%d, %d\n", fn_slot, at, addr, psz);
          set_reg_type(fn_slot, at);
          indirect_fn_reg = next_reg();
          printf("  %%t%d =%c load%c %%t%d\n", indirect_fn_reg, at, at, fn_slot);
          set_reg_type(indirect_fn_reg, at);
        } else {
          indirect_fn_reg = gen(node.lhs);
        }
      }
    }
  } else if (node.lhs != null && node.lhs.kind != NodeKind.NK_dot) {
    if (node.lhs.kind == NodeKind.NK_lambda) {
      fill_untyped_lambda_params_from_args(node.lhs, &node.args);
    }
    Type callee_t;
    get_expr_type(node.lhs, &callee_t);
    if (callee_t.fn_type_id > 0) {
      is_indirect_call = true;
      indirect_ft = get_fn_type(callee_t.fn_type_id);
      if (indirect_ft && indirect_ft.is_delegate) {
        int addr = (node.lhs.kind == NodeKind.NK_lambda || node.lhs.kind == NodeKind.NK_addr)
            ? gen(node.lhs) : gen_addr(node.lhs);
        dg_ctx_reg = next_reg();
        printf("  %%t%d =%c load%c %%t%d\n", dg_ctx_reg, at, at, addr);
        set_reg_type(dg_ctx_reg, at);
        int fn_slot = next_reg();
        printf("  %%t%d =%c add %%t%d, %d\n", fn_slot, at, addr, psz);
        set_reg_type(fn_slot, at);
        indirect_fn_reg = next_reg();
        printf("  %%t%d =%c load%c %%t%d\n", indirect_fn_reg, at, at, fn_slot);
        set_reg_type(indirect_fn_reg, at);
      } else {
        indirect_fn_reg = gen(node.lhs);
      }
    }
  }

  if (!is_indirect_call || !indirect_ft) return 0;
  *out_handled = true;

  int[21] iargs;
  int in_arg = 0;
  if (indirect_ft.is_delegate) {
    iargs[in_arg++] = dg_ctx_reg;
  }
  int p_idx = 0;
  for (NodeList* args = &node.args; args.value; args = args.next) {
    Type* pt = p_idx < indirect_ft.num_params ? &indirect_ft.param_types[p_idx] : null;
    iargs[in_arg] = gen_funcall_arg(args.value, pt);
    if (pt && !pt.is_ref && !pt.is_slice && !is_delegate_type(pt) &&
        !(pt.ptr_depth == 0 && pt.name && find_struct(pt.name) != null)) {
      char expected_c = qbe_type_for_type(pt);
      char actual_c = get_reg_type(iargs[in_arg]);
      if (expected_c == 'l' && actual_c == 'w') {
        int ext_res = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", ext_res, iargs[in_arg]);
        set_reg_type(ext_res, 'l');
        iargs[in_arg] = ext_res;
      } else if (expected_c == 'w' && actual_c == 'l') {
        int trunc_res = next_reg();
        printf("  %%t%d =w copy %%t%d\n", trunc_res, iargs[in_arg]);
        set_reg_type(trunc_res, 'w');
        iargs[in_arg] = trunc_res;
      }
    }
    in_arg++;
    p_idx++;
  }
  bool returns_void_i = indirect_ft.return_type.ptr_depth == 0 &&
    !indirect_ft.return_type.is_ref &&
    indirect_ft.return_type.fn_type_id == 0 &&
    strcmp(indirect_ft.return_type.name, "void") == 0;
  char ret_type_i = qbe_type_for_type(&indirect_ft.return_type);
  int res_i = returns_void_i ? 0 : next_reg();
  if (returns_void_i) {
    printf("  call %%t%d(", indirect_fn_reg);
  } else {
    printf("  %%t%d =%c call %%t%d(", res_i, ret_type_i, indirect_fn_reg);
  }
  for (int i = 0; i < in_arg; ++i) {
    if (indirect_ft.is_variadic && i == indirect_ft.num_params) {
      printf("..., ");
    }
    char c = get_reg_type(iargs[i]);
    if (c != 'w' && c != 'l' && c != 's' && c != 'd') c = 'w';
    printf("%c %%t%d", c, iargs[i]);
    if (i != in_arg - 1) {
      printf(", ");
    }
  }
  printf(")\n");
  if (!returns_void_i) set_reg_type(res_i, ret_type_i);
  return res_i;
}

/// Evaluates and prepares argument 0 (`this` or UFCS receiver) for a method/UFCS call.
int gen_funcall_receiver(Node* node, FunctionSymbol* fs, bool is_member_call) {
  if (is_member_call) {
    Type lt;
    get_expr_type(node.lhs.lhs, &lt);
    if (lt.ptr_depth > 0) {
      return gen(node.lhs.lhs);
    }
    if (node.lhs.lhs.kind == NodeKind.NK_funcall || node.lhs.lhs.kind == NodeKind.NK_ternary) {
      StructType* rst = lt.name != null ? find_struct(lt.name) : null;
      if (rst) return gen_struct_addr_safe(node.lhs.lhs, rst);
      return gen(node.lhs.lhs);
    }
    return gen_addr(node.lhs.lhs);
  }
  if (fs) {
    Type* p0 = null;
    if (fs.num_params > 0) {
      p0 = &fs.params_types[0];
    }
    if (p0 && p0.is_ref) {
      return gen_addr(node.lhs.lhs);
    }
    if (p0 && p0.is_slice) {
      if (node.lhs.lhs.kind == NodeKind.NK_funcall || node.lhs.lhs.kind == NodeKind.NK_ternary) {
        return gen_slice_addr_safe(node.lhs.lhs);
      }
      return gen_slice_addr(node.lhs.lhs);
    }
    if (p0 && p0.ptr_depth == 0 && p0.name != null && find_struct(p0.name) != null) {
      if (node.lhs.lhs.kind == NodeKind.NK_funcall || node.lhs.lhs.kind == NodeKind.NK_ternary) {
        return gen_struct_addr_safe(node.lhs.lhs, find_struct(p0.name));
      }
      if (node.lhs.lhs.kind == NodeKind.NK_slice || node.lhs.lhs.kind == NodeKind.NK_funcall || node.lhs.lhs.kind == NodeKind.NK_ternary) {
        return gen(node.lhs.lhs);
      }
      return gen_addr(node.lhs.lhs);
    }
    return gen(node.lhs.lhs);
  }
  char[256] err_buf;
  snprintf(&err_buf[0], 256, "unknown member or UFCS function '%.*s'",
           node.lhs.ident.len, node.lhs.ident.str);
  error(&err_buf[0]);
  return 0;
}

/// Boxes a string literal AST node into a stack-allocated D slice `{len, ptr}`.
int emit_str_literal_slice(Node* str_node) {
  char at = qbe_address_type();
  int psz = target_pointer_size();
  int sid = add_string_literal(str_node.ident);
  int slot = next_reg();
  printf("  %%t%d =%c alloc%d %d\n", slot, at, psz, psz * 2);
  set_reg_type(slot, at);
  printf("  store%c %d, %%t%d\n", at, cast(int) strlen(string_pool[sid]), slot);
  int ptr_slot = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", ptr_slot, at, slot, psz);
  set_reg_type(ptr_slot, at);
  int sreg = next_reg();
  printf("  %%t%d =%c copy $str%d\n", sreg, at, sid);
  set_reg_type(sreg, at);
  printf("  store%c %%t%d, %%t%d\n", at, sreg, ptr_slot);
  return slot;
}

/// Evaluates a single function call argument, handling `ref`, struct-by-value, and conversions.
/// Copies a slice rvalue returned by a call/ternary into a caller-owned stack slot so a subsequent call cannot clobber it.
int gen_slice_addr_safe(Node* arg_node) {
  int src = gen(arg_node);
  char at = qbe_address_type();
  int psz = target_pointer_size();
  int lval = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", lval, at, at, src);
  set_reg_type(lval, at);
  int sp = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", sp, at, src, psz);
  set_reg_type(sp, at);
  int pval = next_reg();
  printf("  %%t%d =%c load%c %%t%d\n", pval, at, at, sp);
  set_reg_type(pval, at);
  int dst = next_reg();
  printf("  %%t%d =%c alloc%d %d\n", dst, at, psz, psz * 2);
  set_reg_type(dst, at);
  printf("  store%c %%t%d, %%t%d\n", at, lval, dst);
  int dp = next_reg();
  printf("  %%t%d =%c add %%t%d, %d\n", dp, at, dst, psz);
  set_reg_type(dp, at);
  printf("  store%c %%t%d, %%t%d\n", at, pval, dp);
  return dst;
}

int gen_funcall_arg(Node* arg_node, Type* pt) {
  if (pt) arg_node = unwrap_alias_this(arg_node, pt);
  if (pt && pt.is_ref) {
    return gen_addr(arg_node);
  }
  if (pt && is_delegate_type(pt)) {
    if (arg_node.kind == NodeKind.NK_lambda) {
      fill_untyped_lambda_params_from_ft(arg_node, get_fn_type(pt.fn_type_id));
    }
    if (arg_node.kind == NodeKind.NK_lambda || arg_node.kind == NodeKind.NK_addr ||
        arg_node.kind == NodeKind.NK_funcall || arg_node.kind == NodeKind.NK_ternary) {
      return gen(arg_node);
    }
    return gen_addr(arg_node);
  }
  if (pt && (pt.is_slice || (pt.ptr_depth == 0 && pt.name != null && find_struct(pt.name) != null))) {
    if (pt.is_slice && arg_node.kind == NodeKind.NK_str_literal) {
      return emit_str_literal_slice(arg_node);
    }
    if (pt.is_slice && (arg_node.kind == NodeKind.NK_funcall || arg_node.kind == NodeKind.NK_ternary)) {
      return gen_slice_addr_safe(arg_node);
    }
    if (!pt.is_slice && (arg_node.kind == NodeKind.NK_funcall || arg_node.kind == NodeKind.NK_ternary)) {
      return gen_struct_addr_safe(arg_node, find_struct(pt.name));
    }
    if (arg_node.kind == NodeKind.NK_slice || arg_node.kind == NodeKind.NK_funcall || arg_node.kind == NodeKind.NK_ternary) {
      return gen(arg_node);
    }
    return gen_addr(arg_node);
  }
  if (!pt) {
    Type arg_t;
    get_expr_type(arg_node, &arg_t);
    if (arg_t.is_slice) {
      return gen_slice_addr(arg_node);
    }
  }
  return gen(arg_node);
}

/// Applies integer/float widening conversions to match the resolved callee parameter types.
void widen_funcall_args(FunctionSymbol* fs, int* args_vars, int n_arg) {
  if (!fs) return;
  for (int i = 0; i < n_arg && i < fs.num_params; ++i) {
    Type* pt = &fs.params_types[i];
    bool is_agg = pt.is_slice || is_delegate_type(pt) || (pt.ptr_depth == 0 && pt.name != null && find_struct(pt.name) != null);
    if (!pt.is_ref && !is_agg) {
      char expected_c = qbe_type_for_type(pt);
      char actual_c = get_reg_type(args_vars[i]);
      if (expected_c == 'l' && actual_c == 'w') {
        int ext_res = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", ext_res, args_vars[i]);
        set_reg_type(ext_res, 'l');
        args_vars[i] = ext_res;
      } else if (expected_c == 'w' && actual_c == 'l') {
        int trunc_res = next_reg();
        printf("  %%t%d =w copy %%t%d\n", trunc_res, args_vars[i]);
        set_reg_type(trunc_res, 'w');
        args_vars[i] = trunc_res;
      }
    }
  }
}

unittest {
  init_types();
  user_input = cast(char*) "struct WidenBox { int x; }";
  token = tokenize(user_input);
  program();

  FunctionSymbol fs;
  fs.num_params = 1;
  fs.params_types[0].name = "WidenBox";
  fs.params_types[0].ptr_depth = 0;
  fs.params_types[0].is_ref = false;
  fs.params_types[0].is_slice = false;

  int[1] args;
  args[0] = 7;
  set_reg_type(7, 'l');
  widen_funcall_args(&fs, &args[0], 1);
  assert(args[0] == 7);
  assert(get_reg_type(args[0]) == 'l');
}

/// Emits the QBE `call` instruction for a direct or variadic function invocation.
int emit_direct_funcall(FunctionSymbol* fs, char* mangled_func_name, int mangled_func_len, int* args_vars, int n_arg, bool deref_ref_ret) {
  bool returns_void = fs && fs.return_type.ptr_depth == 0 && !fs.return_type.is_ref &&
    fs.return_type.fn_type_id == 0 &&
    strcmp(fs.return_type.name, "void") == 0;
  char ret_type = 'w';
  if (fs) {
    ret_type = qbe_type_for_type(&fs.return_type);
  }
  widen_funcall_args(fs, args_vars, n_arg);
  int res = returns_void ? 0 : next_reg();
  if (returns_void) {
    printf("  call $%.*s(", mangled_func_len, mangled_func_name);
  } else {
    printf("  %%t%d =%c call $%.*s(", res, ret_type, mangled_func_len, mangled_func_name);
  }
  for (int i = 0; i < n_arg; ++i) {
    if (fs && fs.is_variadic && i == fs.num_params) {
      printf("..., ");
    }
    char c = get_reg_type(args_vars[i]);
    if (c != 'w' && c != 'l' && c != 's' && c != 'd') c = 'w';
    printf("%c %%t%d", c, args_vars[i]);
    if (i != n_arg - 1) {
      printf(", ");
    }
  }
  printf(")\n");
  if (!returns_void) set_reg_type(res, ret_type);
  if (deref_ref_ret && fs && fs.return_type.is_ref) {
    Type val_t = fs.return_type;
    val_t.is_ref = false;
    bool is_agg = val_t.is_slice || (val_t.ptr_depth == 0 && val_t.name != null && find_struct(val_t.name) != null);
    if (!is_agg) {
      return emit_load(res, &val_t);
    }
  }
  return res;
}

/// Orchestrates function call code generation (constructors, indirect calls, methods, UFCS, free calls).
int gen_funcall_impl(Node* node, bool deref_ref_ret) {
  bool handled_indirect = false;
  int indirect_res = gen_indirect_funcall(node, &handled_indirect);
  if (handled_indirect) {
    return indirect_res;
  }

  int[21] args_vars;
  int n_arg = 0;
  FunctionSymbol* fs = null;
  int start_arg_idx = 0;
  int struct_addr = 0;
  bool is_member_call = false;

  if (node.type.name != null) {
    int size = get_type_size(&node.type);
    int alignment = get_type_alignment(&node.type);
    alignment = max(alignment, 4);
    struct_addr = next_reg();
    printf("  %%t%d =%c alloc%d %d\n", struct_addr, qbe_address_type(), alignment, size);
    set_reg_type(struct_addr, qbe_address_type());
    args_vars[0] = struct_addr;
    start_arg_idx = 1;
  } else {
    fs = resolve_funcall_symbol(node, false, &is_member_call);
  }

  if (node.lhs) {
    args_vars[0] = gen_funcall_receiver(node, fs, is_member_call);
    start_arg_idx = 1;
  }

  int num_args = 0;
  for (NodeList* args = &node.args; args.value; args = args.next) {
    num_args++;
  }

  FunctionSymbol* candidate_fs = fs;
  if (!candidate_fs && node.type.name != null && node.ident) {
    char* name = cast(char*) calloc(1, node.ident.len + 1);
    memcpy(name, node.ident.str, node.ident.len);
    candidate_fs = resolve_overload_by_nodes(name, &node.args, num_args);
  }

  if (candidate_fs && candidate_fs.is_ctfe_only) {
    char[256] ebuf;
    snprintf(&ebuf[0], 256, "cannot call @__ctfe function '%s' at runtime", candidate_fs.unmangled_name);
    error(&ebuf[0]);
  }

  n_arg = start_arg_idx;
  int user_arg_idx = 0;
  for (NodeList* args = &node.args; args.value; args = args.next) {
    int param_idx = (node.lhs || (candidate_fs && candidate_fs.is_member)) ? (user_arg_idx + 1) : user_arg_idx;
    Type* pt = null;
    if (candidate_fs && param_idx < candidate_fs.num_params) {
      pt = &candidate_fs.params_types[param_idx];
    }
    args_vars[n_arg] = gen_funcall_arg(args.value, pt);
    n_arg++;
    user_arg_idx++;
  }
  if (candidate_fs && !candidate_fs.is_variadic) {
    while (n_arg < candidate_fs.num_params && candidate_fs.default_args[n_arg] != null) {
      args_vars[n_arg] = gen_funcall_arg(candidate_fs.default_args[n_arg], &candidate_fs.params_types[n_arg]);
      n_arg++;
    }
  }
  assert(n_arg < 21);

  char* mangled_func_name = null;
  int mangled_func_len = 0;
  if (!fs && candidate_fs) {
    fs = candidate_fs;
  }
  if (!fs && !node.lhs) {
    char* name = cast(char*) calloc(1, node.ident.len + 1);
    memcpy(name, node.ident.str, node.ident.len);
    fs = resolve_overload(name, &args_vars[start_arg_idx], n_arg - start_arg_idx);
    if (!fs) {
      mangled_func_name = name;
      mangled_func_len = node.ident.len;
    }
  }
  if (fs) {
    mangled_func_name = cast(char*) fs.name;
    mangled_func_len = cast(int) strlen(mangled_func_name);
  }

  int res = emit_direct_funcall(fs, mangled_func_name, mangled_func_len, &args_vars[0], n_arg, deref_ref_ret);
  if (node.type.name != null) {
    return struct_addr;
  }
  return res;
}

/// Emits an indexed QBE loop for `foreach` / `foreach_reverse` over static arrays and slices.
void gen_foreach_array(Node* node, Type* agg_t) {
  bool is_reverse = (node.val != 0);
  Node* arr_ref = new_node(NodeKind.NK_lvar);
  if (node.lhs.kind == NodeKind.NK_lvar) {
    arr_ref.ident = node.lhs.ident;
  } else {
    Node* arr_decl = new_node(NodeKind.NK_var_decl);
    arr_decl.ident = node.params[1];
    arr_decl.type = *agg_t;
    arr_decl.type.is_ref = false;
    arr_decl.lhs = node.lhs;
    gen(arr_decl);
    arr_ref.ident = node.params[1];
  }

  Node* len_dot = new_node(NodeKind.NK_dot);
  len_dot.lhs = arr_ref;
  len_dot.ident = make_fake_token("length");

  Node* len_decl = new_node(NodeKind.NK_var_decl);
  len_decl.ident = node.params[2];
  len_decl.lhs = len_dot;
  gen(len_decl);

  Node* idx_decl = new_node(NodeKind.NK_var_decl);
  idx_decl.ident = node.params[3];
  if (!is_reverse) {
    idx_decl.lhs = new_node_num(0);
  } else {
    Node* len_var = new_node(NodeKind.NK_lvar);
    len_var.ident = node.params[2];
    idx_decl.lhs = new_node_binop(NodeKind.NK_sub, len_var, new_node_num(1));
  }
  gen(idx_decl);

  Node* idx_var = new_node(NodeKind.NK_lvar);
  idx_var.ident = node.params[3];

  Node* cond_node = null;
  if (!is_reverse) {
    Node* len_var_c = new_node(NodeKind.NK_lvar);
    len_var_c.ident = node.params[2];
    cond_node = new_node_binop(NodeKind.NK_lt_op, idx_var, len_var_c);
  } else {
    cond_node = new_node_binop(NodeKind.NK_le, new_node_num(0), idx_var);
  }

  Node* advance_node = new_node(!is_reverse ? NodeKind.NK_post_inc : NodeKind.NK_post_dec);
  advance_node.lhs = idx_var;

  int label_id = next_reg();
  printf("@forcond%d\n", label_id);
  int cond_reg = gen(cond_node);
  printf("  jnz %%t%d, @forthen%d, @forend%d\n", cond_reg, label_id, label_id);
  printf("@forthen%d\n", label_id);

  if (node.params[0] != null) {
    Node* user_idx_decl = new_node(NodeKind.NK_var_decl);
    user_idx_decl.ident = node.params[0];
    user_idx_decl.type = node.params_types[0];
    user_idx_decl.lhs = idx_var;
    gen(user_idx_decl);
  }

  Node* elem_idx = new_node(NodeKind.NK_index);
  elem_idx.lhs = arr_ref;
  elem_idx.rhs = idx_var;

  Node* elem_decl = new_node(NodeKind.NK_var_decl);
  elem_decl.ident = node.ident;
  elem_decl.type = node.type;
  if (node.type.is_ref) {
    Node* addr_node = new_node(NodeKind.NK_addr);
    addr_node.lhs = elem_idx;
    elem_decl.lhs = addr_node;
  } else {
    elem_decl.lhs = elem_idx;
  }
  gen(elem_decl);

  push_loop('f', label_id);
  gen(node.then);
  pop_loop();

  printf("@forpost%d\n", label_id);
  gen(advance_node);
  printf("  jmp @forcond%d\n", label_id);
  printf("@forend%d\n", label_id);
}

/// Clones an `opApply` loop body, rewriting top-level `break` -> `return 1` and `continue` -> `return 0`.
Node* rewrite_opapply_body(Node* n, bool in_nested_loop) {
  if (!n) return null;
  if (!in_nested_loop && n.kind == NodeKind.NK_break_) {
    Node* r = new_node(NodeKind.NK_return_);
    r.lhs = new_node_num(1);
    return r;
  }
  if (!in_nested_loop && n.kind == NodeKind.NK_continue_) {
    Node* r = new_node(NodeKind.NK_return_);
    r.lhs = new_node_num(0);
    return r;
  }
  Node* copy = cast(Node*) calloc(1, Node.sizeof);
  *copy = *n;
  bool next_nested = in_nested_loop || n.kind == NodeKind.NK_while_ ||
                     n.kind == NodeKind.NK_do_while || n.kind == NodeKind.NK_for_ ||
                     n.kind == NodeKind.NK_foreach || n.kind == NodeKind.NK_switch_;
  if (n.kind == NodeKind.NK_block) {
    copy.statements.value = null;
    copy.statements.next = null;
    NodeList* tail = &copy.statements;
    for (NodeList* st = &n.statements; st && st.value; st = st.next) {
      tail = push_back(tail, rewrite_opapply_body(st.value, in_nested_loop));
    }
    return copy;
  }
  copy.lhs = rewrite_opapply_body(n.lhs, next_nested);
  copy.rhs = rewrite_opapply_body(n.rhs, next_nested);
  copy.cond = rewrite_opapply_body(n.cond, next_nested);
  copy.then = rewrite_opapply_body(n.then, next_nested);
  copy.else_ = rewrite_opapply_body(n.else_, next_nested);
  copy.begin = rewrite_opapply_body(n.begin, next_nested);
  copy.advance = rewrite_opapply_body(n.advance, next_nested);
  return copy;
}

/// Emits a `foreach` / `foreach_reverse` loop backed by `opApply` / `opApplyReverse`.
void gen_foreach_opapply(Node* node, Type* agg_t, FunctionSymbol* op_fn) {
  FnType* dg_ft = get_fn_type(op_fn.params_types[1].fn_type_id);
  Node* lam = new_node(NodeKind.NK_lambda);
  if (node.params[0] != null) {
    lam.val = 2;
    lam.params[0] = node.params[0];
    lam.params_types[0] = dg_ft.param_types[0];
    lam.params[1] = node.ident;
    lam.params_types[1] = dg_ft.param_types[1];
  } else {
    lam.val = 1;
    lam.params[0] = node.ident;
    lam.params_types[0] = dg_ft.param_types[0];
  }
  Node* wrapped = new_node(NodeKind.NK_block);
  NodeList* tail = push_back(&wrapped.statements, rewrite_opapply_body(node.then, false));
  Node* ret0 = new_node(NodeKind.NK_return_);
  ret0.lhs = new_node_num(0);
  push_back(tail, ret0);
  lam.then = wrapped;

  const(char)* method = "opApply";
  if (node.val != 0) method = "opApplyReverse";
  Node* dot = new_node(NodeKind.NK_dot);
  dot.lhs = node.lhs;
  dot.ident = make_fake_token(cast(char*) method);

  Node* call = new_node(NodeKind.NK_funcall);
  call.lhs = dot;
  push_back(&call.args, lam);
  gen_funcall_impl(call, true);
}

/// Emits an InputRange / BidirectionalRange QBE loop calling `.empty`, `.front`/`.back`, `.popFront`/`.popBack`.
void gen_foreach_range(Node* node, Type* agg_t) {
  bool is_reverse = (node.val != 0);
  const(char)* elem_prim = is_reverse ? "back" : "front";
  const(char)* pop_prim = is_reverse ? "popBack" : "popFront";

  // Copy aggregate into hidden local __foreach_agg_N
  Node* rng_decl = new_node(NodeKind.NK_var_decl);
  rng_decl.ident = node.params[1];
  rng_decl.type = *agg_t;
  rng_decl.type.is_ref = false;
  rng_decl.lhs = node.lhs;
  gen(rng_decl);

  Node* rng_lvar = new_node(NodeKind.NK_lvar);
  rng_lvar.ident = node.params[1];

  Node* empty_dot = new_node(NodeKind.NK_dot);
  empty_dot.lhs = rng_lvar;
  empty_dot.ident = make_fake_token("empty");

  Node* front_dot = new_node(NodeKind.NK_dot);
  front_dot.lhs = rng_lvar;
  front_dot.ident = make_fake_token(cast(char*) elem_prim);

  Node* pop_dot = new_node(NodeKind.NK_dot);
  pop_dot.lhs = rng_lvar;
  pop_dot.ident = make_fake_token(cast(char*) pop_prim);

  Node* pop_call = new_node(NodeKind.NK_funcall);
  pop_call.lhs = pop_dot;

  int label_id = next_reg();
  printf("@forcond%d\n", label_id);
  int empty_val = gen(empty_dot);
  printf("  jnz %%t%d, @forend%d, @forthen%d\n", empty_val, label_id, label_id);
  printf("@forthen%d\n", label_id);

  Node* front_expr = front_dot;
  bool front_is_mem = false;
  if (find_dot_ufcs(front_dot, false, &front_is_mem) != null) {
    Node* front_call = new_node(NodeKind.NK_funcall);
    front_call.lhs = front_dot;
    front_expr = front_call;
  }

  Node* elem_decl = new_node(NodeKind.NK_var_decl);
  elem_decl.ident = node.ident;
  elem_decl.type = node.type;
  if (node.type.is_ref) {
    Node* addr_node = new_node(NodeKind.NK_addr);
    addr_node.lhs = front_expr;
    elem_decl.lhs = addr_node;
  } else {
    elem_decl.lhs = front_expr;
  }
  gen(elem_decl);

  push_loop('f', label_id);
  gen(node.then);
  pop_loop();

  printf("@forpost%d\n", label_id);
  gen(pop_call);
  printf("  jmp @forcond%d\n", label_id);
  printf("@forend%d\n", label_id);
}

/**
 * Recursively generates QBE IR for the given AST node.
 * Returns: the register index holding the result of the node expression, or 0 if none.
 */
int gen_slice(Node* node) {
    int tmp_slice = next_reg();
    printf("  %%t%d =l alloc8 16\n", tmp_slice);
    set_reg_type(tmp_slice, 'l');
    
    int start_val = gen(node.rhs);
    int end_val = gen(node.cond);
    int len_val = next_reg();
    printf("  %%t%d =w sub %%t%d, %%t%d\n", len_val, end_val, start_val);
    set_reg_type(len_val, 'w');
    
    int len_ext = next_reg();
    printf("  %%t%d =l extsw %%t%d\n", len_ext, len_val);
    set_reg_type(len_ext, 'l');
    printf("  storel %%t%d, %%t%d\n", len_ext, tmp_slice);
    
    Type lt;
    get_expr_type(node.lhs, &lt);
    
    int base_ptr;
    if (lt.is_slice) {
      int slice_addr = gen_addr(node.lhs);
      int ptr_loc = next_reg();
      printf("  %%t%d =l add %%t%d, 8\n", ptr_loc, slice_addr);
      set_reg_type(ptr_loc, 'l');
      base_ptr = next_reg();
      printf("  %%t%d =l loadl %%t%d\n", base_ptr, ptr_loc);
      set_reg_type(base_ptr, 'l');
    } else if (lt.array_dims > 0) {
      base_ptr = gen_addr(node.lhs);
    } else {
      base_ptr = gen(node.lhs);
    }
    
    Type element_type;
    element_type.name = lt.name;
    element_type.is_slice = false;
    element_type.is_ref = false;
    element_type.fn_type_id = lt.fn_type_id;
    if (lt.is_slice) {
      element_type.ptr_depth = lt.ptr_depth;
      element_type.array_dims = lt.array_dims;
      element_type.is_slice = false;
    } else if (lt.array_dims > 0) {
      element_type.ptr_depth = lt.ptr_depth;
      element_type.array_dims = lt.array_dims - 1;
      for (int i = 0; i < element_type.array_dims; i++) {
        element_type.array_sizes[i] = lt.array_sizes[i + 1];
      }
    } else {
      element_type.ptr_depth = lt.ptr_depth - 1;
      element_type.array_dims = 0;
    }
    
    int elem_size = get_type_size(&element_type);
    int offset_reg = start_val;
    if (elem_size > 1) {
      int mul_res = next_reg();
      printf("  %%t%d =w mul %%t%d, %d\n", mul_res, start_val, elem_size);
      set_reg_type(mul_res, 'w');
      offset_reg = mul_res;
    }
    int ext_res = next_reg();
    printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
    set_reg_type(ext_res, 'l');
    
    int start_ptr = next_reg();
    printf("  %%t%d =l add %%t%d, %%t%d\n", start_ptr, base_ptr, ext_res);
    set_reg_type(start_ptr, 'l');
    
    int dst_ptr = next_reg();
    printf("  %%t%d =l add %%t%d, 8\n", dst_ptr, tmp_slice);
    set_reg_type(dst_ptr, 'l');
    printf("  storel %%t%d, %%t%d\n", start_ptr, dst_ptr);
    
    return tmp_slice;
}

/// Emits QBE IR for assignment (`lhs = rhs`), including struct and slice aggregate copies.
int gen_assign(Node* node) {
    Type lt;
    get_expr_type(node.lhs, &lt);
    if (is_delegate_type(&lt)) {
      if (node.rhs.kind == NodeKind.NK_lambda) {
        fill_untyped_lambda_params_from_ft(node.rhs, get_fn_type(lt.fn_type_id));
      }
      int lhs_addr = gen_addr(node.lhs);
      emit_delegate_into_slot(lhs_addr, node.rhs);
      return lhs_addr;
    }
    if ((lt.ptr_depth == 0 && find_struct(lt.name)) || lt.is_slice) {
      int lhs_addr = gen_addr(node.lhs);
      int rhs_addr;
      if (lt.is_slice) {
        rhs_addr = gen_slice_addr(node.rhs);
      } else if (node.rhs.kind == NodeKind.NK_slice || node.rhs.kind == NodeKind.NK_ternary || node.rhs.kind == NodeKind.NK_funcall) {
        rhs_addr = gen(node.rhs);
      } else {
        rhs_addr = gen_addr(node.rhs);
      }
      if (lt.is_slice) {
        int len_reg = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", len_reg, rhs_addr);
        set_reg_type(len_reg, 'l');
        printf("  storel %%t%d, %%t%d\n", len_reg, lhs_addr);
        
        int ptr_src = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_src, rhs_addr);
        set_reg_type(ptr_src, 'l');
        int ptr_val = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
        set_reg_type(ptr_val, 'l');
        
        int ptr_dst = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, lhs_addr);
        set_reg_type(ptr_dst, 'l');
        printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
      } else {
        copy_struct_members(lt.name, lhs_addr, rhs_addr);
      }
      return rhs_addr;
    } else {
      int rhs = gen(node.rhs);
      int lhs_addr = gen_addr(node.lhs);
      emit_store(rhs, lhs_addr, &lt);
      return rhs;
    }
}

/// Emits QBE IR for a local variable declaration, initializer, and RAII registration.
/// Returns true if `st` or any nested struct field declares an explicit default initializer.
bool struct_has_default_init(StructType* st) {
  if (!st) return false;
  for (int i = 0; i < st.members_count; i++) {
    if (st.members[i].default_init != null) return true;
    Type* mt = &st.members[i].type;
    if (mt.ptr_depth == 0 && mt.array_dims == 0 && !mt.is_slice && mt.name != null) {
      StructType* sub = find_struct(mt.name);
      if (sub && sub != st && struct_has_default_init(sub)) return true;
    }
  }
  return false;
}

/// Emits field default initializers for a local struct allocated at `base_addr`.
void emit_struct_default_init(StructType* st, int base_addr) {
  char at = qbe_address_type();
  for (int i = 0; i < st.members_count; i++) {
    Member* m = &st.members[i];
    int m_addr = next_reg();
    printf("  %%t%d =%c add %%t%d, %d\n", m_addr, at, base_addr, m.offset);
    set_reg_type(m_addr, at);
    if (m.default_init != null) {
      int v = gen(m.default_init);
      emit_store(v, m_addr, &m.type);
    } else if (m.type.ptr_depth == 0 && m.type.array_dims == 0 && !m.type.is_slice && m.type.name != null) {
      StructType* sub = find_struct(m.type.name);
      if (sub && sub != st) {
        emit_struct_default_init(sub, m_addr);
      } else if (!sub && strcmp(m.type.name, "float") != 0 && strcmp(m.type.name, "double") != 0) {
        int z = next_reg();
        printf("  %%t%d =w copy 0\n", z);
        set_reg_type(z, 'w');
        emit_store(z, m_addr, &m.type);
      }
    } else if (m.type.ptr_depth > 0 && m.type.array_dims == 0) {
      int z = next_reg();
      printf("  %%t%d =%c copy 0\n", z, at);
      set_reg_type(z, at);
      emit_store(z, m_addr, &m.type);
    }
  }
}

/// If `src` evaluates to a struct defining `alias this` and `dst_t` is a different type, wraps `src` in `src.<alias_this>`.
Node* unwrap_alias_this(Node* src, Type* dst_t) {
  if (!src || !dst_t || !dst_t.name) return src;
  Type st_t;
  get_expr_type(src, &st_t);
  if (st_t.ptr_depth != 0 || st_t.array_dims != 0 || st_t.is_slice || !st_t.name) return src;
  if (strcmp(st_t.name, dst_t.name) == 0 && dst_t.ptr_depth == 0 && dst_t.array_dims == 0 && !dst_t.is_slice) return src;
  StructType* st = find_struct(st_t.name);
  if (!st || !st.alias_this_member) return src;
  Node* dot = new_node(NodeKind.NK_dot);
  dot.lhs = src;
  dot.ident = make_synth_token(TokenKind.TK_identifier, st.alias_this_member);
  return dot;
}

int gen_var_decl(Node* node) {
    if (node.is_static) {
      return 0;
    }
    if (node.lhs) {
      Type t;
      get_local_type(node.ident, &t);
      if (is_delegate_type(&t)) {
        if (node.lhs.kind == NodeKind.NK_lambda) {
          fill_untyped_lambda_params_from_ft(node.lhs, get_fn_type(t.fn_type_id));
        }
        char at = qbe_address_type();
        int lhs_addr = next_reg();
        printf("  %%t%d =%c copy %%%.*s_addr\n", lhs_addr, at, node.ident.len, node.ident.str);
        set_reg_type(lhs_addr, at);
        emit_delegate_into_slot(lhs_addr, node.lhs);
        return lhs_addr;
      }
      if (t.is_ref) {
        char address_type = qbe_address_type();
        int lhs_addr = next_reg();
        printf("  %%t%d =%c copy %%%.*s_addr\n", lhs_addr, address_type, node.ident.len, node.ident.str);
        set_reg_type(lhs_addr, address_type);
        int rhs = gen(node.lhs);
        if (target_layout == TargetLayout.Wasm32) {
          printf("  storew %%t%d, %%t%d\n", rhs, lhs_addr);
        } else {
          char val_type = get_reg_type(rhs);
          if (val_type == 'w') {
            int ext_res = next_reg();
            printf("  %%t%d =l extsw %%t%d\n", ext_res, rhs);
            set_reg_type(ext_res, 'l');
            rhs = ext_res;
          }
          printf("  storel %%t%d, %%t%d\n", rhs, lhs_addr);
        }
        return rhs;
      }
      Node lvar_node;
      lvar_node.kind = NodeKind.NK_lvar;
      lvar_node.ident = node.ident;
      int lhs_addr = gen_addr(&lvar_node);
      if ((t.ptr_depth == 0 && find_struct(t.name)) || t.is_slice) {
        int rhs_addr;
        if (t.is_slice && node.lhs.kind == NodeKind.NK_str_literal) {
          rhs_addr = emit_str_literal_slice(node.lhs);
        } else if (node.lhs.kind == NodeKind.NK_slice || node.lhs.kind == NodeKind.NK_ternary || node.lhs.kind == NodeKind.NK_funcall) {
          rhs_addr = gen(node.lhs);
        } else {
          rhs_addr = gen_addr(node.lhs);
        }
        if (t.is_slice) {
          int len_reg = next_reg();
          printf("  %%t%d =l loadl %%t%d\n", len_reg, rhs_addr);
          set_reg_type(len_reg, 'l');
          printf("  storel %%t%d, %%t%d\n", len_reg, lhs_addr);
          
          int ptr_src = next_reg();
          printf("  %%t%d =l add %%t%d, 8\n", ptr_src, rhs_addr);
          set_reg_type(ptr_src, 'l');
          int ptr_val = next_reg();
          printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
          set_reg_type(ptr_val, 'l');
          
          int ptr_dst = next_reg();
          printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, lhs_addr);
          set_reg_type(ptr_dst, 'l');
          printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
        } else {
          copy_struct_members(t.name, lhs_addr, rhs_addr);
        }
        return rhs_addr;
      } else {
        int rhs = gen(unwrap_alias_this(node.lhs, &t));
        emit_store(rhs, lhs_addr, &t);
        return rhs;
      }
    }
    Type dt;
    get_local_type(node.ident, &dt);
    if (dt.ptr_depth == 0 && dt.array_dims == 0 && !dt.is_slice && dt.name != null) {
      StructType* st = find_struct(dt.name);
      if (st && (!st.is_union || struct_has_default_init(st))) {
        Node lvar_node;
        lvar_node.kind = NodeKind.NK_lvar;
        lvar_node.ident = node.ident;
        int lhs_addr = gen_addr(&lvar_node);
        emit_struct_default_init(st, lhs_addr);
      }
    }
    return 0;
}

/// Emits QBE IR for explicit `cast(T) expr` integer, float, and pointer conversions.
int gen_cast(Node* node) {
    int lhs = gen(node.lhs);
    char tgt_char = qbe_type_for_type(&node.type);
    char src_char = get_reg_type(lhs);
    if (src_char != 'w' && src_char != 'l' && src_char != 's' && src_char != 'd') {
      src_char = 'w';
    }
    int res = next_reg();
    if (tgt_char == src_char) {
      if (tgt_char == 'w' && node.type.ptr_depth == 0) {
        if (strcmp(node.type.name, "byte") == 0) {
          printf("  %%t%d =w extsb %%t%d\n", res, lhs);
        } else if (strcmp(node.type.name, "ubyte") == 0 || strcmp(node.type.name, "char") == 0) {
          printf("  %%t%d =w extub %%t%d\n", res, lhs);
        } else if (strcmp(node.type.name, "short") == 0) {
          printf("  %%t%d =w extsh %%t%d\n", res, lhs);
        } else if (strcmp(node.type.name, "ushort") == 0 || strcmp(node.type.name, "wchar") == 0) {
          printf("  %%t%d =w extuh %%t%d\n", res, lhs);
        } else {
          printf("  %%t%d =%c copy %%t%d\n", res, tgt_char, lhs);
        }
      } else {
        printf("  %%t%d =%c copy %%t%d\n", res, tgt_char, lhs);
      }
    } else if (src_char == 's' && tgt_char == 'd') {
      printf("  %%t%d =d exts %%t%d\n", res, lhs);
    } else if (src_char == 'd' && tgt_char == 's') {
      printf("  %%t%d =s truncd %%t%d\n", res, lhs);
    } else if ((src_char == 'w' || src_char == 'l') && (tgt_char == 's' || tgt_char == 'd')) {
      if (src_char == 'w') {
        printf("  %%t%d =%c swtof %%t%d\n", res, tgt_char, lhs);
      } else {
        printf("  %%t%d =%c sltof %%t%d\n", res, tgt_char, lhs);
      }
    } else if ((src_char == 's' || src_char == 'd') && (tgt_char == 'w' || tgt_char == 'l')) {
      if (src_char == 's') {
        printf("  %%t%d =%c stosi %%t%d\n", res, tgt_char, lhs);
      } else {
        printf("  %%t%d =%c dtosi %%t%d\n", res, tgt_char, lhs);
      }
    } else if (tgt_char == 'l') {
      Type src_t;
      get_expr_type(node.lhs, &src_t);
      if (is_unsigned_type(&src_t)) {
        printf("  %%t%d =l extuw %%t%d\n", res, lhs);
      } else {
        printf("  %%t%d =l extsw %%t%d\n", res, lhs);
      }
    } else {
      printf("  %%t%d =w copy %%t%d\n", res, lhs);
      if (node.type.ptr_depth == 0) {
        if (strcmp(node.type.name, "byte") == 0) {
          int res2 = next_reg();
          printf("  %%t%d =w extsb %%t%d\n", res2, res);
          res = res2;
        } else if (strcmp(node.type.name, "ubyte") == 0 || strcmp(node.type.name, "char") == 0) {
          int res2 = next_reg();
          printf("  %%t%d =w extub %%t%d\n", res2, res);
          res = res2;
        } else if (strcmp(node.type.name, "short") == 0) {
          int res2 = next_reg();
          printf("  %%t%d =w extsh %%t%d\n", res2, res);
          res = res2;
        } else if (strcmp(node.type.name, "ushort") == 0 || strcmp(node.type.name, "wchar") == 0) {
          int res2 = next_reg();
          printf("  %%t%d =w extuh %%t%d\n", res2, res);
          res = res2;
        }
      }
    }
    set_reg_type(res, tgt_char);
    return res;
}

/// Emits active RAII/`scope(exit)` cleanups followed by the QBE `ret` instruction.
int gen_return(Node* node) {
    bool is_void_fn = !current_fn.return_type.is_ref && current_fn.return_type.ptr_depth == 0 &&
                      !current_fn.return_type.is_slice && current_fn.return_type.name != null &&
                      strcmp(current_fn.return_type.name, "void") == 0;
    if (node.lhs && !is_void_fn) {
      Node* ret_expr = current_fn.return_type.is_ref ? node.lhs : unwrap_alias_this(node.lhs, &current_fn.return_type);
      bool is_struct_ret = !current_fn.return_type.is_ref && current_fn.return_type.ptr_depth == 0 &&
                           !current_fn.return_type.is_slice && current_fn.return_type.name != null &&
                           find_struct(current_fn.return_type.name) != null;
      int lhs = 0;
      bool is_this_ret = ret_expr.kind == NodeKind.NK_lvar && ret_expr.ident != null &&
                         ret_expr.ident.len == 4 && strncmp(ret_expr.ident.str, "this", 4) == 0;
      if (current_fn.return_type.is_slice) {
        lhs = gen_slice_addr(ret_expr);
      } else if (current_fn.return_type.is_ref ||
                 (is_struct_ret && !is_this_ret && ret_expr.kind != NodeKind.NK_funcall && ret_expr.kind != NodeKind.NK_ternary)) {
        lhs = gen_addr(ret_expr);
      } else {
        lhs = gen(ret_expr);
      }
      char lhs_type = get_reg_type(lhs);
      char fn_ret_type = qbe_type_for_type(&current_fn.return_type);
      if (fn_ret_type == 'l' && lhs_type == 'w') {
        int ext_res = next_reg();
        Type ret_expr_t;
        get_expr_type(node.lhs, &ret_expr_t);
        if (is_unsigned_type(&ret_expr_t)) {
          printf("  %%t%d =l extuw %%t%d\n", ext_res, lhs);
        } else {
          printf("  %%t%d =l extsw %%t%d\n", ext_res, lhs);
        }
        set_reg_type(ext_res, 'l');
        lhs = ext_res;
      } else if (fn_ret_type == 'w' && lhs_type == 'l') {
        int trunc_res = next_reg();
        printf("  %%t%d =w copy %%t%d\n", trunc_res, lhs);
        set_reg_type(trunc_res, 'w');
        lhs = trunc_res;
      }
      
      for (int i = active_raii_stack_count - 1; i >= 0; i--) {
        Node* cleanup_node = active_raii_stack[i];
        if (cleanup_node.kind == NodeKind.NK_scope_exit) {
          gen(cleanup_node.lhs);
        } else {
          Node lvar;
          lvar.kind = NodeKind.NK_lvar;
          lvar.ident = cleanup_node.ident;
          emit_destructor_call(&lvar);
        }
      }
      
      printf("  ret %%t%d\n", lhs);
      return lhs;
    } else {
      if (node.lhs && is_void_fn) {
        gen(node.lhs);
      }
      for (int i = active_raii_stack_count - 1; i >= 0; i--) {
        Node* cleanup_node = active_raii_stack[i];
        if (cleanup_node.kind == NodeKind.NK_scope_exit) {
          gen(cleanup_node.lhs);
        } else {
          Node lvar;
          lvar.kind = NodeKind.NK_lvar;
          lvar.ident = cleanup_node.ident;
          emit_destructor_call(&lvar);
        }
      }
      
      printf("  ret\n");
      return 0;
    }
}

/// Emits the QBE dispatch chain and body for an integer or string `switch` statement.
int gen_switch(Node* node) {
    int label_id = next_reg();
    Type cond_t;
    get_expr_type(node.lhs, &cond_t);
    int cond;
    if (cond_t.is_slice) {
      cond = gen_slice_addr(node.lhs);
    } else {
      cond = gen(node.lhs);
    }
    
    int[100] case_vals;
    const(Token)*[100] case_strs;
    int case_count = 0;
    bool has_default = false;
    
    if (node.rhs && node.rhs.kind == NodeKind.NK_block) {
      for (NodeList* curr = &node.rhs.statements; curr && curr.value; curr = curr.next) {
        if (curr.value.kind == NodeKind.NK_case_) {
          if (curr.value.ident != null) {
            curr.value.val = case_count;
            case_strs[case_count] = curr.value.ident;
          } else {
            case_strs[case_count] = null;
          }
          case_vals[case_count] = curr.value.val;
          case_count++;
        } else if (curr.value.kind == NodeKind.NK_default_) {
          has_default = true;
        }
      }
    }
    
    char at = qbe_address_type();
    for (int i = 0; i < case_count; i++) {
      int comp = next_reg();
      if (case_strs[i] != null) {
        int sid = add_string_literal(case_strs[i]);
        int sreg = next_reg();
        printf("  %%t%d =%c copy $str%d\n", sreg, at, sid);
        set_reg_type(sreg, at);
        int cmp_res = next_reg();
        if (cond_t.is_slice) {
          int clen = cast(int) strlen(string_pool[sid]);
          int cid = next_reg();
          int cslot = next_reg();
          printf("  %%t%d =%c alloc4 4\n", cslot, at);
          set_reg_type(cslot, at);
          printf("  storew 0, %%t%d\n", cslot);
          int slen = next_reg();
          printf("  %%t%d =%c load%c %%t%d\n", slen, at, at, cond);
          set_reg_type(slen, at);
          int leq = next_reg();
          printf("  %%t%d =w ceq%c %%t%d, %d\n", leq, at, slen, clen);
          set_reg_type(leq, 'w');
          printf("  jnz %%t%d, @sw_mc_%d, @sw_mc_end_%d\n", leq, cid, cid);
          printf("@sw_mc_%d\n", cid);
          if (clen == 0) {
            printf("  storew 1, %%t%d\n", cslot);
          } else {
            int ptr_off = next_reg();
            printf("  %%t%d =%c add %%t%d, %d\n", ptr_off, at, cond, target_pointer_size());
            set_reg_type(ptr_off, at);
            int sptr = next_reg();
            printf("  %%t%d =%c load%c %%t%d\n", sptr, at, at, ptr_off);
            set_reg_type(sptr, at);
            printf("  %%t%d =w call $memcmp(%c %%t%d, %c %%t%d, %c %d)\n", cmp_res, at, sptr, at, sreg, at, clen);
            set_reg_type(cmp_res, 'w');
            int meq = next_reg();
            printf("  %%t%d =w ceqw %%t%d, 0\n", meq, cmp_res);
            set_reg_type(meq, 'w');
            printf("  storew %%t%d, %%t%d\n", meq, cslot);
          }
          printf("@sw_mc_end_%d\n", cid);
          printf("  %%t%d =w loadw %%t%d\n", comp, cslot);
        } else {
          printf("  %%t%d =w call $strcmp(%c %%t%d, %c %%t%d)\n", cmp_res, at, cond, at, sreg);
          set_reg_type(cmp_res, 'w');
          printf("  %%t%d =w ceqw %%t%d, 0\n", comp, cmp_res);
        }
      } else {
        printf("  %%t%d =w ceqw %%t%d, %d\n", comp, cond, case_vals[i]);
      }
      set_reg_type(comp, 'w');
      
      int branch_label = next_reg();
      if (i == case_count - 1) {
        if (has_default) {
          printf("  jnz %%t%d, @switch%d_case_%d, @switch%d_default\n", comp, label_id, case_vals[i], label_id);
        } else {
          printf("  jnz %%t%d, @switch%d_case_%d, @switch_end%d\n", comp, label_id, case_vals[i], label_id);
        }
      } else {
        printf("  jnz %%t%d, @switch%d_case_%d, @switch%d_check%d\n", comp, label_id, case_vals[i], label_id, branch_label);
        printf("@switch%d_check%d\n", label_id, branch_label);
      }
    }
    
    if (case_count == 0) {
      if (has_default) {
        printf("  jmp @switch%d_default\n", label_id);
      } else {
        printf("  jmp @switch_end%d\n", label_id);
      }
    }
    
    push_loop('s', label_id);
    int body_val = gen(node.rhs);
    pop_loop();
    
    printf("@switch_end%d\n", label_id);
    return body_val;
}

/// Emits QBE IR for a lexical `{ ... }` block, running block-scoped RAII/`scope(exit)` cleanups on exit.
int gen_block(Node* node) {
    int ret = 0;
    bool dead = false;
    int stack_base = active_raii_stack_count;
    
    NodeList* stmts = &node.statements;
    while (stmts) {
      if (stmts.value) {
        if (stmts.value.kind == NodeKind.NK_case_ || stmts.value.kind == NodeKind.NK_default_ || stmts.value.kind == NodeKind.NK_label) {
          dead = false;
        }
        if (!dead) {
          ret = gen(stmts.value);
          
          if (stmts.value.kind == NodeKind.NK_var_decl) {
            Type t;
            get_local_type(stmts.value.ident, &t);
            if (!t.is_ref && t.ptr_depth == 0 && t.array_dims == 0 && !t.is_slice && find_destructor(t.name)) {
              assert(active_raii_stack_count < MAX_ACTIVE_RAII, "active_raii_stack overflow");
              active_raii_stack[active_raii_stack_count++] = stmts.value;
            }
          }
          
          if (ends_with_return(stmts.value)) {
            dead = true;
          }
        }
      }
      stmts = stmts.next;
    }
    
    while (active_raii_stack_count > stack_base) {
      Node* cleanup_node = active_raii_stack[--active_raii_stack_count];
      if (!dead) {
        if (cleanup_node.kind == NodeKind.NK_scope_exit) {
          gen(cleanup_node.lhs);
        } else {
          Node lvar;
          lvar.kind = NodeKind.NK_lvar;
          lvar.ident = cleanup_node.ident;
          emit_destructor_call(&lvar);
        }
      }
    }
    
    return ret;
}

/// Emits a complete QBE `function` definition, parameter prologue, local stack allocations, and epilogue.
int gen_defun(Node* node) {
    if (node.is_decl_only || node.is_ctfe_only) {
      return 0;
    }
    current_fn = node;
    
    reg_counter = 0;
    active_raii_stack_count = 0;
    
    locals_count = 0;
    pending_static_locals_count = 0;
    for (int i = 0; node.params[i]; ++i) {
      add_local(node.params[i], &node.params_types[i]);
    }
    collect_locals(node.then);
    
    const(char)* ret_type_str = "w";
    bool returns_void = node.return_type.ptr_depth == 0 && !node.return_type.is_ref &&
      strcmp(node.return_type.name, "void") == 0;
    char ret_c = qbe_type_for_type(&node.return_type);
    if (ret_c == 'l') ret_type_str = "l";
    else if (ret_c == 's') ret_type_str = "s";
    else if (ret_c == 'd') ret_type_str = "d";
    if (returns_void) {
      printf("export function $%s(", node.mangled_name);
    } else {
      printf("export function %s $%s(", ret_type_str, node.mangled_name);
    }
    for (int i = 0; node.params[i]; ++i) {
      const(Token)* p = node.params[i];
      Type t = node.params_types[i];
      const(char)* t_str = "w";
      if (t.is_slice || (t.name != null && find_struct(t.name) != null)) {
        t_str = target_layout == TargetLayout.Wasm32 ? "w" : "l";
      } else {
        char pc = qbe_type_for_type(&t);
        if (pc == 'l') t_str = "l";
        else if (pc == 's') t_str = "s";
        else if (pc == 'd') t_str = "d";
      }
      printf("%s %%%.*s", t_str, p.len, p.str);
      if (node.params[i + 1]) {
        printf(", ");
      }
    }
    if (node.is_variadic) {
      printf(", ...");
    }
    printf(") {\n@%.*s\n", node.ident.len, node.ident.str);
    
    // Emit stack allocations for all variables and parameters
    for (int i = 0; i < locals_count; ++i) {
      if (locals[i].static_label != null) continue;
      Type t = locals[i].type;
      int size = t.is_ref ? target_pointer_size() : get_type_size(&t);
      int align_ = t.is_ref ? target_pointer_size() : get_type_alignment(&t);
      int qbe_align = 4;
      if (align_ > 8) qbe_align = 16;
      else if (align_ > 4) qbe_align = 8;
      printf("  %%%.*s_addr =%c alloc%d %d\n", cast(int)strlen(locals[i].name), locals[i].name, qbe_address_type(), qbe_align, size);
    }
    
    // Store incoming parameters into stack slots
    for (int i = 0; node.params[i]; ++i) {
      const(Token)* p = node.params[i];
      Type t = node.params_types[i];
      if (!is_delegate_type(&t) && (t.is_ref || t.ptr_depth > 0 || t.fn_type_id > 0)) {
        printf(target_layout == TargetLayout.Wasm32 ?
            "  storew %%%.*s, %%%.*s_addr\n" :
            "  storel %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
      } else if (t.is_slice) {
        int dst_addr = next_reg();
        printf("  %%t%d =%c copy %%%.*s_addr\n", dst_addr, qbe_address_type(), p.len, p.str);
        set_reg_type(dst_addr, qbe_address_type());
        int src_addr = next_reg();
        printf("  %%t%d =%c copy %%%.*s\n", src_addr, qbe_address_type(), p.len, p.str);
        set_reg_type(src_addr, qbe_address_type());

        int len_reg = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", len_reg, src_addr);
        set_reg_type(len_reg, 'l');
        printf("  storel %%t%d, %%t%d\n", len_reg, dst_addr);

        int ptr_src = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_src, src_addr);
        set_reg_type(ptr_src, 'l');
        int ptr_val = next_reg();
        printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
        set_reg_type(ptr_val, 'l');

        int ptr_dst = next_reg();
        printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, dst_addr);
        set_reg_type(ptr_dst, 'l');
        printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
      } else if (is_delegate_type(&t)) {
        char at = qbe_address_type();
        int dst_addr = next_reg();
        printf("  %%t%d =%c copy %%%.*s_addr\n", dst_addr, at, p.len, p.str);
        set_reg_type(dst_addr, at);
        int src_addr = next_reg();
        printf("  %%t%d =%c copy %%%.*s\n", src_addr, at, p.len, p.str);
        set_reg_type(src_addr, at);
        emit_copy_two_words(dst_addr, src_addr);
      } else if (t.name != null && find_struct(t.name) != null) {
        int dst_addr = next_reg();
        printf("  %%t%d =%c copy %%%.*s_addr\n", dst_addr, qbe_address_type(), p.len, p.str);
        set_reg_type(dst_addr, qbe_address_type());
        int src_addr = next_reg();
        printf("  %%t%d =%c copy %%%.*s\n", src_addr, qbe_address_type(), p.len, p.str);
        set_reg_type(src_addr, qbe_address_type());
        copy_struct_members(t.name, dst_addr, src_addr);
      } else if (strcmp(t.name, "double") == 0) {
        printf("  stored %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
      } else if (strcmp(t.name, "float") == 0) {
        printf("  stores %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
      } else if (is_64bit_int_type(&t)) {
        printf("  storel %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
      } else if (get_type_size(&t) == 1) {
        printf("  storeb %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
      } else if (get_type_size(&t) == 2) {
        printf("  storeh %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
      } else {
        printf("  storew %%%.*s, %%%.*s_addr\n", p.len, p.str, p.len, p.str);
      }
    }
    
    gen(node.then);
    if (!ends_with_return(node.then)) {
      printf("  ret\n");
    }
    printf("}\n");
    flush_deferred_lambdas();
    for (int i = 0; i < pending_static_locals_count; ++i) {
      Node* snode = pending_static_locals[i];
      const(char)* slabel = pending_static_labels[i];
      int ssize = get_type_size(&snode.type);
      printf("data $%s = ", slabel);
      if (snode.lhs) {
        if (snode.lhs.kind == NodeKind.NK_num ||
            (snode.lhs.kind == NodeKind.NK_sub && snode.lhs.lhs && snode.lhs.rhs &&
             snode.lhs.lhs.kind == NodeKind.NK_num && snode.lhs.rhs.kind == NodeKind.NK_num)) {
          int init_val = (snode.lhs.kind == NodeKind.NK_num) ? snode.lhs.val : (snode.lhs.lhs.val - snode.lhs.rhs.val);
          char c = 'w';
          if (snode.type.ptr_depth > 0 || snode.type.fn_type_id > 0) {
            c = qbe_address_type();
          } else if (is_64bit_int_type(&snode.type)) {
            c = 'l';
          } else if (ssize == 1) {
            c = 'b';
          } else if (ssize == 2) {
            c = 'h';
          }
          printf("{ %c %d }\n", c, init_val);
        } else if (snode.lhs.kind == NodeKind.NK_float_num) {
          char c = (strcmp(snode.type.name, "float") == 0) ? 's' : 'd';
          int lit_len = snode.lhs.ident.len;
          if (lit_len > 0 && (snode.lhs.ident.str[lit_len - 1] == 'f' || snode.lhs.ident.str[lit_len - 1] == 'F')) {
            lit_len--;
          }
          printf("{ %c %c_%.*s }\n", c, c, lit_len, snode.lhs.ident.str);
        } else {
          printf("{ z %d }\n", ssize);
        }
      } else {
        printf("{ z %d }\n", ssize);
      }
    }
    return 0;
}

/// Emits QBE IR for `+`, including pointer arithmetic scaling.
int gen_add(Node* node) {
    Type lt; get_expr_type(node.lhs, &lt);
    Type rt; get_expr_type(node.rhs, &rt);
    if (lt.ptr_depth > 0) {
      int l = gen(node.lhs);
      int r = gen(node.rhs);
      Type tmp_type;
      tmp_type.name = lt.name;
      tmp_type.ptr_depth = lt.ptr_depth - 1;
      tmp_type.array_dims = 0;
      tmp_type.is_slice = false;
      tmp_type.is_ref = false;
      tmp_type.fn_type_id = lt.fn_type_id;
      int scale = get_type_size(&tmp_type);
      int offset_reg = r;
      if (scale > 1) {
        int mul_res = next_reg();
        printf("  %%t%d =w mul %%t%d, %d\n", mul_res, r, scale);
        offset_reg = mul_res;
      }
      int add_res = next_reg();
      if (target_layout == TargetLayout.Wasm32) {
        printf("  %%t%d =w add %%t%d, %%t%d\n", add_res, l, offset_reg);
        set_reg_type(add_res, 'w');
      } else {
        int ext_res = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
        printf("  %%t%d =l add %%t%d, %%t%d\n", add_res, l, ext_res);
        set_reg_type(add_res, 'l');
      }
      return add_res;
    }
    if (rt.ptr_depth > 0) {
      int l = gen(node.lhs);
      int r = gen(node.rhs);
      Type tmp_type;
      tmp_type.name = rt.name;
      tmp_type.ptr_depth = rt.ptr_depth - 1;
      tmp_type.array_dims = 0;
      tmp_type.is_slice = false;
      tmp_type.is_ref = false;
      tmp_type.fn_type_id = rt.fn_type_id;
      int scale = get_type_size(&tmp_type);
      int offset_reg = l;
      if (scale > 1) {
        int mul_res = next_reg();
        printf("  %%t%d =w mul %%t%d, %d\n", mul_res, l, scale);
        offset_reg = mul_res;
      }
      int add_res = next_reg();
      if (target_layout == TargetLayout.Wasm32) {
        printf("  %%t%d =w add %%t%d, %%t%d\n", add_res, r, offset_reg);
        set_reg_type(add_res, 'w');
      } else {
        int ext_res = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
        printf("  %%t%d =l add %%t%d, %%t%d\n", add_res, r, ext_res);
        set_reg_type(add_res, 'l');
      }
      return add_res;
    }
    return gen_binop(node, "add");
}

/// Emits QBE IR for `-`, including pointer subtraction and pointer difference.
int gen_sub(Node* node) {
    Type lt; get_expr_type(node.lhs, &lt);
    Type rt; get_expr_type(node.rhs, &rt);
    if (lt.ptr_depth > 0 && rt.ptr_depth > 0) {
      int l = gen(node.lhs);
      int r = gen(node.rhs);
      int sub_res = next_reg();
      printf(target_layout == TargetLayout.Wasm32 ?
          "  %%t%d =w sub %%t%d, %%t%d\n" :
          "  %%t%d =l sub %%t%d, %%t%d\n", sub_res, l, r);
      Type tmp_type;
      tmp_type.name = lt.name;
      tmp_type.ptr_depth = lt.ptr_depth - 1;
      tmp_type.array_dims = 0;
      tmp_type.is_slice = false;
      tmp_type.is_ref = false;
      tmp_type.fn_type_id = lt.fn_type_id;
      int scale = get_type_size(&tmp_type);
      int div_res = sub_res;
      if (scale > 1) {
        div_res = next_reg();
        printf(target_layout == TargetLayout.Wasm32 ?
            "  %%t%d =w div %%t%d, %d\n" :
            "  %%t%d =l div %%t%d, %d\n", div_res, sub_res, scale);
      }
      if (target_layout == TargetLayout.Wasm32) {
        set_reg_type(div_res, 'w');
        return div_res;
      }
      int copy_res = next_reg();
      printf("  %%t%d =w copy %%t%d\n", copy_res, div_res);
      set_reg_type(copy_res, 'w');
      return copy_res;
    }
    if (lt.ptr_depth > 0) {
      int l = gen(node.lhs);
      int r = gen(node.rhs);
      Type tmp_type;
      tmp_type.name = lt.name;
      tmp_type.ptr_depth = lt.ptr_depth - 1;
      tmp_type.array_dims = 0;
      tmp_type.is_slice = false;
      tmp_type.is_ref = false;
      tmp_type.fn_type_id = lt.fn_type_id;
      int scale = get_type_size(&tmp_type);
      int offset_reg = r;
      if (scale > 1) {
        int mul_res = next_reg();
        printf("  %%t%d =w mul %%t%d, %d\n", mul_res, r, scale);
        offset_reg = mul_res;
      }
      int sub_res = next_reg();
      if (target_layout == TargetLayout.Wasm32) {
        printf("  %%t%d =w sub %%t%d, %%t%d\n", sub_res, l, offset_reg);
        set_reg_type(sub_res, 'w');
      } else {
        int ext_res = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", ext_res, offset_reg);
        printf("  %%t%d =l sub %%t%d, %%t%d\n", sub_res, l, ext_res);
        set_reg_type(sub_res, 'l');
      }
      return sub_res;
    }
    return gen_binop(node, "sub");
}

/// Emits QBE IR for `cond ? then : else` with short-circuit evaluation.
int gen_ternary(Node* node) {
    Type t;
    get_expr_type(node, &t);
    int size = get_type_size(&t);
    
    if (size <= 8) {
      char c = qbe_type_for_type(&t);
      
      int cond = gen(node.cond);
      int label_id = next_reg();
      printf("  jnz %%t%d, @ternary_then%d, @ternary_else%d\n", cond, label_id, label_id);
      
      printf("@ternary_then%d\n", label_id);
      sprintf(last_label.ptr, "@ternary_then%d", label_id);
      int val_then = gen(node.then);
      if (c == 'l' && get_reg_type(val_then) == 'w') {
        int wr = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", wr, val_then);
        set_reg_type(wr, 'l');
        val_then = wr;
      }
      char[128] then_pred;
      strcpy(then_pred.ptr, last_label.ptr);
      printf("  jmp @ternary_end%d\n", label_id);
      
      printf("@ternary_else%d\n", label_id);
      sprintf(last_label.ptr, "@ternary_else%d", label_id);
      int val_else = gen(node.else_);
      if (c == 'l' && get_reg_type(val_else) == 'w') {
        int wr = next_reg();
        printf("  %%t%d =l extsw %%t%d\n", wr, val_else);
        set_reg_type(wr, 'l');
        val_else = wr;
      }
      char[128] else_pred;
      strcpy(else_pred.ptr, last_label.ptr);
      printf("  jmp @ternary_end%d\n", label_id);
      
      printf("@ternary_end%d\n", label_id);
      sprintf(last_label.ptr, "@ternary_end%d", label_id);
      int res = next_reg();
      printf("  %%t%d =%c phi %s %%t%d, %s %%t%d\n", res, c, then_pred.ptr, val_then, else_pred.ptr, val_else);
      set_reg_type(res, c);
      return res;
    }
    
    int align_ = get_type_alignment(&t);
    int qbe_align = 4;
    if (align_ > 8) qbe_align = 16;
    else if (align_ > 4) qbe_align = 8;
    
    int addr = next_reg();
    printf("  %%t%d =l alloc%d %d\n", addr, qbe_align, size);
    set_reg_type(addr, 'l');
    
    int cond = gen(node.cond);
    int label_id = next_reg();
    printf("  jnz %%t%d, @ternary_then%d, @ternary_else%d\n", cond, label_id, label_id);
    
    printf("@ternary_then%d\n", label_id);
    if (size == 16 && t.is_slice) {
      int val_addr;
      if (node.then.kind == NodeKind.NK_slice) val_addr = gen(node.then);
      else val_addr = gen_addr(node.then);
      int len_reg = next_reg();
      printf("  %%t%d =l loadl %%t%d\n", len_reg, val_addr);
      set_reg_type(len_reg, 'l');
      printf("  storel %%t%d, %%t%d\n", len_reg, addr);
      int ptr_src = next_reg();
      printf("  %%t%d =l add %%t%d, 8\n", ptr_src, val_addr);
      set_reg_type(ptr_src, 'l');
      int ptr_val = next_reg();
      printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
      set_reg_type(ptr_val, 'l');
      int ptr_dst = next_reg();
      printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, addr);
      set_reg_type(ptr_dst, 'l');
      printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
    } else if (size > 8) {
      int val_addr = gen_addr(node.then);
      copy_struct_members(t.name, addr, val_addr);
    } else {
      int val = gen(node.then);
      emit_store(val, addr, &t);
    }
    printf("  jmp @ternary_end%d\n", label_id);
    
    printf("@ternary_else%d\n", label_id);
    if (size == 16 && t.is_slice) {
      int val_addr;
      if (node.else_.kind == NodeKind.NK_slice) val_addr = gen(node.else_);
      else val_addr = gen_addr(node.else_);
      int len_reg = next_reg();
      printf("  %%t%d =l loadl %%t%d\n", len_reg, val_addr);
      set_reg_type(len_reg, 'l');
      printf("  storel %%t%d, %%t%d\n", len_reg, addr);
      int ptr_src = next_reg();
      printf("  %%t%d =l add %%t%d, 8\n", ptr_src, val_addr);
      set_reg_type(ptr_src, 'l');
      int ptr_val = next_reg();
      printf("  %%t%d =l loadl %%t%d\n", ptr_val, ptr_src);
      set_reg_type(ptr_val, 'l');
      int ptr_dst = next_reg();
      printf("  %%t%d =l add %%t%d, 8\n", ptr_dst, addr);
      set_reg_type(ptr_dst, 'l');
      printf("  storel %%t%d, %%t%d\n", ptr_val, ptr_dst);
    } else if (size > 8) {
      int val_addr = gen_addr(node.else_);
      copy_struct_members(t.name, addr, val_addr);
    } else {
      int val = gen(node.else_);
      emit_store(val, addr, &t);
    }
    printf("  jmp @ternary_end%d\n", label_id);
    
    printf("@ternary_end%d\n", label_id);
    return addr;
}

/// Emits QBE IR for member access, built-in properties (`.sizeof`/`.length`/`.ptr`), and paren-less UFCS.
int gen_dot(Node* node) {
    if (node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
      int res = next_reg();
      Type t;
      get_expr_type(node.lhs, &t);
      printf("  %%t%d =w copy %d\n", res, get_type_size(&t));
      set_reg_type(res, 'w');
      return res;
    }
    Type lt;
    get_expr_type(node.lhs, &lt);
    if (lt.array_dims > 0) {
      if (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0) {
        return gen_addr(node.lhs);
      }
      if (node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) {
        int res = next_reg();
        printf("  %%t%d =w copy %d\n", res, lt.array_sizes[0]);
        set_reg_type(res, 'w');
        return res;
      }
    }
    bool is_slice_prop = lt.is_slice &&
      ((node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) ||
       (node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0));
    bool is_struct_field = false;
    if (!is_slice_prop && lt.name != null) {
      StructType* st = find_struct(lt.name);
      if (st && find_member(st, node.ident) != null) {
        is_struct_field = true;
      }
    }
    if (!is_slice_prop && !is_struct_field) {
      bool is_mem = false;
      FunctionSymbol* ufcs_fs = find_dot_ufcs(node, false, &is_mem);
      if (ufcs_fs) {
        Node call_node;
        call_node.kind = NodeKind.NK_funcall;
        call_node.lhs = node;
        call_node.ident = null;
        call_node.type.name = null;
        call_node.args.value = null;
        call_node.args.next = null;
        return gen(&call_node);
      }
    }
    int addr = gen_addr(node);
    Type t;
    get_expr_type(node, &t);
    return emit_load(addr, &t);
}

/// Emits QBE data section for a global variable declaration.
int gen_gvar_decl(Node* node) {
  if (node.is_extern_c) return 0;
  int size = get_type_size(&node.type);
  printf("data $%.*s = ", node.ident.len, node.ident.str);
  if (!node.lhs) {
    printf("{ z %d }\n", size);
    return 0;
  }
  if (node.lhs.kind == NodeKind.NK_num ||
      (node.lhs.kind == NodeKind.NK_sub && node.lhs.lhs && node.lhs.rhs &&
       node.lhs.lhs.kind == NodeKind.NK_num && node.lhs.rhs.kind == NodeKind.NK_num)) {
    int init_val = (node.lhs.kind == NodeKind.NK_num) ? node.lhs.val : (node.lhs.lhs.val - node.lhs.rhs.val);
    char c = 'w';
    if (node.type.ptr_depth > 0) c = qbe_address_type();
    else if (is_64bit_int_type(&node.type)) c = 'l';
    else if (size == 1) c = 'b';
    else if (size == 2) c = 'h';
    printf("{ %c %d }\n", c, init_val);
  } else if (node.lhs.kind == NodeKind.NK_float_num) {
    char c = (strcmp(node.type.name, "float") == 0) ? 's' : 'd';
    int lit_len = node.lhs.ident.len;
    if (lit_len > 0 && (node.lhs.ident.str[lit_len - 1] == 'f' || node.lhs.ident.str[lit_len - 1] == 'F')) {
      lit_len--;
    }
    printf("{ %c %c_%.*s }\n", c, c, lit_len, node.lhs.ident.str);
  } else {
    printf("{ z %d }\n", size);
  }
  return 0;
}

/// Emits QBE IR for `if (...) ... else ...` control flow.
int gen_if(Node* node) {
  if (node.cond && node.cond.kind == NodeKind.NK_lvar && node.cond.ident &&
      node.cond.ident.len == 6 && strncmp(node.cond.ident.str, "__ctfe", 6) == 0) {
    return node.else_ ? gen(node.else_) : 0;
  }
  if (node.cond && node.cond.kind == NodeKind.NK_logical_not && node.cond.lhs &&
      node.cond.lhs.kind == NodeKind.NK_lvar && node.cond.lhs.ident &&
      node.cond.lhs.ident.len == 6 && strncmp(node.cond.lhs.ident.str, "__ctfe", 6) == 0) {
    return node.then ? gen(node.then) : 0;
  }
  int cond = gen(node.cond);
  int label_id = next_reg();
  printf("  jnz %%t%d, @then%d, @else%d\n", cond, label_id, label_id);
  printf("@then%d\n", label_id);
  int then = gen(node.then);
  if (!ends_with_return(node.then)) printf("  jmp @endif%d\n", label_id);
  printf("@else%d\n", label_id);
  gen(node.else_);
  if (!ends_with_return(node.then) || !ends_with_return(node.else_)) {
    printf("@endif%d\n", label_id);
  }
  return then;
}

/// Emits QBE IR for `while` or `do-while` loop statements.
int gen_while_or_do(Node* node, bool is_do) {
  int label_id = next_reg();
  if (!is_do) {
    printf("@cond%d\n", label_id);
    int cond = gen(node.cond);
    printf("  jnz %%t%d, @body%d, @break%d\n", cond, label_id, label_id);
    printf("@body%d\n", label_id);
    push_loop('w', label_id);
    int then = gen(node.then);
    pop_loop();
    printf("  jmp @cond%d\n", label_id);
    printf("@break%d\n", label_id);
    return then;
  }
  printf("@dobody%d\n", label_id);
  push_loop('d', label_id);
  int then = gen(node.then);
  pop_loop();
  printf("@docond%d\n", label_id);
  int cond = gen(node.cond);
  printf("  jnz %%t%d, @dobody%d, @doend%d\n", cond, label_id, label_id);
  printf("@doend%d\n", label_id);
  return then;
}

/// Emits QBE IR for a `for` loop statement.
int gen_for(Node* node) {
  int label_id = next_reg();
  gen(node.begin);
  printf("@forcond%d\n", label_id);
  if (node.cond) {
    int cond = gen(node.cond);
    printf("  jnz %%t%d, @forthen%d, @forend%d\n", cond, label_id, label_id);
  }
  printf("@forthen%d\n", label_id);
  push_loop('f', label_id);
  gen(node.then);
  pop_loop();
  printf("@forpost%d\n", label_id);
  gen(node.advance);
  printf("  jmp @forcond%d\n", label_id);
  printf("@forend%d\n", label_id);
  return 0;
}

/// Emits QBE IR for short-circuit `&&` (`is_and == true`) or `||` (`is_and == false`).
int gen_logical_short_circuit(Node* node, bool is_and) {
  const(char)* pfx = "or";
  const(char)* sc_lbl = "or_true";
  int sc_val = 1;
  if (is_and) {
    pfx = "and";
    sc_lbl = "and_false";
    sc_val = 0;
  }

  int addr = next_reg();
  printf("  %%t%d =l alloc4 4\n", addr);
  set_reg_type(addr, 'l');

  int label_id = next_reg();
  int l = gen(node.lhs);
  if (is_and) {
    printf("  jnz %%t%d, @%s_eval_b%d, @%s%d\n", l, pfx, label_id, sc_lbl, label_id);
  } else {
    printf("  jnz %%t%d, @%s%d, @%s_eval_b%d\n", l, sc_lbl, label_id, pfx, label_id);
  }

  printf("@%s_eval_b%d\n", pfx, label_id);
  sprintf(last_label.ptr, "@%s_eval_b%d", pfx, label_id);
  int r = gen(node.rhs);
  int r_bool = next_reg();
  printf("  %%t%d =w cnew %%t%d, 0\n", r_bool, r);
  set_reg_type(r_bool, 'w');
  printf("  storew %%t%d, %%t%d\n", r_bool, addr);
  printf("  jmp @%s_end%d\n", pfx, label_id);

  printf("@%s%d\n", sc_lbl, label_id);
  sprintf(last_label.ptr, "@%s%d", sc_lbl, label_id);
  int sc_reg = next_reg();
  printf("  %%t%d =w copy %d\n", sc_reg, sc_val);
  set_reg_type(sc_reg, 'w');
  printf("  storew %%t%d, %%t%d\n", sc_reg, addr);
  printf("  jmp @%s_end%d\n", pfx, label_id);

  printf("@%s_end%d\n", pfx, label_id);
  sprintf(last_label.ptr, "@%s_end%d", pfx, label_id);
  int res = next_reg();
  printf("  %%t%d =w loadw %%t%d\n", res, addr);
  set_reg_type(res, 'w');
  return res;
}

/// Emits QBE IR for `break` or `continue` jump statements.
int gen_jump_stmt(bool is_break) {
  if (!is_break) {
    char type = current_continue_type();
    int id = current_continue_id();
    if (type == 'w') printf("  jmp @cond%d\n", id);
    else if (type == 'f') printf("  jmp @forpost%d\n", id);
    else if (type == 'd') printf("  jmp @docond%d\n", id);
    return 0;
  }
  char type = current_break_type();
  int id = current_break_id();
  if (type == 'w') printf("  jmp @break%d\n", id);
  else if (type == 'f') printf("  jmp @forend%d\n", id);
  else if (type == 'd') printf("  jmp @doend%d\n", id);
  else if (type == 's') printf("  jmp @switch_end%d\n", id);
  return 0;
}

/// Main AST-to-QBE IR code generation dispatcher.
int gen(Node* node) {
  if (!node) return 0;
  if (node.kind == NodeKind.NK_scope_exit) {
    assert(active_raii_stack_count < MAX_ACTIVE_RAII, "active_raii_stack overflow");
    active_raii_stack[active_raii_stack_count++] = node;
    return 0;
  }
  if (node.kind == NodeKind.NK_continue_) return gen_jump_stmt(false);
  if (node.kind == NodeKind.NK_break_) return gen_jump_stmt(true);
  if (node.kind == NodeKind.NK_lambda) {
    char at = qbe_address_type();
    int psz = target_pointer_size();
    int slot = next_reg();
    printf("  %%t%d =%c alloc%d %d\n", slot, at, psz, psz * 2);
    set_reg_type(slot, at);
    emit_delegate_into_slot(slot, node);
    return slot;
  }
  if (node.kind == NodeKind.NK_addr) {
    if (find_member_delegate_fn(node) != null) {
      char at = qbe_address_type();
      int psz = target_pointer_size();
      int slot = next_reg();
      printf("  %%t%d =%c alloc%d %d\n", slot, at, psz, psz * 2);
      set_reg_type(slot, at);
      emit_delegate_into_slot(slot, node);
      return slot;
    }
    return gen_addr(node.lhs);
  }
  if (node.kind == NodeKind.NK_deref) {
    int addr = gen(node.lhs);
    Type t;
    get_expr_type(node, &t);
    return emit_load(addr, &t);
  }
  if (node.kind == NodeKind.NK_num) {
    int res = next_reg();
    if (node.is_long) {
      printf("  %%t%d =l copy %lld\n", res, cast(long) node.uval);
      set_reg_type(res, 'l');
    } else {
      printf("  %%t%d =w copy %d\n", res, node.val);
      set_reg_type(res, 'w');
    }
    return res;
  }
  if (node.kind == NodeKind.NK_float_num) {
    Type t;
    get_expr_type(node, &t);
    char qbe_type = (strcmp(t.name, "float") == 0) ? 's' : 'd';
    int res = next_reg();
    int lit_len = node.ident.len;
    if (lit_len > 0 && (node.ident.str[lit_len - 1] == 'f' || node.ident.str[lit_len - 1] == 'F')) lit_len--;
    printf("  %%t%d =%c copy %c_%.*s\n", res, qbe_type, qbe_type, lit_len, node.ident.str);
    set_reg_type(res, qbe_type);
    return res;
  }
  if (node.kind == NodeKind.NK_lvar) {
    if (node.ident && node.ident.len == 6 && strncmp(node.ident.str, "__ctfe", 6) == 0) {
      int res = next_reg();
      printf("  %%t%d =w copy 0\n", res);
      set_reg_type(res, 'w');
      return res;
    }
    int addr = gen_addr(node);
    Type t;
    get_local_type(node.ident, &t);
    return emit_load(addr, &t);
  }
  if (node.kind == NodeKind.NK_slice) return gen_slice(node);
  if (node.kind == NodeKind.NK_assign) return gen_assign(node);
  if (node.kind == NodeKind.NK_var_decl) return gen_var_decl(node);
  if (node.kind == NodeKind.NK_gvar_decl) return gen_gvar_decl(node);
  if (node.kind == NodeKind.NK_str_literal) {
    int idx = add_string_literal(node.ident);
    int res = next_reg();
    char address_type = qbe_address_type();
    printf("  %%t%d =%c copy $str%d\n", res, address_type, idx);
    set_reg_type(res, address_type);
    return res;
  }
  if (node.kind == NodeKind.NK_cast_) return gen_cast(node);
  if (node.kind == NodeKind.NK_index) {
    int addr = gen_addr(node);
    Type t;
    get_expr_type(node, &t);
    return emit_load(addr, &t);
  }
  if (node.kind == NodeKind.NK_assert_) {
    int cond = gen(node.cond);
    int label_id = next_reg();
    printf("  jnz %%t%d, @assert_ok%d, @assert_fail%d\n", cond, label_id, label_id);
    printf("@assert_fail%d\n  call $exit(w 1)\n@assert_ok%d\n", label_id, label_id);
    return cond;
  }
  if (node.kind == NodeKind.NK_return_) return gen_return(node);
  if (node.kind == NodeKind.NK_if_) return gen_if(node);
  if (node.kind == NodeKind.NK_while_) return gen_while_or_do(node, false);
  if (node.kind == NodeKind.NK_do_while) return gen_while_or_do(node, true);
  if (node.kind == NodeKind.NK_for_) return gen_for(node);
  if (node.kind == NodeKind.NK_foreach) {
    Type agg_t;
    get_expr_type(node.lhs, &agg_t);
    int arity = (node.params[0] != null) ? 2 : 1;
    FunctionSymbol* op_fn = find_opapply_fn(&agg_t, node.val != 0, arity);
    if (op_fn != null) {
      gen_foreach_opapply(node, &agg_t, op_fn);
    } else if (agg_t.is_slice || agg_t.array_dims > 0) {
      gen_foreach_array(node, &agg_t);
    } else {
      gen_foreach_range(node, &agg_t);
    }
    return 0;
  }
  if (node.kind == NodeKind.NK_switch_) return gen_switch(node);
  if (node.kind == NodeKind.NK_block) return gen_block(node);
  if (node.kind == NodeKind.NK_funcall) return gen_funcall_impl(node, true);
  if (node.kind == NodeKind.NK_defun) return gen_defun(node);
  if (node.kind == NodeKind.NK_add) return gen_add(node);
  if (node.kind == NodeKind.NK_sub) return gen_sub(node);
  if (node.kind == NodeKind.NK_mul) return gen_binop(node, "mul");
  if (node.kind == NodeKind.NK_div) return gen_binop(node, "div");
  if (node.kind == NodeKind.NK_mod) return gen_binop(node, "rem");
  if (node.kind == NodeKind.NK_bitwise_and) return gen_binop(node, "and");
  if (node.kind == NodeKind.NK_bitwise_or) return gen_binop(node, "or");
  if (node.kind == NodeKind.NK_bitwise_xor) return gen_binop(node, "xor");
  if (node.kind == NodeKind.NK_lshift) return gen_binop(node, "shl");
  if (node.kind == NodeKind.NK_rshift) return gen_binop(node, "sar");
  if (node.kind == NodeKind.NK_lt_op) return gen_comparison(node, "lt");
  if (node.kind == NodeKind.NK_le) return gen_comparison(node, "le");
  if (node.kind == NodeKind.NK_eq) return gen_comparison(node, "eq");
  if (node.kind == NodeKind.NK_ne) return gen_comparison(node, "ne");
  if (node.kind == NodeKind.NK_logical_and) return gen_logical_short_circuit(node, true);
  if (node.kind == NodeKind.NK_logical_or) return gen_logical_short_circuit(node, false);
  if (node.kind == NodeKind.NK_ternary) return gen_ternary(node);
  if (node.kind == NodeKind.NK_logical_not) {
    int val = gen(node.lhs);
    int res = next_reg();
    char c = get_reg_type(val);
    if (c != 'w' && c != 'l') c = 'w';
    printf("  %%t%d =w ceq%c %%t%d, 0\n", res, c, val);
    set_reg_type(res, 'w');
    return res;
  }
  if (node.kind == NodeKind.NK_bitwise_not) {
    int val = gen(node.lhs);
    int res = next_reg();
    char c = get_reg_type(val);
    if (c != 'w' && c != 'l') c = 'w';
    printf("  %%t%d =%c xor %%t%d, -1\n", res, c, val);
    set_reg_type(res, c);
    return res;
  }
  if (node.kind == NodeKind.NK_dot) return gen_dot(node);
  if (node.kind == NodeKind.NK_pre_inc) return gen_inc_dec(node, true, true);
  if (node.kind == NodeKind.NK_pre_dec) return gen_inc_dec(node, false, true);
  if (node.kind == NodeKind.NK_post_inc) return gen_inc_dec(node, true, false);
  if (node.kind == NodeKind.NK_post_dec) return gen_inc_dec(node, false, false);
  if (node.kind == NodeKind.NK_case_) {
    printf("@switch%d_case_%d\n", current_break_id(), node.val);
    return 0;
  }
  if (node.kind == NodeKind.NK_default_) {
    printf("@switch%d_default\n", current_break_id());
    return 0;
  }
  if (node.kind == NodeKind.NK_goto) {
    printf("  jmp @user_lbl_%.*s\n", node.ident.len, node.ident.str);
    return 0;
  }
  if (node.kind == NodeKind.NK_label) {
    printf("@user_lbl_%.*s\n", node.ident.len, node.ident.str);
    return 0;
  }
  if (node.kind == NodeKind.NK_cat) {
    int r = next_reg();
    printf("  %%t%d =%c copy 0\n", r, qbe_address_type());
    set_reg_type(r, qbe_address_type());
    return r;
  }
  assert(0);
}

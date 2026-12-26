/**
 * Compile-Time Function Execution (CTFE) AST interpreter.
 * Evaluates constant expressions, `enum` initializers, `static assert`,
 * `static if`, and `static foreach` bounds during parsing.
 */
module d2qbe.ctfe;

import d2qbe.c_declarations;
import d2qbe.config;
import d2qbe.ctfe_mem;
import d2qbe.ast;
import d2qbe.parse;
import d2qbe.tokenize;

// --- Lvalue evaluation ---

bool ctfe_lvalue_var(CtfeFrame* frame, Node* node, CtfeLValue* out_lval) {
  CtfeVar* v = ctfe_find_var(frame, node.ident);
  if (v) {
    out_lval.addr = v.storage;
    out_lval.type = v.type;
    out_lval.type.is_ref = false;
    return true;
  }
  CtfeVar* this_var = ctfe_find_var_by_cstr(frame, "this");
  if (this_var && this_var.type.name) {
    StructType* st = find_struct(this_var.type.name);
    if (st) {
      Member* m = find_member(st, node.ident);
      if (m) {
        char* base = *(cast(char**) this_var.storage);
        if (!base) {
          ctfe_set_error("null this pointer in CTFE");
          return false;
        }
        out_lval.addr = base + m.offset;
        out_lval.type = m.type;
        return true;
      }
    }
  }
  ctfe_set_error("unknown variable in CTFE");
  return false;
}

/// Evaluates an array/pointer indexing expression (`a[i]`) to its CTFE address and type.
bool ctfe_lvalue_index(CtfeFrame* frame, Node* node, CtfeLValue* out_lval) {
  CtfeValue idx_v;
  if (!ctfe_eval_expr(frame, node.rhs, &idx_v)) return false;
  int idx = cast(int) idx_v.int_val;

  if (node.lhs.kind == NodeKind.NK_lvar || node.lhs.kind == NodeKind.NK_dot ||
      node.lhs.kind == NodeKind.NK_index) {
    CtfeLValue base_lv;
    if (!ctfe_eval_lvalue(frame, node.lhs, &base_lv)) return false;
    if (base_lv.type.is_slice) {
      long slen = *(cast(long*) base_lv.addr);
      char* sptr = *(cast(char**) (base_lv.addr + 8));
      if (!sptr || idx < 0 || idx >= cast(int) slen) {
        ctfe_set_error("slice index out of bounds in CTFE");
        return false;
      }
      Type elem_t = base_lv.type;
      elem_t.is_slice = false;
      out_lval.addr = sptr + idx * get_type_size(&elem_t);
      out_lval.type = elem_t;
      return true;
    }
    if (base_lv.type.array_dims > 0) {
      if (idx < 0 || idx >= base_lv.type.array_sizes[0]) {
        ctfe_set_error("array index out of bounds in CTFE");
        return false;
      }
      Type elem_t = base_lv.type;
      ctfe_pop_array_dim(&elem_t);
      out_lval.addr = base_lv.addr + idx * get_type_size(&elem_t);
      out_lval.type = elem_t;
      return true;
    }
    if (base_lv.type.ptr_depth > 0) {
      char* p = *(cast(char**) base_lv.addr);
      if (!p) {
        ctfe_set_error("null pointer index in CTFE");
        return false;
      }
      Type elem_t = base_lv.type;
      elem_t.ptr_depth--;
      out_lval.addr = p + idx * get_type_size(&elem_t);
      out_lval.type = elem_t;
      return true;
    }
  }

  CtfeValue base_v;
  if (!ctfe_eval_expr(frame, node.lhs, &base_v)) return false;
  if (base_v.kind == CtfeValKind.CV_slice) {
    if (!base_v.ptr_val || idx < 0 || idx >= base_v.slice_len) {
      ctfe_set_error("slice index out of bounds in CTFE");
      return false;
    }
    Type elem_t = base_v.type;
    elem_t.is_slice = false;
    out_lval.addr = base_v.ptr_val + idx * get_type_size(&elem_t);
    out_lval.type = elem_t;
    return true;
  }
  if (base_v.kind != CtfeValKind.CV_ptr || !base_v.ptr_val) {
    ctfe_set_error("cannot index non-array/non-pointer in CTFE");
    return false;
  }
  Type elem_t = base_v.type;
  if (elem_t.ptr_depth > 0) elem_t.ptr_depth--;
  out_lval.addr = base_v.ptr_val + idx * get_type_size(&elem_t);
  out_lval.type = elem_t;
  return true;
}

/// Evaluates a struct member access (`s.field`) to its CTFE address and type.
bool ctfe_lvalue_dot(CtfeFrame* frame, Node* node, CtfeLValue* out_lval) {
  char* base_addr = null;
  const(char)* struct_name = null;
  CtfeLValue lhs_lv;
  if (ctfe_eval_lvalue(frame, node.lhs, &lhs_lv)) {
    base_addr = lhs_lv.type.ptr_depth > 0 ? *(cast(char**) lhs_lv.addr) : lhs_lv.addr;
    struct_name = lhs_lv.type.name;
  } else {
    ctfe_failed = false;
    ctfe_error_msg[0] = 0;
    CtfeValue lhs_v;
    if (!ctfe_eval_expr(frame, node.lhs, &lhs_v)) return false;
    if (lhs_v.kind == CtfeValKind.CV_struct && lhs_v.ptr_val) {
      base_addr = lhs_v.ptr_val;
      struct_name = lhs_v.type.name;
    }
  }
  if (!base_addr || !struct_name) {
    ctfe_set_error("invalid struct member access in CTFE");
    return false;
  }
  StructType* st = find_struct(struct_name);
  if (!st) {
    ctfe_set_error("unknown struct in CTFE member access");
    return false;
  }
  Member* m = find_member(st, node.ident);
  if (!m) {
    ctfe_set_error("unknown struct member in CTFE");
    return false;
  }
  out_lval.addr = base_addr + m.offset;
  out_lval.type = m.type;
  return true;
}

/// Resolves an lvalue AST node to its underlying CTFE memory address and type.
bool ctfe_eval_lvalue(CtfeFrame* frame, Node* node, CtfeLValue* out_lval) {
  if (!ctfe_step()) return false;
  if (!node) {
    ctfe_set_error("null lvalue in CTFE");
    return false;
  }
  if (node.kind == NodeKind.NK_lvar) return ctfe_lvalue_var(frame, node, out_lval);
  if (node.kind == NodeKind.NK_index) return ctfe_lvalue_index(frame, node, out_lval);
  if (node.kind == NodeKind.NK_dot) return ctfe_lvalue_dot(frame, node, out_lval);
  if (node.kind == NodeKind.NK_deref) {
    CtfeValue ptr_v;
    if (!ctfe_eval_expr(frame, node.lhs, &ptr_v)) return false;
    if (ptr_v.kind != CtfeValKind.CV_ptr || !ptr_v.ptr_val) {
      ctfe_set_error("invalid pointer dereference in CTFE");
      return false;
    }
    out_lval.addr = ptr_v.ptr_val;
    out_lval.type = ptr_v.type;
    if (out_lval.type.ptr_depth > 0) out_lval.type.ptr_depth--;
    return true;
  }
  ctfe_set_error("expression is not an lvalue in CTFE");
  return false;
}

// --- Expression helpers ---

bool ctfe_eval_dot(CtfeFrame* frame, Node* node, CtfeValue* out_val) {
  if (node.ident && node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) {
    if (node.lhs.kind == NodeKind.NK_lvar || node.lhs.kind == NodeKind.NK_dot || node.lhs.kind == NodeKind.NK_index) {
      CtfeLValue lv;
      if (ctfe_eval_lvalue(frame, node.lhs, &lv)) {
        if (lv.type.is_slice) {
          ctfe_make_long(*(cast(long*) lv.addr), out_val);
          return true;
        }
        if (lv.type.array_dims > 0) {
          ctfe_make_int(lv.type.array_sizes[0], out_val);
          return true;
        }
      }
    }
    CtfeValue base_v;
    if (ctfe_eval_expr(frame, node.lhs, &base_v) && base_v.kind == CtfeValKind.CV_slice) {
      ctfe_make_int(base_v.slice_len, out_val);
      return true;
    }
  }
  if (node.ident && node.ident.len == 3 && strncmp(node.ident.str, "ptr", 3) == 0) {
    CtfeValue base_v;
    if (ctfe_eval_expr(frame, node.lhs, &base_v) &&
        (base_v.kind == CtfeValKind.CV_slice || base_v.kind == CtfeValKind.CV_ptr)) {
      Type pt = base_v.type;
      pt.is_slice = false;
      pt.array_dims = 0;
      pt.ptr_depth++;
      ctfe_make_ptr(base_v.ptr_val, &pt, out_val);
      return true;
    }
  }
  if (node.ident && node.ident.len == 6 && strncmp(node.ident.str, "sizeof", 6) == 0) {
    CtfeLValue lv;
    if (ctfe_eval_lvalue(frame, node.lhs, &lv)) {
      ctfe_make_int(get_type_size(&lv.type), out_val);
      return true;
    }
  }
  CtfeLValue lv;
  if (!ctfe_eval_lvalue(frame, node, &lv)) return false;
  return ctfe_read_mem(lv.addr, &lv.type, out_val);
}

/// Evaluates an explicit `cast(T) expr` conversion during CTFE.
bool ctfe_eval_cast(CtfeFrame* frame, Node* node, CtfeValue* out_val) {
  CtfeValue inner;
  if (!ctfe_eval_expr(frame, node.lhs, &inner)) return false;
  if (node.type.ptr_depth > 0) {
    ctfe_make_ptr(inner.ptr_val, &node.type, out_val);
    return true;
  }
  if (ctfe_is_float_type(&node.type)) {
    double fv = ctfe_as_double(&inner);
    if (strcmp(node.type.name, "float") == 0) fv = cast(double) (cast(float) fv);
    ctfe_make_float(fv, &node.type, out_val);
    return true;
  }
  long v = (inner.kind == CtfeValKind.CV_float) ? cast(long) inner.float_val : inner.int_val;
  if (strcmp(node.type.name, "bool") == 0) v = (v != 0) ? 1 : 0;
  else if (strcmp(node.type.name, "byte") == 0) v = cast(long) (cast(byte) v);
  else if (strcmp(node.type.name, "char") == 0) v = cast(long) (cast(char) v);
  else if (strcmp(node.type.name, "ubyte") == 0) v = cast(long) (cast(ubyte) v);
  else if (strcmp(node.type.name, "short") == 0) v = cast(long) (cast(short) v);
  else if (strcmp(node.type.name, "ushort") == 0) v = cast(long) (cast(ushort) v);
  else if (strcmp(node.type.name, "int") == 0) v = cast(long) (cast(int) v);
  else if (strcmp(node.type.name, "uint") == 0) v = cast(long) (cast(uint) v);
  ctfe_make_long(v, out_val);
  out_val.type = node.type;
  return true;
}

/// Evaluates prefix or postfix `++`/`--` on a CTFE lvalue.
bool ctfe_eval_incdec(CtfeFrame* frame, Node* node, CtfeValue* out_val) {
  CtfeLValue lv;
  if (!ctfe_eval_lvalue(frame, node.lhs, &lv)) return false;
  CtfeValue old_v;
  if (!ctfe_read_mem(lv.addr, &lv.type, &old_v)) return false;
  CtfeValue new_v = old_v;
  int delta = (node.kind == NodeKind.NK_pre_inc || node.kind == NodeKind.NK_post_inc) ? 1 : -1;
  if (old_v.kind == CtfeValKind.CV_ptr) {
    new_v.ptr_val = old_v.ptr_val + delta * ctfe_elem_size(&lv.type);
  } else {
    new_v.int_val = old_v.int_val + delta;
  }
  if (!ctfe_write_mem(lv.addr, &lv.type, &new_v)) return false;
  bool is_post = (node.kind == NodeKind.NK_post_inc || node.kind == NodeKind.NK_post_dec);
  *out_val = is_post ? old_v : new_v;
  return true;
}

/// Evaluates binary arithmetic, bitwise, shift, and comparison operators in CTFE.
bool ctfe_eval_binop(CtfeFrame* frame, Node* node, CtfeValue* out_val) {
  CtfeValue lhs_v;
  CtfeValue rhs_v;
  if (!ctfe_eval_expr(frame, node.lhs, &lhs_v)) return false;
  if (!ctfe_eval_expr(frame, node.rhs, &rhs_v)) return false;

  if (node.kind == NodeKind.NK_cat) {
    if (lhs_v.kind == CtfeValKind.CV_slice && rhs_v.kind == CtfeValKind.CV_slice) {
      int llen = lhs_v.slice_len;
      int rlen = rhs_v.slice_len;
      char* buf = cast(char*) calloc(1, llen + rlen + 1);
      if (llen > 0 && lhs_v.ptr_val) memcpy(buf, lhs_v.ptr_val, llen);
      if (rlen > 0 && rhs_v.ptr_val) memcpy(buf + llen, rhs_v.ptr_val, rlen);
      buf[llen + rlen] = '\0';
      Type st;
      st.name = "char";
      st.ptr_depth = 0;
      st.array_dims = 0;
      st.is_slice = true;
      st.is_ref = false;
      st.fn_type_id = 0;
      st.qualifiers = 0;
      out_val.kind = CtfeValKind.CV_slice;
      out_val.type = st;
      out_val.ptr_val = buf;
      out_val.slice_len = llen + rlen;
      out_val.int_val = 0;
      out_val.float_val = 0.0;
      return true;
    }
    ctfe_set_error("unsupported operand types for ~ in CTFE");
    return false;
  }

  if (lhs_v.kind == CtfeValKind.CV_float || rhs_v.kind == CtfeValKind.CV_float) {
    double fa = ctfe_as_double(&lhs_v);
    double fb = ctfe_as_double(&rhs_v);
    if (node.kind == NodeKind.NK_add) { ctfe_make_float(fa + fb, null, out_val); return true; }
    if (node.kind == NodeKind.NK_sub) { ctfe_make_float(fa - fb, null, out_val); return true; }
    if (node.kind == NodeKind.NK_mul) { ctfe_make_float(fa * fb, null, out_val); return true; }
    if (node.kind == NodeKind.NK_div) { ctfe_make_float(fa / fb, null, out_val); return true; }
    if (node.kind == NodeKind.NK_lt_op) { ctfe_make_int(fa < fb ? 1 : 0, out_val); return true; }
    if (node.kind == NodeKind.NK_le) { ctfe_make_int(fa <= fb ? 1 : 0, out_val); return true; }
    if (node.kind == NodeKind.NK_eq) { ctfe_make_int(fa == fb ? 1 : 0, out_val); return true; }
    if (node.kind == NodeKind.NK_ne) { ctfe_make_int(fa != fb ? 1 : 0, out_val); return true; }
  }

  if (lhs_v.kind == CtfeValKind.CV_ptr && rhs_v.kind == CtfeValKind.CV_int) {
    int offset = cast(int) rhs_v.int_val * ctfe_elem_size(&lhs_v.type);
    if (node.kind == NodeKind.NK_add || node.kind == NodeKind.NK_sub) {
      *out_val = lhs_v;
      out_val.ptr_val = (node.kind == NodeKind.NK_add) ? (lhs_v.ptr_val + offset) : (lhs_v.ptr_val - offset);
      return true;
    }
  }
  if (lhs_v.kind == CtfeValKind.CV_ptr && rhs_v.kind == CtfeValKind.CV_ptr) {
    if (node.kind == NodeKind.NK_eq) { ctfe_make_int(lhs_v.ptr_val == rhs_v.ptr_val ? 1 : 0, out_val); return true; }
    if (node.kind == NodeKind.NK_ne) { ctfe_make_int(lhs_v.ptr_val != rhs_v.ptr_val ? 1 : 0, out_val); return true; }
  }

  long a = lhs_v.int_val;
  long b = rhs_v.int_val;
  long res = 0;
  if (node.kind == NodeKind.NK_add) res = a + b;
  else if (node.kind == NodeKind.NK_sub) res = a - b;
  else if (node.kind == NodeKind.NK_mul) res = a * b;
  else if (node.kind == NodeKind.NK_div) {
    if (b == 0) { ctfe_set_error("division by zero in CTFE"); return false; }
    res = a / b;
  } else if (node.kind == NodeKind.NK_mod) {
    if (b == 0) { ctfe_set_error("modulo by zero in CTFE"); return false; }
    res = a % b;
  } else if (node.kind == NodeKind.NK_lt_op) res = (a < b) ? 1 : 0;
  else if (node.kind == NodeKind.NK_le) res = (a <= b) ? 1 : 0;
  else if (node.kind == NodeKind.NK_eq) res = (a == b) ? 1 : 0;
  else if (node.kind == NodeKind.NK_ne) res = (a != b) ? 1 : 0;
  else if (node.kind == NodeKind.NK_bitwise_and) res = a & b;
  else if (node.kind == NodeKind.NK_bitwise_or) res = a | b;
  else if (node.kind == NodeKind.NK_bitwise_xor) res = a ^ b;
  else if (node.kind == NodeKind.NK_lshift) res = a << b;
  else if (node.kind == NodeKind.NK_rshift) res = a >> b;
  ctfe_make_long(res, out_val);
  return true;
}

/// Invokes a parsed D function or struct method recursively inside CTFE.
bool ctfe_eval_funcall(CtfeFrame* frame, Node* node, CtfeValue* out_val) {
  int depth = frame ? frame.depth + 1 : 1;
  int arg_count = 0;
  for (NodeList* curr = &node.args; curr && curr.value; curr = curr.next) arg_count++;

  if (node.lhs && node.lhs.kind == NodeKind.NK_dot) {
    char* this_ptr = null;
    const(char)* struct_name = null;
    CtfeLValue recv_lv;
    if (ctfe_eval_lvalue(frame, node.lhs.lhs, &recv_lv)) {
      this_ptr = recv_lv.type.ptr_depth > 0 ? *(cast(char**) recv_lv.addr) : recv_lv.addr;
      struct_name = recv_lv.type.name;
    } else {
      ctfe_failed = false;
      ctfe_error_msg[0] = 0;
      CtfeValue recv_v;
      if (ctfe_eval_expr(frame, node.lhs.lhs, &recv_v) && recv_v.kind == CtfeValKind.CV_struct && recv_v.ptr_val) {
        this_ptr = recv_v.ptr_val;
        struct_name = recv_v.type.name;
      }
    }
    if (this_ptr && struct_name) {
      char[256] mangled_buf;
      snprintf(&mangled_buf[0], 256, "_D_struct_%s_%.*s", struct_name, node.lhs.ident.len, node.lhs.ident.str);
      Node* fn = ctfe_find_defun(&mangled_buf[0], cast(int) strlen(&mangled_buf[0]), arg_count + 1);
      if (fn) return ctfe_call_defun(fn, frame, &node.args, this_ptr, struct_name, depth, out_val);
    }
    // UFCS fallback: x.f(args...) -> f(x, args...)
    ctfe_failed = false;
    ctfe_error_msg[0] = 0;
    Node* ufcs_fn = ctfe_find_defun(node.lhs.ident.str, node.lhs.ident.len, arg_count + 1);
    if (!ufcs_fn) { ctfe_set_error("undefined member/UFCS function in CTFE"); return false; }
    NodeList ufcs_args;
    ufcs_args.value = node.lhs.lhs;
    ufcs_args.next = null;
    if (node.args.value) ufcs_args.next = &node.args;
    return ctfe_call_defun(ufcs_fn, frame, &ufcs_args, null, null, depth, out_val);
  }

  if (!node.ident) { ctfe_set_error("invalid function call in CTFE"); return false; }

  // Indirect call through a local function pointer variable
  CtfeVar* fp_var = ctfe_find_var(frame, node.ident);
  if (fp_var && fp_var.type.fn_type_id > 0) {
    Node* target_fn = *(cast(Node**) fp_var.storage);
    if (!target_fn) { ctfe_set_error("null function pointer call in CTFE"); return false; }
    return ctfe_call_defun(target_fn, frame, &node.args, null, null, depth, out_val);
  }

  if (node.type.name && find_struct(node.type.name) != null) {
    StructType* st = find_struct(node.type.name);
    Node* ctor = ctfe_find_defun(node.ident.str, node.ident.len, arg_count + 1);
    if (!ctor) { ctfe_set_error("undefined struct constructor in CTFE"); return false; }
    int sz = st.size > 0 ? st.size : 1;
    char* obj_buf = cast(char*) calloc(1, sz);
    CtfeValue ctor_ret;
    if (!ctfe_call_defun(ctor, frame, &node.args, obj_buf, st.name, depth, &ctor_ret)) {
      free(obj_buf);
      return false;
    }
    out_val.kind = CtfeValKind.CV_struct;
    out_val.int_val = 0;
    out_val.ptr_val = obj_buf;
    out_val.struct_size = sz;
    out_val.type = node.type;
    return true;
  }

  Node* fn = ctfe_find_defun(node.ident.str, node.ident.len, arg_count);
  if (!fn) { ctfe_set_error("undefined function in CTFE"); return false; }
  return ctfe_call_defun(fn, frame, &node.args, null, null, depth, out_val);
}

/// Evaluates a slice expression `base[lo .. hi]` into a `CV_slice` value.
bool ctfe_eval_slice(CtfeFrame* frame, Node* node, CtfeValue* out_val) {
  CtfeValue lo_v;
  CtfeValue hi_v;
  if (!ctfe_eval_expr(frame, node.rhs, &lo_v) || !ctfe_eval_expr(frame, node.cond, &hi_v)) return false;
  int lo = cast(int) lo_v.int_val;
  int hi = cast(int) hi_v.int_val;

  CtfeValue base_v;
  if (!ctfe_eval_expr(frame, node.lhs, &base_v)) return false;
  char* base_ptr = base_v.ptr_val;
  int base_len = -1;
  Type elem_t = base_v.type;
  if (base_v.kind == CtfeValKind.CV_slice) {
    base_len = base_v.slice_len;
    elem_t.is_slice = false;
  } else if (base_v.kind == CtfeValKind.CV_ptr && base_v.type.array_dims > 0) {
    base_len = base_v.type.array_sizes[0];
    ctfe_pop_array_dim(&elem_t);
  } else if (base_v.kind == CtfeValKind.CV_ptr && base_v.type.ptr_depth > 0) {
    elem_t.ptr_depth--;
  } else {
    ctfe_set_error("cannot slice non-array/non-slice in CTFE");
    return false;
  }
  if (lo < 0 || hi < lo || (base_len >= 0 && hi > base_len)) {
    ctfe_set_error("slice bounds out of range in CTFE");
    return false;
  }
  int esz = get_type_size(&elem_t);
  ctfe_make_slice(base_ptr + lo * esz, hi - lo, &elem_t, out_val);
  return true;
}

/// Evaluates an arbitrary expression AST node to a `CtfeValue`.
bool ctfe_eval_expr(CtfeFrame* frame, Node* node, CtfeValue* out_val) {
  if (!ctfe_step()) return false;
  if (!node) { ctfe_make_void(out_val); return true; }

  if (node.kind == NodeKind.NK_num) { ctfe_make_int(node.val, out_val); return true; }
  if (node.kind == NodeKind.NK_float_num) {
    char[64] fbuf;
    int flen = node.ident.len < 63 ? node.ident.len : 63;
    memcpy(&fbuf[0], node.ident.str, flen);
    fbuf[flen] = '\0';
    ctfe_make_float(strtod(&fbuf[0], null), null, out_val);
    return true;
  }
  if (node.kind == NodeKind.NK_str_literal) {
    char* sbuf = cast(char*) calloc(1, node.ident.len + 1);
    int out_len = 0;
    for (int i = 0; i < node.ident.len; i++) {
      if (node.ident.str[i] == '\\' && i + 1 < node.ident.len) {
        i++;
        char c = node.ident.str[i];
        if (c == 'n') sbuf[out_len++] = '\n';
        else if (c == 't') sbuf[out_len++] = '\t';
        else if (c == 'r') sbuf[out_len++] = '\r';
        else if (c == '0') sbuf[out_len++] = '\0';
        else sbuf[out_len++] = c;
      } else {
        sbuf[out_len++] = node.ident.str[i];
      }
    }
    sbuf[out_len] = '\0';
    Type ct;
    ctfe_init_int_type(&ct);
    ct.name = "char";
    ct.qualifiers = QUAL_CONST;
    ctfe_make_slice(sbuf, out_len, &ct, out_val);
    return true;
  }
  if (node.kind == NodeKind.NK_slice) return ctfe_eval_slice(frame, node, out_val);
  if (node.kind == NodeKind.NK_dot) return ctfe_eval_dot(frame, node, out_val);
  if (node.kind == NodeKind.NK_cast_) return ctfe_eval_cast(frame, node, out_val);
  if (node.kind == NodeKind.NK_funcall) return ctfe_eval_funcall(frame, node, out_val);
  if (node.kind == NodeKind.NK_pre_inc || node.kind == NodeKind.NK_pre_dec ||
      node.kind == NodeKind.NK_post_inc || node.kind == NodeKind.NK_post_dec) {
    return ctfe_eval_incdec(frame, node, out_val);
  }
  if (node.kind == NodeKind.NK_lvar && node.ident && node.ident.len == 6 &&
      strncmp(node.ident.str, "__ctfe", 6) == 0) {
    ctfe_make_int(1, out_val);
    return true;
  }
  if (node.kind == NodeKind.NK_lvar || node.kind == NodeKind.NK_deref || node.kind == NodeKind.NK_index) {
    CtfeLValue lv;
    if (!ctfe_eval_lvalue(frame, node, &lv)) return false;
    return ctfe_read_mem(lv.addr, &lv.type, out_val);
  }
  if (node.kind == NodeKind.NK_addr) {
    if (node.lhs && node.lhs.kind == NodeKind.NK_lvar && !ctfe_find_var(frame, node.lhs.ident)) {
      // Address of a function (&fn) for CTFE function pointers
      for (int i = 0; i < code_count; i++) {
        Node* fn = code[i];
        if (fn && fn.kind == NodeKind.NK_defun && fn.ident &&
            fn.ident.len == node.lhs.ident.len &&
            strncmp(fn.ident.str, node.lhs.ident.str, fn.ident.len) == 0) {
          Type ft;
          ctfe_init_int_type(&ft);
          ft.name = "__fnptr";
          ft.fn_type_id = 1;
          ctfe_make_ptr(cast(char*) fn, &ft, out_val);
          return true;
        }
      }
    }
    CtfeLValue lv;
    if (!ctfe_eval_lvalue(frame, node.lhs, &lv)) return false;
    Type pt = lv.type;
    pt.ptr_depth++;
    ctfe_make_ptr(lv.addr, &pt, out_val);
    return true;
  }
  if (node.kind == NodeKind.NK_assign) {
    CtfeValue rhs_v;
    CtfeLValue lv;
    if (!ctfe_eval_expr(frame, node.rhs, &rhs_v)) return false;
    if (!ctfe_eval_lvalue(frame, node.lhs, &lv)) return false;
    if (!ctfe_write_mem(lv.addr, &lv.type, &rhs_v)) return false;
    *out_val = rhs_v;
    return true;
  }
  if (node.kind == NodeKind.NK_logical_not) {
    CtfeValue v;
    if (!ctfe_eval_expr(frame, node.lhs, &v)) return false;
    ctfe_make_int(ctfe_is_truthy(&v) ? 0 : 1, out_val);
    return true;
  }
  if (node.kind == NodeKind.NK_bitwise_not) {
    CtfeValue v;
    if (!ctfe_eval_expr(frame, node.lhs, &v)) return false;
    ctfe_make_long(~v.int_val, out_val);
    return true;
  }
  if (node.kind == NodeKind.NK_logical_and || node.kind == NodeKind.NK_logical_or) {
    CtfeValue lhs_v;
    if (!ctfe_eval_expr(frame, node.lhs, &lhs_v)) return false;
    bool lt = ctfe_is_truthy(&lhs_v);
    if (node.kind == NodeKind.NK_logical_and && !lt) { ctfe_make_int(0, out_val); return true; }
    if (node.kind == NodeKind.NK_logical_or && lt) { ctfe_make_int(1, out_val); return true; }
    CtfeValue rhs_v;
    if (!ctfe_eval_expr(frame, node.rhs, &rhs_v)) return false;
    ctfe_make_int(ctfe_is_truthy(&rhs_v) ? 1 : 0, out_val);
    return true;
  }
  if (node.kind == NodeKind.NK_ternary) {
    CtfeValue cv;
    if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
    return ctfe_eval_expr(frame, ctfe_is_truthy(&cv) ? node.then : node.else_, out_val);
  }
  if (node.kind == NodeKind.NK_add || node.kind == NodeKind.NK_sub ||
      node.kind == NodeKind.NK_mul || node.kind == NodeKind.NK_div ||
      node.kind == NodeKind.NK_mod || node.kind == NodeKind.NK_lt_op ||
      node.kind == NodeKind.NK_le || node.kind == NodeKind.NK_eq ||
      node.kind == NodeKind.NK_ne || node.kind == NodeKind.NK_bitwise_and ||
      node.kind == NodeKind.NK_bitwise_or || node.kind == NodeKind.NK_bitwise_xor ||
      node.kind == NodeKind.NK_lshift || node.kind == NodeKind.NK_rshift ||
      node.kind == NodeKind.NK_cat) {
    return ctfe_eval_binop(frame, node, out_val);
  }

  ctfe_set_error("unsupported expression in CTFE");
  return false;
}

// --- Statement helpers ---

bool ctfe_exec_var_decl(CtfeFrame* frame, Node* node) {
  Type decl_type = node.type;
  bool has_init = (node.lhs != null);
  if (decl_type.is_ref) {
    if (!has_init) { ctfe_set_error("ref variable requires initializer in CTFE"); return false; }
    Node* target = (node.lhs.kind == NodeKind.NK_addr) ? node.lhs.lhs : node.lhs;
    CtfeLValue lv;
    if (!ctfe_eval_lvalue(frame, target, &lv)) return false;
    if (decl_type.name && strcmp(decl_type.name, "auto") == 0) decl_type = lv.type;
    return ctfe_add_var(frame, node.ident, &decl_type, true, lv.addr) != null;
  }

  CtfeValue init_val;
  ctfe_make_int(0, &init_val);
  if (has_init) {
    if (!ctfe_eval_expr(frame, node.lhs, &init_val)) return false;
    if (decl_type.name && strcmp(decl_type.name, "auto") == 0) decl_type = init_val.type;
  } else if (decl_type.name && strcmp(decl_type.name, "auto") == 0) {
    ctfe_init_int_type(&decl_type);
  }

  CtfeVar* v = ctfe_add_var(frame, node.ident, &decl_type, false, null);
  if (!v) return false;
  if (has_init) {
    return ctfe_write_mem(v.storage, &v.type, &init_val);
  }
  return true;
}

/// Executes a `while` or `do-while` loop statement inside CTFE.
bool ctfe_exec_while(CtfeFrame* frame, Node* node) {
  while (true) {
    if (!ctfe_step()) return false;
    CtfeValue cv;
    if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
    if (!ctfe_is_truthy(&cv)) break;
    if (!ctfe_exec_stmt(frame, node.then)) return false;
    if (frame.flow == CtfeFlow.FlowBreak) { frame.flow = CtfeFlow.FlowNone; break; }
    if (frame.flow == CtfeFlow.FlowContinue) { frame.flow = CtfeFlow.FlowNone; continue; }
    if (frame.flow == CtfeFlow.FlowReturn) break;
  }
  return true;
}

/// Executes a `for` loop statement inside CTFE.
bool ctfe_exec_for(CtfeFrame* frame, Node* node) {
  int saved_locals = frame.locals_count;
  if (node.begin && !ctfe_exec_stmt(frame, node.begin)) {
    ctfe_pop_locals(frame, saved_locals);
    return false;
  }
  while (true) {
    if (!ctfe_step()) { ctfe_pop_locals(frame, saved_locals); return false; }
    if (node.cond) {
      CtfeValue cv;
      if (!ctfe_eval_expr(frame, node.cond, &cv)) { ctfe_pop_locals(frame, saved_locals); return false; }
      if (!ctfe_is_truthy(&cv)) break;
    }
    if (!ctfe_exec_stmt(frame, node.then)) { ctfe_pop_locals(frame, saved_locals); return false; }
    if (frame.flow == CtfeFlow.FlowBreak) { frame.flow = CtfeFlow.FlowNone; break; }
    if (frame.flow == CtfeFlow.FlowContinue) frame.flow = CtfeFlow.FlowNone;
    if (frame.flow == CtfeFlow.FlowReturn) break;
    if (node.advance) {
      CtfeValue adv;
      if (!ctfe_eval_expr(frame, node.advance, &adv)) { ctfe_pop_locals(frame, saved_locals); return false; }
    }
  }
  ctfe_pop_locals(frame, saved_locals);
  return true;
}

/// Executes a `switch` statement with case fallthrough inside CTFE.
bool ctfe_exec_switch(CtfeFrame* frame, Node* node) {
  CtfeValue sv;
  if (!ctfe_eval_expr(frame, node.lhs, &sv)) return false;
  if (!node.rhs || node.rhs.kind != NodeKind.NK_block) return true;

  NodeList* match_node = null;
  NodeList* default_node = null;
  for (NodeList* curr = &node.rhs.statements; curr && curr.value; curr = curr.next) {
    if (curr.value.kind == NodeKind.NK_case_ && curr.value.val == sv.int_val) { match_node = curr; break; }
    if (curr.value.kind == NodeKind.NK_default_) default_node = curr;
  }
  NodeList* start = match_node ? match_node : default_node;
  if (!start) return true;

  int saved_locals = frame.locals_count;
  for (NodeList* curr = start.next; curr && curr.value; curr = curr.next) {
    if (curr.value.kind == NodeKind.NK_case_ || curr.value.kind == NodeKind.NK_default_) continue;
    if (!ctfe_exec_stmt(frame, curr.value)) { ctfe_pop_locals(frame, saved_locals); return false; }
    if (frame.flow == CtfeFlow.FlowBreak) { frame.flow = CtfeFlow.FlowNone; break; }
    if (frame.flow != CtfeFlow.FlowNone) break;
  }
  ctfe_pop_locals(frame, saved_locals);
  return true;
}

/// Executes a `do { ... } while (cond);` loop statement inside CTFE.
bool ctfe_exec_do_while(CtfeFrame* frame, Node* node) {
  while (true) {
    if (!ctfe_step()) return false;
    if (!ctfe_exec_stmt(frame, node.then)) return false;
    if (frame.flow == CtfeFlow.FlowBreak) { frame.flow = CtfeFlow.FlowNone; break; }
    if (frame.flow == CtfeFlow.FlowContinue) frame.flow = CtfeFlow.FlowNone;
    if (frame.flow == CtfeFlow.FlowReturn) break;
    CtfeValue cv;
    if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
    if (!ctfe_is_truthy(&cv)) break;
  }
  return true;
}

/// Executes a `foreach` / `foreach_reverse` over a struct InputRange / BidirectionalRange in CTFE.
bool ctfe_exec_foreach_range(CtfeFrame* frame, Node* node, CtfeValue* agg) {
  const(char)* sname = agg.type.name;
  char[256] empty_nm;
  char[256] elem_nm;
  char[256] pop_nm;
  bool rev = (node.val != 0);
  const(char)* elem_fmt = "_D_struct_%s_front";
  const(char)* pop_fmt = "_D_struct_%s_popFront";
  if (rev) {
    elem_fmt = "_D_struct_%s_back";
    pop_fmt = "_D_struct_%s_popBack";
  }
  snprintf(&empty_nm[0], 256, "_D_struct_%s_empty", sname);
  snprintf(&elem_nm[0], 256, elem_fmt, sname);
  snprintf(&pop_nm[0], 256, pop_fmt, sname);

  Node* empty_fn = ctfe_find_defun(&empty_nm[0], cast(int) strlen(&empty_nm[0]), 1);
  Node* elem_fn = ctfe_find_defun(&elem_nm[0], cast(int) strlen(&elem_nm[0]), 1);
  Node* pop_fn = ctfe_find_defun(&pop_nm[0], cast(int) strlen(&pop_nm[0]), 1);
  if (!empty_fn || !elem_fn || !pop_fn) {
    ctfe_set_error("struct in CTFE foreach missing empty/front/popFront");
    return false;
  }

  int depth = frame ? frame.depth + 1 : 1;
  char* rng_ptr = agg.ptr_val;
  NodeList empty_args;
  empty_args.value = null;
  empty_args.next = null;
  int idx = 0;

  while (true) {
    if (!ctfe_step()) return false;
    CtfeValue is_emp;
    if (!ctfe_call_defun(empty_fn, frame, &empty_args, rng_ptr, sname, depth, &is_emp)) return false;
    if (ctfe_is_truthy(&is_emp)) break;

    CtfeValue ev;
    if (!ctfe_call_defun(elem_fn, frame, &empty_args, rng_ptr, sname, depth, &ev)) return false;

    int saved_locals = frame.locals_count;
    if (node.params[0]) {
      Type it;
      ctfe_init_int_type(&it);
      CtfeVar* iv = ctfe_add_var(frame, node.params[0], &it, false, null);
      if (!iv) { ctfe_pop_locals(frame, saved_locals); return false; }
      CtfeValue idx_val;
      ctfe_make_int(idx, &idx_val);
      ctfe_write_mem(iv.storage, &iv.type, &idx_val);
    }
    Type et = ev.type;
    if (node.type.name && strcmp(node.type.name, "auto") != 0) et = node.type;
    CtfeVar* lv = ctfe_add_var(frame, node.ident, &et, false, null);
    if (!lv || !ctfe_write_mem(lv.storage, &lv.type, &ev)) {
      ctfe_pop_locals(frame, saved_locals);
      return false;
    }
    bool ok = ctfe_exec_stmt(frame, node.then);
    ctfe_pop_locals(frame, saved_locals);
    if (!ok) return false;
    if (frame.flow == CtfeFlow.FlowBreak) { frame.flow = CtfeFlow.FlowNone; break; }
    if (frame.flow == CtfeFlow.FlowContinue) frame.flow = CtfeFlow.FlowNone;
    if (frame.flow == CtfeFlow.FlowReturn) break;

    CtfeValue pop_ret;
    if (!ctfe_call_defun(pop_fn, frame, &empty_args, rng_ptr, sname, depth, &pop_ret)) return false;
    idx++;
  }
  return true;
}

/// Executes a `foreach` or `foreach_reverse` over a static array, slice, or range inside CTFE.
bool ctfe_exec_foreach(CtfeFrame* frame, Node* node) {
  CtfeValue agg;
  if (!ctfe_eval_expr(frame, node.lhs, &agg)) return false;
  if (agg.kind == CtfeValKind.CV_struct && agg.ptr_val && agg.type.name) {
    return ctfe_exec_foreach_range(frame, node, &agg);
  }
  char* base_ptr = agg.ptr_val;
  int len = 0;
  Type elem_t = agg.type;
  if (agg.kind == CtfeValKind.CV_slice) {
    len = agg.slice_len;
    elem_t.is_slice = false;
  } else if (agg.kind == CtfeValKind.CV_ptr && agg.type.array_dims > 0) {
    len = agg.type.array_sizes[0];
    ctfe_pop_array_dim(&elem_t);
  } else {
    ctfe_set_error("unsupported foreach aggregate in CTFE");
    return false;
  }
  int esz = get_type_size(&elem_t);
  bool rev = (node.val != 0);
  for (int step = 0; step < len; step++) {
    int i = rev ? (len - 1 - step) : step;
    int saved_locals = frame.locals_count;
    if (node.params[0]) {
      Type it;
      ctfe_init_int_type(&it);
      CtfeVar* iv = ctfe_add_var(frame, node.params[0], &it, false, null);
      if (!iv) { ctfe_pop_locals(frame, saved_locals); return false; }
      CtfeValue idx_val;
      ctfe_make_int(i, &idx_val);
      ctfe_write_mem(iv.storage, &iv.type, &idx_val);
    }
    char* elem_addr = base_ptr + i * esz;
    if (node.type.is_ref) {
      if (!ctfe_add_var(frame, node.ident, &elem_t, true, elem_addr)) {
        ctfe_pop_locals(frame, saved_locals);
        return false;
      }
    } else {
      CtfeValue ev;
      if (!ctfe_read_mem(elem_addr, &elem_t, &ev)) { ctfe_pop_locals(frame, saved_locals); return false; }
      CtfeVar* lv = ctfe_add_var(frame, node.ident, &elem_t, false, null);
      if (!lv || !ctfe_write_mem(lv.storage, &lv.type, &ev)) {
        ctfe_pop_locals(frame, saved_locals);
        return false;
      }
    }
    bool ok = ctfe_exec_stmt(frame, node.then);
    ctfe_pop_locals(frame, saved_locals);
    if (!ok) return false;
    if (frame.flow == CtfeFlow.FlowBreak) { frame.flow = CtfeFlow.FlowNone; break; }
    if (frame.flow == CtfeFlow.FlowContinue) { frame.flow = CtfeFlow.FlowNone; continue; }
    if (frame.flow == CtfeFlow.FlowReturn) break;
  }
  return true;
}

/// Executes a single statement node in `frame`, propagating return/break/continue flow.
bool ctfe_exec_stmt(CtfeFrame* frame, Node* node) {
  if (!ctfe_step()) return false;
  if (!node || frame.flow != CtfeFlow.FlowNone) return true;

  if (node.kind == NodeKind.NK_block) {
    int saved_locals = frame.locals_count;
    Node*[16] defers;
    int defer_count = 0;
    bool ok = true;
    for (NodeList* curr = &node.statements; curr && curr.value; curr = curr.next) {
      if (curr.value.kind == NodeKind.NK_scope_exit) {
        if (defer_count < 16) defers[defer_count++] = curr.value.lhs;
        continue;
      }
      if (!ctfe_exec_stmt(frame, curr.value)) { ok = false; break; }
      if (frame.flow != CtfeFlow.FlowNone) break;
    }
    if (ok && defer_count > 0) {
      CtfeFlow saved_flow = frame.flow;
      frame.flow = CtfeFlow.FlowNone;
      for (int di = defer_count - 1; di >= 0; di--) {
        if (!ctfe_exec_stmt(frame, defers[di])) { ok = false; break; }
      }
      if (frame.flow == CtfeFlow.FlowNone) frame.flow = saved_flow;
    }
    ctfe_pop_locals(frame, saved_locals);
    return ok;
  }
  if (node.kind == NodeKind.NK_var_decl) return ctfe_exec_var_decl(frame, node);
  if (node.kind == NodeKind.NK_while_) return ctfe_exec_while(frame, node);
  if (node.kind == NodeKind.NK_do_while) return ctfe_exec_do_while(frame, node);
  if (node.kind == NodeKind.NK_for_) return ctfe_exec_for(frame, node);
  if (node.kind == NodeKind.NK_foreach) return ctfe_exec_foreach(frame, node);
  if (node.kind == NodeKind.NK_switch_) return ctfe_exec_switch(frame, node);
  if (node.kind == NodeKind.NK_if_) {
    CtfeValue cv;
    if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
    if (ctfe_is_truthy(&cv)) return ctfe_exec_stmt(frame, node.then);
    if (node.else_) return ctfe_exec_stmt(frame, node.else_);
    return true;
  }
  if (node.kind == NodeKind.NK_return_) {
    if (node.lhs) {
      if (!ctfe_eval_expr(frame, node.lhs, &frame.ret_val)) return false;
    } else {
      ctfe_make_void(&frame.ret_val);
    }
    frame.flow = CtfeFlow.FlowReturn;
    return true;
  }
  if (node.kind == NodeKind.NK_break_) { frame.flow = CtfeFlow.FlowBreak; return true; }
  if (node.kind == NodeKind.NK_continue_) { frame.flow = CtfeFlow.FlowContinue; return true; }
  if (node.kind == NodeKind.NK_assert_) {
    CtfeValue cv;
    if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
    if (!ctfe_is_truthy(&cv)) { ctfe_set_error("assertion failure in CTFE"); return false; }
    return true;
  }

  CtfeValue ignored;
  return ctfe_eval_expr(frame, node, &ignored);
}

// --- Function call & entry points ---

bool ctfe_call_defun(Node* fn, CtfeFrame* caller_frame, NodeList* arg_nodes,
                     char* this_ptr, const(char)* this_struct_name,
                     int depth, CtfeValue* out_val) {
  if (!ctfe_step()) return false;
  if (depth > MAX_CTFE_DEPTH) { ctfe_set_error("CTFE recursion depth limit exceeded"); return false; }
  if (!fn || fn.is_decl_only || fn.is_extern_c || !fn.then) {
    ctfe_set_error("cannot call extern(C) or undefined function in CTFE");
    return false;
  }

  CtfeFrame callee;
  callee.locals_count = 0;
  callee.flow = CtfeFlow.FlowNone;
  ctfe_make_void(&callee.ret_val);
  callee.depth = depth;

  int param_idx = 0;
  if (this_ptr != null) {
    Type this_type;
    ctfe_init_int_type(&this_type);
    this_type.name = this_struct_name;
    this_type.ptr_depth = 1;
    CtfeVar* tv = ctfe_add_var(&callee, fn.params[0], &this_type, false, null);
    if (!tv) return false;
    *(cast(char**) tv.storage) = this_ptr;
    param_idx = 1;
  }

  for (NodeList* curr = arg_nodes; curr && curr.value; curr = curr.next) {
    if (param_idx >= MAX_PARAM_SIZE) {
      ctfe_pop_locals(&callee, 0);
      ctfe_set_error("too many arguments in CTFE call");
      return false;
    }
    Type pt = fn.params_types[param_idx];
    if (pt.is_ref) {
      CtfeLValue arg_lv;
      if (!ctfe_eval_lvalue(caller_frame, curr.value, &arg_lv) ||
          !ctfe_add_var(&callee, fn.params[param_idx], &pt, true, arg_lv.addr)) {
        ctfe_pop_locals(&callee, 0);
        return false;
      }
    } else {
      CtfeValue arg_val;
      if (!ctfe_eval_expr(caller_frame, curr.value, &arg_val)) {
        ctfe_pop_locals(&callee, 0);
        return false;
      }
      CtfeVar* pv = ctfe_add_var(&callee, fn.params[param_idx], &pt, false, null);
      if (!pv || !ctfe_write_mem(pv.storage, &pv.type, &arg_val)) {
        ctfe_pop_locals(&callee, 0);
        return false;
      }
    }
    param_idx++;
  }

  bool ok = ctfe_exec_stmt(&callee, fn.then);
  *out_val = callee.ret_val;
  ctfe_pop_locals(&callee, 0);
  return ok;
}

/// Attempts to evaluate `node` at compile time, storing the full `CtfeValue` in `out_val`.
bool ctfe_try_eval_value(Node* node, CtfeValue* out_val) {
  ctfe_steps = 0;
  ctfe_failed = false;
  ctfe_error_msg[0] = 0;
  ctfe_make_int(0, out_val);
  bool ok = ctfe_eval_expr(null, node, out_val);
  return ok && !ctfe_failed;
}

/// Evaluates `node` at compile time to a null-terminated string (used by `mixin(...)`).
bool ctfe_try_eval_str(Node* node, char** out_str) {
  ctfe_steps = 0;
  ctfe_failed = false;
  ctfe_error_msg[0] = 0;

  CtfeValue val;
  ctfe_make_int(0, &val);
  bool ok = ctfe_eval_expr(null, node, &val);
  if (!ok || ctfe_failed || val.kind != CtfeValKind.CV_slice || !val.ptr_val) {
    *out_str = null;
    return false;
  }
  char* res = cast(char*) calloc(1, val.slice_len + 1);
  memcpy(res, val.ptr_val, val.slice_len);
  res[val.slice_len] = '\0';
  *out_str = res;
  return true;
}

/// Attempts to evaluate `node` at compile time, storing the integer result in `out_val`.
bool ctfe_try_eval(Node* node, int* out_val) {
  ctfe_steps = 0;
  ctfe_failed = false;
  ctfe_error_msg[0] = 0;

  CtfeValue val;
  ctfe_make_int(0, &val);
  bool ok = ctfe_eval_expr(null, node, &val);
  if (!ok || ctfe_failed) {
    *out_val = 0;
    return false;
  }
  *out_val = cast(int) val.int_val;
  return true;
}

/// Evaluates `node` at compile time or aborts compilation with a CTFE error.
int ctfe_eval_const(Node* node) {
  int val = 0;
  if (!ctfe_try_eval(node, &val)) {
    if (ctfe_error_msg[0] != 0) {
      error(&ctfe_error_msg[0]);
    } else {
      error("expression is not a compile-time constant");
    }
  }
  return val;
}

/// Resets global compiler tables between CTFE unit tests.
void ctfe_reset_test_state() {
  init_types();
  registered_structs_count = 0;
  registered_functions_count = 0;
  registered_templates_count = 0;
  registered_aliases_count = 0;
  constants_count = 0;
  code_count = 0;
  for (int i = 0; i < MAX_CODE; i++) {
    code[i] = null;
  }
}

unittest {
  int res = 0;
  ctfe_reset_test_state();
  user_input = cast(char*) "int fib(int n) { if (n <= 1) return n; return fib(n - 1) + fib(n - 2); }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "fib(10)";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 55);
  ctfe_reset_test_state();
}

unittest {
  int res = 0;
  ctfe_reset_test_state();
  user_input = cast(char*) "int sum(int n) { int s = 0; for (int i = 1; i <= n; i++) { s += i; } return s; } int gcd(int a, int b) { while (b != 0) { int t = a % b; a = b; b = t; } return a; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "sum(10)";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 55);
  user_input = cast(char*) "gcd(48, 18)";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 6);
  ctfe_reset_test_state();
}

unittest {
  int res = 0;
  ctfe_reset_test_state();
  user_input = cast(char*) "struct Counter { int v; void add(int d) { this.v += d; } } int run_counter() { Counter c; c.v = 10; c.add(5); c.add(7); return c.v; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "run_counter()";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 22);
  ctfe_reset_test_state();
}

unittest {
  int res = 0;
  ctfe_reset_test_state();
  user_input = cast(char*) "int arr_sum() { int[4] a; a[0] = 3; a[1] = 4; a[2] = 5; a[3] = 6; int* p = &a[0]; int s = 0; for (int i = 0; i < a.length; i++) s += *(p + i); return s; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "arr_sum()";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 18);
  ctfe_reset_test_state();
}

unittest {
  int res = 0;
  ctfe_reset_test_state();
  user_input = cast(char*) "void bump(ref int x) { x += 3; } int test_ctrl(int k) { int a = 7; bump(a); int r = 0; switch (k) { case 1: r = a; break; default: r = 99; break; } int z = 0; if (z != 0 && (10 / z) == 1) return -1; return (r == 10) ? cast(int)(cast(ubyte)260) : 0; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "test_ctrl(1)";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 4);
  ctfe_reset_test_state();
}

unittest {
  int res = 0;
  ctfe_reset_test_state();
  user_input = cast(char*) "int inf() { while (1) {} return 0; } int deep(int n) { return deep(n + 1); } int divz() { return 1 / 0; } extern(C) int ext_f();";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "inf()"; token = tokenize(user_input); assert(!ctfe_try_eval(expr(), &res));
  user_input = cast(char*) "deep(0)"; token = tokenize(user_input); assert(!ctfe_try_eval(expr(), &res));
  user_input = cast(char*) "divz()"; token = tokenize(user_input); assert(!ctfe_try_eval(expr(), &res));
  user_input = cast(char*) "ext_f()"; token = tokenize(user_input); assert(!ctfe_try_eval(expr(), &res));
  ctfe_reset_test_state();
}

unittest {
  ctfe_reset_test_state();
  user_input = cast(char*) "int sq(int x) { return x * x; } enum S5 = sq(5); static assert(S5 == 25); static if (sq(3) == 9) { int ok_fn() { return 1; } } else { int bad_fn() { return 0; } } static foreach (k; 0 .. 3) { static assert(sq(k) == k * k); }";
  token = tokenize(user_input);
  program();
  int s5_val = 0;
  Token tS5; tS5.str = cast(char*) "S5"; tS5.len = 2;
  assert(lookup_constant(&tS5, &s5_val) && s5_val == 25);
  assert(find_function("_D_ok_fn") != null);
  assert(find_function("_D_bad_fn") == null);
  ctfe_reset_test_state();
}

unittest {
  int res = 0;
  ctfe_reset_test_state();
  user_input = cast(char*) "int ctfe_str_sum(const(char)[] s) { int acc = 0; foreach (c; s) acc += cast(int) c; return acc; } int ctfe_slice_test() { int[5] a; for (int i = 0; i < 5; i++) a[i] = i + 1; int[] sub = a[1 .. 4]; foreach (ref x; sub) x = x * 10; int total = 0; foreach_reverse (i, v; sub) total += v + i; return total; } int ctfe_float_sqrt_x100(double x) { double g = x; for (int i = 0; i < 12; i++) g = 0.5 * (g + x / g); return cast(int)(g * 100.0 + 0.5); } int ctfe_do_scope() { int v = 1; { scope(exit) v = v * 10; do { v += 2; } while (v < 5); } return v; } int dbl(int x) { return x * 2; } int ctfe_ufcs(int x) { return x.dbl() + 1; } int ctfe_long_shift() { long x = 1; x = x << 35; return cast(int)(x >> 32); }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "ctfe_str_sum(\"ABC\")"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 198);
  user_input = cast(char*) "\"hello\".length"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 5);
  user_input = cast(char*) "ctfe_slice_test()"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 93);
  user_input = cast(char*) "ctfe_float_sqrt_x100(9.0)"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 300);
  user_input = cast(char*) "ctfe_do_scope()"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 50);
  user_input = cast(char*) "ctfe_ufcs(20)"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 41);
  user_input = cast(char*) "ctfe_long_shift()"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 8);

  // Range foreach/foreach_reverse, rvalue struct chaining, fnptr, and string mixin
  user_input = cast(char*) "struct CRng { int lo; int hi; bool empty() { return lo >= hi; } int front() { return lo; } void popFront() { lo = lo + 1; } int back() { return hi - 1; } void popBack() { hi = hi - 1; } } CRng make_rng(int a, int b) { CRng r; r.lo = a; r.hi = b; return r; } int sum_rng() { int s = 0; foreach (v; make_rng(1, 5)) s += v; foreach_reverse (i, v; make_rng(1, 4)) s += v * 10 + i; return s; } int inc1(int x) { return x + 1; } int apply_fp(int function(int) f, int x) { return f(x); } const(char)[] gen_expr() { return \"6 * 7\"; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "sum_rng()"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 73);
  user_input = cast(char*) "make_rng(3, 9).lo"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 3);
  user_input = cast(char*) "apply_fp(&inc1, 41)"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 42);
  user_input = cast(char*) "mixin(gen_expr())"; token = tokenize(user_input);
  assert(eval_const_expr(expr()) == 42);
  ctfe_reset_test_state();
}

unittest {
  ctfe_reset_test_state();
  user_input = cast(char*) "int ctfe_flag() { if (__ctfe) return 100; return 1; } @__ctfe int ctfe_only_lead(int x) { return x * 3; } int ctfe_only_trail(int x) @__ctfe { return x + 7; }";
  token = tokenize(user_input);
  program();
  int res = 0;
  user_input = cast(char*) "ctfe_flag()"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 100);
  user_input = cast(char*) "__ctfe ? 7 : 9"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 7);
  user_input = cast(char*) "ctfe_only_lead(14)"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 42);
  user_input = cast(char*) "ctfe_only_trail(35)"; token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res) && res == 42);
  FunctionSymbol* fs1 = find_function("_D_ctfe_only_lead_i");
  FunctionSymbol* fs2 = find_function("_D_ctfe_only_trail_i");
  assert(fs1 != null && fs1.is_ctfe_only);
  assert(fs2 != null && fs2.is_ctfe_only);
  ctfe_reset_test_state();
}

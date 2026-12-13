module d2qbe.ctfe;

import d2qbe.c_declarations;
import d2qbe.config;
import d2qbe.parse;
import d2qbe.tokenize;

enum CtfeValKind {
  CV_void,
  CV_int,
  CV_ptr,
  CV_struct,
}

struct CtfeValue {
  CtfeValKind kind;
  int int_val;
  char* ptr_val;
  int struct_size;
  Type type;
}

struct CtfeLValue {
  char* addr;
  Type type;
}

struct CtfeVar {
  const(char)* name;
  int name_len;
  Type type;
  bool is_ref;
  char* storage;
  int storage_size;
  bool owns_storage;
}

enum CtfeFlow {
  FlowNone,
  FlowReturn,
  FlowBreak,
  FlowContinue,
}

struct CtfeFrame {
  CtfeVar[MAX_CTFE_LOCALS] locals;
  int locals_count;
  CtfeFlow flow;
  CtfeValue ret_val;
  int depth;
}

int ctfe_steps = 0;
bool ctfe_failed = false;
char[256] ctfe_error_msg;

void ctfe_set_error(const(char)* msg) {
  if (!ctfe_failed) {
    ctfe_failed = true;
    snprintf(&ctfe_error_msg[0], 256, "%s", msg);
  }
}

bool ctfe_step() {
  if (ctfe_failed) return false;
  ctfe_steps++;
  if (ctfe_steps > MAX_CTFE_STEPS) {
    ctfe_set_error("CTFE step limit exceeded");
    return false;
  }
  return true;
}

void ctfe_init_int_type(Type* t) {
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  for (int i = 0; i < 5; i++) {
    t.array_sizes[i] = 0;
  }
}

void ctfe_make_int(int v, CtfeValue* out_val) {
  out_val.kind = CtfeValKind.CV_int;
  out_val.int_val = v;
  out_val.ptr_val = null;
  out_val.struct_size = 0;
  ctfe_init_int_type(&out_val.type);
}

void ctfe_make_void(CtfeValue* out_val) {
  out_val.kind = CtfeValKind.CV_void;
  out_val.int_val = 0;
  out_val.ptr_val = null;
  out_val.struct_size = 0;
  ctfe_init_int_type(&out_val.type);
  out_val.type.name = "void";
}

bool ctfe_is_struct_type(Type* t) {
  if (!t || !t.name) return false;
  if (t.ptr_depth > 0 || t.array_dims > 0 || t.is_slice) return false;
  return find_struct(t.name) != null;
}

int ctfe_elem_size(Type* t) {
  if (t.ptr_depth > 0) {
    Type elem = *t;
    elem.ptr_depth--;
    return get_type_size(&elem);
  }
  if (t.array_dims > 0) {
    Type elem = *t;
    for (int i = 0; i < elem.array_dims - 1; i++) {
      elem.array_sizes[i] = elem.array_sizes[i + 1];
    }
    elem.array_sizes[elem.array_dims - 1] = 0;
    elem.array_dims--;
    return get_type_size(&elem);
  }
  return 1;
}

bool ctfe_read_mem(char* addr, Type* t, CtfeValue* out_val) {
  if (!addr) {
    ctfe_set_error("null pointer dereference in CTFE");
    return false;
  }
  if (t.ptr_depth > 0) {
    out_val.kind = CtfeValKind.CV_ptr;
    out_val.int_val = 0;
    char** pp = cast(char**) addr;
    out_val.ptr_val = *pp;
    out_val.struct_size = 0;
    out_val.type = *t;
    return true;
  }
  if (t.array_dims > 0) {
    // Array decay to pointer to first element
    out_val.kind = CtfeValKind.CV_ptr;
    out_val.int_val = 0;
    out_val.ptr_val = addr;
    out_val.struct_size = 0;
    out_val.type = *t;
    return true;
  }
  if (ctfe_is_struct_type(t)) {
    StructType* st = find_struct(t.name);
    int sz = st.size > 0 ? st.size : 1;
    char* copy_buf = cast(char*) calloc(1, sz);
    memcpy(copy_buf, addr, sz);
    out_val.kind = CtfeValKind.CV_struct;
    out_val.int_val = 0;
    out_val.ptr_val = copy_buf;
    out_val.struct_size = sz;
    out_val.type = *t;
    return true;
  }
  int sz = get_type_size(t);
  int iv = 0;
  if (sz == 1) {
    if (strcmp(t.name, "ubyte") == 0 || strcmp(t.name, "bool") == 0) {
      ubyte* p1 = cast(ubyte*) addr;
      iv = cast(int) (*p1);
    } else {
      char* p1 = addr;
      iv = cast(int) (*p1);
    }
  } else if (sz == 2) {
    ushort* p2 = cast(ushort*) addr;
    iv = cast(int) (*p2);
  } else {
    int* p4 = cast(int*) addr;
    iv = *p4;
  }
  ctfe_make_int(iv, out_val);
  out_val.type = *t;
  return true;
}

bool ctfe_write_mem(char* addr, Type* t, CtfeValue* val) {
  if (!addr) {
    ctfe_set_error("null pointer write in CTFE");
    return false;
  }
  if (t.ptr_depth > 0) {
    char** pp = cast(char**) addr;
    *pp = val.ptr_val;
    return true;
  }
  if (ctfe_is_struct_type(t)) {
    StructType* st = find_struct(t.name);
    if (val.kind != CtfeValKind.CV_struct || !val.ptr_val) {
      ctfe_set_error("expected struct value in CTFE assignment");
      return false;
    }
    int sz = st.size > 0 ? st.size : 1;
    memcpy(addr, val.ptr_val, sz);
    return true;
  }
  int sz = get_type_size(t);
  if (sz == 1) {
    if (strcmp(t.name, "bool") == 0) {
      *addr = val.int_val != 0 ? 1 : 0;
    } else {
      *addr = cast(char) val.int_val;
    }
  } else if (sz == 2) {
    ushort* p2 = cast(ushort*) addr;
    *p2 = cast(ushort) val.int_val;
  } else {
    int* p4 = cast(int*) addr;
    *p4 = val.int_val;
  }
  return true;
}

CtfeVar* ctfe_find_var(CtfeFrame* frame, const(Token)* ident) {
  if (!frame || !ident) return null;
  for (int i = frame.locals_count - 1; i >= 0; i--) {
    if (frame.locals[i].name_len == ident.len &&
        strncmp(frame.locals[i].name, ident.str, ident.len) == 0) {
      return &frame.locals[i];
    }
  }
  return null;
}

CtfeVar* ctfe_find_var_by_cstr(CtfeFrame* frame, const(char)* name) {
  if (!frame || !name) return null;
  int len = cast(int) strlen(name);
  for (int i = frame.locals_count - 1; i >= 0; i--) {
    if (frame.locals[i].name_len == len &&
        strncmp(frame.locals[i].name, name, len) == 0) {
      return &frame.locals[i];
    }
  }
  return null;
}

CtfeVar* ctfe_add_var(CtfeFrame* frame, const(Token)* ident, Type* t, bool is_ref, char* ref_addr) {
  if (frame.locals_count >= MAX_CTFE_LOCALS) {
    ctfe_set_error("too many local variables in CTFE frame");
    return null;
  }
  CtfeVar* v = &frame.locals[frame.locals_count++];
  if (ident) {
    v.name = ident.str;
    v.name_len = ident.len;
  } else {
    v.name = null;
    v.name_len = 0;
  }
  v.type = *t;
  v.type.is_ref = is_ref;
  v.is_ref = is_ref;
  if (is_ref) {
    v.storage = ref_addr;
    v.storage_size = 0;
    v.owns_storage = false;
  } else {
    int sz = get_type_size(t);
    int alloc_sz = sz < 8 ? 8 : sz;
    v.storage = cast(char*) calloc(1, alloc_sz);
    v.storage_size = alloc_sz;
    v.owns_storage = true;
  }
  return v;
}

void ctfe_pop_locals(CtfeFrame* frame, int target_count) {
  while (frame.locals_count > target_count) {
    frame.locals_count--;
    if (frame.locals[frame.locals_count].owns_storage && frame.locals[frame.locals_count].storage) {
      free(frame.locals[frame.locals_count].storage);
      frame.locals[frame.locals_count].storage = null;
    }
  }
}

int ctfe_count_defun_params(Node* fn) {
  int n = 0;
  while (n < MAX_PARAM_SIZE && fn.params_types[n].name != null) {
    n++;
  }
  return n;
}

Node* ctfe_find_defun(const(char)* name, int name_len, int arg_count) {
  Node* fallback = null;
  for (int i = 0; i < code_count; i++) {
    Node* n = code[i];
    if (!n || n.kind != NodeKind.NK_defun || !n.ident) continue;
    if (n.ident.len == name_len && strncmp(n.ident.str, name, name_len) == 0) {
      int pcount = ctfe_count_defun_params(n);
      if (pcount == arg_count) {
        if (!n.is_decl_only) return n;
        fallback = n;
      }
    }
  }
  return fallback;
}

bool ctfe_eval_expr(CtfeFrame* frame, Node* node, CtfeValue* out_val);
bool ctfe_exec_stmt(CtfeFrame* frame, Node* node);
bool ctfe_call_defun(Node* fn, CtfeFrame* caller_frame, NodeList* arg_nodes,
                     char* this_ptr, const(char)* this_struct_name,
                     int depth, CtfeValue* out_val);

bool ctfe_eval_lvalue(CtfeFrame* frame, Node* node, CtfeLValue* out_lval) {
  if (!ctfe_step()) return false;
  if (!node) {
    ctfe_set_error("null lvalue in CTFE");
    return false;
  }

  if (node.kind == NodeKind.NK_lvar) {
    CtfeVar* v = ctfe_find_var(frame, node.ident);
    if (v) {
      out_lval.addr = v.storage;
      out_lval.type = v.type;
      out_lval.type.is_ref = false;
      return true;
    }
    // Implicit member access on `this` inside struct methods
    CtfeVar* this_var = ctfe_find_var_by_cstr(frame, "this");
    if (this_var && this_var.type.name) {
      StructType* st = find_struct(this_var.type.name);
      if (st) {
        Member* m = find_member(st, node.ident);
        if (m) {
          char** pp = cast(char**) this_var.storage;
          char* base = *pp;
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

  if (node.kind == NodeKind.NK_deref) {
    CtfeValue ptr_v;
    if (!ctfe_eval_expr(frame, node.lhs, &ptr_v)) return false;
    if (ptr_v.kind != CtfeValKind.CV_ptr || !ptr_v.ptr_val) {
      ctfe_set_error("invalid pointer dereference in CTFE");
      return false;
    }
    out_lval.addr = ptr_v.ptr_val;
    out_lval.type = ptr_v.type;
    if (out_lval.type.ptr_depth > 0) {
      out_lval.type.ptr_depth--;
    }
    return true;
  }

  if (node.kind == NodeKind.NK_index) {
    CtfeValue idx_v;
    if (!ctfe_eval_expr(frame, node.rhs, &idx_v)) return false;
    int idx = idx_v.int_val;

    CtfeLValue base_lv;
    if (node.lhs.kind == NodeKind.NK_lvar || node.lhs.kind == NodeKind.NK_dot || node.lhs.kind == NodeKind.NK_index) {
      if (!ctfe_eval_lvalue(frame, node.lhs, &base_lv)) return false;
      if (base_lv.type.array_dims > 0) {
        int dim0 = base_lv.type.array_sizes[0];
        if (idx < 0 || idx >= dim0) {
          ctfe_set_error("array index out of bounds in CTFE");
          return false;
        }
        Type elem_t = base_lv.type;
        for (int i = 0; i < elem_t.array_dims - 1; i++) {
          elem_t.array_sizes[i] = elem_t.array_sizes[i + 1];
        }
        elem_t.array_sizes[elem_t.array_dims - 1] = 0;
        elem_t.array_dims--;
        int esz = get_type_size(&elem_t);
        out_lval.addr = base_lv.addr + idx * esz;
        out_lval.type = elem_t;
        return true;
      }
      if (base_lv.type.ptr_depth > 0) {
        char** pp = cast(char**) base_lv.addr;
        char* p = *pp;
        if (!p) {
          ctfe_set_error("null pointer index in CTFE");
          return false;
        }
        Type elem_t = base_lv.type;
        elem_t.ptr_depth--;
        int esz = get_type_size(&elem_t);
        out_lval.addr = p + idx * esz;
        out_lval.type = elem_t;
        return true;
      }
    }
    CtfeValue base_v;
    if (!ctfe_eval_expr(frame, node.lhs, &base_v)) return false;
    if (base_v.kind != CtfeValKind.CV_ptr || !base_v.ptr_val) {
      ctfe_set_error("cannot index non-array/non-pointer in CTFE");
      return false;
    }
    Type elem_t = base_v.type;
    if (elem_t.ptr_depth > 0) elem_t.ptr_depth--;
    int esz = get_type_size(&elem_t);
    out_lval.addr = base_v.ptr_val + idx * esz;
    out_lval.type = elem_t;
    return true;
  }

  if (node.kind == NodeKind.NK_dot) {
    char* base_addr = null;
    const(char)* struct_name = null;

    CtfeLValue lhs_lv;
    if (!ctfe_eval_lvalue(frame, node.lhs, &lhs_lv)) return false;
    if (lhs_lv.type.ptr_depth > 0) {
      char** pp = cast(char**) lhs_lv.addr;
      base_addr = *pp;
      struct_name = lhs_lv.type.name;
    } else {
      base_addr = lhs_lv.addr;
      struct_name = lhs_lv.type.name;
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

  ctfe_set_error("expression is not an lvalue in CTFE");
  return false;
}

bool ctfe_eval_expr(CtfeFrame* frame, Node* node, CtfeValue* out_val) {
  if (!ctfe_step()) return false;
  if (!node) {
    ctfe_make_void(out_val);
    return true;
  }

  if (node.kind == NodeKind.NK_num) {
    ctfe_make_int(node.val, out_val);
    return true;
  }

  if (node.kind == NodeKind.NK_lvar || node.kind == NodeKind.NK_deref || node.kind == NodeKind.NK_index) {
    CtfeLValue lv;
    if (!ctfe_eval_lvalue(frame, node, &lv)) return false;
    return ctfe_read_mem(lv.addr, &lv.type, out_val);
  }

  if (node.kind == NodeKind.NK_addr) {
    CtfeLValue lv;
    if (!ctfe_eval_lvalue(frame, node.lhs, &lv)) return false;
    out_val.kind = CtfeValKind.CV_ptr;
    out_val.int_val = 0;
    out_val.ptr_val = lv.addr;
    out_val.struct_size = 0;
    out_val.type = lv.type;
    out_val.type.ptr_depth++;
    return true;
  }

  if (node.kind == NodeKind.NK_dot) {
    // Handle built-in properties .length and .sizeof on variables
    if (node.ident && node.ident.len == 6 && strncmp(node.ident.str, "length", 6) == 0) {
      CtfeLValue lv;
      if (ctfe_eval_lvalue(frame, node.lhs, &lv)) {
        if (lv.type.array_dims > 0) {
          ctfe_make_int(lv.type.array_sizes[0], out_val);
          return true;
        }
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

  if (node.kind == NodeKind.NK_cast_) {
    CtfeValue inner;
    if (!ctfe_eval_expr(frame, node.lhs, &inner)) return false;
    if (node.type.ptr_depth > 0) {
      out_val.kind = CtfeValKind.CV_ptr;
      out_val.int_val = 0;
      out_val.ptr_val = inner.ptr_val;
      out_val.struct_size = 0;
      out_val.type = node.type;
      return true;
    }
    int cast_v = inner.int_val;
    if (strcmp(node.type.name, "bool") == 0) {
      cast_v = (cast_v != 0) ? 1 : 0;
    } else if (strcmp(node.type.name, "char") == 0) {
      cast_v = cast(int) (cast(char) cast_v);
    } else if (strcmp(node.type.name, "ubyte") == 0) {
      cast_v = cast(int) (cast(ubyte) cast_v);
    } else if (strcmp(node.type.name, "ushort") == 0) {
      cast_v = cast(int) (cast(ushort) cast_v);
    }
    ctfe_make_int(cast_v, out_val);
    out_val.type = node.type;
    return true;
  }

  if (node.kind == NodeKind.NK_assign) {
    CtfeValue rhs_v;
    if (!ctfe_eval_expr(frame, node.rhs, &rhs_v)) return false;
    CtfeLValue lv;
    if (!ctfe_eval_lvalue(frame, node.lhs, &lv)) return false;
    if (!ctfe_write_mem(lv.addr, &lv.type, &rhs_v)) return false;
    *out_val = rhs_v;
    return true;
  }

  if (node.kind == NodeKind.NK_pre_inc || node.kind == NodeKind.NK_pre_dec ||
      node.kind == NodeKind.NK_post_inc || node.kind == NodeKind.NK_post_dec) {
    CtfeLValue lv;
    if (!ctfe_eval_lvalue(frame, node.lhs, &lv)) return false;
    CtfeValue old_v;
    if (!ctfe_read_mem(lv.addr, &lv.type, &old_v)) return false;
    CtfeValue new_v = old_v;
    int delta = (node.kind == NodeKind.NK_pre_inc || node.kind == NodeKind.NK_post_inc) ? 1 : -1;
    if (old_v.kind == CtfeValKind.CV_ptr) {
      int esz = ctfe_elem_size(&lv.type);
      new_v.ptr_val = old_v.ptr_val + delta * esz;
    } else {
      new_v.int_val = old_v.int_val + delta;
    }
    if (!ctfe_write_mem(lv.addr, &lv.type, &new_v)) return false;
    if (node.kind == NodeKind.NK_post_inc || node.kind == NodeKind.NK_post_dec) {
      *out_val = old_v;
    } else {
      *out_val = new_v;
    }
    return true;
  }

  if (node.kind == NodeKind.NK_logical_not) {
    CtfeValue not_v;
    if (!ctfe_eval_expr(frame, node.lhs, &not_v)) return false;
    int truth = (not_v.kind == CtfeValKind.CV_ptr) ? (not_v.ptr_val != null ? 1 : 0) : (not_v.int_val != 0 ? 1 : 0);
    ctfe_make_int(truth == 0 ? 1 : 0, out_val);
    return true;
  }

  if (node.kind == NodeKind.NK_bitwise_not) {
    CtfeValue bnot_v;
    if (!ctfe_eval_expr(frame, node.lhs, &bnot_v)) return false;
    ctfe_make_int(~bnot_v.int_val, out_val);
    return true;
  }

  if (node.kind == NodeKind.NK_logical_and) {
    CtfeValue lhs_v;
    if (!ctfe_eval_expr(frame, node.lhs, &lhs_v)) return false;
    int ltruth = (lhs_v.kind == CtfeValKind.CV_ptr) ? (lhs_v.ptr_val != null ? 1 : 0) : (lhs_v.int_val != 0 ? 1 : 0);
    if (ltruth == 0) {
      ctfe_make_int(0, out_val);
      return true;
    }
    CtfeValue rhs_v;
    if (!ctfe_eval_expr(frame, node.rhs, &rhs_v)) return false;
    int rtruth = (rhs_v.kind == CtfeValKind.CV_ptr) ? (rhs_v.ptr_val != null ? 1 : 0) : (rhs_v.int_val != 0 ? 1 : 0);
    ctfe_make_int(rtruth != 0 ? 1 : 0, out_val);
    return true;
  }

  if (node.kind == NodeKind.NK_logical_or) {
    CtfeValue lhs_v;
    if (!ctfe_eval_expr(frame, node.lhs, &lhs_v)) return false;
    int ltruth = (lhs_v.kind == CtfeValKind.CV_ptr) ? (lhs_v.ptr_val != null ? 1 : 0) : (lhs_v.int_val != 0 ? 1 : 0);
    if (ltruth != 0) {
      ctfe_make_int(1, out_val);
      return true;
    }
    CtfeValue rhs_v;
    if (!ctfe_eval_expr(frame, node.rhs, &rhs_v)) return false;
    int rtruth = (rhs_v.kind == CtfeValKind.CV_ptr) ? (rhs_v.ptr_val != null ? 1 : 0) : (rhs_v.int_val != 0 ? 1 : 0);
    ctfe_make_int(rtruth != 0 ? 1 : 0, out_val);
    return true;
  }

  if (node.kind == NodeKind.NK_ternary) {
    CtfeValue cv;
    if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
    int ctruth = (cv.kind == CtfeValKind.CV_ptr) ? (cv.ptr_val != null ? 1 : 0) : (cv.int_val != 0 ? 1 : 0);
    if (ctruth != 0) {
      return ctfe_eval_expr(frame, node.then, out_val);
    } else {
      return ctfe_eval_expr(frame, node.else_, out_val);
    }
  }

  if (node.kind == NodeKind.NK_add || node.kind == NodeKind.NK_sub ||
      node.kind == NodeKind.NK_mul || node.kind == NodeKind.NK_div ||
      node.kind == NodeKind.NK_mod || node.kind == NodeKind.NK_lt_op ||
      node.kind == NodeKind.NK_le || node.kind == NodeKind.NK_eq ||
      node.kind == NodeKind.NK_ne || node.kind == NodeKind.NK_bitwise_and ||
      node.kind == NodeKind.NK_bitwise_or || node.kind == NodeKind.NK_bitwise_xor ||
      node.kind == NodeKind.NK_lshift || node.kind == NodeKind.NK_rshift) {
    CtfeValue lhs_v;
    CtfeValue rhs_v;
    if (!ctfe_eval_expr(frame, node.lhs, &lhs_v)) return false;
    if (!ctfe_eval_expr(frame, node.rhs, &rhs_v)) return false;

    if (lhs_v.kind == CtfeValKind.CV_ptr && rhs_v.kind == CtfeValKind.CV_int) {
      int esz = ctfe_elem_size(&lhs_v.type);
      if (node.kind == NodeKind.NK_add) {
        *out_val = lhs_v;
        out_val.ptr_val = lhs_v.ptr_val + rhs_v.int_val * esz;
        return true;
      }
      if (node.kind == NodeKind.NK_sub) {
        *out_val = lhs_v;
        out_val.ptr_val = lhs_v.ptr_val - rhs_v.int_val * esz;
        return true;
      }
    }
    if (lhs_v.kind == CtfeValKind.CV_ptr && rhs_v.kind == CtfeValKind.CV_ptr) {
      if (node.kind == NodeKind.NK_eq) {
        ctfe_make_int(lhs_v.ptr_val == rhs_v.ptr_val ? 1 : 0, out_val);
        return true;
      }
      if (node.kind == NodeKind.NK_ne) {
        ctfe_make_int(lhs_v.ptr_val != rhs_v.ptr_val ? 1 : 0, out_val);
        return true;
      }
    }

    int a = lhs_v.int_val;
    int b = rhs_v.int_val;
    int res = 0;
    if (node.kind == NodeKind.NK_add) res = a + b;
    else if (node.kind == NodeKind.NK_sub) res = a - b;
    else if (node.kind == NodeKind.NK_mul) res = a * b;
    else if (node.kind == NodeKind.NK_div) {
      if (b == 0) {
        ctfe_set_error("division by zero in CTFE");
        return false;
      }
      res = a / b;
    } else if (node.kind == NodeKind.NK_mod) {
      if (b == 0) {
        ctfe_set_error("modulo by zero in CTFE");
        return false;
      }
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

    ctfe_make_int(res, out_val);
    return true;
  }

  if (node.kind == NodeKind.NK_funcall) {
    int depth = frame ? frame.depth + 1 : 1;

    // Count arguments
    int arg_count = 0;
    for (NodeList* curr = &node.args; curr && curr.value; curr = curr.next) {
      arg_count++;
    }

    // Struct member call: obj.method(args...)
    if (node.lhs && node.lhs.kind == NodeKind.NK_dot) {
      CtfeLValue recv_lv;
      if (!ctfe_eval_lvalue(frame, node.lhs.lhs, &recv_lv)) return false;
      char* this_ptr = recv_lv.addr;
      const(char)* struct_name = recv_lv.type.name;
      if (recv_lv.type.ptr_depth > 0) {
        char** pp = cast(char**) recv_lv.addr;
        this_ptr = *pp;
      }
      if (!struct_name) {
        ctfe_set_error("cannot resolve receiver type for member call in CTFE");
        return false;
      }
      char[256] mangled_buf;
      snprintf(&mangled_buf[0], 256, "_D_struct_%s_%.*s", struct_name, node.lhs.ident.len, node.lhs.ident.str);
      int mlen = cast(int) strlen(&mangled_buf[0]);
      Node* fn = ctfe_find_defun(&mangled_buf[0], mlen, arg_count + 1);
      if (!fn) {
        ctfe_set_error("undefined member function in CTFE");
        return false;
      }
      return ctfe_call_defun(fn, frame, &node.args, this_ptr, struct_name, depth, out_val);
    }

    if (!node.ident) {
      ctfe_set_error("invalid function call in CTFE");
      return false;
    }

    // Struct constructor call: StructName(args...)
    if (node.type.name && find_struct(node.type.name) != null) {
      StructType* st = find_struct(node.type.name);
      Node* ctor = ctfe_find_defun(node.ident.str, node.ident.len, arg_count + 1);
      if (!ctor) {
        ctfe_set_error("undefined struct constructor in CTFE");
        return false;
      }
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
    if (!fn) {
      ctfe_set_error("undefined function in CTFE");
      return false;
    }
    return ctfe_call_defun(fn, frame, &node.args, null, null, depth, out_val);
  }

  ctfe_set_error("unsupported expression in CTFE");
  return false;
}

bool ctfe_exec_stmt(CtfeFrame* frame, Node* node) {
  if (!ctfe_step()) return false;
  if (!node) return true;
  if (frame.flow != CtfeFlow.FlowNone) return true;

  if (node.kind == NodeKind.NK_block) {
    int saved_locals = frame.locals_count;
    for (NodeList* curr = &node.statements; curr && curr.value; curr = curr.next) {
      if (!ctfe_exec_stmt(frame, curr.value)) {
        ctfe_pop_locals(frame, saved_locals);
        return false;
      }
      if (frame.flow != CtfeFlow.FlowNone) break;
    }
    ctfe_pop_locals(frame, saved_locals);
    return true;
  }

  if (node.kind == NodeKind.NK_var_decl) {
    Type decl_type = node.type;
    bool has_init = (node.lhs != null);
    CtfeValue init_val;
    ctfe_make_int(0, &init_val);

    if (decl_type.is_ref) {
      if (!has_init) {
        ctfe_set_error("ref variable requires initializer in CTFE");
        return false;
      }
      Node* target_node = node.lhs;
      if (target_node.kind == NodeKind.NK_addr) {
        target_node = target_node.lhs;
      }
      CtfeLValue lv;
      if (!ctfe_eval_lvalue(frame, target_node, &lv)) return false;
      if (decl_type.name && strcmp(decl_type.name, "auto") == 0) {
        decl_type = lv.type;
      }
      CtfeVar* rv = ctfe_add_var(frame, node.ident, &decl_type, true, lv.addr);
      return rv != null;
    }

    if (has_init) {
      if (!ctfe_eval_expr(frame, node.lhs, &init_val)) return false;
      if (decl_type.name && strcmp(decl_type.name, "auto") == 0) {
        decl_type = init_val.type;
      }
    } else if (decl_type.name && strcmp(decl_type.name, "auto") == 0) {
      ctfe_init_int_type(&decl_type);
    }

    CtfeVar* v = ctfe_add_var(frame, node.ident, &decl_type, false, null);
    if (!v) return false;
    if (has_init) {
      if (!ctfe_write_mem(v.storage, &v.type, &init_val)) return false;
    }
    return true;
  }

  if (node.kind == NodeKind.NK_if_) {
    CtfeValue cv;
    if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
    int ctruth = (cv.kind == CtfeValKind.CV_ptr) ? (cv.ptr_val != null ? 1 : 0) : (cv.int_val != 0 ? 1 : 0);
    if (ctruth != 0) {
      return ctfe_exec_stmt(frame, node.then);
    } else if (node.else_) {
      return ctfe_exec_stmt(frame, node.else_);
    }
    return true;
  }

  if (node.kind == NodeKind.NK_while_) {
    while (true) {
      if (!ctfe_step()) return false;
      CtfeValue cv;
      if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
      int ctruth = (cv.kind == CtfeValKind.CV_ptr) ? (cv.ptr_val != null ? 1 : 0) : (cv.int_val != 0 ? 1 : 0);
      if (ctruth == 0) break;
      if (!ctfe_exec_stmt(frame, node.then)) return false;
      if (frame.flow == CtfeFlow.FlowBreak) {
        frame.flow = CtfeFlow.FlowNone;
        break;
      }
      if (frame.flow == CtfeFlow.FlowContinue) {
        frame.flow = CtfeFlow.FlowNone;
        continue;
      }
      if (frame.flow == CtfeFlow.FlowReturn) {
        break;
      }
    }
    return true;
  }

  if (node.kind == NodeKind.NK_for_) {
    int saved_locals = frame.locals_count;
    if (node.begin) {
      if (!ctfe_exec_stmt(frame, node.begin)) {
        ctfe_pop_locals(frame, saved_locals);
        return false;
      }
    }
    while (true) {
      if (!ctfe_step()) {
        ctfe_pop_locals(frame, saved_locals);
        return false;
      }
      if (node.cond) {
        CtfeValue cv;
        if (!ctfe_eval_expr(frame, node.cond, &cv)) {
          ctfe_pop_locals(frame, saved_locals);
          return false;
        }
        int ctruth = (cv.kind == CtfeValKind.CV_ptr) ? (cv.ptr_val != null ? 1 : 0) : (cv.int_val != 0 ? 1 : 0);
        if (ctruth == 0) break;
      }
      if (!ctfe_exec_stmt(frame, node.then)) {
        ctfe_pop_locals(frame, saved_locals);
        return false;
      }
      if (frame.flow == CtfeFlow.FlowBreak) {
        frame.flow = CtfeFlow.FlowNone;
        break;
      }
      if (frame.flow == CtfeFlow.FlowContinue) {
        frame.flow = CtfeFlow.FlowNone;
      }
      if (frame.flow == CtfeFlow.FlowReturn) {
        break;
      }
      if (node.advance) {
        CtfeValue adv;
        if (!ctfe_eval_expr(frame, node.advance, &adv)) {
          ctfe_pop_locals(frame, saved_locals);
          return false;
        }
      }
    }
    ctfe_pop_locals(frame, saved_locals);
    return true;
  }

  if (node.kind == NodeKind.NK_switch_) {
    CtfeValue sv;
    if (!ctfe_eval_expr(frame, node.lhs, &sv)) return false;
    int target = sv.int_val;
    if (!node.rhs || node.rhs.kind != NodeKind.NK_block) return true;

    NodeList* match_node = null;
    NodeList* default_node = null;
    for (NodeList* curr = &node.rhs.statements; curr && curr.value; curr = curr.next) {
      if (curr.value.kind == NodeKind.NK_case_ && curr.value.val == target) {
        match_node = curr;
        break;
      }
      if (curr.value.kind == NodeKind.NK_default_) {
        default_node = curr;
      }
    }
    NodeList* start = match_node ? match_node : default_node;
    if (!start) return true;

    int saved_locals = frame.locals_count;
    for (NodeList* curr = start.next; curr && curr.value; curr = curr.next) {
      if (curr.value.kind == NodeKind.NK_case_ || curr.value.kind == NodeKind.NK_default_) {
        continue;
      }
      if (!ctfe_exec_stmt(frame, curr.value)) {
        ctfe_pop_locals(frame, saved_locals);
        return false;
      }
      if (frame.flow == CtfeFlow.FlowBreak) {
        frame.flow = CtfeFlow.FlowNone;
        break;
      }
      if (frame.flow != CtfeFlow.FlowNone) {
        break;
      }
    }
    ctfe_pop_locals(frame, saved_locals);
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

  if (node.kind == NodeKind.NK_break_) {
    frame.flow = CtfeFlow.FlowBreak;
    return true;
  }

  if (node.kind == NodeKind.NK_continue_) {
    frame.flow = CtfeFlow.FlowContinue;
    return true;
  }

  if (node.kind == NodeKind.NK_assert_) {
    CtfeValue cv;
    if (!ctfe_eval_expr(frame, node.cond, &cv)) return false;
    int ctruth = (cv.kind == CtfeValKind.CV_ptr) ? (cv.ptr_val != null ? 1 : 0) : (cv.int_val != 0 ? 1 : 0);
    if (ctruth == 0) {
      ctfe_set_error("assertion failure in CTFE");
      return false;
    }
    return true;
  }

  // Expression statement
  CtfeValue ignored;
  return ctfe_eval_expr(frame, node, &ignored);
}

bool ctfe_call_defun(Node* fn, CtfeFrame* caller_frame, NodeList* arg_nodes,
                     char* this_ptr, const(char)* this_struct_name,
                     int depth, CtfeValue* out_val) {
  if (!ctfe_step()) return false;
  if (depth > MAX_CTFE_DEPTH) {
    ctfe_set_error("CTFE recursion depth limit exceeded");
    return false;
  }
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
    this_type.name = this_struct_name;
    this_type.ptr_depth = 1;
    this_type.array_dims = 0;
    this_type.is_slice = false;
    this_type.is_ref = false;
    this_type.fn_type_id = 0;
    for (int k = 0; k < 5; k++) this_type.array_sizes[k] = 0;

    CtfeVar* tv = ctfe_add_var(&callee, fn.params[0], &this_type, false, null);
    if (!tv) return false;
    char** pp = cast(char**) tv.storage;
    *pp = this_ptr;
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
      if (!ctfe_eval_lvalue(caller_frame, curr.value, &arg_lv)) {
        ctfe_pop_locals(&callee, 0);
        return false;
      }
      if (!ctfe_add_var(&callee, fn.params[param_idx], &pt, true, arg_lv.addr)) {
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
      if (!pv) {
        ctfe_pop_locals(&callee, 0);
        return false;
      }
      if (!ctfe_write_mem(pv.storage, &pv.type, &arg_val)) {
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
  *out_val = val.int_val;
  return true;
}

extern (C) int ctfe_eval_const(Node* node) {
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
  // Test 1: recursive fib(10) == 55
  ctfe_reset_test_state();
  user_input = cast(char*) "int fib(int n) { if (n <= 1) return n; return fib(n - 1) + fib(n - 2); }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "fib(10)";
  token = tokenize(user_input);
  int res = 0;
  assert(ctfe_try_eval(expr(), &res));
  assert(res == 55);

  // Test 2: loop-based sum(10) == 55 and gcd(48, 18) == 6
  ctfe_reset_test_state();
  user_input = cast(char*) "int sum(int n) { int s = 0; for (int i = 1; i <= n; i++) { s += i; } return s; } int gcd(int a, int b) { while (b != 0) { int t = a % b; a = b; b = t; } return a; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "sum(10)";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res));
  assert(res == 55);

  user_input = cast(char*) "gcd(48, 18)";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res));
  assert(res == 6);

  // Test 3: struct mutation & member function in CTFE
  ctfe_reset_test_state();
  user_input = cast(char*) "struct Counter { int v; void add(int d) { this.v += d; } } int run_counter() { Counter c; c.v = 10; c.add(5); c.add(7); return c.v; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "run_counter()";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res));
  assert(res == 22);

  // Test 4: local static array mutation in CTFE
  ctfe_reset_test_state();
  user_input = cast(char*) "int arr_sum() { int[4] a; a[0] = 3; a[1] = 4; a[2] = 5; a[3] = 6; int s = 0; for (int i = 0; i < 4; i++) s += a[i]; return s; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "arr_sum()";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res));
  assert(res == 18);

  // Test 5: ref parameter mutation in CTFE
  ctfe_reset_test_state();
  user_input = cast(char*) "void bump(ref int x) { x += 3; } int test_bump() { int a = 7; bump(a); bump(a); return a; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "test_bump()";
  token = tokenize(user_input);
  assert(ctfe_try_eval(expr(), &res));
  assert(res == 13);

  // Test 6: cycle-limit error on infinite loop
  ctfe_reset_test_state();
  user_input = cast(char*) "int inf() { while (1) {} return 0; }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "inf()";
  token = tokenize(user_input);
  assert(!ctfe_try_eval(expr(), &res));

  // Test 7: recursion depth limit error
  ctfe_reset_test_state();
  user_input = cast(char*) "int deep(int n) { return deep(n + 1); }";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "deep(0)";
  token = tokenize(user_input);
  assert(!ctfe_try_eval(expr(), &res));

  // Test 8: extern(C) function rejected in CTFE
  ctfe_reset_test_state();
  user_input = cast(char*) "extern(C) int ext_f();";
  token = tokenize(user_input);
  program();
  user_input = cast(char*) "ext_f()";
  token = tokenize(user_input);
  assert(!ctfe_try_eval(expr(), &res));

  // Test 9: enum, static assert, static if, and static foreach integration in parser
  ctfe_reset_test_state();
  user_input = cast(char*) "int sq(int x) { return x * x; } enum S5 = sq(5); static assert(S5 == 25); static if (sq(3) == 9) { int ok_fn() { return 1; } } else { int bad_fn() { return 0; } } static foreach (k; 0 .. 3) { static assert(sq(k) == k * k); }";
  token = tokenize(user_input);
  program();
  int s5_val = 0;
  Token tS5; tS5.str = cast(char*) "S5"; tS5.len = 2;
  assert(lookup_constant(&tS5, &s5_val));
  assert(s5_val == 25);
  assert(find_function("_D_ok_fn") != null);
  assert(find_function("_D_bad_fn") == null);

  // Test 10: statement-level static foreach AST expansion
  ctfe_reset_test_state();
  user_input = cast(char*) "static foreach (i; 0 .. 3) { sum += i; }";
  token = tokenize(user_input);
  Node* sf_block = stmt();
  assert(sf_block != null && sf_block.kind == NodeKind.NK_block);
  int sf_count = 0;
  for (NodeList* curr = &sf_block.statements; curr && curr.value; curr = curr.next) {
    assert(curr.value.kind == NodeKind.NK_assign);
    assert(curr.value.rhs.rhs.kind == NodeKind.NK_num);
    assert(curr.value.rhs.rhs.val == sf_count);
    sf_count++;
  }
  assert(sf_count == 3);

  // Leave global parser state clean for other modules' unittests
  ctfe_reset_test_state();
}

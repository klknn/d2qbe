/**
 * Memory model, value representation, and stack frame storage for CTFE.
 * Manages `CtfeValue` tagged values, `CtfeFrame` local variable slots,
 * typed memory reads/writes, and recursion/cycle step guards.
 */
module d2qbe.ctfe_mem;

import d2qbe.c_declarations;
import d2qbe.config;
import d2qbe.ast;
import d2qbe.parse;
import d2qbe.tokenize;

enum CtfeValKind {
  CV_void,
  CV_int,
  CV_float,
  CV_ptr,
  CV_slice,
  CV_struct,
}

struct CtfeValue {
  CtfeValKind kind;
  long int_val;
  double float_val;
  char* ptr_val;
  int slice_len;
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

/// Records the first CTFE failure message and marks the evaluation as failed.
void ctfe_set_error(const(char)* msg) {
  if (!ctfe_failed) {
    ctfe_failed = true;
    snprintf(&ctfe_error_msg[0], 256, "%s", msg);
  }
}

/// Increments the CTFE execution step counter and fails if `MAX_CTFE_STEPS` is exceeded.
bool ctfe_step() {
  if (ctfe_failed) return false;
  ctfe_steps++;
  if (ctfe_steps > MAX_CTFE_STEPS) {
    ctfe_set_error("CTFE step limit exceeded");
    return false;
  }
  return true;
}

/// Returns true if a CTFE value is non-zero (or non-null/non-empty).
bool ctfe_is_truthy(CtfeValue* v) {
  if (v.kind == CtfeValKind.CV_ptr) return v.ptr_val != null;
  if (v.kind == CtfeValKind.CV_slice) return v.slice_len > 0;
  if (v.kind == CtfeValKind.CV_float) return v.float_val != 0.0;
  return v.int_val != 0;
}

unittest {
  CtfeValue z;
  ctfe_make_int(0, &z);
  assert(!ctfe_is_truthy(&z));
  CtfeValue nz;
  ctfe_make_int(42, &nz);
  assert(ctfe_is_truthy(&nz));
  Type pt;
  ctfe_init_int_type(&pt);
  pt.ptr_depth = 1;
  CtfeValue np;
  ctfe_make_ptr(null, &pt, &np);
  assert(!ctfe_is_truthy(&np));
}

/// Initializes `t` to a plain `int` type descriptor.
void ctfe_init_int_type(Type* t) {
  t.name = "int";
  t.ptr_depth = 0;
  t.array_dims = 0;
  t.is_slice = false;
  t.is_ref = false;
  t.fn_type_id = 0;
  t.qualifiers = 0;
  for (int i = 0; i < 5; i++) {
    t.array_sizes[i] = 0;
  }
}

/// Constructs a 64-bit integer `CtfeValue` with value `v`.
void ctfe_make_long(long v, CtfeValue* out_val) {
  out_val.kind = CtfeValKind.CV_int;
  out_val.int_val = v;
  out_val.float_val = 0.0;
  out_val.ptr_val = null;
  out_val.slice_len = 0;
  out_val.struct_size = 0;
  ctfe_init_int_type(&out_val.type);
}

/// Constructs an integer `CtfeValue` with value `v`.
void ctfe_make_int(int v, CtfeValue* out_val) {
  ctfe_make_long(cast(long) v, out_val);
}

/// Constructs a floating-point `CtfeValue` with value `v`.
void ctfe_make_float(double v, Type* t, CtfeValue* out_val) {
  out_val.kind = CtfeValKind.CV_float;
  out_val.int_val = 0;
  out_val.float_val = v;
  out_val.ptr_val = null;
  out_val.slice_len = 0;
  out_val.struct_size = 0;
  if (t) {
    out_val.type = *t;
  } else {
    ctfe_init_int_type(&out_val.type);
    out_val.type.name = "double";
  }
}

/// Constructs a slice `CtfeValue` pointing to `ptr` with `len` elements of type `t`.
void ctfe_make_slice(char* ptr, int len, Type* t, CtfeValue* out_val) {
  out_val.kind = CtfeValKind.CV_slice;
  out_val.int_val = 0;
  out_val.float_val = 0.0;
  out_val.ptr_val = ptr;
  out_val.slice_len = len;
  out_val.struct_size = 0;
  out_val.type = *t;
  out_val.type.is_slice = true;
}

/// Returns true if `t` is a bare `float` or `double` scalar type.
bool ctfe_is_float_type(Type* t) {
  if (!t || !t.name || t.ptr_depth > 0 || t.array_dims > 0 || t.is_slice) return false;
  return strcmp(t.name, "float") == 0 || strcmp(t.name, "double") == 0;
}

/// Converts a numeric `CtfeValue` to `double`.
double ctfe_as_double(CtfeValue* v) {
  if (v.kind == CtfeValKind.CV_float) return v.float_val;
  return cast(double) v.int_val;
}

/// Constructs a void `CtfeValue`.
void ctfe_make_void(CtfeValue* out_val) {
  out_val.kind = CtfeValKind.CV_void;
  out_val.int_val = 0;
  out_val.float_val = 0.0;
  out_val.ptr_val = null;
  out_val.slice_len = 0;
  out_val.struct_size = 0;
  ctfe_init_int_type(&out_val.type);
  out_val.type.name = "void";
}

/// Constructs a pointer `CtfeValue` pointing to `p` with type `t`.
void ctfe_make_ptr(char* p, Type* t, CtfeValue* out_val) {
  out_val.kind = CtfeValKind.CV_ptr;
  out_val.int_val = 0;
  out_val.float_val = 0.0;
  out_val.ptr_val = p;
  out_val.slice_len = 0;
  out_val.struct_size = 0;
  out_val.type = *t;
}

/// Returns true if `t` is a non-pointer, non-array struct or union value type.
bool ctfe_is_struct_type(Type* t) {
  if (!t || !t.name) return false;
  if (t.ptr_depth > 0 || t.array_dims > 0 || t.is_slice) return false;
  return find_struct(t.name) != null;
}

/// Removes the outermost static array dimension from `t` in place.
void ctfe_pop_array_dim(Type* t) {
  for (int i = 0; i < t.array_dims - 1; i++) {
    t.array_sizes[i] = t.array_sizes[i + 1];
  }
  t.array_sizes[t.array_dims - 1] = 0;
  t.array_dims--;
}

/// Returns the byte size of an element pointed to or contained by `t`.
int ctfe_elem_size(Type* t) {
  if (t.ptr_depth > 0) {
    Type elem = *t;
    elem.ptr_depth--;
    return get_type_size(&elem);
  }
  if (t.array_dims > 0) {
    Type elem = *t;
    ctfe_pop_array_dim(&elem);
    return get_type_size(&elem);
  }
  return 1;
}

/// Reads a typed value of type `t` from simulated CTFE memory at `addr`.
bool ctfe_read_mem(char* addr, Type* t, CtfeValue* out_val) {
  if (!addr) {
    ctfe_set_error("null pointer dereference in CTFE");
    return false;
  }
  if (t.is_slice) {
    long slen = *(cast(long*) addr);
    char* sptr = *(cast(char**) (addr + 8));
    ctfe_make_slice(sptr, cast(int) slen, t, out_val);
    return true;
  }
  if (t.ptr_depth > 0 || (t.fn_type_id > 0 && !is_delegate_type(t))) {
    char** pp = cast(char**) addr;
    ctfe_make_ptr(*pp, t, out_val);
    return true;
  }
  if (t.array_dims > 0) {
    ctfe_make_ptr(addr, t, out_val);
    return true;
  }
  if (ctfe_is_float_type(t)) {
    double fv = (strcmp(t.name, "float") == 0) ? cast(double) (*(cast(float*) addr)) : *(cast(double*) addr);
    ctfe_make_float(fv, t, out_val);
    return true;
  }
  if (ctfe_is_struct_type(t)) {
    StructType* st = find_struct(t.name);
    int sz = st.size > 0 ? st.size : 1;
    char* copy_buf = cast(char*) calloc(1, sz);
    memcpy(copy_buf, addr, sz);
    out_val.kind = CtfeValKind.CV_struct;
    out_val.int_val = 0;
    out_val.float_val = 0.0;
    out_val.ptr_val = copy_buf;
    out_val.slice_len = 0;
    out_val.struct_size = sz;
    out_val.type = *t;
    return true;
  }
  int sz = get_type_size(t);
  long iv = 0;
  if (sz == 1) {
    if (strcmp(t.name, "ubyte") == 0 || strcmp(t.name, "bool") == 0) {
      iv = cast(long) (*(cast(ubyte*) addr));
    } else {
      iv = cast(long) (*addr);
    }
  } else if (sz == 2) {
    iv = cast(long) (*(cast(ushort*) addr));
  } else if (sz == 8) {
    iv = *(cast(long*) addr);
  } else {
    iv = cast(long) (*(cast(int*) addr));
  }
  ctfe_make_long(iv, out_val);
  out_val.type = *t;
  return true;
}

/// Writes `val` as type `t` into simulated CTFE memory at `addr`.
bool ctfe_write_mem(char* addr, Type* t, CtfeValue* val) {
  if (!addr) {
    ctfe_set_error("null pointer write in CTFE");
    return false;
  }
  if (t.is_slice) {
    long slen = 0;
    char* sptr = null;
    if (val.kind == CtfeValKind.CV_slice) {
      slen = cast(long) val.slice_len;
      sptr = val.ptr_val;
    } else if (val.kind == CtfeValKind.CV_ptr && val.type.array_dims > 0) {
      slen = cast(long) val.type.array_sizes[0];
      sptr = val.ptr_val;
    } else {
      slen = 0;
      sptr = val.ptr_val;
    }
    *(cast(long*) addr) = slen;
    *(cast(char**) (addr + 8)) = sptr;
    return true;
  }
  if (t.ptr_depth > 0 || (t.fn_type_id > 0 && !is_delegate_type(t))) {
    char** pp = cast(char**) addr;
    *pp = val.ptr_val;
    return true;
  }
  if (ctfe_is_float_type(t)) {
    double fv = ctfe_as_double(val);
    if (strcmp(t.name, "float") == 0) *(cast(float*) addr) = cast(float) fv;
    else *(cast(double*) addr) = fv;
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
    *addr = (strcmp(t.name, "bool") == 0) ? (val.int_val != 0 ? 1 : 0) : cast(char) val.int_val;
  } else if (sz == 2) {
    *(cast(ushort*) addr) = cast(ushort) val.int_val;
  } else if (sz == 8) {
    *(cast(long*) addr) = val.int_val;
  } else {
    *(cast(int*) addr) = cast(int) val.int_val;
  }
  return true;
}

unittest {
  init_types();
  char[8] buf;
  Type tb;
  tb.name = "ubyte";
  CtfeValue w;
  ctfe_make_int(260, &w);
  assert(ctfe_write_mem(&buf[0], &tb, &w));
  CtfeValue r;
  assert(ctfe_read_mem(&buf[0], &tb, &r));
  assert(r.int_val == 4);

  Type ts;
  ts.name = "int";
  ctfe_make_int(-123, &w);
  assert(ctfe_write_mem(&buf[0], &ts, &w));
  assert(ctfe_read_mem(&buf[0], &ts, &r));
  assert(r.int_val == -123);
}

/// Looks up a local variable by token in the current CTFE call frame.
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

/// Looks up a local variable by C-string name in the current CTFE call frame.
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

/// Allocates or binds a local variable slot in `frame` and returns it.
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
    int alloc_sz = sz < 16 ? 16 : sz;
    v.storage = cast(char*) calloc(1, alloc_sz);
    v.storage_size = alloc_sz;
    v.owns_storage = true;
  }
  return v;
}

/// Frees and pops local variables in `frame` back down to `target_count`.
void ctfe_pop_locals(CtfeFrame* frame, int target_count) {
  while (frame.locals_count > target_count) {
    frame.locals_count--;
    if (frame.locals[frame.locals_count].owns_storage && frame.locals[frame.locals_count].storage) {
      free(frame.locals[frame.locals_count].storage);
      frame.locals[frame.locals_count].storage = null;
    }
  }
}

unittest {
  init_types();
  CtfeFrame frame;
  frame.locals_count = 0;
  Type ti;
  ctfe_init_int_type(&ti);
  Token ta; ta.str = cast(char*) "a"; ta.len = 1;
  Token tb; tb.str = cast(char*) "b"; tb.len = 1;
  assert(ctfe_add_var(&frame, &ta, &ti, false, null) != null);
  assert(ctfe_add_var(&frame, &tb, &ti, false, null) != null);
  assert(frame.locals_count == 2);
  assert(ctfe_find_var(&frame, &tb) != null);
  assert(ctfe_find_var_by_cstr(&frame, "a") != null);
  ctfe_pop_locals(&frame, 1);
  assert(frame.locals_count == 1);
  assert(ctfe_find_var(&frame, &tb) == null);
  ctfe_pop_locals(&frame, 0);
}

/// Counts the number of declared parameters on an `NK_defun` AST node.
int ctfe_count_defun_params(Node* fn) {
  int n = 0;
  while (n < MAX_PARAM_SIZE && fn.params_types[n].name != null) {
    n++;
  }
  return n;
}

/// Finds a parsed non-extern `NK_defun` matching `name` and argument count.
Node* ctfe_find_defun(const(char)* name, int name_len, int arg_count) {
  Node* fallback = null;
  for (int i = 0; i < code_count; i++) {
    Node* n = code[i];
    if (!n || n.kind != NodeKind.NK_defun || !n.ident) continue;
    if (n.ident.len == name_len && strncmp(n.ident.str, name, name_len) == 0) {
      if (ctfe_count_defun_params(n) == arg_count) {
        if (!n.is_decl_only) return n;
        fallback = n;
      }
    }
  }
  return fallback;
}

unittest {
  init_types();
  CtfeFrame frame;
  frame.locals_count = 0;
  Type int_t;
  ctfe_init_int_type(&int_t);

  Token tok;
  tok.str = cast(char*) "x";
  tok.len = 1;
  CtfeVar* v = ctfe_add_var(&frame, &tok, &int_t, false, null);
  assert(v != null && ctfe_find_var(&frame, &tok) == v);

  CtfeValue wv;
  ctfe_make_int(42, &wv);
  assert(ctfe_is_truthy(&wv));
  assert(ctfe_write_mem(v.storage, &v.type, &wv));

  CtfeValue rv;
  assert(ctfe_read_mem(v.storage, &v.type, &rv));
  assert(rv.kind == CtfeValKind.CV_int && rv.int_val == 42);

  ctfe_pop_locals(&frame, 0);
  assert(frame.locals_count == 0);
}

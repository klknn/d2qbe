struct Point {
    int x;
    int y;

    void translate(int dx, int dy) {
        this.x = this.x + dx;
        this.y = this.y + dy;
    }

    void copy_x_to(ref int dst) {
        dst = this.x;
    }
}

int g_ref_dtor_count = 0;

struct RefRaii {
    int id;

    this(int v) {
        this.id = v;
    }

    ~this() {
        g_ref_dtor_count = g_ref_dtor_count + 1;
    }
}

int g_counter = 10;

void inc_ref(ref int x) {
    x = x + 1;
}

void swap_ref(ref int a, ref int b) {
    int tmp = a;
    a = b;
    b = tmp;
}

void add_into(ref int dst, int delta) {
    dst += delta;
}

void forward_inc(ref int x) {
    inc_ref(x);
    x++;
    ++x;
}

int* addr_of_ref(ref int x) {
    return &x;
}

void double_val(ref double d) {
    d = d * 2.0;
}

void float_val(ref float f) {
    f = f + 1.5f;
}

void next_char(ref char c) {
    c = cast(char)(cast(int)c + 1);
}

void toggle_bool(ref bool b) {
    b = !b;
}

void advance_ptr(ref int* p) {
    p = p + 1;
}

void move_point(ref Point p, int dx, int dy) {
    p.x = p.x + dx;
    p.y = p.y + dy;
}

void call_method_on_ref(ref Point p) {
    p.translate(3, 4);
}

void overwrite_point(ref Point p, ref Point src) {
    p = src;
}

void mutate_ref_slice(ref int[] s) {
    foreach (ref elem; s) {
        elem += 10;
    }
}

void bump_overload(ref int x) {
    x = x + 100;
}

void bump_overload(ref double d) {
    d = d + 2.5;
}

void bump_overload(ref Point p) {
    p.x = p.x + 7;
    p.y = p.y + 8;
}

int pick_overload(ref int x) {
    x = x + 1;
    return 1;
}

int pick_overload(int x) {
    return 2 + x;
}

extern(C) int main() {
    // 1. Basic ref int, swap, compound assign, forwarding, &x
    int a = 5;
    int b = 20;
    inc_ref(a);
    assert(a == 6);
    swap_ref(a, b);
    assert(a == 20);
    assert(b == 6);
    add_into(a, 15);
    assert(a == 35);
    forward_inc(a);
    assert(a == 38);
    assert(addr_of_ref(a) == &a);

    // 2. Passing diverse lvalues to ref params: global, array elem, slice elem, struct field, deref ptr
    inc_ref(g_counter);
    assert(g_counter == 11);

    int[4] arr;
    arr[0] = 10;
    arr[1] = 20;
    arr[2] = 30;
    arr[3] = 40;
    inc_ref(arr[2]);
    assert(arr[2] == 31);

    int[] sl = arr[1 .. 3];
    inc_ref(sl[0]);
    assert(arr[1] == 21);

    int* ptr = &arr[0];
    inc_ref(*ptr);
    assert(arr[0] == 11);

    // 3. ref double, float, char, bool, pointer
    double d = 3.25;
    double_val(d);
    assert(d > 6.4 && d < 6.6);

    float fl = 2.0f;
    float_val(fl);
    assert(fl > 3.4f && fl < 3.6f);

    char ch = 'a';
    next_char(ch);
    assert(ch == 'b');

    bool flag = false;
    toggle_bool(flag);
    assert(flag == true);
    toggle_bool(flag);
    assert(flag == false);

    int* p_iter = &arr[0];
    advance_ptr(p_iter);
    assert(*p_iter == 21);

    // 4. ref struct params: field mutation, member call, whole-struct assign, member function with ref param
    Point pt;
    pt.x = 1;
    pt.y = 2;
    inc_ref(pt.x);
    assert(pt.x == 2);

    move_point(pt, 10, 20);
    assert(pt.x == 12);
    assert(pt.y == 22);

    call_method_on_ref(pt);
    assert(pt.x == 15);
    assert(pt.y == 26);

    int copied_x = 0;
    pt.copy_x_to(copied_x);
    assert(copied_x == 15);

    Point pt2;
    pt2.x = 77;
    pt2.y = 88;
    overwrite_point(pt, pt2);
    assert(pt.x == 77);
    assert(pt.y == 88);

    // 5. Overloaded ref functions (ref int vs ref double vs ref Point, and ref int vs int)
    int ov_i = 5;
    double ov_d = 1.0;
    Point ov_p;
    ov_p.x = 1;
    ov_p.y = 2;
    bump_overload(ov_i);
    bump_overload(ov_d);
    bump_overload(ov_p);
    assert(ov_i == 105);
    assert(ov_d > 3.4 && ov_d < 3.6);
    assert(ov_p.x == 8);
    assert(ov_p.y == 10);

    int pick_v = 10;
    assert(pick_overload(pick_v) == 1);
    assert(pick_v == 11);
    assert(pick_overload(10) == 12);

    // 6. ref slice parameter
    int[3] sarr;
    sarr[0] = 1;
    sarr[1] = 2;
    sarr[2] = 3;
    int[] ssl = sarr[0 .. 3];
    mutate_ref_slice(ssl);
    assert(sarr[0] == 11);
    assert(sarr[1] == 12);
    assert(sarr[2] == 13);

    // 7. foreach (ref ...) on static arrays (auto, explicit type, index+ref, foreach_reverse)
    int[3] fa;
    fa[0] = 1;
    fa[1] = 2;
    fa[2] = 3;
    foreach (ref int x1; fa) {
        x1 += 5;
    }
    assert(fa[0] == 6);
    assert(fa[1] == 7);
    assert(fa[2] == 8);

    foreach (i1, ref x2; fa) {
        x2 = x2 + cast(int)i1 * 10;
    }
    assert(fa[0] == 6);
    assert(fa[1] == 17);
    assert(fa[2] == 28);

    int rev_acc = 0;
    foreach_reverse (i2, ref x3; fa) {
        rev_acc = rev_acc * 10 + cast(int)i2;
        x3 = x3 - 1;
    }
    assert(rev_acc == 210);
    assert(fa[0] == 5);
    assert(fa[1] == 16);
    assert(fa[2] == 27);

    // 8. foreach (ref ...) on double array, slice variable, and slice expression
    double[2] da;
    da[0] = 1.5;
    da[1] = 2.5;
    foreach (ref dv; da) {
        dv = dv * 2.0;
    }
    assert(da[0] > 2.9 && da[0] < 3.1);
    assert(da[1] > 4.9 && da[1] < 5.1);

    int[4] s_base;
    s_base[0] = 1;
    s_base[1] = 2;
    s_base[2] = 3;
    s_base[3] = 4;
    int[] s_view = s_base[1 .. 3];
    foreach (ref sv; s_view) {
        sv = sv * 10;
    }
    assert(s_base[0] == 1);
    assert(s_base[1] == 20);
    assert(s_base[2] == 30);
    assert(s_base[3] == 4);

    foreach (ref se; s_base[1 .. 4]) {
        se += 1;
    }
    assert(s_base[0] == 1);
    assert(s_base[1] == 21);
    assert(s_base[2] == 31);
    assert(s_base[3] == 5);

    // 9. foreach (ref ...) on struct static array and struct slice
    Point[2] pts;
    pts[0].x = 1;
    pts[0].y = 2;
    pts[1].x = 3;
    pts[1].y = 4;
    foreach (ref rp; pts) {
        rp.x = rp.x * 10;
        rp.translate(1, 2);
    }
    assert(pts[0].x == 11);
    assert(pts[0].y == 4);
    assert(pts[1].x == 31);
    assert(pts[1].y == 6);

    Point[] pts_slice = pts[0 .. 2];
    foreach (ref Point rps; pts_slice) {
        rps.y += 100;
    }
    assert(pts[0].y == 104);
    assert(pts[1].y == 106);

    // 10. foreach (ref ...) on pointer slice
    int v0 = 100;
    int v1 = 200;
    int v2 = 300;
    int*[2] ptrs;
    ptrs[0] = &v0;
    ptrs[1] = &v1;
    int*[] ptr_slice = ptrs[0 .. 2];
    foreach (ref p_elem; ptr_slice) {
        p_elem = &v2;
    }
    assert(*ptrs[0] == 300);
    assert(*ptrs[1] == 300);

    // 11. foreach (ref ...) on RAII struct array must NOT invoke ~this() on ref alias
    g_ref_dtor_count = 0;
    {
        RefRaii[2] raii_arr;
        raii_arr[0].id = 10;
        raii_arr[1].id = 20;
        foreach (ref rr; raii_arr) {
            rr.id += 5;
        }
        assert(raii_arr[0].id == 15);
        assert(raii_arr[1].id == 25);
        assert(g_ref_dtor_count == 0);
    }

    return 0;
}

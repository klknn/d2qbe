import d2std.typecons;

struct Point {
    int x;
    int y;
}

struct Rect {
    Point origin;
    Point size;
}

Point make_point(int x, int y) {
    Point p;
    p.x = x;
    p.y = y;
    return p;
}

int test_tuple_unpack() {
    // 1. auto (a, b, c) = tuple(...)
    string hello = "hello";
    auto (a, b, c) = tuple(10, 2.5, hello);
    assert(a == 10);
    assert(b == 2.5);
    assert(c == "hello");

    // 2. Explicit types: (int x, double y) = tuple(...)
    (int x, double y) = tuple(42, 3.25);
    assert(x == 42);
    assert(y == 3.25);

    // 3. Mixed auto and explicit types
    string mix = "mix";
    (auto m, double n, auto s) = tuple(7, 1.5, mix);
    assert(m == 7);
    assert(n == 1.5);
    assert(s == "mix");

    // 4. Discard bindings with _ (multiple _ allowed)
    auto (first, _, third, _) = tuple(1, 2, 3, 4);
    assert(first == 1);
    assert(third == 3);

    return 0;
}

int test_struct_and_nested_unpack() {
    // 1. Plain struct unpacking
    Point p = make_point(3, 4);
    auto (px, py) = p;
    assert(px == 3 && py == 4);

    // 2. Unpacking directly from function return value
    auto (rx, ry) = make_point(9, 12);
    assert(rx == 9 && ry == 12);

    // 3. Nested struct unpacking
    Rect r;
    r.origin = make_point(1, 2);
    r.size = make_point(10, 20);
    auto ((ox, oy), (sw, sh)) = r;
    assert(ox == 1 && oy == 2 && sw == 10 && sh == 20);

    // 4. Nested Tuple + struct unpacking
    auto (tag, (nx, ny)) = tuple(99, make_point(5, 6));
    assert(tag == 99 && nx == 5 && ny == 6);

    return 0;
}

int test_ref_unpack() {
    Point p = make_point(10, 20);
    auto (ref rx, val_y) = p;
    rx = 100;
    val_y = 200;
    assert(p.x == 100);
    assert(p.y == 20);

    // ref unpack on Tuple
    auto t = tuple(1, 2.0);
    auto (ref ta, ref tb) = t;
    ta = 77;
    tb = 8.5;
    assert(t._0 == 77);
    assert(t._1 == 8.5);

    return 0;
}

int test_static_array_unpack() {
    int[3] arr;
    arr[0] = 11;
    arr[1] = 22;
    arr[2] = 33;
    auto (u, v, w) = arr;
    assert(u == 11 && v == 22 && w == 33);

    auto (ref r0, _, ref r2) = arr;
    r0 = 111;
    r2 = 333;
    assert(arr[0] == 111 && arr[1] == 22 && arr[2] == 333);

    return 0;
}

int test_foreach_unpack() {
    Point[3] pts;
    pts[0] = make_point(1, 10);
    pts[1] = make_point(2, 20);
    pts[2] = make_point(3, 30);

    int sum_x = 0;
    int sum_y = 0;
    foreach ((x, y); pts) {
        sum_x = sum_x + x;
        sum_y = sum_y + y;
    }
    assert(sum_x == 6 && sum_y == 60);

    // With index variable
    int weighted = 0;
    foreach (i, (x, y); pts) {
        weighted = weighted + cast(int) i * (x + y);
    }
    // i=0: 0*11=0, i=1: 1*22=22, i=2: 2*33=66 => 88
    assert(weighted == 88);

    // With ref mutation inside foreach unpacking
    foreach ((ref rx, ry); pts) {
        rx = rx + ry;
    }
    assert(pts[0].x == 11 && pts[1].x == 22 && pts[2].x == 33);

    // foreach_reverse with unpacking
    int rev_x = 0;
    foreach_reverse ((bx, _); pts) {
        rev_x = rev_x * 100 + bx;
    }
    assert(rev_x == 332211);

    // With slice of Points
    Point[] sl = pts[0 .. 3];
    int sl_sum = 0;
    foreach ((a, _); sl) {
        sl_sum = sl_sum + a;
    }
    assert(sl_sum == 66);

    // With array of Tuples
    Tuple!(int, double)[2] pairs;
    pairs[0] = tuple(2, 1.5);
    pairs[1] = tuple(3, 2.5);
    int pi_sum = 0;
    double pd_sum = 0.0;
    foreach ((pi, pd); pairs) {
        pi_sum = pi_sum + pi;
        pd_sum = pd_sum + pd;
    }
    assert(pi_sum == 5 && pd_sum == 4.0);

    return 0;
}

extern(C) int main() {
    test_tuple_unpack();
    test_struct_and_nested_unpack();
    test_ref_unpack();
    test_static_array_unpack();
    test_foreach_unpack();
    return 0;
}

int fib(int n) {
    if (n <= 1) return n;
    return fib(n - 1) + fib(n - 2);
}

int fact(int n) {
    if (n <= 1) return 1;
    return n * fact(n - 1);
}

int gcd(int a, int b) {
    while (b != 0) {
        int t = a % b;
        a = b;
        b = t;
    }
    return a;
}

int sum_to(int n) {
    int total = 0;
    for (int i = 1; i <= n; i++) {
        total += i;
    }
    return total;
}

int sum_skip_even(int n) {
    int total = 0;
    for (int i = 1; i <= n; i++) {
        if (i % 2 == 0) continue;
        if (i > 9) break;
        total += i;
    }
    return total;
}

bool isPowerOf2(int n) {
    return n > 0 && (n & (n - 1)) == 0;
}

int switch_score(int x) {
    switch (x) {
        case 1: return 10;
        case 2: return 20;
        case 3: return 30;
        default: return -1;
    }
}

void inc_ctfe(ref int x) {
    x += 1;
}

int test_ref_ctfe(int start) {
    int v = start;
    inc_ctfe(v);
    inc_ctfe(v);
    return v;
}

struct Acc {
    int total;

    void add(int v) {
        this.total += v;
    }
}

int compute_acc(int n) {
    Acc a;
    a.total = 0;
    for (int i = 1; i <= n; i++) {
        a.add(i);
    }
    return a.total;
}

int array_fib(int n) {
    int[16] buf;
    buf[0] = 0;
    buf[1] = 1;
    for (int i = 2; i <= n; i++) {
        buf[i] = buf[i - 1] + buf[i - 2];
    }
    return buf[n];
}

int ternary_abs(int x) {
    return x < 0 ? -x : x;
}

int get_loop_bound() {
    return 4;
}

// String, slice, foreach, foreach_reverse, ref, float/double, long, do-while, scope(exit), UFCS in CTFE
int ctfe_cstrlen(const(char)* s) {
    int n = 0;
    while (s[n] != 0) n++;
    return n;
}

int ctfe_str_checksum(const(char)[] s) {
    int h = 0;
    foreach (c; s) {
        h = h * 31 + cast(int) c;
    }
    return h;
}

int ctfe_subslice_sum() {
    int[6] arr;
    for (int i = 0; i < 6; i++) arr[i] = i + 1;
    int[] mid = arr[1 .. 5]; // [2, 3, 4, 5]
    foreach (ref x; mid) {
        x = x * 2; // [4, 6, 8, 10]
    }
    int sum = 0;
    foreach_reverse (i, v; mid) {
        sum += v + cast(int) i;
    }
    return sum; // (10+3)+(8+2)+(6+1)+(4+0) = 34
}

int ctfe_newton_sqrt_x100(double x) {
    double g = x;
    for (int i = 0; i < 12; i++) {
        g = 0.5 * (g + x / g);
    }
    return cast(int)(g * 100.0 + 0.5);
}

int ctfe_do_while_sum(int n) {
    int s = 0;
    int i = 1;
    do {
        s += i;
        i++;
    } while (i <= n);
    return s;
}

int ctfe_scope_exit_val() {
    int x = 3;
    {
        scope(exit) x += 10;
        scope(exit) x *= 2;
        x += 1; // 4 -> *2 = 8 -> +10 = 18
    }
    return x;
}

int ctfe_triple(int x) { return x * 3; }

int ctfe_ufcs_chain(int x) {
    return x.ctfe_triple() + 2;
}

int ctfe_long_bits() {
    long v = 1;
    v = v << 36;
    return cast(int)(v >> 32); // 16
}

struct CtfeRange {
    int lo;
    int hi;
    this(int a, int b) { lo = a; hi = b; }
    bool empty() { return lo >= hi; }
    int front() { return lo; }
    void popFront() { lo = lo + 1; }
    int back() { return hi - 1; }
    void popBack() { hi = hi - 1; }
}

int ctfe_range_sum() {
    int s = 0;
    CtfeRange r1 = CtfeRange(1, 5);
    foreach (v; r1) {
        s += v; // 1 + 2 + 3 + 4 = 10
    }
    CtfeRange r2 = CtfeRange(10, 13);
    foreach_reverse (v; r2) {
        s += v; // 12 + 11 + 10 = 33
    }
    return s; // 43
}

int ctfe_apply(int function(int) f, int x) {
    return f(x);
}

const(char)[] ctfe_gen_decl() {
    return "enum MIXIN_CONST = 123;";
}

const(char)[] ctfe_gen_expr() {
    return "6 * 7";
}

const(char)[] ctfe_gen_stmt() {
    return "mix_acc += 20;";
}

mixin(ctfe_gen_decl());

// Mixin templates: struct-level, top-level, and function-local
mixin template CounterMixin(T) {
    T count;
    void inc(T d) { count = count + d; }
}

struct MixedCounter {
    mixin CounterMixin!int;
    mixin("int tag;");
}

int ctfe_mixed_counter() {
    MixedCounter mc;
    mc.count = 10;
    mc.tag = 5;
    mc.inc(7);
    return mc.count + mc.tag; // 22
}

mixin template TopAdder(T) {
    T mixed_add(T a, T b) { return a + b; }
}
mixin TopAdder!int;

mixin template LocalInit(int V) {
    int local_mixed = V;
}

// Compile-time enum manifest constants using CTFE
enum FIB10 = fib(10);
enum FACT6 = fact(6);
enum ARR_LEN = fact(4);
enum SUM10 = sum_to(10);
enum ACC5 = compute_acc(5);
enum AFIB8 = array_fib(8);

// Compile-time static assert using CTFE
static assert(FIB10 == 55);
static assert(FACT6 == 720);
static assert(gcd(48, 18) == 6);
static assert(sum_to(10) == 55);
static assert(sum_skip_even(15) == 25); // 1 + 3 + 5 + 7 + 9
static assert(isPowerOf2(16));
static assert(!isPowerOf2(18));
static assert(switch_score(2) == 20);
static assert(switch_score(99) == -1);
static assert(test_ref_ctfe(10) == 12);
static assert(compute_acc(5) == 15);
static assert(array_fib(10) == 55);
static assert(ternary_abs(-42) == 42);
static assert(ternary_abs(7) == 7);
static assert(ctfe_cstrlen("hello\0") == 5);
static assert("hello".length == 5);
static assert(ctfe_str_checksum("AB") == 65 * 31 + 66);
static assert(ctfe_subslice_sum() == 34);
static assert(ctfe_newton_sqrt_x100(9.0) == 300);
static assert(ctfe_newton_sqrt_x100(2.0) == 141);
static assert(ctfe_do_while_sum(5) == 15);
static assert(ctfe_scope_exit_val() == 18);
static assert(ctfe_ufcs_chain(10) == 32);
static assert(ctfe_long_bits() == 16);
static assert(ctfe_range_sum() == 43);
static assert(CtfeRange(7, 20).lo == 7);
static assert(CtfeRange(7, 20).front() == 7);
static assert(ctfe_apply(&ctfe_triple, 14) == 42);
static assert(MIXIN_CONST == 123);
static assert(mixin(ctfe_gen_expr()) == 42);
static assert(ctfe_mixed_counter() == 22);
static assert(mixed_add(19, 23) == 42);
static assert(MixedCounter.tupleof.length == 2);

// Top-level static if with CTFE condition
static if (isPowerOf2(32)) {
    int selected_branch() { return 100; }
} else {
    int selected_branch() { return 200; }
}

static if (isPowerOf2(30)) {
    int other_branch() { return 1; }
} else {
    int other_branch() { return 2; }
}

// Top-level static foreach over integer range
static foreach (k; 0 .. 4) {
    static assert(fib(k) >= 0);
}

static foreach (k; 1 .. 4) {
    static if (k == 2) {
        int top_sf_val() { return k * 11; }
    }
}

extern(C) int main() {
    assert(FIB10 == 55);
    assert(FACT6 == 720);
    assert(SUM10 == 55);
    assert(ACC5 == 15);
    assert(AFIB8 == 21);

    // Static array dimension from CTFE enum and direct CTFE call
    int[ARR_LEN] arr1;
    assert(arr1.length == 24);

    int[fib(5)] arr2;
    assert(arr2.length == 5);

    // Local enum manifest constant via CTFE
    enum local_gcd = gcd(100, 75);
    assert(local_gcd == 25);

    // Top-level static if results
    assert(selected_branch() == 100);
    assert(other_branch() == 2);
    assert(top_sf_val() == 22);

    // Statement-level static if with CTFE
    int st_if_res = 0;
    static if (fact(4) == 24) {
        st_if_res = 77;
    } else {
        st_if_res = 88;
    }
    assert(st_if_res == 77);

    // Statement-level static foreach over integer range 0 .. 4
    int sf_sum = 0;
    int[4] sf_arr;
    static foreach (i; 0 .. 4) {
        sf_arr[i] = i * 10 + 1;
        sf_sum += i;
    }
    assert(sf_sum == 6);
    assert(sf_arr[0] == 1);
    assert(sf_arr[1] == 11);
    assert(sf_arr[2] == 21);
    assert(sf_arr[3] == 31);

    // Statement-level static foreach with explicit type, nested static if, and CTFE upper bound
    int even_sum = 0;
    static foreach (int idx; 0 .. get_loop_bound()) {
        static if (idx % 2 == 0) {
            even_sum += idx + 10;
        }
    }
    assert(even_sum == 22); // (0 + 10) + (2 + 10)

    // Statement-level static foreach without braces
    int nobrace_sum = 0;
    static foreach (j; 1 .. 5)
        nobrace_sum += j;
    assert(nobrace_sum == 10);

    // Empty range static foreach (should execute 0 times)
    int empty_cnt = 0;
    static foreach (z; 5 .. 5) {
        empty_cnt += 1;
    }
    assert(empty_cnt == 0);

    // String mixin & mixin template at runtime
    int mix_acc = mixin(ctfe_gen_expr());
    mixin(ctfe_gen_stmt());
    assert(mix_acc == 62);
    assert(MIXIN_CONST == 123);
    assert(mixed_add(3, 4) == 7);

    MixedCounter rt_mc;
    rt_mc.count = 1;
    rt_mc.tag = 2;
    rt_mc.inc(9);
    assert(rt_mc.count == 10 && rt_mc.tag == 2);

    mixin LocalInit!25;
    assert(local_mixed == 25);

    return 0;
}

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

    return 0;
}

/**
 * Minimal `-betterC` `std.conv`-compatible library for d2qbe:
 *   - `to!Target(value)` (CTFE `to!string(int/long/bool)`, runtime/CTFE `to!int(str)` /
 *     `to!long(str)`, and numeric casts `to!int(double)`, `to!double(int)`, etc.)
 *   - `parse!Target(ref const(char)[] input)` (consumes leading integer prefix and advances slice)
 *
 * Compatible with both `d2qbe` and `ldc2 -betterC -Isource`.
 */
module d2std.conv;

nothrow string _conv_uint_to_str(long n) {
  if (__ctfe) {
    if (n < 10) return "0123456789"[cast(int) n .. cast(int) n + 1];
    return _conv_uint_to_str(n / 10) ~ "0123456789"[cast(int)(n % 10) .. cast(int)(n % 10) + 1];
  }
  assert(false);
}

long _conv_parse_long(ref const(char)[] s) @nogc nothrow {
  size_t i = 0;
  bool neg = false;
  if (i < s.length && s[i] == '-') {
    neg = true;
    i = i + 1;
  } else if (i < s.length && s[i] == '+') {
    i = i + 1;
  }
  assert(i < s.length && s[i] >= '0' && s[i] <= '9');
  long acc = 0;
  while (i < s.length && s[i] >= '0' && s[i] <= '9') {
    acc = acc * 10 + (s[i] - '0');
    i = i + 1;
  }
  s = s[i .. $];
  return neg ? -acc : acc;
}

template to(Target) {
  Target to(Source)(Source value) {
    static if (is(Target == string)) {
      static if (is(Source == bool)) {
        if (value) return "true";
        return "false";
      } else static if (is(Source == int) || is(Source == long) || is(Source == size_t)) {
        long v = cast(long) value;
        if (v < 0) return "-" ~ _conv_uint_to_str(-v);
        return _conv_uint_to_str(v);
      } else {
        return cast(string) value;
      }
    } else static if ((is(Target == int) || is(Target == long)) &&
                      (is(Source == string) || is(Source == const(char)[]) || is(Source == char[]))) {
      const(char)[] s = value;
      long parsed = _conv_parse_long(s);
      assert(s.length == 0);
      return cast(Target) parsed;
    } else {
      return cast(Target) value;
    }
  }
}

// Phobos std.conv: to!string (CTFE integer/bool)
@nogc nothrow unittest {
  static assert(to!string(0) == "0");
  static assert(to!string(42) == "42");
  static assert(to!string(-123) == "-123");
  static assert(to!string(true) == "true");
  static assert(to!string(false) == "false");
  assert(to!string(true) == "true");
  assert(to!string(false) == "false");
  assert(!__ctfe);
}

// Phobos std.conv: to!int / to!long from string and numeric conversions
@nogc nothrow unittest {
  const(char)[] s1 = "42";
  const(char)[] s2 = "-1234";
  const(char)[] s3 = "+99";
  assert(to!int(s1) == 42);
  assert(to!int(s2) == -1234);
  assert(to!int(s3) == 99);
  assert(to!long(s2) == -1234);
  assert(to!int(3.9) == 3);
  assert(to!double(42) == 42.0);
  assert(s1.to!int == 42);
}

template parse(Target) {
  Target parse(ref const(char)[] input) {
    return cast(Target) _conv_parse_long(input);
  }
}

// Phobos std.conv: parse!int / parse!long advancing slice
@nogc nothrow unittest {
  const(char)[] s = "123abc";
  int n = parse!int(s);
  assert(n == 123);
  assert(s == "abc");

  const(char)[] s2 = "-45,67";
  assert(parse!int(s2) == -45);
  assert(s2 == ",67");
}

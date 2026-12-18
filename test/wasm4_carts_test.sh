#!/bin/sh
set -eu

sh ./demo/wasm4/build.sh all

grep -q '^W4 ?= tmp_w4_cli/w4$' Makefile
grep -q '^W4_PORT ?= 4444$' Makefile
grep -q 'W4_PORT=$(W4_PORT) $(W4) run' Makefile
grep -q '^wasm4-cli:' Makefile
test -f tools/download_w4.sh
grep -q 'archive=w4-mac.zip' tools/download_w4.sh
grep -q 'archive=w4-linux.zip' tools/download_w4.sh
grep -q 'archive=w4-windows.zip' tools/download_w4.sh

# Verify download_w4.sh skips network download when CLI is already cached
rm -rf tmp_w4_cache_test
mkdir -p tmp_w4_cache_test
case "${OS:-$(uname -s)}" in
  Windows_NT|MINGW*|MSYS*) cache_exe=w4.exe ;;
  *) cache_exe=w4 ;;
esac
printf '#!/bin/sh\nexit 0\n' > "tmp_w4_cache_test/$cache_exe"
chmod +x "tmp_w4_cache_test/$cache_exe"
W4_RELEASE_BASE=http://127.0.0.1:1 sh ./tools/download_w4.sh tmp_w4_cache_test >/dev/null
rm -rf tmp_w4_cache_test

for cart in tetromino minicraft flight snake puyo samegame; do
  test -f "demo/wasm4/$cart.d"
  test -f "tmp_wasm4/$cart.wasm"
  test "$(od -An -tx1 -N8 "tmp_wasm4/$cart.wasm" | tr -d '[:space:]')" = 0061736d01000000
  strings "tmp_wasm4/$cart.wasm" | grep -qx start
  strings "tmp_wasm4/$cart.wasm" | grep -qx update
  strings "tmp_wasm4/$cart.wasm" | grep -qx rect
  strings "tmp_wasm4/$cart.wasm" | grep -qx memory
  od -An -tx1 "tmp_wasm4/$cart.wasm" | tr -d '[:space:]' |
    grep -q '021a0203656e760472656374000003656e76066d656d6f7279020001'
  # The allocator global is mutable i32 initialized with i32.const.  Its
  # section length varies with static game data (Snake has two 400-cell arrays).
  od -An -tx1 "tmp_wasm4/$cart.wasm" | tr -d '[:space:]' | grep -q '017f0141'
  od -An -tx1 "tmp_wasm4/$cart.wasm" | tr -d '[:space:]' | grep -q '41a0330b'
done

grep -q 'readGamepad' demo/wasm4/tetromino.d
grep -q 'readGamepad' demo/wasm4/minicraft.d
grep -q 'readGamepad' demo/wasm4/flight.d
grep -q 'int\[400\] snakeX' demo/wasm4/snake.d
grep -q 'int\[400\] snakeY' demo/wasm4/snake.d
grep -q 'fruitX' demo/wasm4/snake.d
grep -q 'ushort\[72\] board' demo/wasm4/puyo.d
grep -q 'void rotatePair' demo/wasm4/puyo.d
grep -q 'int flood' demo/wasm4/puyo.d
grep -q 'readGamepad' demo/wasm4/puyo.d
grep -q 'int\[100\] board' demo/wasm4/samegame.d
grep -q 'void floodSelect' demo/wasm4/samegame.d
grep -q 'void applyGravityAndShift' demo/wasm4/samegame.d
grep -q 'readGamepad' demo/wasm4/samegame.d

JSC=/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc
if [ -x "$JSC" ]; then
  "$JSC" -e '
    for (const cart of ["tetromino", "minicraft", "flight", "snake", "puyo", "samegame"]) {
      const path = "tmp_wasm4/" + cart + ".wasm";
      const bytes = readFile(path, "binary");
      const memory = new WebAssembly.Memory({ initial: 1, maximum: 1 });
      const env = { memory, rect(x, y, w, h) {} };
      const inst = new WebAssembly.Instance(new WebAssembly.Module(bytes), { env });
      const view = new Uint8Array(memory.buffer);
      inst.exports.start();
      for (let frame = 1; frame <= 1200; frame++) {
        // Exercise directional input, action button, and reset button over 20s of 60fps gameplay.
        view[22] = (frame % 17 === 0) ? 32 : ((frame % 23 === 0) ? 128 : ((frame % 31 === 0) ? 1 : 0));
        inst.exports.update();
      }
    }
  '
  echo "PASS: WASM-4 carts survive 1200 frames of 60fps gameplay in fixed 64KB memory (jsc)"
elif command -v node >/dev/null 2>&1; then
  node -e '
    const fs = require("fs");
    for (const cart of ["tetromino", "minicraft", "flight", "snake", "puyo", "samegame"]) {
      const path = "tmp_wasm4/" + cart + ".wasm";
      const bytes = fs.readFileSync(path);
      const memory = new WebAssembly.Memory({ initial: 1, maximum: 1 });
      const env = { memory, rect(x, y, w, h) {} };
      const inst = new WebAssembly.Instance(new WebAssembly.Module(bytes), { env });
      const view = new Uint8Array(memory.buffer);
      inst.exports.start();
      for (let frame = 1; frame <= 1200; frame++) {
        view[22] = (frame % 17 === 0) ? 32 : ((frame % 23 === 0) ? 128 : ((frame % 31 === 0) ? 1 : 0));
        inst.exports.update();
      }
    }
  '
  echo "PASS: WASM-4 carts survive 1200 frames of 60fps gameplay in fixed 64KB memory (node)"
fi

echo "PASS: D-only WASM-4 cartridges build with drawing, input, Snake, Puyo, and SameGame state ABI"

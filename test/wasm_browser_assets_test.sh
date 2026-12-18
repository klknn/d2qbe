#!/bin/bash
set -e

./test/wasm_browser/build.sh test
./test/wasm_browser/build.sh game

test -f tmp_wasm_browser/manifest.json
test -f tmp_wasm_browser/direct_return.wasm
test -f tmp_wasm_browser/host_import.wasm
test -f tmp_wasm_browser/allocator_growth.wasm
test -f tmp_wasm_browser/game.wasm
test -f test/wasm_browser/test.html
test -f test/wasm_browser/demo.html
test -f test/wasm_browser/game.html

grep -q 'WebAssembly.instantiate' test/wasm_browser/test.html
grep -q 'host_increment' test/wasm_browser/test.html
grep -q 'input type="range"' test/wasm_browser/demo.html
grep -q 'Wasm Tetromino' test/wasm_browser/game.html
grep -q 'game.wasm' test/wasm_browser/game.html
grep -q '<canvas' test/wasm_browser/game.html
grep -q 'WebAssembly.instantiate' test/wasm_browser/game.html
grep -q 'instance.exports.main' test/wasm_browser/game.html
grep -q 'WASM_BROWSER_OPEN' test/wasm_browser/serve.sh
grep -q '"allocator_growth"' tmp_wasm_browser/manifest.json
grep -q '"pointer_arithmetic","expected":1' tmp_wasm_browser/manifest.json

if command -v node >/dev/null 2>&1; then
  node -e '
    const fs = require("fs");
    const path = require("path");
    for (const name of fs.readdirSync("tmp_wasm_browser")) {
      if (!name.endsWith(".wasm")) continue;
      const bytes = fs.readFileSync(path.join("tmp_wasm_browser", name));
      if (!WebAssembly.validate(bytes)) {
        throw new Error("Invalid WebAssembly binary: " + name);
      }
    }
  '
  echo "PASS: all browser Wasm binaries validated with WebAssembly.validate (node)"
fi

echo "PASS: browser Wasm fixtures and pages are available"

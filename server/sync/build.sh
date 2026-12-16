#!/bin/sh
# Builds the Worker (Rust, src/lib.rs) into build/. worker-build imports the
# wasm with `import source`, which the test runtime does not take; the classic
# `import X from "./index_bg.wasm"` gives the same WebAssembly.Module in
# workerd, here and in production.
set -eu
cd "$(dirname "$0")"
PATH="$HOME/.cargo/bin:$PATH" worker-build --release
sed -i 's/import source \([A-Za-z_$][A-Za-z0-9_$]*\) from"\.\/index_bg\.wasm"/import \1 from".\/index_bg.wasm"/' build/index.js
grep -q 'import source' build/index.js && { echo "import source ainda no build"; exit 1; } || true

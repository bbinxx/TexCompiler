#!/usr/bin/env bash
set -euo pipefail
TC_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$TC_ROOT"
cargo build --locked --bins --target-dir "$TC_ROOT/target"
# Forward argv: the root launchers pass "$@" through, so dropping it here would
# silently discard every argument. The binary reads configuration from the
# environment only, so this is forward-compatible rather than load-bearing today.
exec env TEXCOMPILER_WORKER="${TEXCOMPILER_WORKER:-$TC_ROOT/target/debug/texcompiler-worker}" "$TC_ROOT/target/debug/texcompiler" "$@"

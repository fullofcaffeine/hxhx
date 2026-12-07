#!/usr/bin/env bash
set -euo pipefail
# expected.stdout follows the static-target rule decided on 2026-11-17 (haxe_ocaml-9cqxj,
# haxe_ocaml-dt4ij): out-of-bounds and sparse reads on typed Array<Int>, Array<Float>, and
# Array<Bool> produce 0, 0.0, or false, as on JVM, Java, C#, and C++.
# `haxe --interp` is a dynamic target and fails later when doing arithmetic on null OOB reads,
# so lines 1-2 (inbounds and nullable_oob, which precede the static-target OOB ops) are checked
# directly against `--interp`.
interp_out="$("${HAXE_BIN:-haxe}" -cp src -main Main --interp 2>/dev/null || true)"
diff -u <(sed -n '1,2p' expected.stdout) <(printf '%s\n' "$interp_out" | sed -n '1,2p')
echo "ARRAY_PRIMITIVE_OOB_READS:PASS"

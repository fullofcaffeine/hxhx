#!/usr/bin/env bash
set -euo pipefail

# Regenerate the committed Stage4 bootstrap snapshot for `hxhx-macro-host`.
#
# Why
# - CI and Gate runners should be able to build/select a macro host without a stage0 `haxe`
#   binary, using `packages/hxhx-macro-host/bootstrap_out`.
# - When macro-host Haxe sources change, we update the snapshot intentionally via this script.
#
# What
# - Builds `packages/hxhx-macro-host` via stage0 `haxe` + `reflaxe.ocaml`.
# - Copies the generated OCaml sources (excluding `_build/` and `_gen_hx/`) into:
#     packages/hxhx-macro-host/bootstrap_out/
#
# How
# - Builds only the core macro host (`hxhxmacrohost.Main`, built-in `BuiltinMacros.*`, and
#   dynamic native-module loading) with no baked-in `EntryPointsGen` fixture registry and no
#   fake `Macro.init()`.
# - Project `--macro` initializers run in default `inproc` mode as native plugins; legacy
#   `external-host` test suites that need generated entrypoints pass `HXHX_MACRO_HOST_ENTRYPOINTS`
#   and `HXHX_MACRO_HOST_EXTRA_CP` explicitly at test time.
#
# Notes
# - This script is expected to be run by repo maintainers as part of a controlled update.
# - Do not edit files inside `bootstrap_out/` by hand.

HAXE_BIN="${HAXE_BIN:-haxe}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOL_DIR="$ROOT/packages/hxhx-macro-host"
OUT_DIR="$TOOL_DIR/out"
BOOTSTRAP_DIR="$TOOL_DIR/bootstrap_out"

if ! command -v "$HAXE_BIN" >/dev/null 2>&1; then
  echo "Missing Haxe compiler on PATH (expected '$HAXE_BIN')." >&2
  exit 1
fi

if ! command -v dune >/dev/null 2>&1 || ! command -v ocamlc >/dev/null 2>&1; then
  echo "Missing dune/ocamlc on PATH." >&2
  exit 1
fi

if [ ! -d "$TOOL_DIR" ]; then
  echo "Missing tool directory: $TOOL_DIR" >&2
  exit 1
fi

echo "== Regenerating macro host via stage0 (this requires Haxe + reflaxe.ocaml)"
(
  cd "$ROOT"
  HXHX_MACRO_HOST_FORCE_STAGE0=1 \
  HXHX_MACRO_HOST_EXTRA_CP="" \
  HXHX_MACRO_HOST_ENTRYPOINTS="" \
  HXHX_MACRO_HOST_OUT_DIR="$OUT_DIR" \
  bash "$ROOT/scripts/hxhx/build-hxhx-macro-host.sh" >/dev/null
)

if [ ! -d "$OUT_DIR" ]; then
  echo "Missing generated output directory: $OUT_DIR" >&2
  exit 1
fi

echo "== Updating bootstrap snapshot: $BOOTSTRAP_DIR"
rm -rf "$BOOTSTRAP_DIR"
mkdir -p "$BOOTSTRAP_DIR"

# Keep the macro-host snapshot under the same build-report and temporary-artifact
# policy as the main compiler snapshot. The shared helper owns that exclusion
# list so new local receipts cannot silently appear in only one bootstrap tree.
bash "$ROOT/scripts/hxhx/copy-bootstrap-snapshot.sh" "$OUT_DIR" "$BOOTSTRAP_DIR"

echo "OK: regenerated bootstrap snapshot"

#!/usr/bin/env bash
set -euo pipefail

# Build the developer-only current-source compiler without Reflaxe expression
# preprocessors. Its output and receipt are intentionally isolated from the
# full compiler used by strict parity and release workflows.
# Set HXHX_STAGE0_OCAML_ONLY=1 for an isolated OCaml-only developer build that
# skips non-OCaml builtin Stage3 backends during Stage0 emit.

SCRIPT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ROOT="${HXHX_CURRENT_SOURCE_ROOT:-$SCRIPT_ROOT}"
OCAML_ONLY="${HXHX_STAGE0_OCAML_ONLY:-0}"
case "$OCAML_ONLY" in
  0|1) ;;
  *)
    echo "build-fast-current-source-hxhx: invalid HXHX_STAGE0_OCAML_ONLY=$OCAML_ONLY (expected 0 or 1)" >&2
    exit 2
    ;;
esac

if [ "$OCAML_ONLY" = "1" ]; then
  DEFAULT_FAST_OUT_DIR="$ROOT/packages/hxhx/out_tmp_current_source_fast_ocaml_only"
  DEFAULT_FAST_META_NAME="hxhx-current-source-fast-ocaml-only.env"
  DEFAULT_FAST_REPORT_NAME="hxhx-current-source-fast-ocaml-only.inputs.json"
  export HXHX_CURRENT_SOURCE_BUILD_PROFILE=no-prepass-ocaml-only-dev
  export HXHX_STAGE0_OCAML_ONLY=1
else
  DEFAULT_FAST_OUT_DIR="$ROOT/packages/hxhx/out_tmp_current_source_fast"
  DEFAULT_FAST_META_NAME="hxhx-current-source-fast.env"
  DEFAULT_FAST_REPORT_NAME="hxhx-current-source-fast.inputs.json"
  export HXHX_CURRENT_SOURCE_BUILD_PROFILE=no-prepass-dev
fi

FAST_OUT_DIR="${HXHX_FAST_CURRENT_SOURCE_OUT_DIR:-$DEFAULT_FAST_OUT_DIR}"
case "$FAST_OUT_DIR" in
  /*) : ;;
  *) FAST_OUT_DIR="$ROOT/$FAST_OUT_DIR" ;;
esac

export HXHX_CURRENT_SOURCE_META="${HXHX_FAST_CURRENT_SOURCE_META:-$FAST_OUT_DIR/$DEFAULT_FAST_META_NAME}"
export HXHX_CURRENT_SOURCE_INPUT_REPORT="${HXHX_FAST_CURRENT_SOURCE_INPUT_REPORT:-$FAST_OUT_DIR/$DEFAULT_FAST_REPORT_NAME}"
export HXHX_STAGE0_OUTPUT_DIR="$FAST_OUT_DIR"
export HXHX_STAGE0_DISABLE_PREPASSES=1

exec bash "$SCRIPT_ROOT/scripts/hxhx/build-current-source-hxhx.sh"

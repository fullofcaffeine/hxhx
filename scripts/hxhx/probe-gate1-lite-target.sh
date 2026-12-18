#!/usr/bin/env bash
set -euo pipefail

# Targeted single-class / single-macro Gate 1 Lite probe.
# Reproduces one upstream unit class or macro hook in seconds using HXHX_BIN
# or zero-Stage0 `--interp` mode with a reusable XDG_CACHE_HOME.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
UPSTREAM_DIR="${HAXE_UPSTREAM_DIR:-$ROOT/vendor/haxe}"
CACHE_DIR="${XDG_CACHE_HOME:-$ROOT/.tmp/gate1-lite-probe-cache}"
HAXE_BIN="${HAXE_BIN:-haxe}"
HAXELIB_BIN="${HAXELIB_BIN:-haxelib}"
HXHX_BIN_ARG="${HXHX_BIN:-}"
OUT_DIR="" MAIN_TYPE="" USE_INTERP=0 WITH_COMPILE_EACH=0 DRY_RUN=0
TARGETS=() MACROS=() EXTRA_ARGS=()

usage() {
  cat <<'EOF'
Usage: bash scripts/hxhx/probe-gate1-lite-target.sh [options] [<TypePath>...] [-- <extra hxhx args...>]
  --target <TypePath>   Upstream unit type path (repeatable; or positional)
  --main <TypePath>     Pass -main <TypePath> instead of positional roots
  --macro <expr>        Add a --macro <expr> directive (repeatable)
  --with-compile-each   Use compile-each.hxml instead of -cp src -lib utest --debug
  --hxhx-bin <path>     Use this hxhx binary (default: $HXHX_BIN)
  --interp              Run current checkout hxhx.Main via `haxe --run` (zero Stage0)
  --upstream-dir <dir>  Upstream Haxe checkout (default: $HAXE_UPSTREAM_DIR or vendor/haxe)
  --cache-dir <dir>     Reusable XDG_CACHE_HOME (default: $XDG_CACHE_HOME or .tmp/gate1-lite-probe-cache)
  --out-dir <dir>       Stage3 output dir (default: .tmp/gate1-lite-probe-out/<target>)
  --dry-run             Print resolved paths and command without executing
  -h, --help            Show this help
EOF
}

need_val() { [ "$1" -ge 2 ] || { echo "probe-gate1-lite-target: $2 requires a value" >&2; exit 2; }; }
abs_path() { case "$1" in /*) printf '%s\n' "$1" ;; *) printf '%s/%s\n' "$PWD" "$1" ;; esac; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    --target) need_val "$#" "$1"; TARGETS+=("$2"); shift 2 ;;
    --main) need_val "$#" "$1"; MAIN_TYPE="$2"; shift 2 ;;
    --macro) need_val "$#" "$1"; MACROS+=("$2"); shift 2 ;;
    --with-compile-each) WITH_COMPILE_EACH=1; shift ;;
    --hxhx-bin) need_val "$#" "$1"; HXHX_BIN_ARG="$2"; shift 2 ;;
    --interp) USE_INTERP=1; shift ;;
    --upstream-dir) need_val "$#" "$1"; UPSTREAM_DIR="$2"; shift 2 ;;
    --cache-dir) need_val "$#" "$1"; CACHE_DIR="$2"; shift 2 ;;
    --out-dir) need_val "$#" "$1"; OUT_DIR="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; EXTRA_ARGS+=("$@"); break ;;
    -*) echo "probe-gate1-lite-target: unknown option: $1" >&2; exit 2 ;;
    *) TARGETS+=("$1"); shift ;;
  esac
done

[ "${#TARGETS[@]}" -gt 0 ] || [ -n "$MAIN_TYPE" ] || [ "${#MACROS[@]}" -gt 0 ] || {
  echo "probe-gate1-lite-target: provide at least one <TypePath>, --main, or --macro" >&2; exit 2
}
[ "$USE_INTERP" = "1" ] || [ -n "$HXHX_BIN_ARG" ] || {
  echo "probe-gate1-lite-target: set HXHX_BIN, pass --hxhx-bin <path>, or pass --interp" >&2; exit 2
}

UPSTREAM_DIR="$(abs_path "$UPSTREAM_DIR")"
CACHE_DIR="$(abs_path "$CACHE_DIR")"
LABEL="${MAIN_TYPE:-${TARGETS[0]:-macro-only}}"
[ -n "$OUT_DIR" ] || OUT_DIR="$ROOT/.tmp/gate1-lite-probe-out/$(printf '%s' "$LABEL" | LC_ALL=C tr -c 'A-Za-z0-9._-' '_')"
OUT_DIR="$(abs_path "$OUT_DIR")"
case "$HAXE_BIN" in */*) HAXE_BIN="$(abs_path "$HAXE_BIN")" ;; esac
case "$HXHX_BIN_ARG" in */*) HXHX_BIN_ARG="$(abs_path "$HXHX_BIN_ARG")" ;; esac
UNIT_DIR="$UPSTREAM_DIR/tests/unit"

if [ "$USE_INTERP" = "1" ]; then
  MODE="interp"
  CMD=("$HAXE_BIN" -cp "$ROOT/packages/hxhx/src" -cp "$ROOT/packages/hxhx-core/src" -cp "$ROOT/packages/reflaxe.ocaml/src" -D reflaxe -D hxhx_stage0_ocaml_only --run hxhx.Main)
else
  MODE="native-bin"
  CMD=("$HXHX_BIN_ARG")
fi
CMD+=(--hxhx-stage3 --hxhx-no-emit)
if [ "$WITH_COMPILE_EACH" = "1" ]; then CMD+=(compile-each.hxml); else CMD+=(-cp src -lib utest --debug); fi
if [ "${#MACROS[@]}" -gt 0 ]; then for expr in "${MACROS[@]}"; do CMD+=(--macro "$expr"); done; fi
[ -z "$MAIN_TYPE" ] || CMD+=(-main "$MAIN_TYPE")
if [ "${#TARGETS[@]}" -gt 0 ]; then CMD+=("${TARGETS[@]}"); fi
CMD+=(--hxhx-out "$OUT_DIR")
if [ "${#EXTRA_ARGS[@]}" -gt 0 ]; then CMD+=("${EXTRA_ARGS[@]}"); fi

: "${HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES:=1}"
export HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES XDG_CACHE_HOME="$CACHE_DIR"
if [ -z "${HAXE_STD_PATH:-}" ] && [ -f "$UPSTREAM_DIR/std/StdTypes.hx" ]; then export HAXE_STD_PATH="$UPSTREAM_DIR/std"; fi

if [ "$DRY_RUN" = "1" ]; then
  printf 'probe_mode=%s\nprobe_unit_dir=%s\nprobe_cache_dir=%s\nprobe_out_dir=%s\n' "$MODE" "$UNIT_DIR" "$CACHE_DIR" "$OUT_DIR"
  printf 'probe_cmd='; printf '%q ' "${CMD[@]}"; printf '\n'
  exit 0
fi

[ -d "$UNIT_DIR" ] || { echo "probe-gate1-lite-target: missing upstream unit directory: $UNIT_DIR" >&2; exit 1; }
[ "$USE_INTERP" = "1" ] || [ -f "$HXHX_BIN_ARG" ] || { echo "probe-gate1-lite-target: HXHX_BIN does not exist: $HXHX_BIN_ARG" >&2; exit 1; }

mkdir -p "$CACHE_DIR" "$OUT_DIR"
if [ ! -s "$UNIT_DIR/haxe_libraries/utest.hxml" ] && command -v "$HAXELIB_BIN" >/dev/null 2>&1; then
  mkdir -p "$UNIT_DIR/haxe_libraries"
  "$HAXELIB_BIN" --always path utest | sed -e 's/^[[:space:]]*//' -e '/^$/d' -e '/^-/!s/^/-cp /' > "$UNIT_DIR/haxe_libraries/utest.hxml"
fi

cd "$UNIT_DIR"
exec "${CMD[@]}"

#!/usr/bin/env bash
set -euo pipefail

# Stage0-free upstream Haxe 4.3.7 JS unit-suite probe runner.
#
# Compiles upstream unit tests (either full compile-js.hxml or individual
# unit.Test* suites) via `hxhx` JS target into a scratch directory without
# mutating the upstream checkout, validates emitted JS with `node --check`,
# executes under Node.js, and summarizes results into 5 deterministic buckets.

ORIGINAL_ARGS=("$@")
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLASSIFIER="$ROOT/scripts/hxhx/classify-upstream-unit-js.js"
LEASE_WRAPPER="$ROOT/scripts/hxhx/with-heavy-run-lease.js"

HAXE_BIN="${HAXE_BIN:-haxe}"
HAXELIB_BIN="${HAXELIB_BIN:-haxelib}"
NODE_BIN="${NODE_BIN:-node}"
HXHX_BIN_ARG="${HXHX_BIN:-}"

UPSTREAM_DIR_ARG=""
OUT_DIR="$ROOT/.tmp/f2-unit-js"
JSON_OUT=""
MODE_FULL=0
MODE_ALL_CASES=0
USE_INTERP=0
NO_LEASE=0
FAIL_ON_ERROR=0
DRY_RUN=0
RAW_CASES=()

usage() {
  cat <<'EOF'
Usage: bash scripts/hxhx/probe-upstream-unit-js.sh [options]

Target selection (choose one):
  --full                     Compile upstream compile-js.hxml to scratch JS and run under Node.js
  --cases <c1,c2,...>        Compile and run individual unit.Test* classes via scratch utest.Runner (repeatable)
  --all-cases                Discover and run JS-applicable unit.Test* suites under tests/unit/src/unit/

Execution options:
  --interp                   Run current checkout hxhx.Main via `haxe --run` (with js-native enabled)
  --hxhx-bin <path>          Use this native hxhx binary (default: $HXHX_BIN or fast-current-source-hxhx-bin.sh)
  --upstream-dir <dir>       Upstream Haxe checkout (default: $HAXE_UPSTREAM_DIR, vendor/haxe, or .tmp/haxe-upstream-4.3.7)
  --out-dir <dir>            Scratch output directory (default: .tmp/f2-unit-js)
  --json-out <file>          Write aggregated 5-bucket summary JSON to this file
  --no-lease                 Skip scripts/hxhx/with-heavy-run-lease.js wrapper
  --fail-on-error            Exit non-zero if any probed case is not in the `pass` bucket
  --dry-run                  Print resolved configuration and exit without executing
  -h, --help                 Show this help
EOF
}

need_val() {
  if [ "$1" -lt 2 ] || [ -z "${3:-}" ]; then
    echo "probe-upstream-unit-js: $2 requires a non-empty value" >&2
    exit 2
  fi
}

abs_path() {
  case "$1" in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s/%s\n' "$PWD" "$1" ;;
  esac
}

trim_ws() {
  local s="$1"
  s="${s%$'\r'}"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

hxml_quote_arg() {
  local v="$1"
  case "$v" in
    *[[:space:]#\\\"\']*|"")
      local escaped
      escaped="$(printf '%s' "$v" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
      printf '"%s"' "$escaped"
      ;;
    *)
      printf '%s' "$v"
      ;;
  esac
}

detect_upstream_dir() {
  if [ -n "$UPSTREAM_DIR_ARG" ]; then
    printf '%s\n' "$UPSTREAM_DIR_ARG"
    return
  fi
  if [ -n "${HAXE_UPSTREAM_DIR:-}" ]; then
    printf '%s\n' "$HAXE_UPSTREAM_DIR"
    return
  fi
  if [ -d "$ROOT/vendor/haxe/tests/unit" ]; then
    printf '%s\n' "$ROOT/vendor/haxe"
    return
  fi
  if [ -d "$ROOT/.tmp/haxe-upstream-4.3.7/tests/unit" ]; then
    printf '%s\n' "$ROOT/.tmp/haxe-upstream-4.3.7"
    return
  fi
  local common_dir=""
  local primary_root=""
  common_dir="$(git -C "$ROOT" rev-parse --git-common-dir 2>/dev/null || true)"
  if [ -n "$common_dir" ]; then
    case "$common_dir" in
      /*) ;;
      *) common_dir="$(cd "$ROOT/$common_dir" 2>/dev/null && pwd -P || true)" ;;
    esac
    if [ -n "$common_dir" ]; then
      primary_root="$(cd "$common_dir/.." 2>/dev/null && pwd -P || true)"
      if [ -n "$primary_root" ] && [ -d "$primary_root/vendor/haxe/tests/unit" ]; then
        printf '%s\n' "$primary_root/vendor/haxe"
        return
      fi
    fi
  fi
  printf '%s\n' "$ROOT/vendor/haxe"
}

is_truthy() {
  case "${1:-}" in
    1|true|yes|TRUE|YES) return 0 ;;
    *) return 1 ;;
  esac
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --full) MODE_FULL=1; shift ;;
    --cases) need_val "$#" "$1" "${2:-}"; RAW_CASES+=("$2"); shift 2 ;;
    --all-cases) MODE_ALL_CASES=1; shift ;;
    --interp) USE_INTERP=1; shift ;;
    --hxhx-bin) need_val "$#" "$1" "${2:-}"; HXHX_BIN_ARG="$2"; shift 2 ;;
    --upstream-dir) need_val "$#" "$1" "${2:-}"; UPSTREAM_DIR_ARG="$2"; shift 2 ;;
    --out-dir) need_val "$#" "$1" "${2:-}"; OUT_DIR="$2"; shift 2 ;;
    --json-out) need_val "$#" "$1" "${2:-}"; JSON_OUT="$2"; shift 2 ;;
    --no-lease) NO_LEASE=1; shift ;;
    --fail-on-error) FAIL_ON_ERROR=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "probe-upstream-unit-js: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

mode_count=0
[ "$MODE_FULL" = "1" ] && mode_count=$((mode_count + 1))
[ "${#RAW_CASES[@]}" -gt 0 ] && mode_count=$((mode_count + 1))
[ "$MODE_ALL_CASES" = "1" ] && mode_count=$((mode_count + 1))

if [ "$mode_count" -eq 0 ]; then
  echo "probe-upstream-unit-js: specify one of --full, --cases <list>, or --all-cases" >&2
  exit 2
fi
if [ "$mode_count" -gt 1 ]; then
  echo "probe-upstream-unit-js: --full, --cases, and --all-cases are mutually exclusive" >&2
  exit 2
fi

UPSTREAM_DIR="$(abs_path "$(detect_upstream_dir)")"
OUT_DIR="$(abs_path "$OUT_DIR")"
[ -z "$JSON_OUT" ] || JSON_OUT="$(abs_path "$JSON_OUT")"
case "$HAXE_BIN" in */*) HAXE_BIN="$(abs_path "$HAXE_BIN")" ;; esac
case "$HAXELIB_BIN" in */*) HAXELIB_BIN="$(abs_path "$HAXELIB_BIN")" ;; esac
case "$NODE_BIN" in */*) NODE_BIN="$(abs_path "$NODE_BIN")" ;; esac
case "$HXHX_BIN_ARG" in */*) HXHX_BIN_ARG="$(abs_path "$HXHX_BIN_ARG")" ;; esac

UNIT_DIR="$UPSTREAM_DIR/tests/unit"
if [ ! -d "$UNIT_DIR" ]; then
  echo "probe-upstream-unit-js: missing upstream unit directory: $UNIT_DIR" >&2
  echo "Pass --upstream-dir <dir> or set HAXE_UPSTREAM_DIR to a local Haxe 4.3.7 checkout." >&2
  exit 1
fi

CASES=()
if [ "${#RAW_CASES[@]}" -gt 0 ]; then
  for group in "${RAW_CASES[@]}"; do
    IFS=',' read -r -a parts <<<"$group"
    for raw_item in "${parts[@]}"; do
      item="$(trim_ws "$raw_item")"
      [ -n "$item" ] || continue
      case "$item" in
        *$'\n'*)
          echo "probe-upstream-unit-js: invalid case type path (contains newline)" >&2
          exit 2
          ;;
        *.*) ;;
        *) item="unit.$item" ;;
      esac
      if ! printf '%s' "$item" | grep -Eq '^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$'; then
        echo "probe-upstream-unit-js: invalid case type path: $item" >&2
        exit 2
      fi
      CASES+=("$item")
    done
  done
  if [ "${#CASES[@]}" -eq 0 ]; then
    echo "probe-upstream-unit-js: --cases list is empty" >&2
    exit 2
  fi
elif [ "$MODE_ALL_CASES" = "1" ]; then
  if [ ! -d "$UNIT_DIR/src/unit" ]; then
    echo "probe-upstream-unit-js: missing upstream unit source directory: $UNIT_DIR/src/unit" >&2
    exit 1
  fi
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    base="$(basename "$file" .hx)"
    # Skip base class, suite entrypoint, and non-JS target-specific suites.
    case "$base" in
      Test|TestMain|TestCSharp|TestJava|TestLua|TestPython|TestHL|TestPhp|TestOverloads|TestUnspecified)
        continue
        ;;
    esac
    if grep -Eq "class[[:space:]]+${base}[[:space:]]+(extends[[:space:]]+(unit\\.|utest\\.)?Test|implements[[:space:]]+(utest\\.)?ITest)\\b" "$file"; then
      CASES+=("unit.$base")
    fi
  done < <(find "$UNIT_DIR/src/unit" -maxdepth 1 -type f -name 'Test*.hx' | LC_ALL=C sort)
  if [ "${#CASES[@]}" -eq 0 ]; then
    echo "probe-upstream-unit-js: no unit.Test* classes discovered in $UNIT_DIR/src/unit" >&2
    exit 1
  fi
fi

if [ "$MODE_FULL" = "1" ] && [ ! -f "$UNIT_DIR/compile-js.hxml" ]; then
  echo "probe-upstream-unit-js: missing upstream compile-js.hxml: $UNIT_DIR/compile-js.hxml" >&2
  exit 1
fi

if [ "$USE_INTERP" = "1" ]; then
  PROBE_MODE="interp"
  DRY_COMPILER_CMD=("$HAXE_BIN" -cp "$ROOT/packages/hxhx/src" -cp "$ROOT/packages/hxhx-core/src" -cp "$ROOT/packages/reflaxe.ocaml/src" -D reflaxe --run hxhx.Main)
else
  PROBE_MODE="native-bin"
  DRY_COMPILER_CMD=("${HXHX_BIN_ARG:-<fast-current-source-hxhx-bin>}")
fi

EFFECTIVE_HXHX_REPO_ROOT="${HXHX_REPO_ROOT:-$ROOT}"
EFFECTIVE_HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES="${HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES:-1}"
EFFECTIVE_HAXE_STD_PATH="${HAXE_STD_PATH:-}"
if [ -z "$EFFECTIVE_HAXE_STD_PATH" ] && [ -d "$UPSTREAM_DIR/std" ]; then
  EFFECTIVE_HAXE_STD_PATH="$UPSTREAM_DIR/std"
fi

if [ "$DRY_RUN" = "1" ]; then
  if [ "$MODE_FULL" = "1" ]; then
    target_mode="full"
    case_summary="full:compile-js.hxml"
  elif [ "$MODE_ALL_CASES" = "1" ]; then
    target_mode="all-cases"
    case_summary="${#CASES[@]} cases"
  else
    target_mode="cases"
    case_summary="$(IFS=','; printf '%s' "${CASES[*]}")"
  fi
  printf 'probe_mode=%s\nprobe_target_mode=%s\nprobe_upstream_dir=%s\nprobe_unit_dir=%s\nprobe_out_dir=%s\nprobe_cases=%s\n' \
    "$PROBE_MODE" "$target_mode" "$UPSTREAM_DIR" "$UNIT_DIR" "$OUT_DIR" "$case_summary"
  printf 'probe_hxhx_repo_root=%s\nprobe_haxe_std_path=%s\nprobe_resolve_implicit_package_types=%s\n' \
    "$EFFECTIVE_HXHX_REPO_ROOT" "$EFFECTIVE_HAXE_STD_PATH" "$EFFECTIVE_HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES"
  printf 'probe_compiler_cmd='; printf '%q ' "${DRY_COMPILER_CMD[@]}"; printf '\n'
  exit 0
fi

if ! command -v "$NODE_BIN" >/dev/null 2>&1; then
  echo "probe-upstream-unit-js: node not found on PATH (expected '$NODE_BIN')" >&2
  exit 1
fi
[ -f "$CLASSIFIER" ] || { echo "probe-upstream-unit-js: missing classifier: $CLASSIFIER" >&2; exit 1; }

# Wrap heavy probe runs once with scripts/hxhx/with-heavy-run-lease.js unless already held or skipped.
lease_held=0
if [ "$NO_LEASE" = "1" ] \
  || is_truthy "${HXHX_HEAVY_RUN_LEASE_HELD:-0}" \
  || is_truthy "${HXHX_HEAVY_RUN_LEASE_SKIP:-0}" \
  || [ -n "${HXHX_HEAVY_RUN_LEASE_OWNER_PID:-}" ] \
  || [ -n "${HAXE_FAMILY_HEAVY_RUN_LEASE_OWNER_PID:-}" ]; then
  lease_held=1
fi

SELF_PATH="$(abs_path "${BASH_SOURCE[0]}")"

if [ "$lease_held" = "0" ] && [ -f "$LEASE_WRAPPER" ]; then
  exec env \
    HXHX_HEAVY_RUN_LEASE_HELD=1 \
    HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_GIB="${HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_GIB:-4}" \
    "$NODE_BIN" "$LEASE_WRAPPER" \
    --wait-seconds "${HAXE_FAMILY_HEAVY_RUN_WAIT_SECONDS:-900}" \
    --label upstream-unit-js-probe \
    -- bash "$SELF_PATH" "${ORIGINAL_ARGS[@]}"
fi

if [ "$USE_INTERP" = "1" ]; then
  if ! command -v "$HAXE_BIN" >/dev/null 2>&1; then
    echo "probe-upstream-unit-js: haxe not found on PATH for --interp mode (expected '$HAXE_BIN')" >&2
    exit 1
  fi
  COMPILER_CMD=("$HAXE_BIN" -cp "$ROOT/packages/hxhx/src" -cp "$ROOT/packages/hxhx-core/src" -cp "$ROOT/packages/reflaxe.ocaml/src" -D reflaxe --run hxhx.Main)
else
  # Resolve/build the fast native binary before exporting HXHX_FORBID_STAGE0=1 so a missing/stale
  # developer cache can still be bootstrapped by fast-current-source-hxhx-bin.sh, while the actual
  # upstream JS probe execution itself runs strictly stage0-free.
  if [ -z "$HXHX_BIN_ARG" ]; then
    HXHX_BIN_ARG="$(HXHX_STAGE0_OCAML_ONLY=0 bash "${HXHX_FAST_BIN_RESOLVER:-$ROOT/scripts/hxhx/fast-current-source-hxhx-bin.sh}" | tail -n 1)"
  fi
  if [ -z "$HXHX_BIN_ARG" ] || { [ ! -x "$HXHX_BIN_ARG" ] && ! command -v "$HXHX_BIN_ARG" >/dev/null 2>&1; }; then
    echo "probe-upstream-unit-js: executable hxhx binary not found: ${HXHX_BIN_ARG:-<empty>}" >&2
    exit 1
  fi
  export HXHX_FORBID_STAGE0=1
  COMPILER_CMD=("$HXHX_BIN_ARG")
fi

mkdir -p "$OUT_DIR" "$OUT_DIR/cache"
RESULTS_JSONL="$OUT_DIR/results.jsonl"
UTEST_HXML="$OUT_DIR/utest.hxml"
: >"$RESULTS_JSONL"

prepare_utest_hxml() {
  local dest="$1"
  local raw_lines=""
  local err_log="$OUT_DIR/.utest-haxelib.err"
  local code=0

  if command -v "$HAXELIB_BIN" >/dev/null 2>&1; then
    for attempt in 1 2 3; do
      set +e
      raw_lines="$("$HAXELIB_BIN" --always path utest 2>"$err_log")"
      code="$?"
      set -e
      if [ "$code" = "0" ]; then
        break
      fi
      if [ "$code" = "244" ] && [ "$attempt" -lt 3 ]; then
        sleep 1
        continue
      fi
      break
    done

    if [ "$code" = "0" ] && [ -n "$raw_lines" ]; then
      rm -f "$err_log"
      : >"$dest"
      while IFS= read -r raw || [ -n "$raw" ]; do
        local line
        line="$(trim_ws "$raw")"
        [ -n "$line" ] || continue
        case "$line" in
          -D\ *|--macro\ *|-cp\ *|--class-path\ *|-*)
            printf '%s\n' "$line" >>"$dest"
            ;;
          *)
            printf -- '-cp %s\n' "$(hxml_quote_arg "$line")" >>"$dest"
            ;;
        esac
      done <<<"$raw_lines"
      if [ -s "$dest" ]; then
        return 0
      fi
    fi
  fi

  if [ -s "$UNIT_DIR/haxe_libraries/utest.hxml" ]; then
    rm -f "$err_log"
    cp "$UNIT_DIR/haxe_libraries/utest.hxml" "$dest"
    return 0
  fi

  echo "probe-upstream-unit-js: failed to resolve utest via '$HAXELIB_BIN --always path utest' and no read-only fallback found at $UNIT_DIR/haxe_libraries/utest.hxml" >&2
  if [ -s "$err_log" ]; then
    tail -n 10 "$err_log" >&2 || true
  fi
  rm -f "$err_log"
  return 1
}

prepare_utest_hxml "$UTEST_HXML"

UPSTREAM_RESOURCE_ARGS=()
load_upstream_resources() {
  local hxml="$UNIT_DIR/compile-each.hxml"
  [ -f "$hxml" ] || return 0
  while IFS= read -r raw || [ -n "$raw" ]; do
    local line
    line="$(trim_ws "$raw")"
    [ -n "$line" ] || continue
    case "$line" in
      \#*) continue ;;
      --resource\ *)
        local spec
        spec="$(trim_ws "${line#--resource }")"
        [ -n "$spec" ] && UPSTREAM_RESOURCE_ARGS+=(--resource "$spec")
        ;;
      -resource\ *)
        local spec
        spec="$(trim_ws "${line#-resource }")"
        [ -n "$spec" ] && UPSTREAM_RESOURCE_ARGS+=(--resource "$spec")
        ;;
    esac
  done <"$hxml"
}

load_upstream_resources

# Recursively expand an upstream .hxml into a scratch .hxml that redirects `-js`
# into OUT_DIR, resolves relative `-cp`/`-p` paths, and substitutes `-lib utest`
# with our scratch utest.hxml so the upstream directory is never mutated.
expand_hxml_for_full_scratch() {
  local src_file="$1"
  local dest_file="$2"
  local utest_hxml="$3"
  local depth="$4"

  if [ "$depth" -gt 16 ]; then
    echo "probe-upstream-unit-js: hxml include depth exceeded: $src_file" >&2
    return 1
  fi
  if [ ! -f "$src_file" ]; then
    echo "probe-upstream-unit-js: missing included hxml file: $src_file" >&2
    return 1
  fi

  local src_dir
  src_dir="$(cd "$(dirname "$src_file")" && pwd)"
  local skip_next=0

  while IFS= read -r raw || [ -n "$raw" ]; do
    local line
    line="$(trim_ws "$raw")"
    [ -n "$line" ] || continue
    case "$line" in
      \#*) continue ;;
    esac

    if [ "$skip_next" = "1" ]; then
      skip_next=0
      continue
    fi

    case "$line" in
      -js|--js)
        skip_next=1
        continue
        ;;
      -js[[:space:]]*|--js[[:space:]]*)
        continue
        ;;
      -lib[[:space:]]*|--library[[:space:]]*|-L[[:space:]]*)
        local lib_flag="${line%%[[:space:]]*}"
        local lib_val
        lib_val="$(trim_ws "${line#"$lib_flag"}")"
        case "$lib_val" in
          utest|utest:*)
            printf '%s\n' "$(hxml_quote_arg "$utest_hxml")" >>"$dest_file"
            continue
            ;;
        esac
        printf '%s\n' "$line" >>"$dest_file"
        continue
        ;;
      -cp[[:space:]]*|-p[[:space:]]*|--class-path[[:space:]]*)
        local flag="${line%%[[:space:]]*}"
        local val
        val="$(trim_ws "${line#"$flag"}")"
        case "$val" in
          /*) printf '%s %s\n' "$flag" "$(hxml_quote_arg "$val")" >>"$dest_file" ;;
          *) printf '%s %s\n' "$flag" "$(hxml_quote_arg "$src_dir/$val")" >>"$dest_file" ;;
        esac
        continue
        ;;
      *)
        # Handle included `.hxml` files (including optional trailing `# comment`).
        local include_token="$line"
        case "$include_token" in
          *[[:space:]]\#*)
            include_token="$(trim_ws "${include_token%%[[:space:]]\#*}")"
            ;;
        esac
        case "$include_token" in
          -*)
            printf '%s\n' "$line" >>"$dest_file"
            ;;
          *.hxml)
            case "$include_token" in
              /*) expand_hxml_for_full_scratch "$include_token" "$dest_file" "$utest_hxml" $((depth + 1)) ;;
              *) expand_hxml_for_full_scratch "$src_dir/$include_token" "$dest_file" "$utest_hxml" $((depth + 1)) ;;
            esac
            ;;
          *)
            printf '%s\n' "$line" >>"$dest_file"
            ;;
        esac
        ;;
    esac
  done <"$src_file"
}

export HXHX_REPO_ROOT="$EFFECTIVE_HXHX_REPO_ROOT"
export HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES="$EFFECTIVE_HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$OUT_DIR/cache}"
if [ -n "$EFFECTIVE_HAXE_STD_PATH" ]; then
  export HAXE_STD_PATH="$EFFECTIVE_HAXE_STD_PATH"
fi

run_probe_case() {
  local case_name="$1"
  local case_dir="$2"
  local js_out="$3"
  local stage3_out="$4"
  shift 4

  local compile_log="$case_dir/logs/compile.log"
  local check_log="$case_dir/logs/check.log"
  local run_log="$case_dir/logs/run.log"
  local compile_exit=0
  local check_exit=""
  local run_exit=""

  mkdir -p "$case_dir/logs" "$stage3_out"

  set +e
  (
    cd "$UNIT_DIR"
    "${COMPILER_CMD[@]}" "$@" --hxhx-out "$stage3_out"
  ) >"$compile_log" 2>&1
  compile_exit="$?"
  set -e

  local classify_args=(
    --case "$case_name"
    --compile-exit "$compile_exit"
    --compile-log "$compile_log"
    --js-file "$js_out"
    --jsonl-out "$RESULTS_JSONL"
  )

  if [ "$compile_exit" = "0" ] && [ -f "$js_out" ]; then
    set +e
    "$NODE_BIN" --check "$js_out" >"$check_log" 2>&1
    check_exit="$?"
    set -e
    classify_args+=(--check-exit "$check_exit" --check-log "$check_log")

    if [ "$check_exit" = "0" ]; then
      set +e
      (
        cd "$case_dir"
        "$NODE_BIN" "$js_out"
      ) >"$run_log" 2>&1
      run_exit="$?"
      set -e
      classify_args+=(--run-exit "$run_exit" --run-log "$run_log")
    fi
  fi

  "$NODE_BIN" "$CLASSIFIER" "${classify_args[@]}" >/dev/null
}

if [ "$MODE_FULL" = "1" ]; then
  full_dir="$OUT_DIR/full"
  full_js="$full_dir/unit.js"
  full_hxml="$full_dir/compile-js-scratch.hxml"
  rm -rf "$full_dir"
  mkdir -p "$full_dir"
  : >"$full_hxml"
  expand_hxml_for_full_scratch "$UNIT_DIR/compile-js.hxml" "$full_hxml" "$UTEST_HXML" 0

  run_probe_case "full:compile-js.hxml" "$full_dir" "$full_js" "$full_dir/stage3_out" "$full_hxml" -js "$full_js"
else
  # Reuse one fixed `-cp "$OUT_DIR/harness"` directory across every case so
  # `Stage3ProjectMacroPlugins.classPathsFor` and `ProjectMacroPluginCache` produce
  # an identical classpath key across cases (reusing compiled `utest`/`unit` macro
  # plugins instead of rebuilding them per case), while copying each generated
  # `ProbeUnitCaseMain.hx` into `$case_dir/src` for per-case debugging provenance.
  HARNESS_SRC="$OUT_DIR/harness"
  rm -rf "$HARNESS_SRC"
  mkdir -p "$HARNESS_SRC"

  for case_type in "${CASES[@]}"; do
    safe_slug="$(printf '%s' "$case_type" | LC_ALL=C tr '.' '_')"
    case_dir="$OUT_DIR/cases/$safe_slug"
    case_src="$case_dir/src"
    case_js="$case_dir/${safe_slug}.js"

    rm -rf "$case_dir"
    mkdir -p "$case_src"

    cat >"$HARNESS_SRC/ProbeUnitCaseMain.hx" <<EOF
class ProbeUnitCaseMain {
	public static function main() {
		var runner = new utest.Runner();
		runner.addCase(new ${case_type}());
		utest.ui.Report.create(runner);
		runner.run();
	}
}
EOF
    cp "$HARNESS_SRC/ProbeUnitCaseMain.hx" "$case_src/ProbeUnitCaseMain.hx"

    # `-D showheader` instructs utest.ui.Report to always print the summary header.
    case_compile_args=(
      -cp "$HARNESS_SRC"
      -cp "$UNIT_DIR/src"
      "$UTEST_HXML"
      --debug
      -D showheader
    )
    if [ "${#UPSTREAM_RESOURCE_ARGS[@]}" -gt 0 ]; then
      case_compile_args+=("${UPSTREAM_RESOURCE_ARGS[@]}")
    fi
    case_compile_args+=(
      -main ProbeUnitCaseMain
      -js "$case_js"
    )

    run_probe_case "$case_type" "$case_dir" "$case_js" "$case_dir/stage3_out" "${case_compile_args[@]}"
  done
fi

summarize_args=(--summarize "$RESULTS_JSONL")
if [ -n "$JSON_OUT" ]; then
  summarize_args+=(--json-out "$JSON_OUT")
fi
if [ "$FAIL_ON_ERROR" = "1" ]; then
  summarize_args+=(--fail-on-error)
fi

"$NODE_BIN" "$CLASSIFIER" "${summarize_args[@]}"

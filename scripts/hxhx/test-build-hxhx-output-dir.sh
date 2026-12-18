#!/usr/bin/env bash
set -euo pipefail

# Prove that a source build can target an isolated directory and refuses to use
# tracked source as disposable output. The fast profile relies on this boundary.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TEST_TMP="$(mktemp -d)"
FAKE_HAXE="$TEST_TMP/fake-haxe.sh"
TRACE_FILE="$TEST_TMP/fake-haxe.trace"
CUSTOM_OUT="$TEST_TMP/current-source-fast"
OUTPUT_FILE="$TEST_TMP/build.output"
mkdir -p "$CUSTOM_OUT"
CUSTOM_OUT="$(cd "$CUSTOM_OUT" && pwd -P)"

cleanup() {
  rm -rf "$TEST_TMP"
}
trap cleanup EXIT

cat >"$FAKE_HAXE" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' "$*" >>"${FAKE_HAXE_TRACE:?missing FAKE_HAXE_TRACE}"
if [ "${FAKE_HAXE_EXIT:-0}" != 0 ]; then
  exit "$FAKE_HAXE_EXIT"
fi
output_dir=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-D" ] && [ "$#" -ge 2 ]; then
    case "$2" in
      ocaml_output=*) output_dir="${2#ocaml_output=}" ;;
    esac
    shift 2
    continue
  fi
  shift
done
[ -n "$output_dir" ] || {
  echo "fake haxe did not receive an ocaml_output override" >&2
  exit 2
}
mkdir -p "$output_dir"
exe_name="$(basename "$output_dir" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]/_/g')"
case "$exe_name" in
  [0-9]*) exe_name="_$exe_name" ;;
esac
cat >"$output_dir/dune-project" <<'DUNE'
(lang dune 3.0)
DUNE
cat >"$output_dir/dune" <<DUNE
(executable
 (name $exe_name)
 (modes (byte exe)))
DUNE
printf 'let () = ()\n' >"$output_dir/$exe_name.ml"
if [ -n "${FAKE_HAXE_EXTRA_ML:-}" ]; then
  printf '%s\n' "$FAKE_HAXE_EXTRA_ML" >"$output_dir/Extra.ml"
fi
EOF
chmod +x "$FAKE_HAXE"

HXHX_FORCE_STAGE0=1 \
HAXE_BIN="$FAKE_HAXE" \
FAKE_HAXE_TRACE="$TRACE_FILE" \
HXHX_STAGE0_OUTPUT_DIR="$CUSTOM_OUT" \
HXHX_STAGE0_HEARTBEAT=0 \
HXHX_STAGE0_FAILFAST_SECS=0 \
HXHX_BOOTSTRAP_HEARTBEAT=0 \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$OUTPUT_FILE" 2>&1

grep -Fq -- "-D ocaml_output=$CUSTOM_OUT" "$TRACE_FILE" || {
  echo "custom output build did not forward its Reflaxe output directory" >&2
  cat "$TRACE_FILE" >&2
  exit 1
}
expected="$CUSTOM_OUT/_build/default/current_source_fast.bc"
[ "$(tail -n 1 "$OUTPUT_FILE")" = "$expected" ] || {
  echo "custom output build returned the wrong artifact path" >&2
  cat "$OUTPUT_FILE" >&2
  exit 1
}
[ -f "$expected" ]

# An emission error must preserve its status and must not regenerate in another mode.
: >"$TRACE_FILE"
set +e
HXHX_FORCE_STAGE0=1 HAXE_BIN="$FAKE_HAXE" FAKE_HAXE_TRACE="$TRACE_FILE" FAKE_HAXE_EXIT=42 \
HXHX_STAGE0_OUTPUT_DIR="$CUSTOM_OUT" HXHX_STAGE0_OCAML_BUILD=native \
HXHX_STAGE0_HEARTBEAT=0 HXHX_STAGE0_FAILFAST_SECS=0 \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$TEST_TMP/emission-error.output" 2>&1
emission_code="$?"
set -e
[ "$emission_code" -eq 42 ] && [ "$(wc -l <"$TRACE_FILE" | tr -d ' ')" = 1 ] || {
  cat "$TEST_TMP/emission-error.output" >&2
  echo "Emission failure must stop after one invocation and retain its exit status" >&2
  exit 1
}

# Only the native target fails. The bytecode target must reuse that emission.
REAL_DUNE="$(command -v dune)"
export REAL_DUNE
mkdir -p "$TEST_TMP/bin"
cat >"$TEST_TMP/bin/dune" <<'DUNE_WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
for arg in "$@"; do
  case "$arg" in *.exe) exit 19 ;; esac
done
exec "$REAL_DUNE" "$@"
DUNE_WRAPPER
chmod +x "$TEST_TMP/bin/dune"
: >"$TRACE_FILE"
PATH="$TEST_TMP/bin:$PATH" HXHX_FORCE_STAGE0=1 HAXE_BIN="$FAKE_HAXE" \
FAKE_HAXE_TRACE="$TRACE_FILE" HXHX_STAGE0_OUTPUT_DIR="$CUSTOM_OUT" HXHX_STAGE0_OCAML_BUILD=native \
HXHX_STAGE0_HEARTBEAT=0 HXHX_STAGE0_FAILFAST_SECS=0 HXHX_BOOTSTRAP_HEARTBEAT=0 \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$TEST_TMP/native-fallback.output" 2>&1
[ "$(wc -l <"$TRACE_FILE" | tr -d ' ')" = 1 ] && [ -f "$expected" ] || {
  cat "$TEST_TMP/native-fallback.output" >&2
  echo "Native compilation fallback must reuse one successful emission" >&2
  exit 1
}
[ "$(tail -n 1 "$TEST_TMP/native-fallback.output")" = "$expected" ]
grep -Fq 'native compilation failed; retrying bytecode from emitted source' "$TEST_TMP/native-fallback.output"

set +e
HXHX_FORCE_STAGE0=1 \
HAXE_BIN="$FAKE_HAXE" \
FAKE_HAXE_TRACE="$TRACE_FILE" \
HXHX_STAGE0_OUTPUT_DIR="$ROOT/packages/hxhx/src" \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$TEST_TMP/unsafe.output" 2>&1
unsafe_code="$?"
set -e
[ "$unsafe_code" -eq 2 ] || {
  echo "tracked source was not rejected as a Stage0 output directory" >&2
  cat "$TEST_TMP/unsafe.output" >&2
  exit 1
}
grep -Fq 'Unsafe HXHX_STAGE0_OUTPUT_DIR contains tracked files' "$TEST_TMP/unsafe.output"

# Stage0 incremental rebuild preserves _build/ and unchanged file mtime, prunes
# deleted modules, and honors HXHX_FORCE_CLEAN_BUILD=1 and toolchain changes.
mtime_of() {
  node -e 'process.stdout.write(String(Math.floor(require("fs").statSync(process.argv[1]).mtimeMs)))' "$1"
}
INC_OUT="$TEST_TMP/inc-stage0"
mkdir -p "$INC_OUT"
INC_OUT="$(cd "$INC_OUT" && pwd -P)"
HXHX_FORCE_STAGE0=1 HAXE_BIN="$FAKE_HAXE" FAKE_HAXE_TRACE="$TRACE_FILE" FAKE_HAXE_EXTRA_ML='let x = 1' \
HXHX_STAGE0_OUTPUT_DIR="$INC_OUT" HXHX_STAGE0_HEARTBEAT=0 HXHX_STAGE0_FAILFAST_SECS=0 HXHX_BOOTSTRAP_HEARTBEAT=0 \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >/dev/null 2>&1
[ -f "$INC_OUT/Extra.ml" ]
touch -t 202401010101 "$INC_OUT/inc_stage0.ml"
before_mtime="$(mtime_of "$INC_OUT/inc_stage0.ml")"
printf 'keep\n' >"$INC_OUT/_build/s5-sentinel"
HXHX_FORCE_STAGE0=1 HAXE_BIN="$FAKE_HAXE" FAKE_HAXE_TRACE="$TRACE_FILE" \
HXHX_STAGE0_OUTPUT_DIR="$INC_OUT" HXHX_STAGE0_HEARTBEAT=0 HXHX_STAGE0_FAILFAST_SECS=0 HXHX_BOOTSTRAP_HEARTBEAT=0 \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >/dev/null 2>&1
[ -f "$INC_OUT/_build/s5-sentinel" ] || { echo "Stage0 incremental rebuild wiped _build/" >&2; exit 1; }
[ "$(mtime_of "$INC_OUT/inc_stage0.ml")" = "$before_mtime" ] || { echo "Stage0 incremental rebuild clobbered unchanged mtime" >&2; exit 1; }
[ ! -e "$INC_OUT/Extra.ml" ] || { echo "Stage0 incremental rebuild left deleted Extra.ml behind" >&2; exit 1; }

set +e
HXHX_FORCE_STAGE0=1 HAXE_BIN="$FAKE_HAXE" FAKE_HAXE_TRACE="$TRACE_FILE" FAKE_HAXE_EXIT=42 \
HXHX_STAGE0_OUTPUT_DIR="$INC_OUT" HXHX_STAGE0_HEARTBEAT=0 HXHX_STAGE0_FAILFAST_SECS=0 HXHX_BOOTSTRAP_HEARTBEAT=0 \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >/dev/null 2>&1
inc_fail_code="$?"
set -e
[ "$inc_fail_code" -eq 42 ] && [ -f "$INC_OUT/_build/s5-sentinel" ] && [ -f "$INC_OUT/.hxhx-build-toolchain" ] || {
  echo "Stage0 emit failure did not restore _build/ and .hxhx-build-toolchain" >&2; exit 1
}
! find "$(dirname "$INC_OUT")" -maxdepth 1 -name 'out_tmp_stage0_prev.*' | grep -q . || {
  echo "Stage0 emit failure leaked out_tmp_stage0_prev.* directory" >&2; exit 1
}

HXHX_FORCE_CLEAN_BUILD=1 HXHX_FORCE_STAGE0=1 HAXE_BIN="$FAKE_HAXE" FAKE_HAXE_TRACE="$TRACE_FILE" \
HXHX_STAGE0_OUTPUT_DIR="$INC_OUT" HXHX_STAGE0_HEARTBEAT=0 HXHX_STAGE0_FAILFAST_SECS=0 HXHX_BOOTSTRAP_HEARTBEAT=0 \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >/dev/null 2>&1
[ ! -e "$INC_OUT/_build/s5-sentinel" ] || { echo "HXHX_FORCE_CLEAN_BUILD=1 failed to wipe Stage0 _build/" >&2; exit 1; }

# Bootstrap incremental rebuild with explicit HXHX_BOOTSTRAP_BUILD_DIR preserves
# _build/ and unchanged/hydrated mtimes, prunes deleted files, drops stale binaries
# on mode switches, and wipes _build/ on toolchain mismatch or HXHX_FORCE_CLEAN_BUILD=1.
FAKE_BOOT="$TEST_TMP/fake-bootstrap"
BOOT_WORK="$TEST_TMP/boot-work"
STUB_BIN="$TEST_TMP/stub-boot-bin"
mkdir -p "$FAKE_BOOT" "$STUB_BIN"
printf '(lang dune 3.0)\n' >"$FAKE_BOOT/dune-project"
printf '(executable (name out))\n' >"$FAKE_BOOT/dune"
printf 'let keep = 1\n' >"$FAKE_BOOT/Keep.ml"
printf 'let ro = 1\n' >"$FAKE_BOOT/Ro.ml"
printf 'let stale = 1\n' >"$FAKE_BOOT/Stale.ml"
printf 'Part.ml.part001\n' >"$FAKE_BOOT/Part.ml.parts"
printf 'let shard = 1\n' >"$FAKE_BOOT/Part.ml.part001"
cat >"$STUB_BIN/ocamlc" <<'EOF'
#!/usr/bin/env bash
echo "${STUB_OCAML_VERSION:-5.4.0}"
EOF
cat >"$STUB_BIN/dune" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--version" ]; then echo "3.21.0"; exit 0; fi
target="${2:?missing target}"
mkdir -p _build/default
printf 'stub\n' >"_build/default/${target#./}"
EOF
chmod +x "$STUB_BIN/ocamlc" "$STUB_BIN/dune"

first_bin="$(PATH="$STUB_BIN:$PATH" HXHX_BOOTSTRAP_SNAPSHOT_DIR="$FAKE_BOOT" HXHX_BOOTSTRAP_BUILD_DIR="$BOOT_WORK" HXHX_BOOTSTRAP_PREFER_NATIVE=1 HXHX_BOOTSTRAP_HEARTBEAT=0 bash "$ROOT/scripts/hxhx/build-hxhx.sh" | tail -n 1)"
[ "$first_bin" = "$BOOT_WORK/_build/default/out.exe" ]
touch -t 202401010101 "$BOOT_WORK/Keep.ml" "$BOOT_WORK/Part.ml"
keep_mtime="$(mtime_of "$BOOT_WORK/Keep.ml")"
part_mtime="$(mtime_of "$BOOT_WORK/Part.ml")"
printf 'keep\n' >"$BOOT_WORK/_build/boot-sentinel"
chmod 444 "$BOOT_WORK/Ro.ml"
printf 'let ro = 2\n' >"$FAKE_BOOT/Ro.ml"
rm -f "$FAKE_BOOT/Stale.ml"

second_bin="$(PATH="$STUB_BIN:$PATH" HXHX_BOOTSTRAP_SNAPSHOT_DIR="$FAKE_BOOT/" HXHX_BOOTSTRAP_BUILD_DIR="$BOOT_WORK/" HXHX_BOOTSTRAP_PREFER_NATIVE=0 HXHX_BOOTSTRAP_HEARTBEAT=0 bash "$ROOT/scripts/hxhx/build-hxhx.sh" | tail -n 1)"
[ "$second_bin" = "$BOOT_WORK/_build/default/out.bc" ] || { echo "Mode switch returned stale binary: $second_bin" >&2; exit 1; }
[ -f "$BOOT_WORK/_build/boot-sentinel" ] || { echo "Bootstrap incremental rebuild wiped _build/" >&2; exit 1; }
[ "$(mtime_of "$BOOT_WORK/Keep.ml")" = "$keep_mtime" ] || { echo "Bootstrap incremental rebuild clobbered unchanged Keep.ml mtime" >&2; exit 1; }
[ "$(mtime_of "$BOOT_WORK/Part.ml")" = "$part_mtime" ] || { echo "Bootstrap incremental rebuild clobbered unchanged hydrated Part.ml mtime" >&2; exit 1; }
grep -Fq 'let ro = 2' "$BOOT_WORK/Ro.ml" || { echo "Bootstrap incremental rebuild failed to replace read-only Ro.ml" >&2; exit 1; }
[ ! -e "$BOOT_WORK/Stale.ml" ] || { echo "Bootstrap incremental rebuild left deleted Stale.ml behind" >&2; exit 1; }
[ ! -e "$BOOT_WORK/_build/default/out.exe" ] || { echo "Bytecode rebuild left stale out.exe behind" >&2; exit 1; }

PATH="$STUB_BIN:$PATH" STUB_OCAML_VERSION=5.5.0 HXHX_BOOTSTRAP_SNAPSHOT_DIR="$FAKE_BOOT" HXHX_BOOTSTRAP_BUILD_DIR="$BOOT_WORK" HXHX_BOOTSTRAP_HEARTBEAT=0 bash "$ROOT/scripts/hxhx/build-hxhx.sh" >/dev/null
[ ! -e "$BOOT_WORK/_build/boot-sentinel" ] || { echo "Toolchain version change failed to wipe _build/" >&2; exit 1; }

set +e
HXHX_FORCE_CLEAN_BUILD=2 bash "$ROOT/scripts/hxhx/build-hxhx.sh" >/dev/null 2>&1
invalid_clean_code="$?"
set -e
[ "$invalid_clean_code" -eq 2 ] || { echo "Invalid HXHX_FORCE_CLEAN_BUILD must exit 2 (got $invalid_clean_code)" >&2; exit 1; }

echo "BUILD_HXHX_OUTPUT_DIR_SMOKE:PASS"

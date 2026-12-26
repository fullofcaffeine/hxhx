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
if [ -n "${STUB_DUNE_TRACE:-}" ]; then
  printf '%s\n' "$*" >>"$STUB_DUNE_TRACE"
fi
target="${!#}"
mkdir -p _build/default
rm -f "_build/default/${target#./}"
printf 'stub\n' >"_build/default/${target#./}"
EOF
chmod +x "$STUB_BIN/ocamlc" "$STUB_BIN/dune"

DUNE_TRACE="$TEST_TMP/stub-dune.trace"
: >"$DUNE_TRACE"
first_bin="$(PATH="$STUB_BIN:$PATH" STUB_DUNE_TRACE="$DUNE_TRACE" HXHX_DUNE_JOBS=2 DUNE_JOBS=9 HXHX_BOOTSTRAP_SNAPSHOT_DIR="$FAKE_BOOT" HXHX_BOOTSTRAP_BUILD_DIR="$BOOT_WORK" HXHX_BOOTSTRAP_PREFER_NATIVE=1 HXHX_BOOTSTRAP_HEARTBEAT=0 HXHX_BOOTSTRAP_BUILD_TIMEOUT_SECS=0 bash "$ROOT/scripts/hxhx/build-hxhx.sh" | tail -n 1)"
[ "$first_bin" = "$BOOT_WORK/_build/default/out.exe" ]
grep -Fxq 'build -j 2 ./out.exe' "$DUNE_TRACE" || {
  echo "HXHX_DUNE_JOBS=2 did not take precedence over DUNE_JOBS=9 and pass -j 2 to bootstrap dune build" >&2
  cat "$DUNE_TRACE" >&2
  exit 1
}
touch -t 202401010101 "$BOOT_WORK/Keep.ml" "$BOOT_WORK/Part.ml"
keep_mtime="$(mtime_of "$BOOT_WORK/Keep.ml")"
part_mtime="$(mtime_of "$BOOT_WORK/Part.ml")"
printf 'keep\n' >"$BOOT_WORK/_build/boot-sentinel"
chmod 444 "$BOOT_WORK/Ro.ml"
printf 'let ro = 2\n' >"$FAKE_BOOT/Ro.ml"
rm -f "$FAKE_BOOT/Stale.ml"

: >"$DUNE_TRACE"
second_bin="$(PATH="$STUB_BIN:$PATH" STUB_DUNE_TRACE="$DUNE_TRACE" HXHX_DUNE_JOBS=auto DUNE_JOBS=3 HXHX_BOOTSTRAP_SNAPSHOT_DIR="$FAKE_BOOT/" HXHX_BOOTSTRAP_BUILD_DIR="$BOOT_WORK/" HXHX_BOOTSTRAP_PREFER_NATIVE=0 HXHX_BOOTSTRAP_HEARTBEAT=0 HXHX_BOOTSTRAP_BUILD_TIMEOUT_SECS=0 bash "$ROOT/scripts/hxhx/build-hxhx.sh" | tail -n 1)"
[ "$second_bin" = "$BOOT_WORK/_build/default/out.bc" ] || { echo "Mode switch returned stale binary: $second_bin" >&2; exit 1; }
grep -Fxq 'build -j 3 ./out.bc' "$DUNE_TRACE" || {
  echo "Inherited DUNE_JOBS=3 did not pass -j 3 to bootstrap dune build" >&2
  cat "$DUNE_TRACE" >&2
  exit 1
}
[ -f "$BOOT_WORK/_build/boot-sentinel" ] || { echo "Bootstrap incremental rebuild wiped _build/" >&2; exit 1; }
[ "$(mtime_of "$BOOT_WORK/Keep.ml")" = "$keep_mtime" ] || { echo "Bootstrap incremental rebuild clobbered unchanged Keep.ml mtime" >&2; exit 1; }
[ "$(mtime_of "$BOOT_WORK/Part.ml")" = "$part_mtime" ] || { echo "Bootstrap incremental rebuild clobbered unchanged hydrated Part.ml mtime" >&2; exit 1; }
grep -Fq 'let ro = 2' "$BOOT_WORK/Ro.ml" || { echo "Bootstrap incremental rebuild failed to replace read-only Ro.ml" >&2; exit 1; }
[ ! -e "$BOOT_WORK/Stale.ml" ] || { echo "Bootstrap incremental rebuild left deleted Stale.ml behind" >&2; exit 1; }
[ ! -e "$BOOT_WORK/_build/default/out.exe" ] || { echo "Bytecode rebuild left stale out.exe behind" >&2; exit 1; }

: >"$DUNE_TRACE"
PATH="$STUB_BIN:$PATH" STUB_DUNE_TRACE="$DUNE_TRACE" HXHX_DUNE_JOBS=auto DUNE_JOBS= STUB_OCAML_VERSION=5.5.0 HXHX_BOOTSTRAP_SNAPSHOT_DIR="$FAKE_BOOT" HXHX_BOOTSTRAP_BUILD_DIR="$BOOT_WORK" HXHX_BOOTSTRAP_HEARTBEAT=0 HXHX_BOOTSTRAP_BUILD_TIMEOUT_SECS=0 bash "$ROOT/scripts/hxhx/build-hxhx.sh" >/dev/null
[ ! -e "$BOOT_WORK/_build/boot-sentinel" ] || { echo "Toolchain version change failed to wipe _build/" >&2; exit 1; }
grep -Fxq 'build ./out.bc' "$DUNE_TRACE" || {
  echo "HXHX_DUNE_JOBS=auto with empty DUNE_JOBS unexpectedly passed -j" >&2
  cat "$DUNE_TRACE" >&2
  exit 1
}

# Stage0 target compilation must also honor HXHX_DUNE_JOBS via dune -j.
STAGE0_JOBS_OUT="$TEST_TMP/stage0-jobs"
mkdir -p "$STAGE0_JOBS_OUT"
STAGE0_JOBS_OUT="$(cd "$STAGE0_JOBS_OUT" && pwd -P)"
: >"$DUNE_TRACE"
PATH="$STUB_BIN:$PATH" STUB_DUNE_TRACE="$DUNE_TRACE" HXHX_DUNE_JOBS=4 DUNE_JOBS=9 \
HXHX_FORCE_STAGE0=1 HAXE_BIN="$FAKE_HAXE" FAKE_HAXE_TRACE="$TRACE_FILE" \
HXHX_STAGE0_OUTPUT_DIR="$STAGE0_JOBS_OUT" HXHX_STAGE0_OCAML_BUILD=byte HXHX_STAGE0_PREFER_NATIVE=0 \
HXHX_STAGE0_HEARTBEAT=0 HXHX_STAGE0_FAILFAST_SECS=0 HXHX_BOOTSTRAP_HEARTBEAT=0 HXHX_BOOTSTRAP_BUILD_TIMEOUT_SECS=0 \
bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$TEST_TMP/stage0-dune-jobs.output" 2>&1 || {
  cat "$TEST_TMP/stage0-dune-jobs.output" >&2
  exit 1
}
grep -Fxq 'build -j 4 ./stage0_jobs.bc' "$DUNE_TRACE" || {
  echo "Stage0 dune build did not forward -j 4 from HXHX_DUNE_JOBS=4" >&2
  cat "$DUNE_TRACE" >&2
  exit 1
}

# Macro host bootstrap dune build must also forward -j from HXHX_DUNE_JOBS / DUNE_JOBS.
FAKE_MACRO_REPO="$TEST_TMP/fake-macro-repo"
mkdir -p "$FAKE_MACRO_REPO/scripts/hxhx" "$FAKE_MACRO_REPO/packages/hxhx-macro-host/bootstrap_out"
cp "$ROOT/scripts/hxhx/build-hxhx-macro-host.sh" "$FAKE_MACRO_REPO/scripts/hxhx/build-hxhx-macro-host.sh"
cp "$ROOT/scripts/hxhx/with-heavy-run-lease.js" "$FAKE_MACRO_REPO/scripts/hxhx/with-heavy-run-lease.js"
cp "$ROOT/scripts/hxhx/local-heavy-run-lease.js" "$FAKE_MACRO_REPO/scripts/hxhx/local-heavy-run-lease.js"
: >"$DUNE_TRACE"
macro_bin="$(PATH="$STUB_BIN:$PATH" STUB_DUNE_TRACE="$DUNE_TRACE" HXHX_HEAVY_RUN_LEASE_FILE="$TEST_TMP/macro-lease.json" HXHX_MACRO_HOST_BUILD_DEPTH=0 HXHX_MACRO_HOST_ENTRYPOINTS= HXHX_MACRO_HOST_EXTRA_CP= HXHX_MACRO_HOST_LEASE_PID= HXHX_DUNE_JOBS=2 DUNE_JOBS=9 HXHX_MACRO_HOST_FORCE_STAGE0=0 bash "$FAKE_MACRO_REPO/scripts/hxhx/build-hxhx-macro-host.sh" | tail -n 1)"
[ "$macro_bin" = "$FAKE_MACRO_REPO/packages/hxhx-macro-host/bootstrap_out/_build/default/out.exe" ]
grep -Fxq 'build --display=quiet -j 2 ./out.exe' "$DUNE_TRACE" || {
  echo "build-hxhx-macro-host.sh did not forward -j 2 from HXHX_DUNE_JOBS=2" >&2
  cat "$DUNE_TRACE" >&2
  exit 1
}
: >"$DUNE_TRACE"
PATH="$STUB_BIN:$PATH" STUB_DUNE_TRACE="$DUNE_TRACE" HXHX_HEAVY_RUN_LEASE_FILE="$TEST_TMP/macro-lease.json" HXHX_MACRO_HOST_BUILD_DEPTH=0 HXHX_MACRO_HOST_ENTRYPOINTS= HXHX_MACRO_HOST_EXTRA_CP= HXHX_MACRO_HOST_LEASE_PID= HXHX_DUNE_JOBS=auto DUNE_JOBS=3 HXHX_MACRO_HOST_FORCE_STAGE0=0 bash "$FAKE_MACRO_REPO/scripts/hxhx/build-hxhx-macro-host.sh" >/dev/null
grep -Fxq 'build --display=quiet -j 3 ./out.exe' "$DUNE_TRACE" || {
  echo "build-hxhx-macro-host.sh did not forward -j 3 from inherited DUNE_JOBS=3" >&2
  cat "$DUNE_TRACE" >&2
  exit 1
}
: >"$DUNE_TRACE"
PATH="$STUB_BIN:$PATH" STUB_DUNE_TRACE="$DUNE_TRACE" HXHX_HEAVY_RUN_LEASE_FILE="$TEST_TMP/macro-lease.json" HXHX_MACRO_HOST_BUILD_DEPTH=0 HXHX_MACRO_HOST_ENTRYPOINTS= HXHX_MACRO_HOST_EXTRA_CP= HXHX_MACRO_HOST_LEASE_PID= HXHX_DUNE_JOBS=auto DUNE_JOBS= HXHX_MACRO_HOST_FORCE_STAGE0=0 bash "$FAKE_MACRO_REPO/scripts/hxhx/build-hxhx-macro-host.sh" >/dev/null
grep -Fxq 'build --display=quiet ./out.exe' "$DUNE_TRACE" || {
  echo "build-hxhx-macro-host.sh unexpectedly passed -j for auto/empty DUNE_JOBS" >&2
  cat "$DUNE_TRACE" >&2
  exit 1
}

set +e
PATH=/usr/bin:/bin HXHX_DUNE_JOBS=auto DUNE_JOBS=invalid bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$TEST_TMP/invalid-dune-jobs.err" 2>&1
invalid_dune_jobs_code="$?"
PATH=/usr/bin:/bin HXHX_DUNE_JOBS=auto DUNE_JOBS=0 bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$TEST_TMP/zero-dune-jobs.err" 2>&1
zero_dune_jobs_code="$?"
PATH=/usr/bin:/bin HXHX_DUNE_JOBS=00 bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$TEST_TMP/zerozero-hxhx-jobs.err" 2>&1
zerozero_hxhx_jobs_code="$?"
PATH=/usr/bin:/bin HXHX_DUNE_JOBS=02 bash "$ROOT/scripts/hxhx/build-hxhx.sh" >"$TEST_TMP/leadzero-hxhx-jobs.err" 2>&1
leadzero_hxhx_jobs_code="$?"
PATH=/usr/bin:/bin HXHX_MACRO_HOST_BUILD_DEPTH=0 HXHX_MACRO_HOST_LEASE_PID= HXHX_DUNE_JOBS=auto DUNE_JOBS=invalid bash "$FAKE_MACRO_REPO/scripts/hxhx/build-hxhx-macro-host.sh" >"$TEST_TMP/invalid-macro-dune-jobs.err" 2>&1
invalid_macro_dune_jobs_code="$?"
HXHX_FORCE_CLEAN_BUILD=2 bash "$ROOT/scripts/hxhx/build-hxhx.sh" >/dev/null 2>&1
invalid_clean_code="$?"
set -e
[ "$invalid_dune_jobs_code" -eq 2 ] && grep -Fq 'Invalid DUNE_JOBS: invalid' "$TEST_TMP/invalid-dune-jobs.err" || { echo "Invalid inherited DUNE_JOBS in build-hxhx.sh must fail closed with exit 2 even without dune on PATH (got $invalid_dune_jobs_code)" >&2; cat "$TEST_TMP/invalid-dune-jobs.err" >&2; exit 1; }
[ "$zero_dune_jobs_code" -eq 2 ] && grep -Fq 'Invalid DUNE_JOBS: 0' "$TEST_TMP/zero-dune-jobs.err" || { echo "Zero inherited DUNE_JOBS in build-hxhx.sh must exit 2 (got $zero_dune_jobs_code)" >&2; cat "$TEST_TMP/zero-dune-jobs.err" >&2; exit 1; }
[ "$zerozero_hxhx_jobs_code" -eq 2 ] && grep -Fq 'Invalid HXHX_DUNE_JOBS: 00' "$TEST_TMP/zerozero-hxhx-jobs.err" || { echo "Zero-padded HXHX_DUNE_JOBS=00 in build-hxhx.sh must exit 2 (got $zerozero_hxhx_jobs_code)" >&2; cat "$TEST_TMP/zerozero-hxhx-jobs.err" >&2; exit 1; }
[ "$leadzero_hxhx_jobs_code" -eq 2 ] && grep -Fq 'Invalid HXHX_DUNE_JOBS: 02' "$TEST_TMP/leadzero-hxhx-jobs.err" || { echo "Leading-zero HXHX_DUNE_JOBS=02 in build-hxhx.sh must exit 2 (got $leadzero_hxhx_jobs_code)" >&2; cat "$TEST_TMP/leadzero-hxhx-jobs.err" >&2; exit 1; }
[ "$invalid_macro_dune_jobs_code" -eq 2 ] && grep -Fq 'Invalid DUNE_JOBS: invalid' "$TEST_TMP/invalid-macro-dune-jobs.err" || { echo "Invalid inherited DUNE_JOBS in build-hxhx-macro-host.sh must exit 2 (got $invalid_macro_dune_jobs_code)" >&2; cat "$TEST_TMP/invalid-macro-dune-jobs.err" >&2; exit 1; }
[ "$invalid_clean_code" -eq 2 ] || { echo "Invalid HXHX_FORCE_CLEAN_BUILD must exit 2 (got $invalid_clean_code)" >&2; exit 1; }

echo "BUILD_HXHX_OUTPUT_DIR_SMOKE:PASS"

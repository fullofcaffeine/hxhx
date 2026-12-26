#!/usr/bin/env bash
set -euo pipefail

# Self-contained TDD fixture test for the F2-0 upstream JS unit-suite probe runner
# and 5-bucket classifier. Uses only tiny repo-owned synthetic fixtures in a temp
# directory (zero upstream Haxe files copied).

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CLASSIFIER="$ROOT/scripts/hxhx/classify-upstream-unit-js.js"
RUNNER="$ROOT/scripts/hxhx/probe-upstream-unit-js.sh"

TMP_DIR="$(mktemp -d)"
MOCK_UPSTREAM="$TMP_DIR/mock-upstream"

cleanup() {
  if [ -d "$MOCK_UPSTREAM" ]; then
    chmod -R u+w "$MOCK_UPSTREAM" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local label="$3"
  if [ "$expected" != "$actual" ]; then
    fail "$label: expected '$expected', got '$actual'"
  fi
}

[ -f "$CLASSIFIER" ] || fail "missing classifier script: $CLASSIFIER"
[ -x "$RUNNER" ] || fail "missing or non-executable runner script: $RUNNER"

# ---------------------------------------------------------------------------
# 1. Classifier unit tests (all 5 buckets + sanitization + summary)
# ---------------------------------------------------------------------------

node "$CLASSIFIER" --help >/dev/null

LOGS_DIR="$TMP_DIR/classifier-logs"
mkdir -p "$LOGS_DIR"
CLASSIFIER_JSONL="$TMP_DIR/classifier.jsonl"
CLASSIFIER_SUMMARY_JSON="$TMP_DIR/classifier-summary.json"

# Construct synthetic host-like path dynamically so tracked files contain no local paths.
SYNTH_HOME_PREFIX="/""Users""/example-dev"

# Bucket 1: typing_or_macro_error (with host-like path to verify sanitization)
cat >"$LOGS_DIR/type_err.log" <<EOF
${SYNTH_HOME_PREFIX}/repo/src/unit/TestAlpha.hx:12: characters 4-9 : Unknown identifier bogus
EOF
rec_type="$(
  node "$CLASSIFIER" \
    --case unit.TestType \
    --compile-exit 1 \
    --compile-log "$LOGS_DIR/type_err.log" \
    --jsonl-out "$CLASSIFIER_JSONL"
)"

# Bucket 2a: js_emit_unsupported ([js-native:unsupported_expr])
cat >"$LOGS_DIR/emit_err.log" <<'EOF'
hxhx(stage3): emit failed: [js-native:unsupported_expr] kind=EUnsupported detail=demo in unit.TestEmit.run (instance function body)
EOF
rec_emit="$(
  node "$CLASSIFIER" \
    --case unit.TestEmit \
    --compile-exit 2 \
    --compile-log "$LOGS_DIR/emit_err.log" \
    --jsonl-out "$CLASSIFIER_JSONL"
)"

# Bucket 2b: js_emit_unsupported (exact_enum_constructor / JsTargetCore / JavaScript error)
cat >"$LOGS_DIR/emit_enum_err.log" <<'EOF'
hxhx(stage3): emit failed: [js-native:exact_enum_constructor] missing carrier for demo.MyEnum.Ctor
EOF
rec_emit_enum="$(
  node "$CLASSIFIER" \
    --case unit.TestEmitEnum \
    --compile-exit 2 \
    --compile-log "$LOGS_DIR/emit_enum_err.log"
)"

# Bucket 2c: js_emit_unsupported (compile exit 0 but emitted JS missing)
: >"$LOGS_DIR/empty.log"
rec_missing_js="$(
  node "$CLASSIFIER" \
    --case unit.TestMissingJs \
    --compile-exit 0 \
    --compile-log "$LOGS_DIR/empty.log" \
    --js-file "$LOGS_DIR/does-not-exist.js"
)"

# Bucket 3: js_syntax_error
printf 'function broken( {\n' >"$LOGS_DIR/broken.js"
cat >"$LOGS_DIR/syntax_err.log" <<EOF
${SYNTH_HOME_PREFIX}/out/broken.js:1
function broken( {
                 ^
SyntaxError: Unexpected token '{'
EOF
rec_syntax="$(
  node "$CLASSIFIER" \
    --case unit.TestSyntax \
    --compile-exit 0 \
    --compile-log "$LOGS_DIR/empty.log" \
    --js-file "$LOGS_DIR/broken.js" \
    --check-exit 1 \
    --check-log "$LOGS_DIR/syntax_err.log" \
    --jsonl-out "$CLASSIFIER_JSONL"
)"

# Bucket 4a: js_runtime_error (non-zero node exit)
printf 'throw new Error("boom");\n' >"$LOGS_DIR/runtime_fail.js"
cat >"$LOGS_DIR/runtime_err.log" <<'EOF'
Error: boom
    at Object.<anonymous>
EOF
rec_runtime="$(
  node "$CLASSIFIER" \
    --case unit.TestRuntime \
    --compile-exit 0 \
    --compile-log "$LOGS_DIR/empty.log" \
    --js-file "$LOGS_DIR/runtime_fail.js" \
    --check-exit 0 \
    --check-log "$LOGS_DIR/empty.log" \
    --run-exit 1 \
    --run-log "$LOGS_DIR/runtime_err.log" \
    --jsonl-out "$CLASSIFIER_JSONL"
)"

# Bucket 4b: js_runtime_error (exit 0 with utest failure markers)
cat >"$LOGS_DIR/utest_fail.log" <<'EOF'
assertations: 2
successes: 1
errors: 0
failures: 1
results: SOME TESTS FAILURES (success: false)
EOF
rec_utest_fail="$(
  node "$CLASSIFIER" \
    --case unit.TestUtestFail \
    --compile-exit 0 \
    --compile-log "$LOGS_DIR/empty.log" \
    --js-file "$LOGS_DIR/runtime_fail.js" \
    --check-exit 0 \
    --check-log "$LOGS_DIR/empty.log" \
    --run-exit 0 \
    --run-log "$LOGS_DIR/utest_fail.log"
)"

# Bucket 1b: typing_or_macro_error mentioning "JavaScript class" must NOT false-positive as js_emit_unsupported
cat >"$LOGS_DIR/type_js_mention.log" <<'EOF'
src/unit/TestAlpha.hx:1: characters 0-3 : Error: JavaScript class Foo cannot be used here
EOF
rec_type_js_mention="$(
  node "$CLASSIFIER" \
    --case unit.TestTypeJsMention \
    --compile-exit 1 \
    --compile-log "$LOGS_DIR/type_js_mention.log"
)"

# Bucket 3b: omitted --check-exit after compile-exit 0 -> js_syntax_error
printf 'console.log("ok");\n' >"$LOGS_DIR/pass.js"
rec_missing_check="$(
  node "$CLASSIFIER" \
    --case unit.TestMissingCheck \
    --compile-exit 0 \
    --compile-log "$LOGS_DIR/empty.log" \
    --js-file "$LOGS_DIR/pass.js"
)"

# Bucket 4c: omitted --run-exit after check-exit 0 -> js_runtime_error
rec_missing_run="$(
  node "$CLASSIFIER" \
    --case unit.TestMissingRun \
    --compile-exit 0 \
    --compile-log "$LOGS_DIR/empty.log" \
    --js-file "$LOGS_DIR/pass.js" \
    --check-exit 0 \
    --check-log "$LOGS_DIR/empty.log"
)"

# Bucket 5: pass (clean utest output including lowercase `failures: 0` & `errors: 0`)
cat >"$LOGS_DIR/utest_pass.log" <<'EOF'
assertations: 10
successes: 10
errors: 0
failures: 0
warnings: 0
results: ALL TESTS OK (success: true)
EOF
rec_pass="$(
  node "$CLASSIFIER" \
    --case unit.TestPass \
    --compile-exit 0 \
    --compile-log "$LOGS_DIR/empty.log" \
    --js-file "$LOGS_DIR/pass.js" \
    --check-exit 0 \
    --check-log "$LOGS_DIR/empty.log" \
    --run-exit 0 \
    --run-log "$LOGS_DIR/utest_pass.log" \
    --jsonl-out "$CLASSIFIER_JSONL"
)"

summary_stdout="$(
  node "$CLASSIFIER" \
    --summarize "$CLASSIFIER_JSONL" \
    --json-out "$CLASSIFIER_SUMMARY_JSON"
)"

node -e '
  const fs = require("fs");
  const assert = require("assert");
  const classifier = require(process.argv[14]);
  const recType = JSON.parse(process.argv[1]);
  const recEmit = JSON.parse(process.argv[2]);
  const recEmitEnum = JSON.parse(process.argv[3]);
  const recMissingJs = JSON.parse(process.argv[4]);
  const recSyntax = JSON.parse(process.argv[5]);
  const recRuntime = JSON.parse(process.argv[6]);
  const recUtestFail = JSON.parse(process.argv[7]);
  const recPass = JSON.parse(process.argv[8]);
  const summary = JSON.parse(fs.readFileSync(process.argv[9], "utf8"));
  const synthHome = process.argv[10];
  const recTypeJsMention = JSON.parse(process.argv[11]);
  const recMissingCheck = JSON.parse(process.argv[12]);
  const recMissingRun = JSON.parse(process.argv[13]);

  assert.strictEqual(recType.bucket, "typing_or_macro_error");
  assert.strictEqual(recType.detail.includes(synthHome), false, "host home path leaked in detail");
  assert.strictEqual(recType.detail.includes("Unknown identifier bogus"), true);
  assert.strictEqual(recTypeJsMention.bucket, "typing_or_macro_error");

  assert.strictEqual(recEmit.bucket, "js_emit_unsupported");
  assert.strictEqual(recEmit.detail.includes("[js-native:unsupported_expr]"), true);

  assert.strictEqual(recEmitEnum.bucket, "js_emit_unsupported");
  assert.strictEqual(recMissingJs.bucket, "js_emit_unsupported");

  assert.strictEqual(recSyntax.bucket, "js_syntax_error");
  assert.strictEqual(recSyntax.detail.includes("SyntaxError"), true);
  assert.strictEqual(recSyntax.detail.includes(synthHome), false, "host home path leaked in syntax detail");
  assert.strictEqual(recMissingCheck.bucket, "js_syntax_error");

  assert.strictEqual(recRuntime.bucket, "js_runtime_error");
  assert.strictEqual(recUtestFail.bucket, "js_runtime_error");
  assert.strictEqual(recMissingRun.bucket, "js_runtime_error");
  assert.strictEqual(recPass.bucket, "pass");

  // ReDoS regression guard: 40k newlines must scan in linear time.
  const t0 = Date.now();
  assert.strictEqual(classifier.hasRuntimeFailureMarker("\n".repeat(40000)), false);
  const elapsedMs = Date.now() - t0;
  assert.strictEqual(elapsedMs < 500, true, `expected linear regex scan, took ${elapsedMs}ms`);

  assert.strictEqual(summary.total, 5);
  assert.deepStrictEqual(summary.buckets, {
    typing_or_macro_error: 1,
    js_emit_unsupported: 1,
    js_syntax_error: 1,
    js_runtime_error: 1,
    pass: 1,
  });
  assert.strictEqual(summary.cases.length, 5);
' \
  "$rec_type" \
  "$rec_emit" \
  "$rec_emit_enum" \
  "$rec_missing_js" \
  "$rec_syntax" \
  "$rec_runtime" \
  "$rec_utest_fail" \
  "$rec_pass" \
  "$CLASSIFIER_SUMMARY_JSON" \
  "$SYNTH_HOME_PREFIX" \
  "$rec_type_js_mention" \
  "$rec_missing_check" \
  "$rec_missing_run" \
  "$CLASSIFIER"

grep -Fq "typing_or_macro_error" <<<"$summary_stdout" || fail "summary stdout missing typing_or_macro_error"
grep -Fq "js_emit_unsupported" <<<"$summary_stdout" || fail "summary stdout missing js_emit_unsupported"
grep -Fq "js_syntax_error" <<<"$summary_stdout" || fail "summary stdout missing js_syntax_error"
grep -Fq "js_runtime_error" <<<"$summary_stdout" || fail "summary stdout missing js_runtime_error"
grep -Fq "pass" <<<"$summary_stdout" || fail "summary stdout missing pass"

# ---------------------------------------------------------------------------
# 2. Runner CLI, --help, missing upstream error, and --dry-run tests
# ---------------------------------------------------------------------------

help_out="$(bash "$RUNNER" --help)"
grep -Fq -- "--full" <<<"$help_out" || fail "--help missing --full"
grep -Fq -- "--cases" <<<"$help_out" || fail "--help missing --cases"
grep -Fq -- "--all-cases" <<<"$help_out" || fail "--help missing --all-cases"
grep -Fq -- "--interp" <<<"$help_out" || fail "--help missing --interp"

set +e
missing_out="$(bash "$RUNNER" --upstream-dir "$TMP_DIR/nonexistent-upstream" --cases unit.TestPass --no-lease 2>&1)"
missing_code="$?"
set -e
[ "$missing_code" -ne 0 ] || fail "expected non-zero exit for missing upstream dir"
grep -Fqi "upstream" <<<"$missing_out" || fail "expected helpful upstream error message, got: $missing_out"

# ---------------------------------------------------------------------------
# 3. End-to-end runner smoke with repo-owned mock upstream + mock HXHX_BIN
# ---------------------------------------------------------------------------

MOCK_UNIT="$MOCK_UPSTREAM/tests/unit"
MOCK_BIN="$TMP_DIR/mock-bin"
MOCK_UTEST="$TMP_DIR/mock-utest/src"
mkdir -p "$MOCK_UPSTREAM/std" "$MOCK_UNIT/src/unit" "$MOCK_BIN" "$MOCK_UTEST"

printf 'extern class StdTypes {}\n' >"$MOCK_UPSTREAM/std/StdTypes.hx"
printf 'resource one\n' >"$MOCK_UNIT/res1.txt"
printf 'resource two\n' >"$MOCK_UNIT/res2.bin"
printf 'resource three\n' >"$MOCK_UNIT/res3.txt"

cat >"$MOCK_UNIT/compile-each.hxml" <<'EOF'
--debug
-p src
--resource res1.txt@fixture/res!%[]("')1.txt
--resource res2.bin@fixture/res?[]('"2.bin
--resource res3.txt
-lib utest
EOF

cat >"$MOCK_UNIT/compile-js.hxml" <<'EOF'
compile-each.hxml # include shared unit flags
unit.TestMain
-js bin/unit.js
EOF

printf 'package unit;\nclass Test {}\n' >"$MOCK_UNIT/src/unit/Test.hx"
printf 'package unit;\nclass TestMain { public static function main() {} }\n' >"$MOCK_UNIT/src/unit/TestMain.hx"
for cls in TestPass TestRuntimeFail TestSyntaxFail TestEmitFail TestTypeFail TestPhp TestLua; do
  printf 'package unit;\nclass %s extends Test { public function new() {} }\n' "$cls" >"$MOCK_UNIT/src/unit/${cls}.hx"
done

cat >"$MOCK_BIN/haxelib" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [ "\${1:-}" = "--always" ] && [ "\${2:-}" = "path" ] && [ "\${3:-}" = "utest" ]; then
  printf '%s\n' "$MOCK_UTEST"
  printf '%s\n' "-D utest=mock"
  exit 0
fi
echo "unexpected mock haxelib args: \$*" >&2
exit 64
EOF
chmod +x "$MOCK_BIN/haxelib"

cat >"$MOCK_BIN/mock-hxhx" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [ "${HXHX_FORBID_STAGE0:-0}" != "1" ]; then
  echo "mock-hxhx: expected HXHX_FORBID_STAGE0=1 in native mode" >&2
  exit 91
fi
if [ -n "${EXPECTED_HXHX_REPO_ROOT:-}" ] && [ "${HXHX_REPO_ROOT:-}" != "$EXPECTED_HXHX_REPO_ROOT" ]; then
  echo "mock-hxhx: expected HXHX_REPO_ROOT='$EXPECTED_HXHX_REPO_ROOT', got '${HXHX_REPO_ROOT:-}'" >&2
  exit 85
fi
if [ -n "${EXPECTED_HAXE_STD_PATH:-}" ] && [ "${HAXE_STD_PATH:-}" != "$EXPECTED_HAXE_STD_PATH" ]; then
  echo "mock-hxhx: expected HAXE_STD_PATH='$EXPECTED_HAXE_STD_PATH', got '${HAXE_STD_PATH:-}'" >&2
  exit 86
fi
if [ -n "${EXPECTED_RESOLVE_IMPLICIT_PACKAGE_TYPES:-}" ] && [ "${HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES:-}" != "$EXPECTED_RESOLVE_IMPLICIT_PACKAGE_TYPES" ]; then
  echo "mock-hxhx: expected HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES='$EXPECTED_RESOLVE_IMPLICIT_PACKAGE_TYPES', got '${HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES:-}'" >&2
  exit 87
fi

js_out=""
stage3_out=""
main_cls=""
hxml_file=""
res_count=0
saw_special_res=0
saw_utest_hxml=0
harness_cp=""
harness_cp_hits=0
leaked_case_cp=""
prev=""

for arg in "$@"; do
  case "$prev" in
    -js|--js) js_out="$arg"; prev=""; continue ;;
    --hxhx-out) stage3_out="$arg"; prev=""; continue ;;
    -main|--main) main_cls="$arg"; prev=""; continue ;;
    -cp|--class-path|-p)
      case "$arg" in
        */cases/*) leaked_case_cp="$arg" ;;
      esac
      if [ -f "$arg/ProbeUnitCaseMain.hx" ]; then
        harness_cp="$arg"
        harness_cp_hits=$((harness_cp_hits + 1))
      fi
      prev=""
      continue
      ;;
    --resource|-resource)
      res_count=$((res_count + 1))
      if [ "$arg" = 'res1.txt@fixture/res!%[]("'\'')1.txt' ]; then
        saw_special_res=1
      fi
      prev=""
      continue
      ;;
  esac
  case "$arg" in
    -js|--js|--hxhx-out|-main|--main|-cp|--class-path|-p|--resource|-resource)
      prev="$arg"
      ;;
    *.hxml)
      case "$arg" in
        *utest.hxml) saw_utest_hxml=1 ;;
        *) hxml_file="$arg" ;;
      esac
      ;;
  esac
done

# When invoked via --full scratch hxml, parse --resource and utest.hxml lines from the hxml file.
if [ -n "$hxml_file" ] && [ -f "$hxml_file" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      -js\ *|--js\ *)
        echo "mock-hxhx: scratch hxml must not contain -js directive (expected CLI argv): $line" >&2
        exit 92
        ;;
      --resource\ *)
        res_count=$((res_count + 1))
        spec="${line#--resource }"
        if [ "$spec" = 'res1.txt@fixture/res!%[]("'\'')1.txt' ]; then
          saw_special_res=1
        fi
        ;;
      *utest.hxml|*utest.hxml\") saw_utest_hxml=1 ;;
    esac
  done <"$hxml_file"
fi

if [ -z "$js_out" ]; then
  echo "mock-hxhx: missing -js output path" >&2
  exit 92
fi
case "$js_out" in
  bin/*|*/mock-upstream/*)
    echo "mock-hxhx: forbidden upstream mutation output path: $js_out" >&2
    exit 93
    ;;
esac
if [ -z "$stage3_out" ]; then
  echo "mock-hxhx: missing --hxhx-out" >&2
  exit 94
fi
case "$stage3_out" in
  */mock-upstream/*)
    echo "mock-hxhx: forbidden upstream mutation stage3 out: $stage3_out" >&2
    exit 95
    ;;
esac
if [ "$res_count" -lt 3 ] || [ "$saw_special_res" != "1" ]; then
  echo "mock-hxhx: expected 3 --resource flags with verbatim special chars (count=$res_count special=$saw_special_res)" >&2
  exit 96
fi
if [ "$saw_utest_hxml" != "1" ]; then
  echo "mock-hxhx: expected resolved utest.hxml on compile args" >&2
  exit 97
fi

# Determine which mock test case is being compiled by inspecting the generated ProbeUnitCaseMain.hx
case_tag="full"
if [ "$main_cls" = "ProbeUnitCaseMain" ]; then
  if [ -n "${EXPECTED_HARNESS_CP:-}" ]; then
    if [ -n "$leaked_case_cp" ]; then
      echo "mock-hxhx: per-case classpath leaked into compile args: '$leaked_case_cp'" >&2
      exit 83
    fi
    if [ "$harness_cp_hits" != "1" ] || [ "$harness_cp" != "$EXPECTED_HARNESS_CP" ]; then
      echo "mock-hxhx: expected exactly 1 shared harness -cp '$EXPECTED_HARNESS_CP', got hits=$harness_cp_hits cp='$harness_cp'" >&2
      exit 84
    fi
  fi
  if [ -n "$harness_cp" ] && [ -f "$harness_cp/ProbeUnitCaseMain.hx" ]; then
    add_case_count="$(grep -Fc "runner.addCase(" "$harness_cp/ProbeUnitCaseMain.hx" || true)"
    if [ "$add_case_count" != "1" ]; then
      echo "mock-hxhx: expected exactly 1 runner.addCase in ProbeUnitCaseMain.hx, got $add_case_count" >&2
      exit 82
    fi
    if grep -Fq "new unit.TestPass()" "$harness_cp/ProbeUnitCaseMain.hx"; then case_tag="pass"; fi
    if grep -Fq "new unit.TestRuntimeFail()" "$harness_cp/ProbeUnitCaseMain.hx"; then case_tag="runtime"; fi
    if grep -Fq "new unit.TestSyntaxFail()" "$harness_cp/ProbeUnitCaseMain.hx"; then case_tag="syntax"; fi
    if grep -Fq "new unit.TestEmitFail()" "$harness_cp/ProbeUnitCaseMain.hx"; then case_tag="emit"; fi
    if grep -Fq "new unit.TestTypeFail()" "$harness_cp/ProbeUnitCaseMain.hx"; then case_tag="type"; fi
  fi
fi

mkdir -p "$(dirname "$js_out")" "$stage3_out"

case "$case_tag" in
  type)
    echo "src/unit/TestTypeFail.hx:2: characters 1-5 : Unknown identifier badSym" >&2
    exit 1
    ;;
  emit)
    echo "hxhx(stage3): emit failed: [js-native:unsupported_expr] kind=EMockUnsupported"
    exit 2
    ;;
  syntax)
    printf 'function broken_js_syntax( {\n' >"$js_out"
    exit 0
    ;;
  runtime)
    cat >"$js_out" <<'JS'
console.log("failures: 1");
console.log("results: SOME TESTS FAILURES (success: false)");
process.exit(1);
JS
    exit 0
    ;;
  pass|full)
    cat >"$js_out" <<'JS'
console.log("assertations: 1");
console.log("errors: 0");
console.log("failures: 0");
console.log("results: ALL TESTS OK (success: true)");
JS
    exit 0
    ;;
  *)
    echo "mock-hxhx: unexpected case_tag=$case_tag" >&2
    exit 98
    ;;
esac
EOF
chmod +x "$MOCK_BIN/mock-hxhx"

# Verify --interp --dry-run does NOT pass -D hxhx_stage0_ocaml_only and reports worktree env defaults
dry_interp_out="$(
  env -u HXHX_REPO_ROOT -u HAXE_STD_PATH -u HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES \
    HAXELIB_BIN="$MOCK_BIN/haxelib" \
    bash "$RUNNER" --interp --dry-run --upstream-dir "$MOCK_UPSTREAM" --cases unit.TestPass --out-dir "$TMP_DIR/out-dry"
)"
grep -Fq "probe_mode=interp" <<<"$dry_interp_out" || fail "--interp --dry-run missing probe_mode=interp"
grep -Fq "probe_hxhx_repo_root=$ROOT" <<<"$dry_interp_out" || fail "--dry-run missing probe_hxhx_repo_root=$ROOT"
grep -Fq "probe_haxe_std_path=$MOCK_UPSTREAM/std" <<<"$dry_interp_out" || fail "--dry-run missing probe_haxe_std_path=$MOCK_UPSTREAM/std"
grep -Fq "probe_resolve_implicit_package_types=1" <<<"$dry_interp_out" || fail "--dry-run missing probe_resolve_implicit_package_types=1"
if grep -Fq "hxhx_stage0_ocaml_only" <<<"$dry_interp_out"; then
  fail "--interp mode must NOT pass -D hxhx_stage0_ocaml_only"
fi

# Verify caller overrides for HXHX_REPO_ROOT, HAXE_STD_PATH, and HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES are respected
dry_override_out="$(
  HXHX_REPO_ROOT="$TMP_DIR/custom-repo" \
    HAXE_STD_PATH="$TMP_DIR/custom-std" \
    HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES=0 \
    HAXELIB_BIN="$MOCK_BIN/haxelib" \
    bash "$RUNNER" --interp --dry-run --upstream-dir "$MOCK_UPSTREAM" --cases unit.TestPass --out-dir "$TMP_DIR/out-dry-override"
)"
grep -Fq "probe_hxhx_repo_root=$TMP_DIR/custom-repo" <<<"$dry_override_out" || fail "--dry-run failed to honor HXHX_REPO_ROOT override"
grep -Fq "probe_haxe_std_path=$TMP_DIR/custom-std" <<<"$dry_override_out" || fail "--dry-run failed to honor HAXE_STD_PATH override"
grep -Fq "probe_resolve_implicit_package_types=0" <<<"$dry_override_out" || fail "--dry-run failed to honor HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES override"

# Lock mock upstream read-only and snapshot listing to prove ZERO mutation!
upstream_before="$(cd "$MOCK_UPSTREAM" && find . | LC_ALL=C sort)"
chmod -R a-w "$MOCK_UPSTREAM"

# 3a. Multi-case --cases covering all 5 buckets + default worktree env exports + shared harness -cp cache reuse
CASES_JSON="$TMP_DIR/cases-summary.json"
env -u HXHX_REPO_ROOT -u HAXE_STD_PATH -u HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES \
  EXPECTED_HXHX_REPO_ROOT="$ROOT" \
  EXPECTED_HAXE_STD_PATH="$MOCK_UPSTREAM/std" \
  EXPECTED_RESOLVE_IMPLICIT_PACKAGE_TYPES=1 \
  EXPECTED_HARNESS_CP="$TMP_DIR/out-cases/harness" \
  HAXELIB_BIN="$MOCK_BIN/haxelib" HXHX_BIN="$MOCK_BIN/mock-hxhx" \
  bash "$RUNNER" \
    --upstream-dir "$MOCK_UPSTREAM" \
    --out-dir "$TMP_DIR/out-cases" \
    --cases unit.TestPass,unit.TestRuntimeFail,unit.TestSyntaxFail,unit.TestEmitFail,unit.TestTypeFail \
    --json-out "$CASES_JSON" \
    --no-lease >/dev/null

# Verify all 5 per-case provenance copies match exact single-case contents and match the shared harness
for expected_case in unit.TestPass unit.TestRuntimeFail unit.TestSyntaxFail unit.TestEmitFail unit.TestTypeFail; do
  expected_slug="$(printf '%s' "$expected_case" | LC_ALL=C tr '.' '_')"
  prov_file="$TMP_DIR/out-cases/cases/$expected_slug/src/ProbeUnitCaseMain.hx"
  [ -f "$prov_file" ] || fail "missing provenance copy for $expected_case: $prov_file"
  assert_eq "1" "$(grep -Fc 'runner.addCase(' "$prov_file")" "single addCase in provenance copy for $expected_case"
  grep -Fq "new ${expected_case}()" "$prov_file" || fail "provenance copy for $expected_case missing expected constructor"
done
cmp -s "$TMP_DIR/out-cases/harness/ProbeUnitCaseMain.hx" "$TMP_DIR/out-cases/cases/unit_TestTypeFail/src/ProbeUnitCaseMain.hx" \
  || fail "shared harness ProbeUnitCaseMain.hx must match final case provenance copy byte-for-byte"

# Verify shared harness works cleanly when --out-dir contains spaces
SPACES_CASES_JSON="$TMP_DIR/cases with spaces/summary.json"
EXPECTED_HARNESS_CP="$TMP_DIR/cases with spaces/harness" \
  HAXELIB_BIN="$MOCK_BIN/haxelib" HXHX_BIN="$MOCK_BIN/mock-hxhx" \
  bash "$RUNNER" \
    --upstream-dir "$MOCK_UPSTREAM" \
    --out-dir "$TMP_DIR/cases with spaces" \
    --cases unit.TestPass \
    --json-out "$SPACES_CASES_JSON" \
    --fail-on-error \
    --no-lease >/dev/null
node -e '
  const fs = require("fs");
  const assert = require("assert");
  const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  assert.strictEqual(s.total, 1);
  assert.strictEqual(s.buckets.pass, 1);
' "$SPACES_CASES_JSON"
cmp -s "$TMP_DIR/cases with spaces/harness/ProbeUnitCaseMain.hx" "$TMP_DIR/cases with spaces/cases/unit_TestPass/src/ProbeUnitCaseMain.hx" \
  || fail "shared harness with spaces in --out-dir must match provenance copy"

node -e '
  const fs = require("fs");
  const assert = require("assert");
  const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  assert.strictEqual(s.total, 5);
  assert.deepStrictEqual(s.buckets, {
    typing_or_macro_error: 1,
    js_emit_unsupported: 1,
    js_syntax_error: 1,
    js_runtime_error: 1,
    pass: 1,
  });
' "$CASES_JSON"

# 3b. --all-cases discovery with HXHX_HEAVY_RUN_LEASE_HELD=1
ALL_JSON="$TMP_DIR/all-cases-summary.json"
HXHX_HEAVY_RUN_LEASE_HELD=1 HAXELIB_BIN="$MOCK_BIN/haxelib" HXHX_BIN="$MOCK_BIN/mock-hxhx" \
  bash "$RUNNER" \
    --upstream-dir "$MOCK_UPSTREAM" \
    --out-dir "$TMP_DIR/out-all" \
    --all-cases \
    --json-out "$ALL_JSON" >/dev/null

node -e '
  const fs = require("fs");
  const assert = require("assert");
  const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  assert.strictEqual(s.total, 5);
  assert.strictEqual(s.buckets.pass, 1);
  assert.strictEqual(s.buckets.typing_or_macro_error, 1);
  assert.strictEqual(s.buckets.js_emit_unsupported, 1);
  assert.strictEqual(s.buckets.js_syntax_error, 1);
  assert.strictEqual(s.buckets.js_runtime_error, 1);
  const names = s.cases.map(c => c.case);
  assert.strictEqual(names.includes("unit.Test"), false, "base class unit.Test must be excluded");
  assert.strictEqual(names.includes("unit.TestMain"), false, "unit.TestMain must be excluded");
  assert.strictEqual(names.includes("unit.TestPhp"), false, "non-JS unit.TestPhp must be excluded");
  assert.strictEqual(names.includes("unit.TestLua"), false, "non-JS unit.TestLua must be excluded");
' "$ALL_JSON"

# 3c. --full mode with spaces in --out-dir (scratch hxml rewrite, real node --check & node, read-only upstream)
FULL_JSON="$TMP_DIR/out with spaces/full-summary.json"
HAXELIB_BIN="$MOCK_BIN/haxelib" HXHX_BIN="$MOCK_BIN/mock-hxhx" \
  bash "$RUNNER" \
    --upstream-dir "$MOCK_UPSTREAM" \
    --out-dir "$TMP_DIR/out with spaces" \
    --full \
    --json-out "$FULL_JSON" \
    --no-lease >/dev/null

node -e '
  const fs = require("fs");
  const assert = require("assert");
  const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  assert.strictEqual(s.total, 1);
  assert.strictEqual(s.buckets.pass, 1);
  assert.strictEqual(s.cases[0].case, "full:compile-js.hxml");
' "$FULL_JSON"

# Verify utest.hxml path inside scratch hxml is quoted when --out-dir contains spaces
grep -Fq '"'"$TMP_DIR/out with spaces/utest.hxml"'"' "$TMP_DIR/out with spaces/full/compile-js-scratch.hxml" \
  || fail "expected quoted utest.hxml path in scratch hxml when out-dir has spaces"

# 3d. --fail-on-error returns non-zero when a case fails, and 0 when all pass
set +e
HAXELIB_BIN="$MOCK_BIN/haxelib" HXHX_BIN="$MOCK_BIN/mock-hxhx" \
  bash "$RUNNER" \
    --upstream-dir "$MOCK_UPSTREAM" \
    --out-dir "$TMP_DIR/out-strict-fail" \
    --cases unit.TestEmitFail \
    --fail-on-error \
    --no-lease >/dev/null 2>&1
strict_fail_code="$?"
set -e
[ "$strict_fail_code" -ne 0 ] || fail "expected --fail-on-error to exit non-zero on failing case"

HAXELIB_BIN="$MOCK_BIN/haxelib" HXHX_BIN="$MOCK_BIN/mock-hxhx" \
  bash "$RUNNER" \
    --upstream-dir "$MOCK_UPSTREAM" \
    --out-dir "$TMP_DIR/out-strict-pass" \
    --cases unit.TestPass \
    --fail-on-error \
    --no-lease >/dev/null

# 3e. Isolated heavy-run lease integration (acquires & releases temp lease file)
LEASE_JSON="$TMP_DIR/lease-summary.json"
lease_stderr="$(
  env -u CI -u HXHX_HEAVY_RUN_LEASE_HELD -u HXHX_HEAVY_RUN_LEASE_SKIP \
    -u HXHX_HEAVY_RUN_LEASE_OWNER_PID -u HAXE_FAMILY_HEAVY_RUN_LEASE_OWNER_PID \
    -u HAXE_FAMILY_HEAVY_RUN_LEASE_FILE \
    HXHX_HEAVY_RUN_LEASE_FILE="$TMP_DIR/fixture-heavy-run.lease" \
    HAXELIB_BIN="$MOCK_BIN/haxelib" \
    HXHX_BIN="$MOCK_BIN/mock-hxhx" \
    bash "$RUNNER" \
      --upstream-dir "$MOCK_UPSTREAM" \
      --out-dir "$TMP_DIR/out-lease" \
      --cases unit.TestPass \
      --json-out "$LEASE_JSON" 2>&1 >/dev/null
)"
grep -Fq "HAXE_FAMILY_HEAVY_RUN:ACQUIRED" <<<"$lease_stderr" || fail "expected heavy-run lease acquire log, got: $lease_stderr"
grep -Fq "HAXE_FAMILY_HEAVY_RUN:LEASE_RELEASED" <<<"$lease_stderr" || fail "expected heavy-run lease release log, got: $lease_stderr"
node -e '
  const fs = require("fs");
  const assert = require("assert");
  const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  assert.strictEqual(s.total, 1);
  assert.strictEqual(s.buckets.pass, 1);
' "$LEASE_JSON"

# 3f. Default native resolver path (HXHX_BIN unset): resolver runs before HXHX_FORBID_STAGE0=1,
# while compiler execution itself receives HXHX_FORBID_STAGE0=1.
cat >"$MOCK_BIN/mock-fast-resolver.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [ "\${HXHX_FORBID_STAGE0:-0}" = "1" ]; then
  echo "mock-fast-resolver: HXHX_FORBID_STAGE0=1 must not be exported before resolving fast hxhx binary" >&2
  exit 88
fi
if [ "\${HXHX_STAGE0_OCAML_ONLY:-}" != "0" ]; then
  echo "mock-fast-resolver: expected HXHX_STAGE0_OCAML_ONLY=0, got '\${HXHX_STAGE0_OCAML_ONLY:-}'" >&2
  exit 89
fi
printf '%s\n' "$MOCK_BIN/mock-hxhx"
EOF
chmod +x "$MOCK_BIN/mock-fast-resolver.sh"

RESOLVER_JSON="$TMP_DIR/resolver-summary.json"
env -u HXHX_BIN -u HXHX_FORBID_STAGE0 \
  HXHX_FAST_BIN_RESOLVER="$MOCK_BIN/mock-fast-resolver.sh" \
  HAXELIB_BIN="$MOCK_BIN/haxelib" \
  bash "$RUNNER" \
    --upstream-dir "$MOCK_UPSTREAM" \
    --out-dir "$TMP_DIR/out-resolver" \
    --cases unit.TestPass \
    --json-out "$RESOLVER_JSON" \
    --no-lease >/dev/null

node -e '
  const fs = require("fs");
  const assert = require("assert");
  const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  assert.strictEqual(s.total, 1);
  assert.strictEqual(s.buckets.pass, 1);
' "$RESOLVER_JSON"

# 3g. Caller overrides for HXHX_REPO_ROOT, HAXE_STD_PATH, and HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES reach the compiler process
OVERRIDE_JSON="$TMP_DIR/override-summary.json"
HXHX_REPO_ROOT="$TMP_DIR/override-repo" \
  HAXE_STD_PATH="$TMP_DIR/override-std" \
  HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES=0 \
  EXPECTED_HXHX_REPO_ROOT="$TMP_DIR/override-repo" \
  EXPECTED_HAXE_STD_PATH="$TMP_DIR/override-std" \
  EXPECTED_RESOLVE_IMPLICIT_PACKAGE_TYPES=0 \
  HAXELIB_BIN="$MOCK_BIN/haxelib" \
  HXHX_BIN="$MOCK_BIN/mock-hxhx" \
  bash "$RUNNER" \
    --upstream-dir "$MOCK_UPSTREAM" \
    --out-dir "$TMP_DIR/out-override" \
    --cases unit.TestPass \
    --json-out "$OVERRIDE_JSON" \
    --no-lease >/dev/null

node -e '
  const fs = require("fs");
  const assert = require("assert");
  const s = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  assert.strictEqual(s.total, 1);
  assert.strictEqual(s.buckets.pass, 1);
' "$OVERRIDE_JSON"

# Verify upstream directory was completely untouched!
upstream_after="$(cd "$MOCK_UPSTREAM" && find . | LC_ALL=C sort)"
assert_eq "$upstream_before" "$upstream_after" "mock upstream directory listing unchanged"
[ ! -e "$MOCK_UNIT/bin" ] || fail "upstream tests/unit/bin must not be created"
[ ! -e "$MOCK_UNIT/haxe_libraries" ] || fail "upstream tests/unit/haxe_libraries must not be created"

echo "UPSTREAM_UNIT_JS_PROBE_FIXTURE:PASS"

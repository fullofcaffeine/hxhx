#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PILOT_SCRIPT="$ROOT/scripts/hxhx/run-reflaxe-elixir-todo-promotion-pilot.sh"

if [ ! -x "$PILOT_SCRIPT" ]; then
  echo "rpmx hxhx plugin proof: missing pilot script: $PILOT_SCRIPT" >&2
  exit 1
fi

if ! command -v node >/dev/null 2>&1; then
  echo "rpmx hxhx plugin proof: missing required command: node" >&2
  exit 1
fi

run_id="$(date +%Y%m%d-%H%M%S)"
artifact_dir="${RPMX_HXHX_PLUGIN_ARTIFACT_DIR:-$ROOT/.artifacts/rpmx/hxhx-plugin/$run_id}"
mkdir -p "$artifact_dir"

now_ms() {
  node -e 'process.stdout.write(String(Date.now()))'
}

total_start_ms="$(now_ms)"
pilot_start_ms="$(now_ms)"
set +e
pilot_output="$(
  HXHX_PILOT_ARTIFACT_DIR="$artifact_dir" \
    "$PILOT_SCRIPT" 2>&1
)"
pilot_status="$?"
set -e
pilot_end_ms="$(now_ms)"

printf '%s\n' "$pilot_output" >"$artifact_dir/rpmx-hxhx-plugin.stdout.log"

if [ "$pilot_status" -ne 0 ]; then
  echo "rpmx harness failed with exit $pilot_status. See $artifact_dir/rpmx-hxhx-plugin.stdout.log" >&2
  exit "$pilot_status"
fi

if ! grep -qx 'HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:PASS' "$artifact_dir/rpmx-hxhx-plugin.stdout.log"; then
  echo "Missing JS harness success marker in $artifact_dir/rpmx-hxhx-plugin.stdout.log" >&2
  exit 1
fi

summary="$artifact_dir/rpmx-hxhx-plugin.summary.json"
total_end_ms="$(now_ms)"
node - "$artifact_dir" "$summary" "$total_start_ms" "$total_end_ms" "$pilot_start_ms" "$pilot_end_ms" <<'NODE'
const fs = require('fs')
const [artifactDir, summaryPath, totalStartMs, totalEndMs, pilotStartMs, pilotEndMs] = process.argv.slice(2)
const seconds = (start, end) => Number(((Number(end) - Number(start)) / 1000).toFixed(3))
const pilotSummaryPath = `${artifactDir}/hxhx-backend-plugin-harness-smoke.summary.json`
const pilotSummary = JSON.parse(fs.readFileSync(pilotSummaryPath, 'utf8'))
if (pilotSummary.status !== 'pass' || pilotSummary.marker !== 'HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:PASS'
    || pilotSummary.compiler_under_test !== 'hxhx_builtin_js_backend_harness_only'
    || pilotSummary.reflaxe_elixir_executed !== false) {
  throw new Error('expected a successful built-in JS backend harness smoke')
}

fs.writeFileSync(summaryPath, JSON.stringify({
  workload: 'hxhx-backend-plugin-harness-smoke',
  compiler_under_test: pilotSummary.compiler_under_test,
  reflaxe_elixir_executed: pilotSummary.reflaxe_elixir_executed,
  proof: {
    host: 'hxhx',
    mode: 'builtin-js-backend-plugin-harness',
    pilotMarker: pilotSummary.marker,
    pilotSummary: pilotSummaryPath,
    sourceCommit: pilotSummary.sourceCommit,
    hxhxBin: pilotSummary.hxhxBin,
  },
  timings: {
    totalSeconds: seconds(totalStartMs, totalEndMs),
    pilotSeconds: seconds(pilotStartMs, pilotEndMs),
    pilotBreakdown: pilotSummary.timings,
  },
  result: 'RPMX_HXHX_HARNESS_SMOKE:PASS',
}, null, 2) + '\n')
NODE

printf '%s\n' "$pilot_output"
echo "rpmx_hxhx_plugin_artifact_dir=$artifact_dir"
echo "rpmx_hxhx_plugin_summary=$summary"
echo "RPMX_HXHX_HARNESS_SMOKE:PASS"

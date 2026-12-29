#!/usr/bin/env node
const fs = require('fs')
const path = require('path')

function readEnvFile(file) {
  const out = {}
  if (!fs.existsSync(file)) return out
  const text = fs.readFileSync(file, 'utf8')
  for (const rawLine of text.split(/\r?\n/)) {
    const line = rawLine.trim()
    if (!line || line.startsWith('#')) continue
    const eq = line.indexOf('=')
    if (eq === -1) continue
    out[line.slice(0, eq)] = line.slice(eq + 1)
  }
  return out
}

function parseArgs(argv) {
  const out = {
    artifactDir: '',
    jsonOut: '',
    lanes: '',
    sourceRepo: '',
    sourceCommit: '',
  }
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]
    if (arg === '--artifact-dir') out.artifactDir = argv[++i] || ''
    else if (arg === '--json-out') out.jsonOut = argv[++i] || ''
    else if (arg === '--lanes') out.lanes = argv[++i] || ''
    else if (arg === '--source-repo') out.sourceRepo = argv[++i] || ''
    else if (arg === '--source-commit') out.sourceCommit = argv[++i] || ''
    else {
      console.error(`unknown argument: ${arg}`)
      process.exit(2)
    }
  }
  if (!out.artifactDir) throw new Error('missing --artifact-dir')
  if (!out.jsonOut) throw new Error('missing --json-out')
  return out
}

function readHarness(artifactDir) {
  const dir = path.join(artifactDir, 'backend-plugin-harness')
  const summaryPath = path.join(dir, 'hxhx-backend-plugin-harness-smoke.summary.json')
  const result = readEnvFile(dir + '.result.env')
  const pilot = fs.existsSync(summaryPath) ? JSON.parse(fs.readFileSync(summaryPath, 'utf8')) : null
  const passed = result.status === 'pass' && result.exit_code === '0'
    && pilot?.status === 'pass' && pilot.marker === 'HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:PASS'
    && pilot.compiler_under_test === 'hxhx_builtin_js_backend_harness_only'
    && pilot.reflaxe_elixir_executed === false
  return {
    status: passed ? 'pass' : 'fail',
    marker: passed ? pilot.marker : '',
    compiler_under_test: pilot?.compiler_under_test,
    reflaxe_elixir_executed: pilot?.reflaxe_elixir_executed,
    artifactDir: dir,
    exitCode: result.exit_code ? Number(result.exit_code) : null,
    summaryPath: pilot ? summaryPath : '',
  }
}

function readDiagnosticLane(artifactDir, lane) {
  const safeLane = lane.replace(/[^A-Za-z0-9_.-]/g, '_')
  const laneDir = path.join(artifactDir, 'diagnostic-source-host', safeLane)
  const result = readEnvFile(path.join(laneDir, 'result.env'))
  return {
    status: result.status || 'skipped',
    exitCode: result.exit_code ? Number(result.exit_code) : null,
    failureCategory: result.failure_category || '',
    cwd: result.cwd || '',
    command: result.command || '',
    logPath: fs.existsSync(path.join(laneDir, 'native.stderr.log')) ? path.join(laneDir, 'native.stderr.log') : '',
  }
}

function main() {
  const args = parseArgs(process.argv.slice(2))
  const lanes = args.lanes.split(',').map((s) => s.trim()).filter(Boolean)
  const diagnosticLaneNames = lanes.filter((lane) => lane !== 'backend-plugin-harness')
  const diagnostics = {}
  for (const lane of diagnosticLaneNames) diagnostics[lane] = readDiagnosticLane(args.artifactDir, lane)

  const harness = lanes.includes('backend-plugin-harness') ? readHarness(args.artifactDir) : { status: 'skipped' }
  const diagnosticStatuses = Object.values(diagnostics).map((lane) => lane.status)
  const diagnosticStatus = diagnosticStatuses.length === 0
    ? 'skipped'
    : (diagnosticStatuses.every((s) => s === 'pass') ? 'pass' : 'diagnostic_fail')
  // Neither a JavaScript harness nor the source-host diagnostics verify a native Elixir compiler.
  const failed = harness.status === 'fail' || diagnosticStatus === 'diagnostic_fail'

  const summary = {
    schema: 'reflaxe-elixir-native-verification.v2',
    status: failed ? 'fail' : 'unverified',
    marker: '',
    sourceRepo: args.sourceRepo,
    sourceCommit: args.sourceCommit,
    lanesRequested: lanes,
    proof: {
      backendPluginHarness: harness,
      diagnosticSourceHostBaseline: {
        status: diagnosticStatus,
        contractRole: 'diagnostic-only',
        lanes: diagnostics,
      },
    },
  }

  fs.mkdirSync(path.dirname(args.jsonOut), { recursive: true })
  fs.writeFileSync(args.jsonOut, `${JSON.stringify(summary, null, 2)}\n`)
  console.log(`reflaxe_elixir_native_verify_summary=${args.jsonOut}`)
  if (failed) process.exitCode = harness.exitCode || 1
}

main()

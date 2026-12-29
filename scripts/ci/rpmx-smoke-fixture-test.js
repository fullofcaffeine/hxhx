#!/usr/bin/env node
'use strict'

// Run the real shell decisions with local stand-ins for fetching, compiling and loading.
// No output from these tests leaves the temporary directory as promotion evidence.
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'rpmx-smoke-'))
const commit = '5b322236e0627f8322394e819cf28ba6c1271a83'
const cliMarker = 'RPMX_CLI_PLUGIN_LOAD_SMOKE:PASS'
const harnessMarker = 'HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:PASS'

function write(file, text) {
  const target = path.join(root, file)
  fs.mkdirSync(path.dirname(target), { recursive: true })
  fs.writeFileSync(target, text, { mode: 0o755 })
}

function run(command, args, env = {}) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8',
    env: {
      ...process.env, PATH: root + '/bin:' + process.env.PATH,
      GITHUB_SHA: commit, FULL1_PLUGIN_UPSTREAM_HOST_ADAPTER_ARTIFACT_DIR: root + '/adapter',
      RPMX_MATRIX_SUMMARY_OUT: root + '/matrix.json',
      REFLAXE_ELIXIR_DIR: '', RPMX_HAXE_PLUGIN_HOST: root + '/bin/haxe',
      RPMX_HAXE_PLUGIN_OCAML_ENV: 'system', HXHX_BIN: root + '/bin/hxhx',
      PYBM_ARTIFACT_DIR: root + '/verify', PYBM_LANES: 'backend-plugin-harness',
      RPMX_HXHX_PLUGIN_ARTIFACT_DIR: root + '/pilot', ...env,
    },
  })
  assert.ifError(result.error)
  assert.equal(result.signal, null)
  return result
}

function rejected(result) {
  assert.notEqual(result.status, 0, result.stdout)
  assert.doesNotMatch(result.stdout + result.stderr, /:PASS/)
}

function setup() {
  for (const script of [
    'ci/run-rpmx-haxe-plugin-proof.sh', 'ci/run-rpmx-hxhx-plugin-proof.sh',
    'ci/run-full1-plugin-upstream-host-adapter-proof.sh', 'ci/reflaxe-elixir-native-verification-summary.js',
    'hxhx/run-reflaxe-elixir-todo-promotion-pilot.sh', 'hxhx/run-reflaxe-elixir-native-verification.sh',
  ]) write('scripts/' + script, fs.readFileSync(path.join(__dirname, '..', script)))

  write('scripts/vendor/fetch-reflaxe-elixir-upstream.sh', `
echo "reflaxe_elixir_dir=$PWD/source"
echo reflaxe_elixir_commit=${commit}
echo REFLAXE_ELIXIR_PINNED:PASS
`)
  write('source/.git/HEAD', commit)
  write('source/examples/todo-app/src_haxe/server/services/MockOAuthIdentity.hx', 'fixture')
  // Timing is irrelevant here. Avoid spawning a Node process for every shell timestamp.
  write('bin/node', `#!/bin/sh
case "$2" in *Date.now*) echo 1 ;; *) exec "${process.execPath}" "$@" ;; esac
`)
  write('bin/git', '#!/bin/sh\necho ' + commit)
  for (const tool of ['ocamlc', 'ocamlopt']) write('bin/' + tool, '#!/bin/sh\necho fixture')
  write('bin/dune', `#!/bin/sh
if [ "$1" = build ]; then
  mkdir -p _build/default && touch _build/default/out.cma _build/default/out.cmxs
else echo fixture; fi
`)
  write('bin/haxe', `#!/bin/sh
case "$*" in
  --version) echo 4.3.7 ;;
  *--interp*)
    case "$PROBE:$*" in
      fallback:*.cmxs) echo loaded_null_api ;;
      fail:*) echo 'load error'; exit 1 ;;
      *) echo 'Dynlink.Not_a_bytecode_file'; exit 1 ;;
    esac ;;
  *reflaxe_runtime*) exit 2 ;;
  *"-main Run "*)
    for arg in "$@"; do
      case "$arg" in ocaml_output=*) cd "\${arg#*=}" || exit 1 ;; esac
    done
    touch dune out.ml Run.ml reflaxe_elixir_generator_ProjectGenerator.ml reflaxe_elixir_generator_TemplateEngine.ml ;;
  *) exit 3 ;;
esac
`)
  write('scripts/hxhx/promote-backend-plugin.sh', `
while [ "$1" != --out-dir ]; do shift || exit 1; done
mkdir -p "$2/plugins"
touch "$2/backend-plugin.json" "$2/plugins/pilot_hxhx_js_harness.cmxs"
`)
  write('bin/hxhx', `#!/bin/sh
[ "$1" = --js ] || exit 1
echo 'console.log("TODO_PILOT:sum=6")' > "$2"
echo backend_selected_impl=provider/js-native-wrapper
`)
}

function testLoads() {
  const args = ['scripts/ci/run-rpmx-haxe-plugin-proof.sh']
  for (const status of ['skip_host_abi', 'fail', 'fallback']) {
    const result = run('bash', args, { PROBE: status })
    if (status !== 'fallback') rejected(result)
    else assert.equal(result.status, 0, result.stderr)
    const summary = JSON.parse(fs.readFileSync(result.stdout.match(/^rpmx_haxe_plugin_summary=(.+)$/m)[1]))
    assert.equal(summary.scope, 'cli_run_without_reflaxe_runtime')
    assert.equal(summary.elixir_compiler_included, false)
    if (status === 'fallback') {
      assert.equal(summary.result, cliMarker)
      assert.match(result.stdout, /^RPMX_CLI_PLUGIN_LOAD_SMOKE:PASS$/m)
      assert.equal(summary.proof.loadStatus, 'pass')
      assert.match(summary.proof.loadArtifact, /\.cmxs$/)
    } else {
      assert.equal(summary.proof.loadStatus, status)
      assert.equal(summary.proof.loadArtifact, null)
      assert.doesNotMatch(summary.result, /:PASS/)
    }
  }
  const adapter = ['scripts/ci/run-full1-plugin-upstream-host-adapter-proof.sh']
  rejected(run('bash', adapter, { PROBE: 'skip_host_abi' }))
  const loaded = run('bash', adapter, { PROBE: 'fallback' })
  assert.equal(loaded.status, 0, loaded.stderr)
  const proof = JSON.parse(fs.readFileSync(path.join(root, 'adapter/full1-plugin-upstream-host-adapter.summary.json')))
  assert.equal(proof.scope, 'cli_run_without_reflaxe_runtime')
  assert.equal(proof.elixir_compiler_included, false)
  assert.equal(proof.evidence.upstreamProofResult, cliMarker)
}

function testHarness() {
  const result = run('bash', ['scripts/ci/run-rpmx-hxhx-plugin-proof.sh'])
  assert.equal(result.status, 0, result.stderr)
  assert.match(result.stdout, /^HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:PASS$/m)
  assert.doesNotMatch(result.stdout, /REFLAXE_ELIXIR_PROMOTION_NATIVE:PASS|PILOT_REFLAXE_ELIXIR_TODO:PASS/)
  const read = file => JSON.parse(fs.readFileSync(path.join(root, file)))
  const pilot = read('pilot/hxhx-backend-plugin-harness-smoke.summary.json')
  const wrapper = read('pilot/rpmx-hxhx-plugin.summary.json')
  assert.equal(pilot.marker, harnessMarker)
  for (const summary of [pilot, wrapper]) {
    assert.equal(summary.compiler_under_test, 'hxhx_builtin_js_backend_harness_only')
    assert.equal(summary.reflaxe_elixir_executed, false)
  }

  const verify = ['scripts/hxhx/run-reflaxe-elixir-native-verification.sh']
  const diagnostic = run('bash', verify)
  assert.equal(diagnostic.status, 0, diagnostic.stderr)
  assert.doesNotMatch(diagnostic.stdout, /:PASS/)
  const summary = read('verify/reflaxe-elixir-native-verify.summary.json')
  assert.equal(summary.proof.backendPluginHarness.status, 'pass')
  assert.equal(summary.status, 'unverified')
  assert.equal(summary.marker, '')

  // A stale successful summary and exit zero must not rescue an obsolete marker.
  write('scripts/hxhx/run-reflaxe-elixir-todo-promotion-pilot.sh',
    '#!/bin/sh\necho REFLAXE_ELIXIR_PROMOTION_NATIVE:PASS\n')
  for (const args of [verify, ['scripts/ci/run-rpmx-hxhx-plugin-proof.sh']]) {
    rejected(run('bash', args))
  }
}

function testMatrix() {
  const builtin = { result: 'RPMX_HXHX_BUILTIN:PASS', proof: { sourceCommit: commit },
    timings: { totalSeconds: 5, sourceResolveSeconds: 1, hxhxResolveSeconds: 1, compileSeconds: 2, artifactSeconds: 1 } }
  const upstream = { result: cliMarker, scope: 'cli_run_without_reflaxe_runtime', elixir_compiler_included: false,
    source: { commit }, proof: { loadStatus: 'pass', loadArtifact: 'out.cmxs', builtArtifacts: ['out.cma', 'out.cmxs'] },
    timings: { totalSeconds: 3, compileSeconds: 1, buildSeconds: 1, loadProbeSeconds: 1 } }
  const harness = { result: 'RPMX_HXHX_HARNESS_SMOKE:PASS', compiler_under_test: 'hxhx_builtin_js_backend_harness_only',
    reflaxe_elixir_executed: false, proof: { sourceCommit: commit, pilotMarker: harnessMarker },
    timings: { totalSeconds: 4, pilotSeconds: 3, pilotBreakdown: {
      totalSeconds: 3, pluginPromoteSeconds: 1, compileSeconds: 1, nodeRunSeconds: 1 } } }
  function check(cli, js) {
    const entries = { 'haxe-plugin': cli, 'hxhx-plugin': js, 'hxhx-builtin': builtin }
    const paths = Object.entries(entries).map(([kind, value]) => {
      const file = '.artifacts/rpmx/' + kind + '/fixture/test.summary.json'
      write(file, JSON.stringify(value))
      return '`' + file + '`'
    })
    write('docs/00-project/REFLAXE_PROMOTION_MATRIX_TRADEOFFS.md', paths.join('\n'))
    write('docs/01-getting-started/CHOOSE_A_REFLAXE_PROMOTION_PATH.md', '')
    return run(process.execPath, [path.join(__dirname, 'rpmx-promotion-matrix-evidence-check.js')])
  }
  const smoke = check(upstream, harness)
  assert.equal(smoke.status, 0, smoke.stderr)
  assert.match(smoke.stdout, /^RPMX_SMOKE_MATRIX:PASS$/m)
  assert.doesNotMatch(smoke.stdout, /RO_PROMOTION_MATRIX:PASS/)
  const matrix = JSON.parse(fs.readFileSync(path.join(root, 'matrix.json')))
  assert.equal(matrix.marker, 'RPMX_SMOKE_MATRIX:PASS')
  assert.equal(matrix.evidence['hxhx-plugin'].reflaxe_elixir_executed, false)
  assert.equal(matrix.evidence['haxe-plugin'].elixir_compiler_included, false)
  rejected(check({ ...upstream, result: 'RPMX_HAXE_PLUGIN:PASS' }, harness))
  rejected(check({ ...upstream, proof: { ...upstream.proof, loadStatus: 'skip_host_abi' } }, harness))
  rejected(check({ ...upstream, elixir_compiler_included: true }, harness))
  rejected(check({ ...upstream, scope: undefined }, harness))
  rejected(check(upstream, { ...harness, reflaxe_elixir_executed: undefined }))
  rejected(check(upstream, { ...harness, result: 'RPMX_HXHX_PLUGIN:PASS' }))
  rejected(check(upstream, { ...harness, reflaxe_elixir_executed: true }))
  rejected(check(upstream, { ...harness, proof: { ...harness.proof, pilotMarker: 'REFLAXE_ELIXIR_PROMOTION_NATIVE:PASS' } }))
}

try {
  setup()
  testLoads()
  testHarness()
  testMatrix()
} finally {
  fs.rmSync(root, { recursive: true, force: true })
}
console.log('RPMX_SMOKE_FIXTURES:PASS')

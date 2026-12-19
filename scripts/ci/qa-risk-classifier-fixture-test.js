#!/usr/bin/env node
/**
 * Locks the fail-safe Q0-Q4 routing behavior without starting costly jobs.
 */

const assert = require('assert')
const crypto = require('crypto')
const fs = require('fs')
const os = require('os')
const path = require('path')
const { execFileSync } = require('child_process')
const {
  RESULT_SCHEMA,
  classify,
  loadPolicy,
  needsMacroHostStage0Rebuild,
  needsReflaxePortableSurface,
  needsReflaxeSelfCompile
} = require('./qa-risk-classifier')

const loaded = loadPolicy()

function expectTier(name, options, expectedTier, expectedRuns) {
  const result = classify(options, loaded)
  assert.strictEqual(result.schema, RESULT_SCHEMA, `${name}: result schema`)
  assert.strictEqual(result.tier, expectedTier, `${name}: tier`)
  for (const [run, expected] of Object.entries(expectedRuns || {})) {
    assert.strictEqual(result.runs[run], expected, `${name}: runs.${run}`)
  }
  return result
}

expectTier('docs and beads only', {
  event: 'push',
  changedPaths: ['docs/00-project/CI_GATES.md', '.beads/issues.jsonl', 'README.md']
}, 'Q0', {
  routingAggregate: true,
  focusedTarget: false,
  standalonePackage: false,
  hxhxCanary: false,
  largeHxhxConsumer: false,
  authenticCompilerPromotion: false
})

const standaloneExample = expectTier('standalone example', {
  event: 'pull_request',
  changedPaths: ['packages/reflaxe.ocaml/examples/mini-compiler/Main.hx']
}, 'Q1', {
  standalonePackage: true,
  hxhxCanary: false
})
assert.deepStrictEqual(standaloneExample.semanticOwners, ['standalone-target-examples-and-consumers'])
assert.deepStrictEqual(standaloneExample.productSurfaces, [
  'ocaml-native-runtime',
  'package-downstream-examples',
  'reflaxe-ocaml-backend'
])

expectTier('documentation nested under target source', {
  event: 'push',
  changedPaths: ['packages/reflaxe.ocaml/src/reflaxe/ocaml/README.md']
}, 'Q0', {
  standalonePackage: false,
  hxhxCanary: false
})

expectTier('hxhx-specific target example', {
  event: 'pull_request',
  changedPaths: ['packages/reflaxe.ocaml/examples/hxhx-target-ocaml/Main.hx']
}, 'Q2', {
  standalonePackage: true,
  hxhxCanary: true
})

expectTier('root hxhx application example', {
  event: 'pull_request',
  changedPaths: ['examples/hxhx-js-todoapp/src/Main.hx']
}, 'Q2', {
  standalonePackage: true,
  hxhxCanary: true
})

expectTier('standalone benchmark workload', {
  event: 'push',
  changedPaths: ['workloads/regex/build.hxml']
}, 'Q1', {
  standalonePackage: true,
  hxhxCanary: false
})

expectTier('ordinary target module', {
  event: 'pull_request',
  changedPaths: ['packages/reflaxe.ocaml/src/reflaxe/ocaml/ast/OcamlExpr.hx']
}, 'Q2', {
  hxhxCanary: true,
  largeHxhxConsumer: false
})

const centralRepresentation = expectTier('central target representation', {
  event: 'pull_request',
  changedPaths: ['packages/reflaxe.ocaml/src/reflaxe/ocaml/ast/OcamlBuilder.hx']
}, 'Q3', {
  hxhxCanary: true,
  largeHxhxConsumer: true,
  authenticCompilerPromotion: true,
  hxhxReleaseEvidence: false
})
assert.deepStrictEqual(centralRepresentation.semanticOwners, [
  'ocaml-representation-lowering-and-runtime',
  'target-lowering-and-compiler-contracts'
])
assert.deepStrictEqual(centralRepresentation.productSurfaces, [
  'hxhx-compiler-bootstrap',
  'ocaml-native-runtime',
  'package-downstream-examples',
  'reflaxe-ocaml-backend'
])

expectTier('plugin ABI', {
  event: 'pull_request',
  changedPaths: ['packages/hxhx/src/hxhx/NativeBackendPluginHostAbi.hx']
}, 'Q3', {
  largeHxhxConsumer: true,
  authenticCompilerPromotion: true
})

expectTier('CI evidence and shard enforcement', {
  event: 'pull_request',
  changedPaths: [
    'scripts/ci/ci-evidence-ownership.js',
    'scripts/ci/core-test-shards.json'
  ]
}, 'Q3', {
  largeHxhxConsumer: true,
  authenticCompilerPromotion: true
})

const unknown = expectTier('unknown code path', {
  event: 'pull_request',
  changedPaths: ['new-compiler-layer/Thing.hx']
}, 'Q2', {
  hxhxCanary: true
})
assert.deepStrictEqual(unknown.unknownPaths, ['new-compiler-layer/Thing.hx'])
assert.deepStrictEqual(unknown.semanticOwners, ['unclassified-change'])
assert.deepStrictEqual(unknown.productSurfaces, [
  'bootstrap-reproducibility',
  'hxhx-compiler-bootstrap',
  'ocaml-native-runtime',
  'package-downstream-examples',
  'reflaxe-ocaml-backend'
])

expectTier('mixed documentation and compiler source', {
  event: 'pull_request',
  changedPaths: ['docs/design.md', 'packages/hxhx-core/src/CompilerDriver.hx']
}, 'Q2', {
  hxhxCanary: true
})

expectTier('scheduled proof', {
  event: 'schedule',
  changedPaths: []
}, 'Q3', {
  largeHxhxConsumer: true,
  authenticCompilerPromotion: true
})

expectTier('manual exact-commit proof', {
  event: 'workflow_dispatch',
  requestedTier: 'Q3',
  changedPaths: []
}, 'Q3', {
  largeHxhxConsumer: true,
  authenticCompilerPromotion: true
})

expectTier('manual release proof', {
  event: 'workflow_dispatch',
  requestedTier: 'Q4',
  changedPaths: []
}, 'Q4', {
  hxhxReleaseEvidence: true
})

expectTier('missing pull request inventory', {
  event: 'pull_request',
  changedPaths: []
}, 'Q3', {
  largeHxhxConsumer: true
})

// A push to main runs at most Q1 (route, secret scan, guards). Pull requests prove each
// change, and the 02:00 schedule runs the full cumulative route that gates releases.
const cappedPush = expectTier('push capped at Q1', {
  event: 'push',
  changedPaths: ['packages/hxhx/src/hxhx/NativeBackendPluginHostAbi.hx']
}, 'Q1', {
  focusedTarget: true,
  hxhxCanary: false,
  largeHxhxConsumer: false,
  authenticCompilerPromotion: false
})
assert.ok(
  cappedPush.reasons.includes('push runs at most Q1; the routed Q3 runs on pull requests and the scheduled full run'),
  'push capped at Q1: reason'
)

expectTier('missing push inventory capped at Q1', {
  event: 'push',
  changedPaths: []
}, 'Q1', {
  largeHxhxConsumer: false
})

expectTier('schedule keeps the full route', {
  event: 'schedule',
  changedPaths: ['packages/hxhx/src/hxhx/NativeBackendPluginHostAbi.hx']
}, 'Q3', {
  largeHxhxConsumer: true,
  authenticCompilerPromotion: true
})

assert.throws(
  () => classify({ event: 'push', requestedTier: 'Q9', changedPaths: ['README.md'] }, loaded),
  /unknown QA tier/
)

const tempRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'hxhx-qa-risk-'))
try {
  const pathsFile = path.join(tempRoot, 'changed.txt')
  const outputFile = path.join(tempRoot, 'classification.json')
  const githubOutput = path.join(tempRoot, 'github-output.txt')
  const inventoryFile = path.join(tempRoot, 'change-inventory.json')
  const producerSha = '0123456789abcdef0123456789abcdef01234567'
  const renderedPaths = 'docs/README.md\npackages/hxhx-core/src/CompilerDriver.hx\n'
  fs.writeFileSync(pathsFile, renderedPaths)
  fs.writeFileSync(inventoryFile, `${JSON.stringify({
    schema: 'hxhx.qa-risk-change-inventory.v1',
    event: 'pull_request',
    complete: true,
    headSha: producerSha,
    eventBaseSha: 'f'.repeat(40),
    base: { kind: 'pull_request_merge_base', sha: 'f'.repeat(40), tag: null },
    changedPathCount: 2,
    changedPathsSha256: crypto.createHash('sha256').update(renderedPaths).digest('hex')
  }, null, 2)}\n`)
  execFileSync(process.execPath, [
    path.join(__dirname, 'qa-risk-classifier.js'),
    '--event', 'pull_request',
    '--paths-file', pathsFile,
    '--requested-tier', 'auto',
    '--producer-sha', producerSha,
    '--inventory-file', inventoryFile,
    '--repository', 'fullofcaffeine/hxhx',
    '--workflow', 'CI / Core PR Checks',
    '--run-id', '12345',
    '--run-attempt', '2',
    '--output', outputFile,
    '--github-output', githubOutput
  ], { stdio: ['ignore', 'pipe', 'inherit'] })

  const receipt = JSON.parse(fs.readFileSync(outputFile, 'utf8'))
  assert.strictEqual(receipt.tier, 'Q2')
  assert.strictEqual(receipt.producerSha, producerSha)
  assert.strictEqual(receipt.inventory.changedPathsSha256, crypto.createHash('sha256').update(renderedPaths).digest('hex'))
  assert.deepStrictEqual(receipt.source, {
    repository: 'fullofcaffeine/hxhx',
    workflow: 'CI / Core PR Checks',
    runId: 12345,
    runAttempt: 2
  })
  assert.match(fs.readFileSync(githubOutput, 'utf8'), /^run_q2=true$/m)
  assert.match(fs.readFileSync(githubOutput, 'utf8'), /^run_q3=false$/m)
  assert.match(fs.readFileSync(githubOutput, 'utf8'), /^run_reflaxe_portable_surface=false$/m)
  assert.match(fs.readFileSync(githubOutput, 'utf8'), /^run_reflaxe_self_compile=true$/m)
  assert.match(fs.readFileSync(githubOutput, 'utf8'), /^rebuild_macro_host_stage0=false$/m)
  assert.match(fs.readFileSync(githubOutput, 'utf8'), /^policy_sha256=[a-f0-9]{64}$/m)
} finally {
  fs.rmSync(tempRoot, { recursive: true, force: true })
}

// Surface-routing invariants: pure hxhx PRs at Q2 skip standalone reflaxe.ocaml
// portable fixtures, while reflaxe.ocaml, Q3, scheduled, empty, or unknown changes fail closed.
assert.strictEqual(
  needsReflaxePortableSurface(classify({ event: 'pull_request', changedPaths: ['packages/hxhx-core/src/TyperStage.hx', 'test/M14DemoTest.hx'] }, loaded)),
  false,
  'pure hxhx PR at Q2 must allow skipping standalone reflaxe.ocaml portable shards'
)
assert.strictEqual(
  needsReflaxePortableSurface(classify({ event: 'pull_request', changedPaths: ['packages/reflaxe.ocaml/src/reflaxe/ocaml/ast/OcamlExpr.hx'] }, loaded)),
  true,
  'reflaxe.ocaml PR must run portable shards'
)
assert.strictEqual(
  needsReflaxePortableSurface(classify({ event: 'pull_request', changedPaths: ['packages/hxhx/src/hxhx/NativeBackendPluginHostAbi.hx'] }, loaded)),
  true,
  'Q3 PR must always run portable shards'
)
assert.strictEqual(
  needsReflaxePortableSurface(classify({ event: 'schedule', changedPaths: ['packages/hxhx-core/src/TyperStage.hx'] }, loaded)),
  true,
  'scheduled run must always run portable shards'
)
assert.strictEqual(
  needsReflaxePortableSurface(classify({ event: 'pull_request', changedPaths: ['new-compiler-layer/Thing.hx'] }, loaded)),
  true,
  'unknown path must fail closed to running portable shards'
)
assert.strictEqual(
  needsMacroHostStage0Rebuild(classify({ event: 'pull_request', changedPaths: ['packages/hxhx-core/src/TyperStage.hx'] }, loaded)),
  false,
  'non-macro-host hxhx PR can reuse committed macro-host bootstrap_out'
)
assert.strictEqual(
  needsMacroHostStage0Rebuild(classify({ event: 'pull_request', changedPaths: ['packages/hxhx-macro-host/src/hxhxmacrohost/Main.hx'] }, loaded)),
  true,
  'macro-host source PR must rebuild macro host from stage0'
)
assert.strictEqual(
  needsMacroHostStage0Rebuild(classify({ event: 'pull_request', changedPaths: ['packages/hxhx-core/src/hxhxmacrohost/MacroContextWire.hx'] }, loaded)),
  true,
  'macro-host wire protocol PR must rebuild macro host from stage0'
)
assert.strictEqual(
  needsMacroHostStage0Rebuild(classify({ event: 'schedule', changedPaths: ['packages/hxhx-core/src/TyperStage.hx'] }, loaded)),
  true,
  'scheduled run must always rebuild macro host from stage0'
)

// Self-compile surface-routing invariants: pure test/doc/probe/oracle PRs at Q2
// skip the 60m stage0 emit, while compiler/reflaxe/build/Q3/scheduled/unknown fail closed.
for (const [label, options, expected] of [
  ['test-only Q2 PR', { event: 'pull_request', changedPaths: ['test/M14DemoTest.hx', 'docs/README.md'] }, false],
  ['probe/upstream-runner Q2 PR', { event: 'pull_request', changedPaths: ['scripts/hxhx/probe-gate1-lite-target.sh', 'scripts/hxhx/run-upstream-unit-macro-stage3-no-emit.sh'] }, false],
  ['oracle/stdlib-tooling Q2 PR', { event: 'pull_request', changedPaths: ['test/oracle/parse-baseline.json', 'scripts/stdlib/generate-portable-baseline-ocaml.js'] }, false],
  ['hxhx-core source Q2 PR', { event: 'pull_request', changedPaths: ['packages/hxhx-core/src/TyperStage.hx'] }, true],
  ['hxhx source Q2 PR', { event: 'pull_request', changedPaths: ['packages/hxhx/src/hxhx/Main.hx'] }, true],
  ['reflaxe.ocaml src Q2 PR', { event: 'pull_request', changedPaths: ['packages/reflaxe.ocaml/src/reflaxe/ocaml/ast/OcamlExpr.hx'] }, true],
  ['reflaxe.ocaml std Q2 PR', { event: 'pull_request', changedPaths: ['packages/reflaxe.ocaml/std/haxe/io/Bytes.hx'] }, true],
  ['build script PR', { event: 'pull_request', changedPaths: ['scripts/hxhx/regenerate-hxhx-bootstrap.sh'] }, true],
  ['Q3 PR', { event: 'pull_request', changedPaths: ['packages/hxhx/src/hxhx/NativeBackendPluginHostAbi.hx'] }, true],
  ['scheduled run', { event: 'schedule', changedPaths: ['test/M14DemoTest.hx'] }, true],
  ['unknown path', { event: 'pull_request', changedPaths: ['new-compiler-layer/Thing.hx'] }, true]
]) {
  assert.strictEqual(needsReflaxeSelfCompile(classify(options, loaded)), expected, `needsReflaxeSelfCompile(${label})`)
}

console.log('QA_RISK_CLASSIFIER_FIXTURES:PASS')

#!/usr/bin/env node
/**
 * Fixture tests for duration-weighted bin-packing, heavy-test spreading,
 * CLI `--list-only` determinism, duration-table validation, and CI Dune worker
 * capping in `scripts/test-m14-typed-inference-and-capture.js`.
 */

const assert = require('assert')
const childProcess = require('child_process')
const fs = require('fs')
const os = require('os')
const path = require('path')
const {
  DEFAULT_SHARD_COUNT,
  DEFAULT_WEIGHT_SECONDS,
  DURATION_TABLE_RELATIVE,
  DURATION_TABLE_SCHEMA,
  buildChildEnv,
  discoverTests,
  loadDurations,
  runTests,
  selectShard,
  testWeight
} = require('../test-m14-typed-inference-and-capture')

const repoRoot = path.resolve(__dirname, '../..')

function withTempFile(name, content, callback) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'm14-shard-fixture-'))
  try {
    const target = path.join(dir, name)
    fs.writeFileSync(target, content)
    return callback(target)
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

function checkRealPartitionAndHeavySpread() {
  const all = discoverTests(repoRoot)
  const durations = loadDurations(path.join(repoRoot, DURATION_TABLE_RELATIVE))
  assert.ok(durations.weights.size >= 30, `expected >= 30 weighted heavy tests, got ${durations.weights.size}`)

  const seen = new Set()
  const shards = []
  const loads = []
  for (let index = 1; index <= DEFAULT_SHARD_COUNT; index++) {
    const spec = `${index}/${DEFAULT_SHARD_COUNT}`
    const slice = selectShard(all, spec, durations)
    assert.ok(slice.length > 0, `shard ${spec} must be non-empty`)
    for (const item of slice) {
      assert.ok(!seen.has(item), `duplicate test across shards: ${item}`)
      seen.add(item)
    }
    shards.push(slice)
    loads.push(slice.reduce((sum, item) => sum + testWeight(item, durations), 0))
  }
  assert.strictEqual(seen.size, all.length, 'union of shards 1/6..6/6 must equal all discovered tests')
  assert.ok(
    Math.max(...loads) - Math.min(...loads) <= 20,
    `expected balanced shard weights within 20s, got loads=${JSON.stringify(loads)}`
  )

  const heaviest = [...all]
    .sort((left, right) => testWeight(right, durations) - testWeight(left, durations) || (left < right ? -1 : 1))
    .slice(0, DEFAULT_SHARD_COUNT)
  const heavyShardIndexes = new Set(heaviest.map(item => shards.findIndex(slice => slice.includes(item))))
  assert.strictEqual(
    heavyShardIndexes.size,
    DEFAULT_SHARD_COUNT,
    `top ${DEFAULT_SHARD_COUNT} heaviest tests must land on distinct shards`
  )
  const topTwelve = [...all]
    .sort((left, right) => testWeight(right, durations) - testWeight(left, durations) || (left < right ? -1 : 1))
    .slice(0, 12)
  for (let index = 0; index < shards.length; index++) {
    const heavyCount = shards[index].filter(item => topTwelve.includes(item)).length
    assert.ok(heavyCount <= 3, `shard ${index + 1}/${DEFAULT_SHARD_COUNT} accumulated ${heavyCount} of top-12 heavy tests`)
  }
}

function checkListOnlyDeterminism() {
  const runner = path.join(repoRoot, 'scripts/test-m14-typed-inference-and-capture.js')
  for (const spec of ['1/6', '4/6']) {
    const first = childProcess.spawnSync(process.execPath, [runner, '--shard', spec, '--list-only'], {
      cwd: repoRoot,
      encoding: 'utf8'
    })
    const second = childProcess.spawnSync(process.execPath, [runner, '--shard', spec, '--list'], {
      cwd: repoRoot,
      encoding: 'utf8'
    })
    assert.strictEqual(first.status, 0, `--list-only failed for ${spec}: ${first.stderr}`)
    assert.strictEqual(second.status, 0, `--list failed for ${spec}: ${second.stderr}`)
    assert.strictEqual(first.stdout, second.stdout, `--list-only and --list output must match for ${spec}`)
  }
}

function checkDurationTableValidationAndFallback() {
  const missing = loadDurations(path.join(os.tmpdir(), `nonexistent-${Date.now()}.json`))
  assert.strictEqual(missing.weights.size, 0)
  assert.strictEqual(missing.defaultWeight, DEFAULT_WEIGHT_SECONDS)

  // Equal weights must keep round-robin size balance (<= 1 difference).
  const synthetic = ['a.hxml', 'b.hxml', 'c.hxml', 'd.hxml', 'e.hxml', 'f.hxml', 'g.hxml']
  const equalSlices = [1, 2, 3].map(index => selectShard(synthetic, `${index}/3`, missing))
  assert.deepStrictEqual(equalSlices, [
    ['a.hxml', 'd.hxml', 'g.hxml'],
    ['b.hxml', 'e.hxml'],
    ['c.hxml', 'f.hxml']
  ])

  // Bad schema or non-positive weights must fail closed.
  withTempFile('bad-schema.json', JSON.stringify({ schema: 'wrong', defaultWeightSeconds: 5, tests: {} }), file => {
    assert.throws(() => loadDurations(file), /must be a hxhx\.m14-typed-inference-durations\.v1 table/)
  })
  withTempFile(
    'bad-weight.json',
    JSON.stringify({ schema: DURATION_TABLE_SCHEMA, defaultWeightSeconds: 5, tests: { 'test/a.hxml': 0 } }),
    file => {
      assert.throws(() => loadDurations(file), /must be a positive integer/)
    }
  )
  withTempFile(
    'dup-key.json',
    JSON.stringify({
      schema: DURATION_TABLE_SCHEMA,
      defaultWeightSeconds: 5,
      tests: { 'test/a.hxml': 10, 'test/./a.hxml': 20 }
    }),
    file => {
      assert.throws(() => loadDurations(file), /duplicate normalized/)
    }
  )
}

function checkCiDuneJobsCap() {
  const ciDefault = buildChildEnv({ CI: 'true', PATH: '/usr/bin' })
  assert.strictEqual(ciDefault.DUNE_JOBS, '1')
  assert.strictEqual(ciDefault.HXHX_DUNE_JOBS, '1')

  const ciExplicit = buildChildEnv({ CI: 'true', DUNE_JOBS: '2', HXHX_DUNE_JOBS: 'auto' })
  assert.strictEqual(ciExplicit.DUNE_JOBS, '2')
  assert.strictEqual(ciExplicit.HXHX_DUNE_JOBS, 'auto')

  const localEnv = buildChildEnv({ PATH: '/usr/bin' })
  assert.strictEqual(localEnv.DUNE_JOBS, undefined)
  assert.strictEqual(localEnv.HXHX_DUNE_JOBS, undefined)

  let observedEnv = null
  runTests(
    repoRoot,
    ['test/a.hxml'],
    { index: 1, count: 6 },
    (_cmd, _args, options) => {
      observedEnv = options.env
      return { status: 0 }
    },
    null,
    { CI: 'true' }
  )
  assert.strictEqual(observedEnv.DUNE_JOBS, '1')
  assert.strictEqual(observedEnv.HXHX_DUNE_JOBS, '1')
}

function runAll() {
  checkRealPartitionAndHeavySpread()
  checkListOnlyDeterminism()
  checkDurationTableValidationAndFallback()
  checkCiDuneJobsCap()
}

if (require.main === module) {
  runAll()
  console.log('M14_TYPED_INFERENCE_SHARD_FIXTURE:PASS')
}

module.exports = { runAll }

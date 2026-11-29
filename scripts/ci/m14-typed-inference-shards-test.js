#!/usr/bin/env node
/**
 * Contract tests for scripts/test-m14-typed-inference-and-capture.js.
 *
 * Verifies:
 * 1. Real repository discovery finds all legacy entries, sorts them
 *    deterministically, and partitions them across shards 1/3..3/3 with no
 *    drops, duplicates, or imbalance > 1.
 * 2. Drop-in `.hxml` files under `test/m14-typed-inference-suite/` merge cleanly
 *    with legacy `.sh` entries, ignore non-`.hxml` docs, and fail closed on
 *    missing files, duplicates, or malformed `haxe` lines.
 * 3. Execution stops immediately on non-zero exits, spawn errors, and signals.
 */

const assert = require('assert')
const childProcess = require('child_process')
const fs = require('fs')
const os = require('os')
const path = require('path')
const {
  DEFAULT_SHARD_COUNT,
  DROP_IN_DIR_RELATIVE,
  LEGACY_SCRIPT_RELATIVE,
  discoverTests,
  parseShardSpec,
  runTests,
  selectShard
} = require('../test-m14-typed-inference-and-capture')

const repoRoot = path.resolve(__dirname, '../..')

function writeTempRepo(files) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'm14-shards-test-'))
  for (const [relative, content] of Object.entries(files)) {
    const absolute = path.join(root, relative)
    fs.mkdirSync(path.dirname(absolute), { recursive: true })
    fs.writeFileSync(absolute, content)
  }
  return root
}

function checkRealRepositoryPartition() {
  const all = discoverTests(repoRoot)
  assert.ok(all.length >= 80, `expected at least 80 m14 tests, got ${all.length}`)

  const seen = new Set()
  const sizes = []
  for (let index = 1; index <= DEFAULT_SHARD_COUNT; index++) {
    const slice = selectShard(all, `${index}/${DEFAULT_SHARD_COUNT}`)
    assert.ok(slice.length > 0, `shard ${index}/${DEFAULT_SHARD_COUNT} must be non-empty`)
    sizes.push(slice.length)
    for (const item of slice) {
      assert.ok(!seen.has(item), `duplicate test across shards: ${item}`)
      seen.add(item)
    }

    const cli = childProcess.spawnSync(
      process.execPath,
      [path.join(repoRoot, 'scripts/test-m14-typed-inference-and-capture.js'), '--shard', `${index}/${DEFAULT_SHARD_COUNT}`, '--list'],
      { cwd: repoRoot, encoding: 'utf8' }
    )
    assert.strictEqual(cli.status, 0, `CLI --list failed for shard ${index}/${DEFAULT_SHARD_COUNT}: ${cli.stderr}`)
    const listed = cli.stdout.trim().split(/\r?\n/).filter(Boolean)
    assert.deepStrictEqual(listed, slice, `CLI --list disagreed with selectShard for ${index}/${DEFAULT_SHARD_COUNT}`)
  }

  assert.strictEqual(seen.size, all.length, 'union of shards must cover every discovered test')
  assert.ok(Math.max(...sizes) - Math.min(...sizes) <= 1, `shard sizes unbalanced: ${sizes.join(', ')}`)
}

function checkDropInAndValidation() {
  const repo = writeTempRepo({
    [LEGACY_SCRIPT_RELATIVE]: [
      '#!/usr/bin/env bash',
      'set -euxo pipefail',
      'haxe test/m14_zeta_test.hxml',
      'haxe test/m14_alpha_test.hxml'
    ].join('\n'),
    'test/m14_zeta_test.hxml': '--interp\n',
    'test/m14_alpha_test.hxml': '--interp\n',
    [`${DROP_IN_DIR_RELATIVE}/README.md`]: '# Drop-in tests\n',
    [`${DROP_IN_DIR_RELATIVE}/m14_mid_test.hxml`]: '--interp\n',
    [`${DROP_IN_DIR_RELATIVE}/m14_beta_test.hxml`]: '--interp\n'
  })
  const discovered = discoverTests(repo)
  assert.deepStrictEqual(discovered, [
    'test/m14-typed-inference-suite/m14_beta_test.hxml',
    'test/m14-typed-inference-suite/m14_mid_test.hxml',
    'test/m14_alpha_test.hxml',
    'test/m14_zeta_test.hxml'
  ])

  const missingRepo = writeTempRepo({
    [LEGACY_SCRIPT_RELATIVE]: 'haxe test/m14_missing_test.hxml\n'
  })
  assert.throws(() => discoverTests(missingRepo), /does not exist/)

  const dupRepo = writeTempRepo({
    [LEGACY_SCRIPT_RELATIVE]: 'haxe test/m14_a_test.hxml\nhaxe test/m14_a_test.hxml\n',
    'test/m14_a_test.hxml': '--interp\n'
  })
  assert.throws(() => discoverTests(dupRepo), /duplicate test entry/)

  const badLineRepo = writeTempRepo({
    [LEGACY_SCRIPT_RELATIVE]: 'haxe test/m14_a_test.hxml -D extra\n',
    'test/m14_a_test.hxml': '--interp\n'
  })
  assert.throws(() => discoverTests(badLineRepo), /expected "haxe <path>\.hxml"/)
}

function checkShardSpecValidation() {
  assert.deepStrictEqual(parseShardSpec('1/3'), { index: 1, count: 3 })
  assert.deepStrictEqual(parseShardSpec('3/3'), { index: 3, count: 3 })
  for (const invalid of ['0/3', '4/3', '1/0', 'abc', '1/2/3', '']) {
    assert.throws(() => parseShardSpec(invalid), /invalid --shard/, `expected ${invalid} to fail`)
  }
}

function checkFailClosedExecution() {
  const ran = []
  runTests(repoRoot, ['test/a.hxml', 'test/b.hxml'], { index: 1, count: 3 }, (cmd, args) => {
    assert.strictEqual(cmd, 'haxe')
    ran.push(args[0])
    return { status: 0 }
  })
  assert.deepStrictEqual(ran, ['test/a.hxml', 'test/b.hxml'])

  const stoppedOnExit = []
  assert.throws(
    () => runTests(repoRoot, ['test/a.hxml', 'test/b.hxml'], { index: 1, count: 3 }, (_cmd, args) => {
      stoppedOnExit.push(args[0])
      return { status: 2 }
    }),
    /failed with exit 2/
  )
  assert.deepStrictEqual(stoppedOnExit, ['test/a.hxml'])

  assert.throws(
    () => runTests(repoRoot, ['test/a.hxml'], null, () => ({ status: null, signal: 'SIGKILL' })),
    /terminated by signal SIGKILL/
  )

  assert.throws(
    () => runTests(repoRoot, ['test/a.hxml'], null, () => ({ error: new Error('ENOENT') })),
    /could not start/
  )
}

checkRealRepositoryPartition()
checkDropInAndValidation()
checkShardSpecValidation()
checkFailClosedExecution()

console.log('M14_TYPED_INFERENCE_SHARDS_CONTRACT:PASS')

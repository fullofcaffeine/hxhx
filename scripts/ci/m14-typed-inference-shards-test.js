#!/usr/bin/env node
/**
 * Contract tests for scripts/test-m14-typed-inference-and-capture.js.
 *
 * Verifies:
 * 1. Real repository discovery finds all legacy entries, sorts them
 *    deterministically, and duration-balances them across shards 1/6..6/6 with
 *    no drops or duplicates.
 * 2. Repository wiring in `package.json`, `scripts/ci/core-test-shards.json`,
 *    and `.github/workflows/ci.yml` keeps `--shard 1/6..6/6`, the two parallel
 *    CI jobs (`compiler-focused-m14-inference-1` and `-2`), and
 *    `command_timeout_seconds: "900"` locked together.
 * 3. Drop-in `.hxml` files under `test/m14-typed-inference-suite/` merge cleanly
 *    with legacy `.sh` entries, ignore non-`.hxml` docs, and fail closed on
 *    subdirectories, missing files, path traversal, duplicates, or unexpected
 *    legacy shell lines.
 * 4. Execution stops immediately on non-zero exits, spawn errors, and signals.
 */

const assert = require('assert')
const childProcess = require('child_process')
const fs = require('fs')
const os = require('os')
const path = require('path')
const {
  DEFAULT_SHARD_COUNT,
  DROP_IN_DIR_RELATIVE,
  DURATION_TABLE_RELATIVE,
  LEGACY_SCRIPT_RELATIVE,
  discoverTests,
  loadDurations,
  main,
  parseArgs,
  parseShardSpec,
  runTests,
  selectShard,
  testWeight
} = require('../test-m14-typed-inference-and-capture')
const shardFixtureTest = require('./m14-typed-inference-shard-fixture-test')

const repoRoot = path.resolve(__dirname, '../..')

function withTempRepo(files, callback) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'm14-shards-test-'))
  try {
    for (const [relative, content] of Object.entries(files)) {
      const absolute = path.join(root, relative)
      fs.mkdirSync(path.dirname(absolute), { recursive: true })
      fs.writeFileSync(absolute, content)
    }
    return callback(root)
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
}

function checkRealRepositoryPartition() {
  const all = discoverTests(repoRoot)
  assert.ok(all.length >= 80, `expected at least 80 m14 tests, got ${all.length}`)

  const durations = loadDurations(path.join(repoRoot, DURATION_TABLE_RELATIVE))
  const seen = new Set()
  const loads = []
  for (let index = 1; index <= DEFAULT_SHARD_COUNT; index++) {
    const slice = selectShard(all, `${index}/${DEFAULT_SHARD_COUNT}`, durations)
    assert.ok(slice.length > 0, `shard ${index}/${DEFAULT_SHARD_COUNT} must be non-empty`)
    loads.push(slice.reduce((sum, item) => sum + testWeight(item, durations), 0))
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
  assert.ok(Math.max(...loads) - Math.min(...loads) <= 20, `shard duration weights unbalanced: ${loads.join(', ')}`)
}

function checkRepositoryWiring() {
  const pkg = JSON.parse(fs.readFileSync(path.join(repoRoot, 'package.json'), 'utf8'))
  const expectedCommands = []
  for (let index = 1; index <= DEFAULT_SHARD_COUNT; index++) {
    const scriptName = `test:m14:typed-inference-and-capture:${index}`
    const expectedScript = `node scripts/test-m14-typed-inference-and-capture.js --shard ${index}/${DEFAULT_SHARD_COUNT}`
    assert.strictEqual(
      pkg.scripts[scriptName],
      expectedScript,
      `package.json script ${scriptName} must stay pinned to ${expectedScript}`
    )
    expectedCommands.push(`npm run ${scriptName}`)
  }
  assert.strictEqual(
    pkg.scripts['test:m14:typed-inference-and-capture'],
    expectedCommands.join(' && '),
    'aggregate test:m14:typed-inference-and-capture script must chain all shard scripts in order'
  )

  const shardPlan = JSON.parse(fs.readFileSync(path.join(repoRoot, 'scripts/ci/core-test-shards.json'), 'utf8'))
  const expectedJobs = [
    { id: 'compiler-focused-m14-inference-1', scripts: expectedCommands.slice(0, 3).map(c => c.replace(/^npm run /, '')) },
    { id: 'compiler-focused-m14-inference-2', scripts: expectedCommands.slice(3, 6).map(c => c.replace(/^npm run /, '')) }
  ]
  const ciWorkflow = fs.readFileSync(path.join(repoRoot, '.github/workflows/ci.yml'), 'utf8')
  for (const job of expectedJobs) {
    const m14Shard = shardPlan.shards.find(shard => shard.id === job.id)
    assert.ok(m14Shard, `core-test-shards.json must define ${job.id}`)
    const assignedScripts = Object.entries(shardPlan.assignments)
      .filter(([, shardId]) => shardId === job.id)
      .map(([scriptName]) => scriptName)
    assert.deepStrictEqual(
      assignedScripts,
      job.scripts,
      `${job.id} must own exact ordered m14 shard scripts`
    )
    const shardBlock = ciWorkflow.match(
      new RegExp(`- shard:\\s*${job.id}\\b[\\s\\S]*?(?=\\n\\s*- shard:|\\n\\s*exclude:|\\n\\s*steps:)`)
    )
    assert.ok(shardBlock, `ci.yml must include matrix entry for ${job.id}`)
    assert.match(shardBlock[0], /timeout_minutes:\s*40\b/, `${job.id} must keep timeout_minutes: 40`)
    assert.match(
      shardBlock[0],
      /command_timeout_seconds:\s*"900"/,
      `${job.id} must keep command_timeout_seconds: "900"`
    )
  }
}

function checkDropInAndValidation() {
  withTempRepo(
    {
      [LEGACY_SCRIPT_RELATIVE]: [
        '#!/usr/bin/env bash',
        'set -euxo pipefail',
        'cd "$(dirname "${BASH_SOURCE[0]}")/.."',
        'haxe test/m14_zeta_test.hxml',
        'haxe\ttest/m14_tab_test.hxml',
        'haxe test/m14_alpha_test.hxml'
      ].join('\n'),
      'test/m14_zeta_test.hxml': '--interp\n',
      'test/m14_tab_test.hxml': '--interp\n',
      'test/m14_alpha_test.hxml': '--interp\n',
      [`${DROP_IN_DIR_RELATIVE}/README.md`]: '# Drop-in tests\n',
      [`${DROP_IN_DIR_RELATIVE}/m14_mid_test.hxml`]: '--interp\n',
      [`${DROP_IN_DIR_RELATIVE}/m14_beta_test.hxml`]: '--interp\n'
    },
    repo => {
      const discovered = discoverTests(repo)
      assert.deepStrictEqual(discovered, [
        'test/m14-typed-inference-suite/m14_beta_test.hxml',
        'test/m14-typed-inference-suite/m14_mid_test.hxml',
        'test/m14_alpha_test.hxml',
        'test/m14_tab_test.hxml',
        'test/m14_zeta_test.hxml'
      ])
      assert.throws(() => main(['--shard', '10/10', '--list'], repo), /selected zero tests/)
    }
  )

  withTempRepo({ [LEGACY_SCRIPT_RELATIVE]: 'haxe test/m14_missing_test.hxml\n' }, repo => {
    assert.throws(() => discoverTests(repo), /does not exist/)
  })

  withTempRepo(
    {
      [LEGACY_SCRIPT_RELATIVE]: 'haxe test/m14_a_test.hxml\nhaxe test/m14_a_test.hxml\n',
      'test/m14_a_test.hxml': '--interp\n'
    },
    repo => {
      assert.throws(() => discoverTests(repo), /duplicate test entry/)
    }
  )

  for (const badLine of [
    'haxe test/m14_a_test.hxml -D extra',
    'FOO=1 haxe test/m14_a_test.hxml',
    'npx haxe test/m14_a_test.hxml',
    'hxae test/m14_a_test.hxml'
  ]) {
    withTempRepo(
      {
        [LEGACY_SCRIPT_RELATIVE]: `${badLine}\n`,
        'test/m14_a_test.hxml': '--interp\n'
      },
      repo => {
        assert.throws(() => discoverTests(repo), /expected "haxe <path>\.hxml"/, `expected ${badLine} to fail closed`)
      }
    )
  }

  for (const escapingPath of ['../outside.hxml', '/abs/outside.hxml']) {
    withTempRepo({ [LEGACY_SCRIPT_RELATIVE]: `haxe ${escapingPath}\n` }, repo => {
      assert.throws(() => discoverTests(repo), /escapes repository root/, `expected ${escapingPath} to fail closed`)
    })
  }

  withTempRepo(
    {
      [LEGACY_SCRIPT_RELATIVE]: 'haxe test/m14_a_test.hxml\n',
      'test/m14_a_test.hxml': '--interp\n',
      [`${DROP_IN_DIR_RELATIVE}/nested/m14_hidden_test.hxml`]: '--interp\n'
    },
    repo => {
      assert.throws(() => discoverTests(repo), /subdirectories are not supported/)
    }
  )
}

function checkShardSpecValidation() {
  assert.deepStrictEqual(parseShardSpec('1/3'), { index: 1, count: 3 })
  assert.deepStrictEqual(parseShardSpec('3/3'), { index: 3, count: 3 })
  for (const invalid of ['0/3', '4/3', '1/0', 'abc', '1/2/3', '']) {
    assert.throws(() => parseShardSpec(invalid), /invalid --shard/, `expected ${invalid} to fail`)
  }
  for (const invalidObj of [{ index: 0, count: 3 }, { index: 4, count: 3 }, { index: 1.5, count: 3 }]) {
    assert.throws(() => selectShard(['a.hxml'], invalidObj), /invalid --shard object/)
  }
  assert.throws(() => parseArgs(['--shard']), /requires a "<index>\/<count>" value/)
  assert.throws(() => parseArgs(['--shard', '1/3', '--shard', '2/3']), /duplicate --shard/)
  assert.throws(() => parseArgs(['--unknown']), /unknown argument/)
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
checkRepositoryWiring()
checkDropInAndValidation()
checkShardSpecValidation()
checkFailClosedExecution()
shardFixtureTest.runAll()

console.log('M14_TYPED_INFERENCE_SHARDS_CONTRACT:PASS')

#!/usr/bin/env node
/**
 * Runs the M14 typed-inference, parser, and macro-syntax regression suite,
 * either as a whole or as one deterministic duration-balanced shard (`--shard k/n`).
 *
 * Why this exists:
 * Running all tests in one shell script or using unweighted `index % n` sharding
 * clustered heavy Dune/macro-plugin tests onto a single shard and crossed CI's
 * 900-second per-command timeout (`CORE_TEST_COMMAND_TIMEOUT_SECONDS`). Keeping
 * every PR editing one shared shell list also caused constant merge conflicts.
 *
 * How tests are discovered and balanced:
 * 1. Legacy entries (`haxe test/m14_*.hxml`) are read directly from
 *    `scripts/test-m14-typed-inference-and-capture.sh`, left intact so in-flight
 *    pull requests merge cleanly without rewriting their test list.
 * 2. New tests can be dropped into `test/m14-typed-inference-suite/*.hxml` (one
 *    file per test, zero edits to shared files).
 * 3. `scripts/ci/m14-typed-inference-durations.json` records CI-measured weights
 *    for slow tests; `--shard k/n` bin-packs heaviest-first onto the lightest
 *    shard (ties by ASCII path and lowest shard index), guaranteeing an exact,
 *    disjoint partition across shards `1/n..n/n`.
 * 4. Under `CI=true`, unset `DUNE_JOBS` and `HXHX_DUNE_JOBS` default to `1` so
 *    two concurrent shards on a 2-vCPU CI runner do not oversubscribe Dune.
 *
 * Why each test runs in a fresh `haxe` process (not `haxe --wait`/`--connect`):
 * Empirical testing against Haxe 4.3.7 `--wait` showed two blockers for `--interp`
 * M14 tests: (a) `sys.io.Process.stdout.readAll()` throws `haxe.io.Error.Blocked`
 * under the compilation server (`m14_macro_block_syntax_test.hxml`; 112/147 tests
 * spawn child processes), and (b) mixed `-cp`/`-D` contexts (12 distinct sets)
 * plus eval heap retention made `--connect` 41% slower than cold runs while
 * sharing mutable process env across tests.
 *
 * Invariants:
 * - Discovery is fail-closed: missing `.hxml` files, malformed `haxe` lines in
 *   the legacy script, or duplicate test paths throw immediately.
 * - Execution stops on the first non-zero exit code, spawn error, or signal.
 */

const childProcess = require('child_process')
const fs = require('fs')
const path = require('path')

const LEGACY_SCRIPT_RELATIVE = 'scripts/test-m14-typed-inference-and-capture.sh'
const DROP_IN_DIR_RELATIVE = 'test/m14-typed-inference-suite'
const DURATION_TABLE_RELATIVE = 'scripts/ci/m14-typed-inference-durations.json'
const DURATION_TABLE_SCHEMA = 'hxhx.m14-typed-inference-durations.v1'
const DEFAULT_WEIGHT_SECONDS = 5
const DEFAULT_REPO_ROOT = path.resolve(__dirname, '..')
const DEFAULT_SHARD_COUNT = 6
const LEGACY_PREAMBLE_PATTERNS = [/^set\s+/, /^cd\s+/]

function fail(message) {
  throw new Error(message)
}

function asciiCompare(left, right) {
  if (left < right) return -1
  if (left > right) return 1
  return 0
}

function isFile(repoRoot, relativePath) {
  try {
    return fs.statSync(path.join(repoRoot, relativePath)).isFile()
  } catch (error) {
    return false
  }
}

/**
 * Parses `haxe <path>.hxml` entries from the legacy bash script.
 * Only allows the shell preamble (`set ...` and `cd ...`); fails closed on any
 * other non-comment, non-blank line so typos or prefixed commands cannot be
 * silently skipped.
 */
function parseLegacyScriptEntries(scriptText, sourceLabel = LEGACY_SCRIPT_RELATIVE) {
  const entries = []
  const lines = scriptText.split(/\r?\n/)
  for (let index = 0; index < lines.length; index++) {
    const trimmed = lines[index].trim()
    if (!trimmed || trimmed.startsWith('#')) continue
    if (LEGACY_PREAMBLE_PATTERNS.some(pattern => pattern.test(trimmed))) continue
    const match = trimmed.match(/^haxe\s+([A-Za-z0-9_./-]+\.hxml)$/)
    if (!match) {
      fail(`${sourceLabel}:${index + 1}: expected "haxe <path>.hxml", got ${JSON.stringify(trimmed)}`)
    }
    entries.push(path.posix.normalize(match[1]))
  }
  return entries
}

/**
 * Discovers all M14 typed-inference suite `.hxml` files from both the legacy
 * shell script and the flat drop-in directory, validates uniqueness, file type,
 * and existence, and returns a deterministically sorted array of repo-relative
 * paths.
 */
function discoverTests(repoRoot = DEFAULT_REPO_ROOT) {
  const discovered = []
  const seen = new Set()

  const addEntry = (relativePath, origin) => {
    const normalized = path.posix.normalize(relativePath)
    if (normalized.startsWith('..') || path.posix.isAbsolute(normalized)) {
      fail(`${origin}: test path escapes repository root: ${relativePath}`)
    }
    if (seen.has(normalized)) {
      fail(`${origin}: duplicate test entry: ${normalized}`)
    }
    if (!isFile(repoRoot, normalized)) {
      fail(`${origin}: test file does not exist: ${normalized}`)
    }
    seen.add(normalized)
    discovered.push(normalized)
  }

  const legacyAbsolute = path.join(repoRoot, LEGACY_SCRIPT_RELATIVE)
  if (!fs.existsSync(legacyAbsolute)) {
    fail(`missing legacy test list: ${LEGACY_SCRIPT_RELATIVE}`)
  }
  const legacyEntries = parseLegacyScriptEntries(fs.readFileSync(legacyAbsolute, 'utf8'), LEGACY_SCRIPT_RELATIVE)
  for (const entry of legacyEntries) addEntry(entry, LEGACY_SCRIPT_RELATIVE)

  const dropInAbsolute = path.join(repoRoot, DROP_IN_DIR_RELATIVE)
  if (fs.existsSync(dropInAbsolute)) {
    const dirEntries = fs.readdirSync(dropInAbsolute, { withFileTypes: true })
    dirEntries.sort((a, b) => asciiCompare(a.name, b.name))
    for (const entry of dirEntries) {
      const relative = `${DROP_IN_DIR_RELATIVE}/${entry.name}`
      let stat
      try {
        stat = fs.statSync(path.join(repoRoot, relative))
      } catch (error) {
        fail(`${DROP_IN_DIR_RELATIVE}: unreadable entry ${relative}: ${error.message}`)
      }
      if (stat.isDirectory()) {
        fail(
          `${DROP_IN_DIR_RELATIVE}: subdirectories are not supported (${relative}); place .hxml files directly in ${DROP_IN_DIR_RELATIVE}/`
        )
      }
      if (!entry.name.endsWith('.hxml')) continue
      if (!stat.isFile()) {
        fail(`${DROP_IN_DIR_RELATIVE}: expected regular file for ${relative}`)
      }
      addEntry(relative, DROP_IN_DIR_RELATIVE)
    }
  }

  if (discovered.length === 0) {
    fail('discovered zero M14 typed-inference tests')
  }
  discovered.sort(asciiCompare)
  return discovered
}

/** Validates and parses a 1-based `<index>/<count>` shard selector. */
function parseShardSpec(spec) {
  if (typeof spec !== 'string') fail('shard spec must be a string in "<index>/<count>" form')
  const match = spec.match(/^([1-9][0-9]*)\/([1-9][0-9]*)$/)
  if (!match) fail(`invalid --shard value ${JSON.stringify(spec)}; expected "<index>/<count>" such as "1/3"`)
  const index = Number(match[1])
  const count = Number(match[2])
  if (index > count) fail(`invalid --shard value ${JSON.stringify(spec)}: index ${index} exceeds count ${count}`)
  return { index, count }
}

/** Validates a parsed `{ index, count }` shard object or parses a string spec. */
function normalizeShardSpec(shardSpec) {
  if (typeof shardSpec === 'string') return parseShardSpec(shardSpec)
  if (
    !shardSpec ||
    typeof shardSpec !== 'object' ||
    !Number.isInteger(shardSpec.index) ||
    !Number.isInteger(shardSpec.count) ||
    shardSpec.index < 1 ||
    shardSpec.count < 1 ||
    shardSpec.index > shardSpec.count
  ) {
    fail(`invalid --shard object ${JSON.stringify(shardSpec)}; expected positive integers with index <= count`)
  }
  return { index: shardSpec.index, count: shardSpec.count }
}

/**
 * Loads recorded M14 test duration weights. Any test absent from the table
 * receives `defaultWeightSeconds` (never dropped). Missing files fall back to
 * equal weights so isolated temporary-repository tests stay self-contained.
 */
function loadDurations(file = path.join(DEFAULT_REPO_ROOT, DURATION_TABLE_RELATIVE)) {
  if (!fs.existsSync(file)) {
    return { weights: new Map(), defaultWeight: DEFAULT_WEIGHT_SECONDS }
  }
  const table = JSON.parse(fs.readFileSync(file, 'utf8'))
  if (
    !table ||
    typeof table !== 'object' ||
    table.schema !== DURATION_TABLE_SCHEMA ||
    !Number.isInteger(table.defaultWeightSeconds) ||
    table.defaultWeightSeconds <= 0 ||
    !table.tests ||
    typeof table.tests !== 'object' ||
    Array.isArray(table.tests)
  ) {
    fail(`${file} must be a ${DURATION_TABLE_SCHEMA} table with positive integer defaultWeightSeconds and tests map`)
  }
  const weights = new Map()
  for (const [rawName, seconds] of Object.entries(table.tests)) {
    const normalized = path.posix.normalize(rawName)
    if (!Number.isInteger(seconds) || seconds <= 0) {
      fail(`m14 test duration for ${rawName} must be a positive integer, got: ${seconds}`)
    }
    if (weights.has(normalized)) {
      fail(`duplicate normalized m14 test duration entry: ${normalized}`)
    }
    weights.set(normalized, seconds)
  }
  return { weights, defaultWeight: table.defaultWeightSeconds }
}

/** Returns the positive integer duration weight assigned to a single test path. */
function testWeight(hxmlPath, durations) {
  if (durations && durations.weights && durations.weights.has(hxmlPath)) {
    return durations.weights.get(hxmlPath)
  }
  if (durations && Number.isInteger(durations.defaultWeight) && durations.defaultWeight > 0) {
    return durations.defaultWeight
  }
  return DEFAULT_WEIGHT_SECONDS
}

/**
 * Partitions tests across `count` shards by greedy heaviest-first bin-packing
 * without omissions or overlap. Ties break deterministically by ASCII path and
 * lowest shard index. With equal weights this matches `position % count`.
 */
function selectShard(tests, shardSpec, durations = loadDurations()) {
  if (!shardSpec) return [...tests]
  const { index, count } = normalizeShardSpec(shardSpec)
  const order = [...tests].sort(
    (left, right) => testWeight(right, durations) - testWeight(left, durations) || asciiCompare(left, right)
  )
  const loads = new Array(count).fill(0)
  const assigned = Array.from({ length: count }, () => [])
  for (const name of order) {
    let target = 0
    for (let shardIndex = 1; shardIndex < count; shardIndex++) {
      if (loads[shardIndex] < loads[target]) target = shardIndex
    }
    loads[target] += testWeight(name, durations)
    assigned[target].push(name)
  }
  return assigned[index - 1]
}

/**
 * Caps Dune worker parallelism to 1 under CI when not explicitly configured,
 * preventing two concurrent M14 shards on a 2-vCPU runner from oversubscribing.
 */
function buildChildEnv(baseEnv = process.env) {
  const env = { ...baseEnv }
  if (env.CI === 'true') {
    if (!env.DUNE_JOBS) env.DUNE_JOBS = '1'
    if (!env.HXHX_DUNE_JOBS) env.HXHX_DUNE_JOBS = '1'
  }
  return env
}

function parseArgs(argv) {
  let listOnly = false
  let shard = null
  for (let index = 0; index < argv.length; index++) {
    const arg = argv[index]
    if (arg === '--list' || arg === '--list-only') {
      listOnly = true
    } else if (arg === '--shard') {
      if (shard !== null) fail('duplicate --shard argument')
      const value = argv[++index]
      if (!value) fail('--shard requires a "<index>/<count>" value')
      shard = parseShardSpec(value)
    } else {
      fail(`unknown argument: ${arg}`)
    }
  }
  return { listOnly, shard }
}

function runTests(repoRoot, selected, shard, spawnSyncImpl = childProcess.spawnSync, durations = null, baseEnv = process.env) {
  const label = shard ? `${shard.index}/${shard.count}` : 'all'
  const hasExplicitDuneJobs = Boolean(baseEnv && baseEnv.DUNE_JOBS)
  const ciCapped = Boolean(baseEnv && baseEnv.CI === 'true' && !hasExplicitDuneJobs)
  const duneJobsMode = ciCapped ? 'ci-1' : (hasExplicitDuneJobs ? 'custom' : 'default')
  const childEnv = buildChildEnv(baseEnv)
  const suiteStartedAt = Date.now()
  const recordedSuffix = durations
    ? ` recorded_seconds=${selected.reduce((sum, name) => sum + testWeight(name, durations), 0)}`
    : ''
  console.log(
    `[m14-typed-inference] START shard=${label} tests=${selected.length}${recordedSuffix} dune_jobs_mode=${duneJobsMode}`
  )
  for (let index = 0; index < selected.length; index++) {
    const hxmlPath = selected[index]
    const startedAt = Date.now()
    console.log(`+ haxe ${hxmlPath}`)
    const result = spawnSyncImpl('haxe', [hxmlPath], {
      cwd: repoRoot,
      env: childEnv,
      shell: process.platform === 'win32',
      stdio: 'inherit'
    })
    const elapsedSeconds = ((Date.now() - startedAt) / 1000).toFixed(2)
    if (result.error) {
      fail(`${hxmlPath} could not start after ${elapsedSeconds}s: ${result.error.message}`)
    }
    if (result.signal) {
      fail(`${hxmlPath} terminated by signal ${result.signal} after ${elapsedSeconds}s`)
    }
    if (result.status !== 0) {
      fail(`${hxmlPath} failed with exit ${result.status} after ${elapsedSeconds}s`)
    }
    console.log(`[m14-typed-inference] PASS (${index + 1}/${selected.length}) ${hxmlPath} elapsed=${elapsedSeconds}s`)
  }
  const totalSeconds = ((Date.now() - suiteStartedAt) / 1000).toFixed(2)
  console.log(`[m14-typed-inference] PASS shard=${label} tests=${selected.length} elapsed=${totalSeconds}s`)
}

function main(argv = process.argv.slice(2), repoRoot = DEFAULT_REPO_ROOT) {
  const { listOnly, shard } = parseArgs(argv)
  const tests = discoverTests(repoRoot)
  const durations = loadDurations(path.join(repoRoot, DURATION_TABLE_RELATIVE))
  const selected = selectShard(tests, shard, durations)
  if (selected.length === 0) {
    fail(`shard ${shard ? `${shard.index}/${shard.count}` : 'all'} selected zero tests`)
  }
  if (listOnly) {
    for (const hxmlPath of selected) console.log(hxmlPath)
    return
  }
  runTests(repoRoot, selected, shard, childProcess.spawnSync, durations)
}

if (require.main === module) {
  try {
    main()
  } catch (error) {
    console.error(`[m14-typed-inference] ERROR: ${error.message}`)
    process.exitCode = 1
  }
}

module.exports = {
  DEFAULT_REPO_ROOT,
  DEFAULT_SHARD_COUNT,
  DEFAULT_WEIGHT_SECONDS,
  DROP_IN_DIR_RELATIVE,
  DURATION_TABLE_RELATIVE,
  DURATION_TABLE_SCHEMA,
  LEGACY_SCRIPT_RELATIVE,
  buildChildEnv,
  discoverTests,
  loadDurations,
  main,
  normalizeShardSpec,
  parseArgs,
  parseLegacyScriptEntries,
  parseShardSpec,
  runTests,
  selectShard,
  testWeight
}

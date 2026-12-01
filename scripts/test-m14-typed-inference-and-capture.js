#!/usr/bin/env node
/**
 * Runs the M14 typed-inference, parser, and macro-syntax regression suite,
 * either as a whole or as one deterministic round-robin shard (`--shard k/n`).
 *
 * Why this exists:
 * Running all ~89 tests in a single shell script crossed CI's 900-second
 * per-command timeout (`CORE_TEST_COMMAND_TIMEOUT_SECONDS`), breaking nightly
 * `main` runs and blocking PR merges (bead `haxe_ocaml-buhae`). Keeping every
 * PR editing one shared shell list also caused constant merge conflicts.
 *
 * How tests are discovered:
 * 1. Legacy entries (`haxe test/m14_*.hxml`) are read directly from
 *    `scripts/test-m14-typed-inference-and-capture.sh`, left intact so in-flight
 *    pull requests merge cleanly without rewriting their test list.
 * 2. New tests can be dropped into `test/m14-typed-inference-suite/*.hxml` (one
 *    file per test, zero edits to shared files).
 *
 * Invariants:
 * - Discovery is fail-closed: missing `.hxml` files, malformed `haxe` lines in
 *   the legacy script, or duplicate test paths throw immediately.
 * - The combined list is sorted by ASCII code point (never locale-dependent),
 *   and `--shard k/n` selects entries where `index % n === k - 1`, guaranteeing
 *   an exact, disjoint partition across shards `1/n..n/n`.
 * - Execution stops on the first non-zero exit code, spawn error, or signal.
 */

const childProcess = require('child_process')
const fs = require('fs')
const path = require('path')

const LEGACY_SCRIPT_RELATIVE = 'scripts/test-m14-typed-inference-and-capture.sh'
const DROP_IN_DIR_RELATIVE = 'test/m14-typed-inference-suite'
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

/** Returns the deterministic round-robin slice for a shard spec (or all tests when null). */
function selectShard(tests, shardSpec) {
  if (!shardSpec) return [...tests]
  const { index, count } = normalizeShardSpec(shardSpec)
  return tests.filter((_, position) => (position % count) === (index - 1))
}

function parseArgs(argv) {
  let listOnly = false
  let shard = null
  for (let index = 0; index < argv.length; index++) {
    const arg = argv[index]
    if (arg === '--list') {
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

function runTests(repoRoot, selected, shard, spawnSyncImpl = childProcess.spawnSync) {
  const label = shard ? `${shard.index}/${shard.count}` : 'all'
  const suiteStartedAt = Date.now()
  console.log(`[m14-typed-inference] START shard=${label} tests=${selected.length}`)
  for (let index = 0; index < selected.length; index++) {
    const hxmlPath = selected[index]
    const startedAt = Date.now()
    console.log(`+ haxe ${hxmlPath}`)
    const result = spawnSyncImpl('haxe', [hxmlPath], {
      cwd: repoRoot,
      env: process.env,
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
  const selected = selectShard(tests, shard)
  if (selected.length === 0) {
    fail(`shard ${shard ? `${shard.index}/${shard.count}` : 'all'} selected zero tests`)
  }
  if (listOnly) {
    for (const hxmlPath of selected) console.log(hxmlPath)
    return
  }
  runTests(repoRoot, selected, shard)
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
  DROP_IN_DIR_RELATIVE,
  LEGACY_SCRIPT_RELATIVE,
  discoverTests,
  main,
  normalizeShardSpec,
  parseArgs,
  parseLegacyScriptEntries,
  parseShardSpec,
  runTests,
  selectShard
}

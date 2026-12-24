#!/usr/bin/env node
'use strict'

/**
 * Frontend typed oracle: compare how hxhx and upstream Haxe 4.3.7 type the same Haxe modules.
 *
 * Why
 *   Milestone B1 of docs/00-project/ARCHITECTURE_REVIEW_2026_11_16.md (bead haxe_ocaml-7cxgt) needs a
 *   direct measure of typing parity next to the parse oracle. This first version compares method
 *   signatures after typing: parameter names, optional flags, and types, and the return type, with
 *   inferred types filled in.
 *
 * How
 *   1. Upstream Haxe compiles the corpus for the interp target with a macro
 *      (scripts/oracle/upstream/TypedOracleUpstream.hx) that records each typed method signature.
 *   2. hxhx-core, under `haxe --run`, parses and types the same modules with the same defines
 *      (scripts/oracle/TypedOracleHxhx.hx).
 *   3. Both sides print types in one canonical form; see the two Haxe files for the rules.
 *
 * Usage
 *   node scripts/oracle/typed-oracle.js [--out DIR] [--package PKG]... [--exclude MODULE]... [--check-baseline] [--no-heavy-lease] [--dry-run-lease]
 *   Prints `TYPED_ORACLE: ...` and writes report.json and mismatches.txt to DIR.
 *   Acquires the cross-repo cooperative heavy-run lease (`haxe-family.heavy-run-lease.v1`, default
 *   `HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_GIB=6`) around the heavy full-stdlib `haxe` executions
 *   unless running in CI, nested inside an active lease (`HXHX_HEAVY_RUN_LEASE_HELD=1` or inherited
 *   lease owner PID), or skipped via `--no-heavy-lease` / `HXHX_ORACLE_NO_HEAVY_LEASE=1`.
 */

const fs = require('fs')
const os = require('os')
const path = require('path')
const {
  DEFAULT_ORACLE_MIN_AVAILABLE_MEMORY_GIB,
  HeavyLeaseExitError,
  checkAvailableMemory,
  isCiEnvironment,
  resolveHeavyLeaseConfig,
  run,
  runDryRunLease: runSharedDryRunLease,
  withOracleHeavyLease: withSharedOracleHeavyLease
} = require('./parse-oracle.js')

const root = path.resolve(__dirname, '../..')
const ORACLE_LABEL = 'typed-oracle'

function printUsage() {
  console.log(
    'Usage: node scripts/oracle/typed-oracle.js [--out DIR] [--package PKG]... [--exclude MODULE]... [--check-baseline] [--no-heavy-lease] [--dry-run-lease]'
  )
}

function parseArgs(argv, env = process.env) {
  const options = {
    out: path.join(root, '.tmp/typed-oracle'),
    packages: [],
    excludes: [],
    haxe: env.HAXE_BIN || 'haxe',
    checkBaseline: false,
    noHeavyLease: false,
    dryRunLease: false,
    help: false
  }
  for (let index = 0; index < argv.length; index++) {
    const arg = argv[index]
    const next = () => {
      if (index + 1 >= argv.length) throw new Error(`${arg} needs a value`)
      return argv[++index]
    }
    if (arg === '--out') options.out = path.resolve(next())
    else if (arg === '--package') options.packages.push(next())
    else if (arg === '--exclude') options.excludes.push(next())
    else if (arg === '--check-baseline') options.checkBaseline = true
    else if (arg === '--no-heavy-lease') options.noHeavyLease = true
    else if (arg === '--dry-run-lease') options.dryRunLease = true
    else if (arg === '--help' || arg === '-h') options.help = true
    else throw new Error(`unknown argument: ${arg}`)
  }
  if (options.packages.length === 0) {
    options.packages = ['haxe']
    if (options.excludes.length === 0) options.excludes = ['haxe.atomic']
  }
  return options
}

function withOracleHeavyLease(options, env, fn, hooks = {}) {
  return withSharedOracleHeavyLease(options, env, fn, { label: ORACLE_LABEL, ...hooks })
}

function runDryRunLease(options, env = process.env, hooks = {}) {
  return runSharedDryRunLease(options, env, { label: ORACLE_LABEL, ...hooks })
}

function quote(value) {
  return `'${value.replace(/\\/g, '\\\\').replace(/'/g, "\\'")}'`
}

function standardLibraryRoot(haxe, env = process.env) {
  if (env.HAXE_STD_PATH) return env.HAXE_STD_PATH.split(path.delimiter)[0]
  const versioned = path.join(os.homedir(), 'haxe/versions/4.3.7/std')
  if (fs.existsSync(versioned)) return versioned
  throw new Error('cannot find the Haxe 4.3.7 standard library; set HAXE_STD_PATH')
}

async function main(argv = process.argv.slice(2), env = process.env) {
  const options = parseArgs(argv, env)
  if (options.help) {
    printUsage()
    return 0
  }
  if (options.dryRunLease) {
    return await runDryRunLease(options, env)
  }
  const upstreamJson = path.join(options.out, 'upstream.json')
  const hxhxJson = path.join(options.out, 'hxhx.json')
  const excludes = `[${options.excludes.map(quote).join(', ')}]`
  const includeMacros = options.packages.flatMap(pkg => ['--macro', `include(${quote(pkg)}, true, ${excludes})`])
  await withOracleHeavyLease(options, env, async ({ childEnv, cancellation }) => {
    fs.mkdirSync(options.out, { recursive: true })
    await run(
      options.haxe,
      ['-cp', 'scripts/oracle/upstream', '--macro', `TypedOracleUpstream.install(${quote(upstreamJson)})`, ...includeMacros, '--interp', '--no-output'],
      'upstream typed dump',
      childEnv,
      cancellation
    )
    await run(
      options.haxe,
      ['-cp', 'packages/hxhx-core/src', '-cp', 'packages/reflaxe.ocaml/src', '-cp', 'packages/hxhx/src', '-cp', 'scripts/oracle', '-cp', 'scripts/oracle/shared', '--run', 'TypedOracleHxhx', upstreamJson, hxhxJson, standardLibraryRoot(options.haxe, env)],
      'hxhx typed dump',
      childEnv,
      cancellation
    )
  })
  const upstream = JSON.parse(fs.readFileSync(upstreamJson, 'utf8'))
  const hxhx = JSON.parse(fs.readFileSync(hxhxJson, 'utf8'))
  const byKey = new Map(hxhx.records.map(record => [record.key, record]))
  // matchTruncated: matches where a signature was cut at the depth limit ("..."), so the part
  // below the cut is unproven. It is part of match, not a separate outcome.
  const counts = { match: 0, matchTruncated: 0, mismatch: 0, missingInHxhx: 0, hxhxError: 0 }
  const mismatches = []
  for (const record of upstream.records) {
    const other = byKey.get(record.key)
    if (!other) counts.missingInHxhx++
    else if (other.error) counts.hxhxError++
    else if (other.signature === record.signature) {
      counts.match++
      if (record.signature.includes('...')) counts.matchTruncated++
    }
    else {
      counts.mismatch++
      mismatches.push({ key: record.key, upstream: record.signature, hxhx: other.signature })
    }
  }
  const total = upstream.records.length
  const report = {
    corpus: { packages: options.packages, excludes: options.excludes, target: 'interp' },
    methods: total,
    counts,
    matchPercent: total === 0 ? 0 : (100 * counts.match) / total,
    moduleErrors: hxhx.moduleErrors,
    mismatches
  }
  fs.writeFileSync(path.join(options.out, 'report.json'), JSON.stringify(report, null, 2))
  fs.writeFileSync(path.join(options.out, 'mismatches.txt'), mismatches.map(item => `${item.key}\n  upstream ${item.upstream}\n  hxhx     ${item.hxhx}\n`).join('\n'))
  console.log(
    `TYPED_ORACLE: methods=${total} match=${counts.match} (${report.matchPercent.toFixed(1)}%) mismatch=${counts.mismatch} ` +
      `missing=${counts.missingInHxhx} hxhx_error=${counts.hxhxError} module_errors=${hxhx.moduleErrors.length} ` +
      `match_truncated=${counts.matchTruncated}`
  )
  if (options.checkBaseline) {
    const baseline = JSON.parse(fs.readFileSync(path.join(__dirname, 'typed-oracle-baseline.json'), 'utf8'))
    if (counts.match < baseline.matchingMethods) throw new Error(`typed oracle regressed: matching methods ${counts.match} < baseline ${baseline.matchingMethods}`)
    if (counts.match > baseline.matchingMethods) console.log(`[typed-oracle] improved: raise scripts/oracle/typed-oracle-baseline.json to matchingMethods=${counts.match}`)
    console.log('TYPED_ORACLE_BASELINE:PASS')
  }
  return 0
}

if (require.main === module) {
  main()
    .then(code => {
      if (typeof code === 'number' && code !== 0) process.exitCode = code
    })
    .catch(error => {
      if (!error || !error.silent) console.error(`[typed-oracle] ERROR: ${error ? error.message : String(error)}`)
      process.exitCode = error && Number.isInteger(error.exitCode) ? error.exitCode : 1
    })
}

module.exports = {
  DEFAULT_ORACLE_MIN_AVAILABLE_MEMORY_GIB,
  HeavyLeaseExitError,
  checkAvailableMemory,
  isCiEnvironment,
  main,
  parseArgs,
  resolveHeavyLeaseConfig,
  runDryRunLease,
  withOracleHeavyLease
}

#!/usr/bin/env node
'use strict'

/**
 * Frontend parse oracle: compare how hxhx and upstream Haxe 4.3.7 parse the same Haxe files.
 *
 * Why
 *   hxhx targets upstream Haxe 4.3.7 behaviour, and its frontend needs a direct progress number.
 *   This compares the parsed body of every field (function bodies and field initializers) in a
 *   corpus, after the same conditional compilation, printed with haxe.macro.Printer.
 *   See docs/00-project/ARCHITECTURE_REVIEW_2026_11_16.md (milestone B1, bead haxe_ocaml-7cxgt).
 *
 * How
 *   1. Upstream Haxe compiles the corpus for the interp target with a global build macro
 *      (scripts/oracle/upstream) that records each field body. Upstream is a black box.
 *   2. hxhx-core, running under `haxe --run`, parses the same files with the recorded defines
 *      and exports the same bodies (scripts/oracle/ParseOracleHxhx.hx).
 *   3. Both sides use scripts/oracle/shared/ParseOracleNormalize.hx, so only spellings that
 *      cannot change meaning are ignored.
 *
 * Usage
 *   node scripts/oracle/parse-oracle.js [--out DIR] [--package PKG]... [--exclude MODULE]... [--check-baseline] [--no-heavy-lease] [--dry-run-lease]
 *   Defaults: the `haxe` package of the upstream standard library, excluding haxe.atomic.
 *   Prints `PARSE_ORACLE: ...` and writes report.json and mismatches.txt to DIR.
 *   --check-baseline fails when the matching field or file count falls below
 *   scripts/oracle/parse-oracle-baseline.json, and asks for the baseline to be raised when it improves.
 *   Acquires the cross-repo cooperative heavy-run lease (`haxe-family.heavy-run-lease.v1`, default
 *   `HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_GIB=6`) around the heavy full-stdlib `haxe` executions
 *   unless running in CI, nested inside an active lease (`HXHX_HEAVY_RUN_LEASE_HELD=1` or inherited
 *   lease owner PID), or skipped via `--no-heavy-lease` / `HXHX_ORACLE_NO_HEAVY_LEASE=1`.
 */

const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawn } = require('child_process')
const {
  DEFAULT_HEARTBEAT_INTERVAL_MS, acquireLease, defaultLeasePath, inspectLease,
  leaseSummary, readLeaseSnapshot, releaseLease, touchLease
} = require('../hxhx/local-heavy-run-lease.js')
const { DEFAULT_MIN_AVAILABLE_FRACTION, assessMemoryCapacity, collectAvailableMemory } = require('../hxhx/local-memory-capacity.js')
const { isCiEnvironment } = require('../hxhx/check-local-capacity.js')
const { TEMPORARY_FAILURE_EXIT_CODE, inheritedOwnerPid, waitingStateSignature } = require('../hxhx/with-heavy-run-lease.js')

const root = path.resolve(__dirname, '../..')
const ORACLE_LABEL = 'parse-oracle'
const DEFAULT_ORACLE_MIN_AVAILABLE_MEMORY_GIB = 6
const DEFAULT_ORACLE_WAIT_SECONDS = 1800
const DEFAULT_ORACLE_POLL_SECONDS = 2
const VALID_CAPACITY_POLICIES = new Set(['auto', 'require', 'warn', 'off'])
const SIGNAL_EXIT_CODES = new Map([['SIGINT', 130], ['SIGTERM', 143], ['SIGHUP', 129]])

class HeavyLeaseExitError extends Error {
  constructor(exitCode, message) {
    super(message)
    this.exitCode = exitCode
    this.silent = true
  }
}

function printUsage() {
  console.log('Usage: node scripts/oracle/parse-oracle.js [--out DIR] [--package PKG]... [--exclude MODULE]... [--check-baseline] [--no-heavy-lease] [--dry-run-lease]')
}

function isTruthyEnv(value) {
  return ['1', 'true', 'yes'].includes(String(value || '').trim().toLowerCase())
}

function firstNonEmptyEnv(env, names, fallback) {
  for (const name of names) {
    const value = String(env[name] || '').trim()
    if (value !== '') return value
  }
  return fallback
}

function parseNumberOption(raw, label, allowZero) {
  const value = Number(raw)
  if (!Number.isFinite(value) || (allowZero ? value < 0 : value <= 0)) {
    throw new Error(`${label} must be a ${allowZero ? 'non-negative' : 'positive'} number, received ${raw}`)
  }
  return value
}

function parseArgs(argv, env = process.env) {
  const options = {
    out: path.join(root, '.tmp/parse-oracle'), packages: [], excludes: [],
    haxe: env.HAXE_BIN || 'haxe', checkBaseline: false, noHeavyLease: false, dryRunLease: false, help: false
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

function resolveHeavyLeaseConfig(options, env = process.env) {
  const explicitLeasePath = firstNonEmptyEnv(env, ['HAXE_FAMILY_HEAVY_RUN_LEASE_FILE', 'HXHX_HEAVY_RUN_LEASE_FILE'], '')
  const minAvailableMemoryGiB = parseNumberOption(
    firstNonEmptyEnv(env, ['HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_GIB'], String(DEFAULT_ORACLE_MIN_AVAILABLE_MEMORY_GIB)),
    'HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_GIB', false
  )
  const minAvailableMemoryFraction = parseNumberOption(
    firstNonEmptyEnv(env, ['HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_FRACTION'], String(DEFAULT_MIN_AVAILABLE_FRACTION)),
    'HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_FRACTION', false
  )
  if (minAvailableMemoryFraction > 1) {
    throw new Error(`HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_FRACTION must be within (0, 1], received ${minAvailableMemoryFraction}`)
  }
  const waitSeconds = parseNumberOption(
    firstNonEmptyEnv(env, ['HAXE_FAMILY_HEAVY_RUN_WAIT_SECONDS', 'HXHX_HEAVY_RUN_WAIT_SECONDS'], String(DEFAULT_ORACLE_WAIT_SECONDS)),
    'HXHX_HEAVY_RUN_WAIT_SECONDS', true
  )
  const pollSeconds = parseNumberOption(
    firstNonEmptyEnv(env, ['HAXE_FAMILY_HEAVY_RUN_POLL_SECONDS', 'HXHX_HEAVY_RUN_POLL_SECONDS'], String(DEFAULT_ORACLE_POLL_SECONDS)),
    'HXHX_HEAVY_RUN_POLL_SECONDS', false
  )
  const capacityPolicy = firstNonEmptyEnv(env, ['HXHX_HEAVY_RUN_CAPACITY_POLICY'], 'auto').toLowerCase()
  if (!VALID_CAPACITY_POLICIES.has(capacityPolicy)) {
    throw new Error(`HXHX_HEAVY_RUN_CAPACITY_POLICY must be auto, require, warn, or off, received ${capacityPolicy}`)
  }
  const skipReason = options.noHeavyLease ? 'cli_flag'
    : isTruthyEnv(env.HXHX_ORACLE_NO_HEAVY_LEASE) ? 'env_oracle_no_heavy_lease'
    : isTruthyEnv(env.HXHX_HEAVY_RUN_LEASE_SKIP) ? 'env_heavy_run_lease_skip'
    : isCiEnvironment(env) ? 'ci'
    : isTruthyEnv(env.HXHX_HEAVY_RUN_LEASE_HELD) ? 'nested_lease_held'
    : ''
  return {
    skip: skipReason !== '', skipReason,
    leaseFile: explicitLeasePath ? path.resolve(explicitLeasePath) : defaultLeasePath(env),
    minAvailableMemoryGiB, minAvailableMemoryFraction, waitSeconds, pollSeconds, capacityPolicy
  }
}

function delay(milliseconds, cancellation) {
  return new Promise(resolve => {
    const timer = setTimeout(() => { cancellation.wake = null; resolve() }, milliseconds)
    cancellation.wake = () => { clearTimeout(timer); cancellation.wake = null; resolve() }
  })
}

function checkAvailableMemory(config, hooks = {}) {
  if (config.capacityPolicy === 'off') return { status: 'off', availableMemoryGiB: null, thresholdGiB: config.minAvailableMemoryGiB }
  const totalMemoryBytes = hooks.totalMemoryBytes !== undefined ? hooks.totalMemoryBytes : os.totalmem()
  const collected = hooks.collectMemory ? hooks.collectMemory(totalMemoryBytes) : collectAvailableMemory(process.platform, totalMemoryBytes)
  return assessMemoryCapacity(
    { totalMemoryBytes, availableMemoryBytes: collected.availableMemoryBytes, availableMemoryReliable: collected.reliable, availableMemoryProvenance: collected.provenance },
    { minAvailableMemoryGiB: config.minAvailableMemoryGiB, minAvailableMemoryFraction: config.minAvailableMemoryFraction }
  )
}

function forwardSignalToChild(child, signal) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return
  try {
    if (process.platform !== 'win32') process.kill(-child.pid, signal)
    else child.kill(signal)
  } catch (error) {
    if (!error || error.code !== 'ESRCH') throw error
  }
}

async function withOracleHeavyLease(options, env, fn, hooks = {}) {
  const oracleLabel = hooks.label || ORACLE_LABEL
  const config = resolveHeavyLeaseConfig(options, env)
  if (config.skip) {
    return await fn({ action: 'skipped', reason: config.skipReason, config, childEnv: env, cancellation: { child: null, signal: '', wake: null } })
  }

  let ownedRecord = null
  let heartbeat = null
  const cancellation = { child: null, signal: '', wake: null }
  const onSignal = signal => {
    if (!cancellation.signal) cancellation.signal = signal
    if (cancellation.wake) cancellation.wake()
    forwardSignalToChild(cancellation.child, signal)
  }
  for (const signal of SIGNAL_EXIT_CODES.keys()) process.on(signal, onSignal)

  try {
    const inheritedPid = inheritedOwnerPid(env)
    const ownerPid = inheritedPid || process.pid
    let lease = null
    if (inheritedPid > 0) {
      const existing = inspectLease(config.leaseFile)
      if (existing.status === 'busy' && existing.record && existing.record.owner.pid === inheritedPid) {
        const reentrant = acquireLease({ leasePath: config.leaseFile, ownerPid: inheritedPid, label: oracleLabel, repository: 'hxhx' })
        if (reentrant.status === 'reentrant') lease = reentrant
      }
    }

    const deadline = Date.now() + config.waitSeconds * 1000
    let lastSignature = ''
    let warnedMemory = false
    while (!lease && !cancellation.signal) {
      let waitReason = ''
      let waitSignature = ''
      let waitMessage = ''
      const memory = checkAvailableMemory(config, hooks)
      if (memory.status === 'pressured' && config.capacityPolicy !== 'warn') {
        waitReason = 'available_memory'
        waitSignature = `memory:${memory.thresholdGiB}`
        waitMessage = `reason="available_memory" available_gib=${memory.availableMemoryGiB} threshold_gib=${memory.thresholdGiB}`
      } else {
        if (memory.status === 'pressured' && !warnedMemory) {
          console.error(`HAXE_FAMILY_HEAVY_RUN:MEMORY_WARNING label=${JSON.stringify(oracleLabel)} available_gib=${memory.availableMemoryGiB} threshold_gib=${memory.thresholdGiB}`)
          warnedMemory = true
        }
        const attempt = acquireLease({ leasePath: config.leaseFile, ownerPid, label: oracleLabel, repository: 'hxhx' })
        if (attempt.status === 'acquired' || attempt.status === 'reentrant') { lease = attempt; break }
        if (attempt.status === 'incompatible') throw new Error(`shared lease is incompatible (${leaseSummary(attempt).reason || 'unknown format'}); refusing to replace it`)
        const summary = leaseSummary(attempt)
        waitReason = 'cooperative_lease'
        waitSignature = waitingStateSignature(summary)
        waitMessage = `owner_pid=${summary.ownerPid || 'unknown'} owner=${JSON.stringify(summary.ownerLabel || 'unknown')} repository=${JSON.stringify(summary.ownerRepository || 'unknown')}`
      }
      if (waitSignature !== lastSignature) {
        console.error(`HAXE_FAMILY_HEAVY_RUN:WAITING label=${JSON.stringify(oracleLabel)} ${waitMessage}`)
        lastSignature = waitSignature
      }
      const remainingMs = deadline - Date.now()
      if (remainingMs <= 0) {
        console.error(`HAXE_FAMILY_HEAVY_RUN:TIMEOUT label=${JSON.stringify(oracleLabel)} reason=${JSON.stringify(waitReason)} wait_seconds=${config.waitSeconds}`)
        throw new HeavyLeaseExitError(TEMPORARY_FAILURE_EXIT_CODE, `timed out waiting (${waitReason})`)
      }
      await delay(Math.min(config.pollSeconds * 1000, remainingMs), cancellation)
    }

    if (cancellation.signal) throw new HeavyLeaseExitError(SIGNAL_EXIT_CODES.get(cancellation.signal) || 1, `cancelled by ${cancellation.signal}`)
    if (lease.status === 'acquired') {
      ownedRecord = lease.record
      heartbeat = setInterval(() => {
        if (!touchLease({ leasePath: config.leaseFile, ownerToken: ownedRecord.owner.token })) {
          console.error('HAXE_FAMILY_HEAVY_RUN:LEASE_LOST')
          onSignal('SIGTERM')
        }
      }, DEFAULT_HEARTBEAT_INTERVAL_MS)
      heartbeat.unref()
    }

    console.error(`HAXE_FAMILY_HEAVY_RUN:${lease.status.toUpperCase()} label=${JSON.stringify(oracleLabel)} owner_pid=${ownerPid}`)
    const childEnv = {
      ...env, HXHX_HEAVY_RUN_LEASE_HELD: '1', HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_GIB: String(config.minAvailableMemoryGiB),
      HAXE_FAMILY_HEAVY_RUN_LEASE_FILE: config.leaseFile, HAXE_FAMILY_HEAVY_RUN_LEASE_OWNER_PID: String(ownerPid),
      HXHX_HEAVY_RUN_LEASE_FILE: config.leaseFile, HXHX_HEAVY_RUN_LEASE_OWNER_PID: String(ownerPid)
    }
    try {
      const result = await fn({ action: lease.status, reason: lease.status, config, childEnv, cancellation, ownerPid, leaseRecord: lease.record })
      if (cancellation.signal) throw new HeavyLeaseExitError(SIGNAL_EXIT_CODES.get(cancellation.signal) || 1, `cancelled by ${cancellation.signal}`)
      return result
    } catch (error) {
      if (cancellation.signal && !(error instanceof HeavyLeaseExitError)) {
        throw new HeavyLeaseExitError(SIGNAL_EXIT_CODES.get(cancellation.signal) || 1, `cancelled by ${cancellation.signal}`)
      }
      throw error
    }
  } finally {
    if (heartbeat) clearInterval(heartbeat)
    if (ownedRecord) {
      const released = releaseLease({ leasePath: config.leaseFile, ownerPid: ownedRecord.owner.pid, ownerToken: ownedRecord.owner.token })
      console.error(`HAXE_FAMILY_HEAVY_RUN:LEASE_${released.status.toUpperCase()}`)
    }
    for (const signal of SIGNAL_EXIT_CODES.keys()) process.removeListener(signal, onSignal)
  }
}

function sanitizeDryRunAction(action) {
  switch (action) {
    case 'acquired': return 'acquired'
    case 'reentrant': return 'reentrant'
    case 'skipped': return 'skipped'
    default: return 'unknown'
  }
}

function sanitizeDryRunReason(reason) {
  switch (reason) {
    case 'acquired': return 'acquired'
    case 'reentrant': return 'reentrant'
    case 'ci': return 'ci'
    case 'flag': return 'flag'
    case 'oracle_env': return 'oracle_env'
    case 'skip_env': return 'skip_env'
    case 'held_env': return 'held_env'
    default: return 'other'
  }
}

async function runDryRunLease(options, env = process.env, hooks = {}) {
  const oracleLabel = hooks.label === 'typed-oracle' ? 'typed-oracle' : ORACLE_LABEL
  let inside = null
  await withOracleHeavyLease(options, env, async state => {
    const snapshot = state.action === 'skipped' ? null : readLeaseSnapshot(state.config.leaseFile)
    const threshold = Math.max(0, Math.round(Number(state.config.minAvailableMemoryGiB) * 100) / 100)
    const hasOwnerPid = Boolean(snapshot && snapshot.record && snapshot.record.owner && Number.isInteger(snapshot.record.owner.pid) && snapshot.record.owner.pid > 0)
    inside = {
      oracle: oracleLabel,
      action: sanitizeDryRunAction(state.action),
      reason: sanitizeDryRunReason(state.reason),
      minAvailableMemoryGiB: Number.isFinite(threshold) ? threshold : 0,
      leasePresentInside: Boolean(snapshot && snapshot.status === 'read'),
      leaseOwnerPresentInside: hasOwnerPid,
      childLeaseHeld: Boolean(state.childEnv && state.childEnv.HXHX_HEAVY_RUN_LEASE_HELD === '1')
    }
  }, hooks)
  const afterStatus = inside.action === 'acquired' ? readLeaseSnapshot(resolveHeavyLeaseConfig(options, env).leaseFile).status : null
  const summary = { ...inside, leaseReleasedAfter: inside.action === 'acquired' ? afterStatus === 'missing' : null }
  if (inside.action === 'acquired' && !summary.leaseReleasedAfter) throw new Error(`heavy-run lease was not released after dry run (status=${afterStatus})`)
  console.log(JSON.stringify(summary))
  return 0
}

function run(haxe, args, label, env = process.env, activeState = null) {
  return new Promise((resolve, reject) => {
    const child = spawn(haxe, args, { cwd: root, detached: process.platform !== 'win32', env, stdio: ['ignore', 'pipe', 'pipe'] })
    if (activeState) activeState.child = child
    let stdout = ''
    let stderr = ''
    child.stdout.setEncoding('utf8')
    child.stderr.setEncoding('utf8')
    child.stdout.on('data', chunk => { stdout += chunk })
    child.stderr.on('data', chunk => { stderr += chunk })
    child.once('error', error => { if (activeState && activeState.child === child) activeState.child = null; reject(error) })
    child.once('close', (status, signal) => {
      if (activeState && activeState.child === child) activeState.child = null
      if (status !== 0) reject(new Error(`${label} failed (status ${status}, signal ${signal}):\n${stdout}${stderr}`))
      else resolve(stdout)
    })
  })
}

function quote(value) {
  return `'${value.replace(/\\/g, '\\\\').replace(/'/g, "\\'")}'`
}

/**
 * Give the second and later records with one key an ordinal suffix (`key#2`), in record order.
 * Overloads share a name (haxe.ds.Vector declares two constructors); both sides record them in
 * declaration order, so the suffix pairs them. A pair still matches only when the bodies are equal.
 */
function withOrdinals(records) {
  const seen = new Map()
  return records.map(record => {
    const count = (seen.get(record.key) || 0) + 1
    seen.set(record.key, count)
    return count === 1 ? record : { ...record, key: `${record.key}#${count}` }
  })
}

function compare(upstreamDump, hxhxDump) {
  const upstream = { ...upstreamDump, records: withOrdinals(upstreamDump.records) }
  const hxhx = { ...hxhxDump, records: withOrdinals(hxhxDump.records) }
  const byKey = new Map(hxhx.records.map(record => [record.key, record]))
  const counts = { match: 0, mismatch: 0, missingInHxhx: 0, hxhxExportError: 0, upstreamError: 0 }
  const files = new Map()
  const mismatches = []
  const exportErrors = new Map()
  for (const record of upstream.records) {
    const file = files.get(record.file) || { total: 0, match: 0 }
    files.set(record.file, file)
    if (record.error) {
      counts.upstreamError++
      continue
    }
    file.total++
    const other = byKey.get(record.key)
    if (!other) counts.missingInHxhx++
    else if (other.error) {
      counts.hxhxExportError++
      const reason = other.error.slice(0, 120)
      exportErrors.set(reason, (exportErrors.get(reason) || 0) + 1)
    } else if (other.body === record.body) {
      counts.match++
      file.match++
    } else {
      counts.mismatch++
      mismatches.push({ key: record.key, upstream: record.body, hxhx: other.body })
    }
  }
  const compared = upstream.records.length - counts.upstreamError
  const fileList = [...files.values()].filter(file => file.total > 0)
  const fullFiles = fileList.filter(file => file.match === file.total).length
  // Bodies only hxhx has. Informational: they count toward no field, match, file or baseline number.
  // `lowering` marks members that hxhx's enum lowering adds (see ParseOracleHxhx.loweredMembers).
  const upstreamKeys = new Set(upstream.records.map(record => record.key))
  const extras = hxhx.records.filter(record => !upstreamKeys.has(record.key))
  return {
    counts,
    hxhxOnly: extras.filter(record => !record.lowering).map(record => record.key),
    hxhxOnlyLowering: extras.filter(record => record.lowering).map(record => record.key),
    comparedFields: compared,
    fieldMatchPercent: compared === 0 ? 0 : (100 * counts.match) / compared,
    files: fileList.length,
    fullyMatchingFiles: fullFiles,
    fileMatchPercent: fileList.length === 0 ? 0 : (100 * fullFiles) / fileList.length,
    hxhxFileParseErrors: hxhx.fileErrors,
    exportErrors: [...exportErrors.entries()].sort((a, b) => b[1] - a[1]).map(([reason, count]) => ({ reason, count })),
    mismatches
  }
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
      ['-cp', 'scripts/oracle/upstream', '-cp', 'scripts/oracle/shared', '--macro', `ParseOracleUpstream.install(${quote(upstreamJson)})`, ...includeMacros, '--interp', '--no-output'],
      'upstream parse dump',
      childEnv,
      cancellation
    )
    await run(
      options.haxe,
      ['-cp', 'packages/hxhx-core/src', '-cp', 'packages/reflaxe.ocaml/src', '-cp', 'packages/hxhx/src', '-cp', 'scripts/oracle', '-cp', 'scripts/oracle/shared', '--run', 'ParseOracleHxhx', upstreamJson, hxhxJson],
      'hxhx parse dump',
      childEnv,
      cancellation
    )
  })
  const report = compare(JSON.parse(fs.readFileSync(upstreamJson, 'utf8')), JSON.parse(fs.readFileSync(hxhxJson, 'utf8')))
  report.corpus = { packages: options.packages, excludes: options.excludes, target: 'interp' }
  fs.writeFileSync(path.join(options.out, 'report.json'), JSON.stringify(report, null, 2))
  fs.writeFileSync(
    path.join(options.out, 'mismatches.txt'),
    report.mismatches.map(item => `===== ${item.key}\n--- upstream\n${item.upstream}\n--- hxhx\n${item.hxhx}\n`).join('\n')
  )
  const c = report.counts
  console.log(
    `PARSE_ORACLE: fields=${report.comparedFields} match=${c.match} (${report.fieldMatchPercent.toFixed(1)}%) mismatch=${c.mismatch} ` +
      `missing=${c.missingInHxhx} export_error=${c.hxhxExportError} files=${report.files} fully_matching=${report.fullyMatchingFiles} ` +
      `(${report.fileMatchPercent.toFixed(1)}%) hxhx_file_parse_errors=${report.hxhxFileParseErrors.length} ` +
      `hxhx_only=${report.hxhxOnly.length} hxhx_only_lowering=${report.hxhxOnlyLowering.length}`
  )
  console.log(`[parse-oracle] report: ${path.relative(root, path.join(options.out, 'report.json'))}`)
  if (options.checkBaseline) checkBaseline(report)
  return 0
}

/** Keep the default corpus from losing matches; a gain should raise the recorded baseline. */
function checkBaseline(report) {
  const baselinePath = path.join(__dirname, 'parse-oracle-baseline.json')
  const baseline = JSON.parse(fs.readFileSync(baselinePath, 'utf8'))
  const failures = []
  if (report.counts.match < baseline.matchingFields) failures.push(`matching fields ${report.counts.match} < baseline ${baseline.matchingFields}`)
  if (report.fullyMatchingFiles < baseline.fullyMatchingFiles) failures.push(`fully matching files ${report.fullyMatchingFiles} < baseline ${baseline.fullyMatchingFiles}`)
  if (failures.length > 0) throw new Error(`parse oracle regressed: ${failures.join('; ')}`)
  if (report.counts.match > baseline.matchingFields || report.fullyMatchingFiles > baseline.fullyMatchingFiles) {
    console.log(`[parse-oracle] improved: raise ${path.relative(root, baselinePath)} to matchingFields=${report.counts.match} fullyMatchingFiles=${report.fullyMatchingFiles}`)
  }
  console.log('PARSE_ORACLE_BASELINE:PASS')
}

if (require.main === module) {
  main()
    .then(code => {
      if (typeof code === 'number' && code !== 0) process.exitCode = code
    })
    .catch(error => {
      if (!error || !error.silent) console.error(`[parse-oracle] ERROR: ${error ? error.message : String(error)}`)
      process.exitCode = error && Number.isInteger(error.exitCode) ? error.exitCode : 1
    })
}

module.exports = {
  DEFAULT_ORACLE_MIN_AVAILABLE_MEMORY_GIB,
  HeavyLeaseExitError,
  checkAvailableMemory,
  compare,
  isCiEnvironment,
  main,
  parseArgs,
  resolveHeavyLeaseConfig,
  run,
  runDryRunLease,
  withOracleHeavyLease,
  withOrdinals
}

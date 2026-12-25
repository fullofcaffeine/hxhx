#!/usr/bin/env node
/**
 * Runs one validated Core Tests shard and reports independent failures together.
 *
 * By default (`--jobs 1` / `CORE_SHARD_JOBS=1`), commands execute synchronously
 * in exact `npm test` order via `spawnSync`. When a shard opts into bounded
 * concurrency (`--jobs N` or `CORE_SHARD_JOBS=N`, `N > 1`) and has no shared
 * macro-host preparation artifact, independent commands run through a bounded
 * worker pool with buffered per-command logs so multi-core hosted runners finish
 * shards 2-3x faster without dropping or weakening any command. Repo-wide
 * cleanup commands (`test:clean-artifacts`) always drain and run serially alone.
 */

const childProcess = require('child_process')
const fs = require('fs')
const path = require('path')
const { loadPlan } = require('./core-test-shards')
const { maybePrepareSharedArtifact } = require('./macro-host-test-artifact')

const SERIAL_ONLY_COMMANDS = new Set(['test:clean-artifacts'])

function ensureTmpDir(cwd) {
  fs.mkdirSync(path.join(cwd, '.tmp'), { recursive: true })
}

function fail(message) {
  throw new Error(message)
}

function parsePositiveInt(raw, label) {
  if (!/^[1-9][0-9]*$/.test(String(raw))) fail(`${label} must be a positive integer`)
  const parsed = Number(raw)
  if (!Number.isSafeInteger(parsed) || parsed < 1) fail(`${label} must be a positive integer`)
  return parsed
}

function parseArgs(argv) {
  let listOnly = false
  let shardId = null
  let jobsArg = null
  for (let index = 0; index < argv.length; index++) {
    const arg = argv[index]
    if (arg === '--list') {
      listOnly = true
    } else if (arg === '--shard') {
      shardId = argv[++index]
      if (!shardId) fail('--shard requires an id')
    } else if (arg === '--jobs') {
      jobsArg = argv[++index]
      if (!jobsArg) fail('--jobs requires a positive integer')
    } else {
      fail(`unknown argument: ${arg}`)
    }
  }
  if (!shardId) fail('usage: core-test-shard.js --shard <id> [--list] [--jobs <n>]')
  return { jobsArg, listOnly, shardId }
}

function resolveJobs(jobsArg) {
  if (jobsArg !== null) return parsePositiveInt(jobsArg, '--jobs')
  const envValue = process.env.CORE_SHARD_JOBS
  if (envValue === undefined || envValue === '') return 1
  return parsePositiveInt(envValue, 'CORE_SHARD_JOBS')
}

/**
 * Reads the optional per-command limit. A command that exceeds it is killed
 * and reported by name, instead of the whole CI job hitting its own timeout
 * with no hint of which command was starved. Unset means no limit.
 */
function commandTimeoutMs() {
  const value = process.env.CORE_TEST_COMMAND_TIMEOUT_SECONDS
  if (value === undefined || value === '') return undefined
  const seconds = Number(value)
  if (!Number.isFinite(seconds) || seconds <= 0) fail('CORE_TEST_COMMAND_TIMEOUT_SECONDS must be a positive number of seconds')
  return seconds * 1000
}

function killChildTree(child) {
  if (!child) return
  if (process.platform !== 'win32' && typeof process.kill === 'function' && typeof child.pid === 'number' && child.pid > 0) {
    try {
      process.kill(-child.pid, 'SIGKILL')
      return
    } catch (_error) {
      // Fall through to direct child.kill when not running in a detached process group.
    }
  }
  if (typeof child.kill === 'function') {
    try {
      child.kill('SIGKILL')
    } catch (_error) {
      // Child already exited.
    }
  }
}

function runCommandSync(command, index, total, commandEnv, timeoutMs, sharedArtifact, commandFailures) {
  const commandStartedAt = Date.now()
  console.log(`[core-test-shard] COMMAND ${index + 1}/${total} START ${command}`)
  if (sharedArtifact) {
    try {
      sharedArtifact.verify(command)
    } catch (error) {
      sharedArtifact.failConsumer(command, 0, `preflight: ${error.message}`)
      throw error
    }
  }
  const npm = process.platform === 'win32' ? 'npm.cmd' : 'npm'
  const spawnOptions = { cwd: process.cwd(), env: commandEnv, stdio: 'inherit' }
  if (timeoutMs !== undefined) Object.assign(spawnOptions, { timeout: timeoutMs, killSignal: 'SIGKILL' })
  const result = childProcess.spawnSync(npm, ['run', command], spawnOptions)
  const elapsedSeconds = (Date.now() - commandStartedAt) / 1000
  if (result.error && result.error.code === 'ETIMEDOUT') {
    const message = `${command} timed out after ${timeoutMs / 1000}s (CORE_TEST_COMMAND_TIMEOUT_SECONDS)`
    if (sharedArtifact) sharedArtifact.failConsumer(command, elapsedSeconds, message)
    // Its child processes may still run, so stop the shard here.
    fail(message)
  }
  if (result.error) {
    if (sharedArtifact) sharedArtifact.failConsumer(command, elapsedSeconds, result.error.message)
    fail(`${command} could not start: ${result.error.message}`)
  }
  if (result.status !== 0) {
    const outcome = result.signal ? `signal ${result.signal}` : `exit ${result.status}`
    if (sharedArtifact) sharedArtifact.failConsumer(command, elapsedSeconds, outcome)
    const message = `${command} failed with ${outcome} after ${elapsedSeconds.toFixed(3)}s`
    // A signal or shared preparation failure ends this execution boundary.
    // Ordinary independent test failures must not hide the rest of the shard.
    if (result.signal || result.status === null || sharedArtifact) fail(message)
    commandFailures.push(message)
    console.error(`[core-test-shard] COMMAND ${index + 1}/${total} FAIL ${message}`)
    return
  }
  if (sharedArtifact) {
    try {
      sharedArtifact.passConsumer(command, elapsedSeconds)
    } catch (error) {
      sharedArtifact.failConsumer(command, elapsedSeconds, `postflight: ${error.message}`)
      throw error
    }
  }
  console.log(`[core-test-shard] COMMAND ${index + 1}/${total} PASS ${command} elapsed=${elapsedSeconds.toFixed(3)}s`)
}

function flushBufferedOutput(chunks) {
  const rendered = chunks.join('').replace(/\r?\n$/, '')
  if (rendered.length > 0) console.log(rendered)
}

function runSingleAsync(entry, total, commandEnv, timeoutMs, activeChildren) {
  const { command, index } = entry
  const commandStartedAt = Date.now()
  console.log(`[core-test-shard] COMMAND ${index + 1}/${total} START ${command}`)
  const npm = process.platform === 'win32' ? 'npm.cmd' : 'npm'
  const spawnOptions = {
    cwd: process.cwd(),
    env: commandEnv,
    stdio: ['ignore', 'pipe', 'pipe'],
    detached: process.platform !== 'win32'
  }
  return new Promise(resolve => {
    const chunks = []
    let settled = false
    let timedOut = false
    let timer = null
    let child
    try {
      child = childProcess.spawn(npm, ['run', command], spawnOptions)
    } catch (error) {
      resolve({ entry, elapsedSeconds: (Date.now() - commandStartedAt) / 1000, error, status: null, signal: null, chunks })
      return
    }
    activeChildren.add(child)
    const finish = outcome => {
      if (settled) return
      settled = true
      if (timer !== null) clearTimeout(timer)
      activeChildren.delete(child)
      resolve({ entry, elapsedSeconds: (Date.now() - commandStartedAt) / 1000, chunks, ...outcome })
    }
    if (child.stdout && typeof child.stdout.on === 'function') {
      child.stdout.on('data', chunk => chunks.push(typeof chunk === 'string' ? chunk : chunk.toString('utf8')))
    }
    if (child.stderr && typeof child.stderr.on === 'function') {
      child.stderr.on('data', chunk => chunks.push(typeof chunk === 'string' ? chunk : chunk.toString('utf8')))
    }
    if (timeoutMs !== undefined && typeof setTimeout === 'function') {
      timer = setTimeout(() => {
        timedOut = true
        killChildTree(child)
      }, timeoutMs)
    }
    child.on('error', error => {
      finish({ error, status: null, signal: null })
    })
    child.on('close', (code, signal) => {
      if (timedOut) {
        const timeoutError = new Error(`spawn ${npm} ETIMEDOUT`)
        timeoutError.code = 'ETIMEDOUT'
        finish({ error: timeoutError, status: null, signal: signal || 'SIGKILL' })
        return
      }
      finish({ error: null, status: code, signal })
    })
  })
}

async function runShardParallel(shard, jobs, commandEnv, timeoutMs, shardStartedAt) {
  const total = shard.commands.length
  const parallelEntries = []
  const serialEntries = []
  for (let index = 0; index < total; index++) {
    const entry = { command: shard.commands[index], index }
    if (SERIAL_ONLY_COMMANDS.has(entry.command)) serialEntries.push(entry)
    else parallelEntries.push(entry)
  }

  const commandFailures = []
  const activeChildren = new Set()
  let nextCursor = 0
  let fatalError = null

  async function worker() {
    while (fatalError === null && nextCursor < parallelEntries.length) {
      const entry = parallelEntries[nextCursor++]
      const result = await runSingleAsync(entry, total, commandEnv, timeoutMs, activeChildren)
      const { command, index } = entry
      flushBufferedOutput(result.chunks)
      if (result.error && result.error.code === 'ETIMEDOUT') {
        const message = `${command} timed out after ${timeoutMs / 1000}s (CORE_TEST_COMMAND_TIMEOUT_SECONDS)`
        if (fatalError === null) fatalError = new Error(message)
        for (const sibling of activeChildren) killChildTree(sibling)
        return
      }
      if (result.error) {
        const message = `${command} could not start: ${result.error.message}`
        if (fatalError === null) fatalError = new Error(message)
        for (const sibling of activeChildren) killChildTree(sibling)
        return
      }
      if (result.status !== 0) {
        const outcome = result.signal ? `signal ${result.signal}` : `exit ${result.status}`
        const message = `${command} failed with ${outcome} after ${result.elapsedSeconds.toFixed(3)}s`
        if (result.signal || result.status === null) {
          if (fatalError === null) fatalError = new Error(message)
          for (const sibling of activeChildren) killChildTree(sibling)
          return
        }
        commandFailures.push(message)
        console.error(`[core-test-shard] COMMAND ${index + 1}/${total} FAIL ${message}`)
        continue
      }
      console.log(`[core-test-shard] COMMAND ${index + 1}/${total} PASS ${command} elapsed=${result.elapsedSeconds.toFixed(3)}s`)
    }
  }

  const workerCount = Math.min(jobs, parallelEntries.length)
  const workers = []
  for (let w = 0; w < workerCount; w++) workers.push(worker())
  await Promise.all(workers)
  if (fatalError !== null) throw fatalError

  for (const entry of serialEntries) {
    runCommandSync(entry.command, entry.index, total, commandEnv, timeoutMs, null, commandFailures)
  }

  if (commandFailures.length > 0) {
    fail(`${commandFailures.length}/${total} commands failed in shard=${shard.id}:\n${commandFailures.join('\n')}`)
  }
  console.log(`[core-test-shard] PASS shard=${shard.id} elapsed=${((Date.now() - shardStartedAt) / 1000).toFixed(3)}s`)
}

function main() {
  const { jobsArg, listOnly, shardId } = parseArgs(process.argv.slice(2))
  const jobs = resolveJobs(jobsArg)
  const timeoutMs = commandTimeoutMs()
  let plan
  try {
    plan = loadPlan()
  } catch (error) {
    fail(error.message)
  }
  const shard = plan.shards.find(candidate => candidate.id === shardId)
  if (!shard) fail(`unknown shard ${shardId}; expected one of ${plan.shards.map(candidate => candidate.id).join(', ')}`)
  if (shard.commands.length === 0) fail(`shard ${shardId} has no commands`)

  if (listOnly) {
    for (const command of shard.commands) console.log(command)
    return
  }

  const shardStartedAt = Date.now()
  let sharedArtifact = null
  let failure = null
  const commandFailures = []
  try {
    sharedArtifact = maybePrepareSharedArtifact(process.cwd(), shard)
    const effectiveJobs = sharedArtifact ? 1 : jobs
    console.log(`[core-test-shard] START shard=${shard.id} commands=${shard.commands.length}${effectiveJobs > 1 ? ` jobs=${effectiveJobs}` : ''}`)
    if (sharedArtifact) console.log('[core-test-shard] SHARED_ARTIFACT macro-host PASS build_count=1')
    const commandEnv = sharedArtifact ? { ...process.env, ...sharedArtifact.environment } : process.env
    // Pre-create .tmp once before spawning workers so concurrent commands and
    // upstream `haxe` invocations do not race on mkdir(".tmp").
    ensureTmpDir(process.cwd())
    if (effectiveJobs > 1 && shard.commands.length > 1) {
      return runShardParallel(shard, effectiveJobs, commandEnv, timeoutMs, shardStartedAt)
    }
    for (let index = 0; index < shard.commands.length; index++) {
      runCommandSync(shard.commands[index], index, shard.commands.length, commandEnv, timeoutMs, sharedArtifact, commandFailures)
    }
    if (commandFailures.length > 0) {
      fail(`${commandFailures.length}/${shard.commands.length} commands failed in shard=${shard.id}:\n${commandFailures.join('\n')}`)
    }
    console.log(`[core-test-shard] PASS shard=${shard.id} elapsed=${((Date.now() - shardStartedAt) / 1000).toFixed(3)}s`)
  } catch (error) {
    failure = error
    throw error
  } finally {
    if (sharedArtifact) sharedArtifact.finish(failure ? 'failed' : 'passed', failure && failure.message)
  }
}

try {
  const maybePromise = main()
  if (maybePromise && typeof maybePromise.then === 'function') {
    maybePromise.catch(error => {
      console.error(`[core-test-shard] ERROR: ${error.message}`)
      process.exitCode = 1
    })
  }
} catch (error) {
  console.error(`[core-test-shard] ERROR: ${error.message}`)
  process.exitCode = 1
}

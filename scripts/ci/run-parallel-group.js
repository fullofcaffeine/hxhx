#!/usr/bin/env node
/**
 * Runs an explicit JSON manifest of independent `haxe <file.hxml>` or
 * `npm run <script>` test commands through a bounded worker pool.
 *
 * Why this exists: several single npm scripts in `package.json` chain 15-31
 * independent Haxe test invocations (`&&`), leaving 3 of 4 CI runner vCPUs idle
 * for 25-40 minutes. Keeping the exact command list in a reviewed JSON file
 * preserves `scripts/ci/test-entry-reachability.js` reachability while letting
 * CI (and local developers) run the exact same commands concurrently (`--jobs`
 * or `HXHX_TEST_GROUP_JOBS`, defaulting to 3 in CI and 2 locally; set to 1 for
 * strict serial debugging).
 */

const childProcess = require('child_process')
const fs = require('fs')
const path = require('path')

const SCHEMA = 'hxhx.parallel-test-group.v1'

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
  let manifestPath = null
  let jobsArg = null
  let listOnly = false
  for (let index = 0; index < argv.length; index++) {
    const arg = argv[index]
    if (arg === '--jobs') {
      jobsArg = argv[++index]
      if (!jobsArg) fail('--jobs requires a positive integer')
    } else if (arg === '--list') {
      listOnly = true
    } else if (arg.startsWith('--')) {
      fail(`unknown argument: ${arg}`)
    } else if (manifestPath === null) {
      manifestPath = arg
    } else {
      fail(`unexpected extra argument: ${arg}`)
    }
  }
  if (!manifestPath) fail('usage: run-parallel-group.js <manifest.json> [--jobs <n>] [--list]')
  return { jobsArg, listOnly, manifestPath }
}

function resolveJobs(jobsArg) {
  if (jobsArg !== null) return parsePositiveInt(jobsArg, '--jobs')
  const envValue = process.env.HXHX_TEST_GROUP_JOBS
  if (envValue !== undefined && envValue !== '') return parsePositiveInt(envValue, 'HXHX_TEST_GROUP_JOBS')
  return process.env.CI ? 3 : 2
}

/** Parses one strict, shell-free test entry from a parallel-group manifest. */
function parseEntry(entry, index) {
  if (typeof entry !== 'string' || entry.trim() === '') {
    fail(`command ${index + 1} must be a non-empty string`)
  }
  const haxeMatch = entry.match(/^haxe\s+(test\/[A-Za-z0-9_./-]+\.hxml)$/)
  if (haxeMatch) {
    return { label: entry, executable: 'haxe', args: [haxeMatch[1]] }
  }
  const npmMatch = entry.match(/^npm run\s+([A-Za-z0-9:._-]+)$/)
  if (npmMatch) {
    const npm = process.platform === 'win32' ? 'npm.cmd' : 'npm'
    return { label: entry, executable: npm, args: ['run', npmMatch[1]] }
  }
  fail(`command ${index + 1} must be "haxe test/...hxml" or "npm run <script>", got ${JSON.stringify(entry)}`)
}

function loadManifest(manifestPath) {
  const resolved = path.resolve(process.cwd(), manifestPath)
  const manifest = JSON.parse(fs.readFileSync(resolved, 'utf8'))
  if (!manifest || manifest.schema !== SCHEMA) {
    fail(`manifest schema must be ${SCHEMA}`)
  }
  if (typeof manifest.name !== 'string' || manifest.name.trim() === '') {
    fail('manifest name must be a non-empty string')
  }
  if (!Array.isArray(manifest.commands) || manifest.commands.length === 0) {
    fail('manifest commands must be a non-empty array')
  }
  const seen = new Set()
  const entries = manifest.commands.map((command, index) => {
    if (seen.has(command)) fail(`duplicate command in manifest: ${command}`)
    seen.add(command)
    return parseEntry(command, index)
  })
  return { name: manifest.name, entries }
}

function killChildTree(child) {
  if (!child) return
  if (process.platform !== 'win32' && typeof child.pid === 'number' && child.pid > 0) {
    try {
      process.kill(-child.pid, 'SIGKILL')
      return
    } catch (_error) {
      // Fall through to child.kill.
    }
  }
  try {
    child.kill('SIGKILL')
  } catch (_error) {
    // Already exited.
  }
}

function runOne(entry, index, total, activeChildren) {
  const startedAt = Date.now()
  console.log(`[parallel-group] STEP ${index + 1}/${total} START ${entry.label}`)
  return new Promise(resolve => {
    const chunks = []
    let settled = false
    let child
    try {
      child = childProcess.spawn(entry.executable, entry.args, {
        cwd: process.cwd(),
        env: process.env,
        stdio: ['ignore', 'pipe', 'pipe'],
        detached: process.platform !== 'win32'
      })
    } catch (error) {
      resolve({ entry, index, elapsedSeconds: (Date.now() - startedAt) / 1000, error, status: null, signal: null, chunks })
      return
    }
    activeChildren.add(child)
    const finish = outcome => {
      if (settled) return
      settled = true
      activeChildren.delete(child)
      resolve({ entry, index, elapsedSeconds: (Date.now() - startedAt) / 1000, chunks, ...outcome })
    }
    child.stdout.on('data', chunk => chunks.push(chunk.toString('utf8')))
    child.stderr.on('data', chunk => chunks.push(chunk.toString('utf8')))
    child.on('error', error => finish({ error, status: null, signal: null }))
    child.on('close', (code, signal) => finish({ error: null, status: code, signal }))
  })
}

async function runManifest(manifest, jobs) {
  const total = manifest.entries.length
  const startedAt = Date.now()
  // Pre-create .tmp once before parallel workers start so concurrent Haxe
  // invocations do not race on mkdir(".tmp").
  fs.mkdirSync(path.join(process.cwd(), '.tmp'), { recursive: true })
  console.log(`[parallel-group] START group=${manifest.name} steps=${total} jobs=${Math.min(jobs, total)}`)
  const failures = []
  const activeChildren = new Set()
  let nextCursor = 0
  let fatalError = null

  async function worker() {
    while (fatalError === null && nextCursor < total) {
      const index = nextCursor++
      const entry = manifest.entries[index]
      const result = await runOne(entry, index, total, activeChildren)
      const output = result.chunks.join('').replace(/\r?\n$/, '')
      if (output.length > 0) console.log(output)
      if (result.error) {
        if (fatalError === null) fatalError = new Error(`${entry.label} could not start: ${result.error.message}`)
        for (const sibling of activeChildren) killChildTree(sibling)
        return
      }
      if (result.status !== 0) {
        const outcome = result.signal ? `signal ${result.signal}` : `exit ${result.status}`
        const message = `${entry.label} failed with ${outcome} after ${result.elapsedSeconds.toFixed(3)}s`
        if (result.signal || result.status === null) {
          if (fatalError === null) fatalError = new Error(message)
          for (const sibling of activeChildren) killChildTree(sibling)
          return
        }
        failures.push(message)
        console.error(`[parallel-group] STEP ${index + 1}/${total} FAIL ${message}`)
        continue
      }
      console.log(`[parallel-group] STEP ${index + 1}/${total} PASS ${entry.label} elapsed=${result.elapsedSeconds.toFixed(3)}s`)
    }
  }

  const workers = []
  for (let w = 0; w < Math.min(jobs, total); w++) workers.push(worker())
  await Promise.all(workers)
  if (fatalError !== null) throw fatalError
  if (failures.length > 0) {
    fail(`${failures.length}/${total} steps failed in group=${manifest.name}:\n${failures.join('\n')}`)
  }
  console.log(`[parallel-group] PASS group=${manifest.name} steps=${total} elapsed=${((Date.now() - startedAt) / 1000).toFixed(3)}s`)
}

async function main() {
  const { jobsArg, listOnly, manifestPath } = parseArgs(process.argv.slice(2))
  const jobs = resolveJobs(jobsArg)
  const manifest = loadManifest(manifestPath)
  if (listOnly) {
    for (const entry of manifest.entries) console.log(entry.label)
    return
  }
  await runManifest(manifest, jobs)
}

if (require.main === module) {
  main().catch(error => {
    console.error(`[parallel-group] ERROR: ${error.message}`)
    process.exitCode = 1
  })
}

module.exports = {
  SCHEMA,
  loadManifest,
  parseEntry,
  resolveJobs
}

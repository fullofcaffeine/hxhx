#!/usr/bin/env node
/** Contract tests for scripts/ci/run-parallel-group.js and its reviewed manifests. */

const assert = require('assert')
const childProcess = require('child_process')
const { EventEmitter } = require('events')
const fs = require('fs')
const os = require('os')
const path = require('path')
const vm = require('vm')
const { SCHEMA, loadManifest, parseEntry, resolveJobs } = require('./run-parallel-group')

const repoRoot = process.cwd()

for (const relative of [
  'scripts/ci/groups/stage3-call-argument-policy.json',
  'scripts/ci/groups/runtime-type-neko.json',
  'scripts/ci/groups/hih-generic-function-decl.json'
]) {
  const manifest = loadManifest(path.join(repoRoot, relative))
  assert.ok(manifest.entries.length > 0, `${relative}: must list commands`)
  const listed = childProcess.spawnSync(process.execPath, [
    path.join(repoRoot, 'scripts/ci/run-parallel-group.js'),
    relative,
    '--list'
  ], { cwd: repoRoot, encoding: 'utf8' })
  assert.strictEqual(listed.status, 0, `${relative}: --list failed\n${listed.stderr}`)
  assert.strictEqual(
    listed.stdout.trim().split(/\r?\n/).length,
    manifest.entries.length,
    `${relative}: --list count mismatch`
  )
}

assert.deepStrictEqual(parseEntry('haxe test/example_test.hxml', 0), {
  label: 'haxe test/example_test.hxml',
  executable: 'haxe',
  args: ['test/example_test.hxml']
})
assert.strictEqual(parseEntry('npm run test:m14:neko-prototypes', 0).args.join(' '), 'run test:m14:neko-prototypes')
assert.throws(() => parseEntry('bash -c "rm -rf /"', 0), /must be "haxe test/)
assert.throws(() => parseEntry('haxe test/a.hxml && echo bad', 0), /must be "haxe test/)
assert.strictEqual(resolveJobs('3'), 3)
assert.throws(() => resolveJobs('0'), /positive integer/)

const tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'hxhx-parallel-group-'))
try {
  const dupManifest = path.join(tempDir, 'dup.json')
  fs.writeFileSync(dupManifest, JSON.stringify({
    schema: SCHEMA,
    name: 'dup',
    commands: ['haxe test/a.hxml', 'haxe test/a.hxml']
  }))
  assert.throws(() => loadManifest(dupManifest), /duplicate command/)

  const validManifest = path.join(tempDir, 'valid.json')
  fs.writeFileSync(validManifest, JSON.stringify({
    schema: SCHEMA,
    name: 'tmp-precreate',
    commands: ['haxe test/a.hxml', 'haxe test/b.hxml']
  }))
  const listDir = path.join(tempDir, 'list-cwd')
  fs.mkdirSync(listDir)
  const listRun = childProcess.spawnSync(process.execPath, [
    path.join(repoRoot, 'scripts/ci/run-parallel-group.js'),
    validManifest,
    '--list'
  ], { cwd: listDir, encoding: 'utf8' })
  assert.strictEqual(listRun.status, 0, `--list failed: ${listRun.stderr}`)
  assert.strictEqual(fs.existsSync(path.join(listDir, '.tmp')), false, '--list must not create .tmp')

  const execDir = path.join(tempDir, 'exec-cwd')
  fs.mkdirSync(execDir)
  const runnerSource = fs.readFileSync(path.join(repoRoot, 'scripts/ci/run-parallel-group.js'), 'utf8')
  const spawned = []
  const runtime = { argv: ['node', 'run-parallel-group.js', validManifest, '--jobs', '2'], platform: 'linux', env: {}, cwd: () => execDir }
  const runnerModule = { exports: {} }
  let finishedWorkers = 0
  let resolveDone
  const allClosed = new Promise(resolve => {
    resolveDone = resolve
  })
  const fakeRequire = name => {
    if (name === 'fs') return fs
    if (name === 'path') return path
    if (name === 'child_process') return {
      spawn: (executable, args) => {
        const tmpPath = path.join(execDir, '.tmp')
        assert.ok(fs.existsSync(tmpPath) && fs.statSync(tmpPath).isDirectory(), '.tmp must exist before parallel-group spawns workers')
        spawned.push(`${executable} ${args.join(' ')}`)
        const child = new EventEmitter()
        child.stdout = new EventEmitter()
        child.stderr = new EventEmitter()
        setImmediate(() => {
          child.emit('close', 0, null)
          finishedWorkers += 1
          if (finishedWorkers === 2) resolveDone()
        })
        return child
      }
    }
    throw new Error(`unexpected dependency: ${name}`)
  }
  fakeRequire.main = runnerModule
  vm.runInNewContext(runnerSource, {
    process: runtime,
    console: { log: () => {}, error: () => {} },
    module: runnerModule,
    exports: runnerModule.exports,
    require: fakeRequire,
    setImmediate
  }, { filename: 'run-parallel-group.js' })
  allClosed.then(() => new Promise(resolve => setImmediate(resolve))).then(() => {
    try {
      assert.strictEqual(runtime.exitCode || 0, 0, 'parallel-group runner must succeed')
      assert.strictEqual(spawned.length, 2, 'parallel-group runner must spawn all commands')
      assert.ok(fs.existsSync(path.join(execDir, '.tmp')), 'parallel-group runner must pre-create .tmp')
    } finally {
      fs.rmSync(tempDir, { recursive: true, force: true })
    }
    console.log('RUN_PARALLEL_GROUP_CONTRACT:PASS')
  }).catch(error => {
    fs.rmSync(tempDir, { recursive: true, force: true })
    console.error(error)
    process.exit(1)
  })
} catch (error) {
  fs.rmSync(tempDir, { recursive: true, force: true })
  throw error
}

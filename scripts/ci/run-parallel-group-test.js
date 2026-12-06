#!/usr/bin/env node
/** Contract tests for scripts/ci/run-parallel-group.js and its reviewed manifests. */

const assert = require('assert')
const childProcess = require('child_process')
const fs = require('fs')
const os = require('os')
const path = require('path')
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
} finally {
  fs.rmSync(tempDir, { recursive: true, force: true })
}

console.log('RUN_PARALLEL_GROUP_CONTRACT:PASS')

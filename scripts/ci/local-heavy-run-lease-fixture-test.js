#!/usr/bin/env node
/** Verify safe cooperative lease acquisition, recovery, heartbeat, and release. */

'use strict'

const assert = require('assert')
const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawn, spawnSync } = require('child_process')
const {
  LEASE_SCHEMA,
  acquireLease,
  inspectLease,
  readLeaseSnapshot,
  releaseLease,
  touchLease,
} = require('../hxhx/local-heavy-run-lease.js')

const owner = { status: 'found', pid: 4101, startedAt: 'Sat Jul 18 12:00:00 2026' }
const competitor = { status: 'found', pid: 4102, startedAt: 'Sat Jul 18 12:00:01 2026' }

function identities(entries) {
  return pid => entries.get(pid) || { status: 'missing' }
}

function acquire(leasePath, identityMap, overrides = {}) {
  return acquireLease({
    leasePath,
    ownerPid: overrides.ownerPid || owner.pid,
    label: overrides.label || 'fixture-gate',
    repository: overrides.repository || 'fixture-repository',
    nowMs: overrides.nowMs || Date.parse('2026-07-18T18:00:00.000Z'),
    lookupIdentity: identities(identityMap),
    token: overrides.token || 'a'.repeat(32),
    staleAfterMs: 1_000,
  })
}

function sleepSync(milliseconds) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, milliseconds)
}

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'haxe-heavy-lease-fixture-'))
const leasePath = path.join(temp, 'shared.lease.json')
const capacityScript = path.resolve(__dirname, '../hxhx/check-local-capacity.js')
const wrapperScript = path.resolve(__dirname, '../hxhx/with-heavy-run-lease.js')
const { waitingStateSignature } = require(wrapperScript)

try {
  const active = new Map([
    [owner.pid, owner],
    [competitor.pid, competitor],
  ])
  const first = acquire(leasePath, active)
  assert.strictEqual(first.status, 'acquired')
  assert.strictEqual(readLeaseSnapshot(leasePath).record.schema, LEASE_SCHEMA)

  const reentrant = acquire(leasePath, active, { token: 'b'.repeat(32) })
  assert.strictEqual(reentrant.status, 'reentrant')
  assert.strictEqual(reentrant.record.owner.token, 'a'.repeat(32))

  const blocked = acquire(leasePath, active, {
    ownerPid: competitor.pid,
    token: 'b'.repeat(32),
  })
  assert.strictEqual(blocked.status, 'busy')
  assert.strictEqual(blocked.inspection.reason, 'owner_active')

  const stableWait = {
    status: 'busy',
    reason: 'owner_active',
    ownerPid: owner.pid,
    ownerStartedAt: owner.startedAt,
    ownerLabel: 'fixture-gate',
    ownerRepository: 'fixture-repository',
    heartbeatAgeMs: 10
  }
  assert.strictEqual(
    waitingStateSignature(stableWait),
    waitingStateSignature({ ...stableWait, heartbeatAgeMs: 900 }),
    'heartbeat age alone must not repeat the waiting message'
  )
  assert.notStrictEqual(
    waitingStateSignature(stableWait),
    waitingStateSignature({ ...stableWait, ownerPid: competitor.pid }),
    'a different owner must produce a new waiting state'
  )

  const notOwned = releaseLease({
    leasePath,
    ownerPid: competitor.pid,
    lookupIdentity: identities(active),
  })
  assert.strictEqual(notOwned.status, 'not_owned')
  assert.strictEqual(readLeaseSnapshot(leasePath).status, 'read')

  const heartbeatBefore = fs.statSync(leasePath).mtimeMs
  assert.strictEqual(touchLease({ leasePath, ownerToken: 'a'.repeat(32), nowMs: heartbeatBefore + 500 }), true)
  assert.ok(fs.statSync(leasePath).mtimeMs >= heartbeatBefore + 499)

  const released = releaseLease({ leasePath, ownerPid: owner.pid, lookupIdentity: identities(active) })
  assert.strictEqual(released.status, 'released')
  assert.strictEqual(readLeaseSnapshot(leasePath).status, 'missing')

  acquire(leasePath, active)
  const ownerGone = new Map([[competitor.pid, competitor]])
  const recoveredMissing = acquire(leasePath, ownerGone, {
    ownerPid: competitor.pid,
    token: 'c'.repeat(32),
  })
  assert.strictEqual(recoveredMissing.status, 'acquired')
  assert.strictEqual(recoveredMissing.recoveredReason, 'owner_missing')
  releaseLease({ leasePath, ownerPid: competitor.pid, ownerToken: 'c'.repeat(32) })

  acquire(leasePath, active)
  const reused = new Map([
    [owner.pid, { ...owner, startedAt: 'Sat Jul 18 12:10:00 2026' }],
    [competitor.pid, competitor],
  ])
  const recoveredReuse = acquire(leasePath, reused, {
    ownerPid: competitor.pid,
    token: 'd'.repeat(32),
  })
  assert.strictEqual(recoveredReuse.status, 'acquired')
  assert.strictEqual(recoveredReuse.recoveredReason, 'owner_pid_reused')
  releaseLease({ leasePath, ownerPid: competitor.pid, ownerToken: 'd'.repeat(32) })

  fs.writeFileSync(leasePath, '{')
  const recentMalformed = inspectLease(leasePath, {
    nowMs: fs.statSync(leasePath).mtimeMs + 100,
    staleAfterMs: 1_000,
    lookupIdentity: identities(active),
  })
  assert.strictEqual(recentMalformed.status, 'busy')
  assert.strictEqual(recentMalformed.reason, 'lease_initializing')
  const old = new Date(Date.now() - 5_000)
  fs.utimesSync(leasePath, old, old)
  const recoveredMalformed = acquire(leasePath, active, { token: 'e'.repeat(32), nowMs: Date.now() })
  assert.strictEqual(recoveredMalformed.status, 'acquired')
  assert.strictEqual(recoveredMalformed.recoveredReason, 'malformed_expired')
  releaseLease({ leasePath, ownerPid: owner.pid, ownerToken: 'e'.repeat(32) })

  fs.writeFileSync(leasePath, `${JSON.stringify({ schema: 'future.lease.v9' })}\n`)
  const mismatch = acquire(leasePath, active, { token: 'f'.repeat(32) })
  assert.strictEqual(mismatch.status, 'incompatible')
  assert.strictEqual(mismatch.inspection.reason, 'schema_mismatch')
  assert.strictEqual(readLeaseSnapshot(leasePath).status, 'read')

  fs.unlinkSync(leasePath)
  const idleFixture = path.join(temp, 'idle.json')
  const cliLease = path.join(temp, 'cli.lease.json')
  fs.writeFileSync(
    idleFixture,
    `${JSON.stringify({ cpuCount: 8, loadavg: [1, 1, 1], ci: false, processes: [] })}\n`
  )
  const admitted = spawnSync(
    process.execPath,
    [
      capacityScript,
      '--policy',
      'require',
      '--wait-seconds',
      '1',
      '--poll-seconds',
      '0.01',
      '--fixture',
      idleFixture,
      '--lease-owner-pid',
      String(process.pid),
      '--lease-file',
      cliLease,
      '--label',
      'fixture-cli',
    ],
    { encoding: 'utf8' }
  )
  assert.strictEqual(admitted.status, 0, admitted.stderr)
  assert.match(admitted.stdout, /HXHX_LOCAL_CAPACITY:PASS/)
  assert.match(admitted.stdout, /queue=admitted_immediately/)
  assert.strictEqual(readLeaseSnapshot(cliLease).status, 'read')

  const cliRelease = spawnSync(
    process.execPath,
    [
      capacityScript,
      '--release-lease',
      '--lease-owner-pid',
      String(process.pid),
      '--lease-file',
      cliLease,
    ],
    { encoding: 'utf8' }
  )
  assert.strictEqual(cliRelease.status, 0, cliRelease.stderr)
  assert.match(cliRelease.stdout, /HXHX_LOCAL_CAPACITY:LEASE_RELEASED/)
  assert.strictEqual(readLeaseSnapshot(cliLease).status, 'missing')

  const ciFixture = path.join(temp, 'ci.json')
  const ciLease = path.join(temp, 'ci.lease.json')
  fs.writeFileSync(
    ciFixture,
    `${JSON.stringify({ cpuCount: 8, loadavg: [1, 1, 1], ci: true, processes: [] })}\n`
  )
  const ci = spawnSync(
    process.execPath,
    [
      capacityScript,
      '--policy',
      'require',
      '--wait-seconds',
      '1',
      '--fixture',
      ciFixture,
      '--lease-owner-pid',
      String(process.pid),
      '--lease-file',
      ciLease,
    ],
    { encoding: 'utf8' }
  )
  assert.strictEqual(ci.status, 0, ci.stderr)
  assert.strictEqual(readLeaseSnapshot(ciLease).status, 'missing')

  const competingLease = path.join(temp, 'competing.lease.json')
  const competingOwner = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], {
    stdio: 'ignore',
  })
  try {
    const competing = acquireLease({
      leasePath: competingLease,
      ownerPid: competingOwner.pid,
      label: 'other-repository-gate',
      repository: 'other-repository',
      token: '9'.repeat(32),
    })
    assert.strictEqual(competing.status, 'acquired')

    const timedOut = spawnSync(
      process.execPath,
      [
        capacityScript,
        '--policy',
        'require',
        '--wait-seconds',
        '0.03',
        '--poll-seconds',
        '0.01',
        '--fixture',
        idleFixture,
        '--lease-owner-pid',
        String(process.pid),
        '--lease-file',
        competingLease,
        '--label',
        'waiting-repository-gate',
      ],
      { encoding: 'utf8' }
    )
    assert.strictEqual(timedOut.status, 75, timedOut.stderr)
    assert.strictEqual((timedOut.stdout.match(/HXHX_LOCAL_CAPACITY:WAITING/g) || []).length, 1)
    assert.match(timedOut.stdout, /observations=cooperative_lease/)
    assert.match(timedOut.stdout, /HXHX_LOCAL_CAPACITY:BLOCKED/)
    assert.match(timedOut.stdout, /queue=timed_out/)
    process.kill(competingOwner.pid, 0)
    assert.strictEqual(readLeaseSnapshot(competingLease).record.owner.pid, competingOwner.pid)

    const wrapperTimedOut = spawnSync(
      process.execPath,
      [
        wrapperScript,
        '--wait-seconds',
        '0.05',
        '--poll-seconds',
        '0.01',
        '--lease-file',
        competingLease,
        '--label',
        'waiting-wrapper-gate',
        '--',
        process.execPath,
        '-e',
        'process.exit(0)'
      ],
      {
        encoding: 'utf8',
        env: {
          ...process.env,
          CI: '',
          HAXE_FAMILY_HEAVY_RUN_LEASE_OWNER_PID: '',
          HXHX_HEAVY_RUN_LEASE_OWNER_PID: ''
        }
      }
    )
    assert.strictEqual(wrapperTimedOut.status, 75, wrapperTimedOut.stderr)
    assert.strictEqual(
      (wrapperTimedOut.stderr.match(/HAXE_FAMILY_HEAVY_RUN:WAITING/g) || []).length,
      1,
      wrapperTimedOut.stdout
    )
    releaseLease({ leasePath: competingLease, ownerPid: competingOwner.pid, ownerToken: '9'.repeat(32) })
  } finally {
    competingOwner.kill('SIGTERM')
  }

  const abandonedLease = path.join(temp, 'abandoned.lease.json')
  const orphanLaunch = spawnSync(
    'sh',
    ['-c', '"$1" -e \'setInterval(() => {}, 1000)\' </dev/null >/dev/null 2>&1 & echo $!', 'sh', process.execPath],
    { encoding: 'utf8' }
  )
  assert.strictEqual(orphanLaunch.status, 0, orphanLaunch.stderr)
  const abandonedOwnerPid = Number(orphanLaunch.stdout.trim())
  assert.ok(Number.isInteger(abandonedOwnerPid) && abandonedOwnerPid > 0)
  const abandonedAdmission = spawnSync(
    process.execPath,
    [
      capacityScript,
      '--policy',
      'require',
      '--wait-seconds',
      '1',
      '--fixture',
      idleFixture,
      '--lease-owner-pid',
      String(abandonedOwnerPid),
      '--lease-file',
      abandonedLease,
      '--label',
      'abandoned-owner-gate',
    ],
    { encoding: 'utf8', env: { ...process.env, HXHX_HEAVY_RUN_LEASE_HEARTBEAT_MS: '20' } }
  )
  assert.strictEqual(abandonedAdmission.status, 0, abandonedAdmission.stderr)
  assert.strictEqual(readLeaseSnapshot(abandonedLease).status, 'read')
  process.kill(abandonedOwnerPid, 'SIGKILL')
  for (let attempt = 0; attempt < 50 && readLeaseSnapshot(abandonedLease).status !== 'missing'; attempt += 1) {
    sleepSync(20)
  }
  assert.strictEqual(readLeaseSnapshot(abandonedLease).status, 'missing')

  const nestedLease = path.join(temp, 'nested-wrapper.lease.json')
  const nestedWrapper = spawnSync(
    process.execPath,
    [
      wrapperScript,
      '--wait-seconds',
      '0',
      '--lease-file',
      nestedLease,
      '--label',
      'outer-wrapper-fixture',
      '--',
      process.execPath,
      wrapperScript,
      '--wait-seconds',
      '0',
      '--lease-file',
      nestedLease,
      '--label',
      'inner-wrapper-fixture',
      '--',
      process.execPath,
      '-e',
      'console.log("NESTED_WRAPPER_CHILD:PASS")',
    ],
    {
      encoding: 'utf8',
      env: {
        ...process.env,
        CI: '',
        HAXE_FAMILY_HEAVY_RUN_LEASE_OWNER_PID: '',
        HXHX_HEAVY_RUN_LEASE_OWNER_PID: '',
      },
    }
  )
  assert.strictEqual(nestedWrapper.status, 0, nestedWrapper.stderr)
  assert.match(nestedWrapper.stderr, /HAXE_FAMILY_HEAVY_RUN:ACQUIRED/)
  assert.match(nestedWrapper.stderr, /HAXE_FAMILY_HEAVY_RUN:REENTRANT/)
  assert.strictEqual(nestedWrapper.stdout, 'NESTED_WRAPPER_CHILD:PASS\n', 'scheduling diagnostics must not alter child stdout')
  assert.match(nestedWrapper.stderr, /HAXE_FAMILY_HEAVY_RUN:LEASE_RELEASED/)
  assert.strictEqual(readLeaseSnapshot(nestedLease).status, 'missing')

  // Verify external scheduler wrapper parsing, outer delegation, recursion guard, and --lease-file isolation.
  const { parseExternalWrapper } = require('../hxhx/with-heavy-run-lease.js')
  assert.deepStrictEqual(parseExternalWrapper(''), [])
  assert.deepStrictEqual(parseExternalWrapper('scheduler run --'), ['scheduler', 'run', '--'])
  assert.deepStrictEqual(parseExternalWrapper('["scheduler","--label","a b","--"]'), ['scheduler', '--label', 'a b', '--'])
  assert.throws(() => parseExternalWrapper('[invalid'), /JSON array is invalid/)
  assert.throws(() => parseExternalWrapper('["ok", ""]'), /non-empty strings/)

  const fakeSchedulerPath = path.join(temp, 'fake-scheduler.js')
  const schedulerLogPath = path.join(temp, 'fake-scheduler.log')
  fs.writeFileSync(
    fakeSchedulerPath,
    [
      "const fs = require('fs')",
      "const { spawnSync } = require('child_process')",
      `fs.appendFileSync(${JSON.stringify(schedulerLogPath)}, 'INVOKED\\n')`,
      'const cmd = process.argv.slice(2)',
      "const res = spawnSync(cmd[0], cmd.slice(1), { stdio: 'inherit', env: { ...process.env, FAKE_SCHEDULER_SEEN: 'yes' } })",
      'process.exit(res.status === null ? 1 : res.status)',
      '',
    ].join('\n'),
    'utf8'
  )

  // Explicit --lease-file stays isolated from ambient HXHX_HEAVY_RUN_EXTERNAL_WRAPPER.
  const isolatedLease = path.join(temp, 'isolated-wrapper.lease.json')
  const isolatedRun = spawnSync(
    process.execPath,
    [
      wrapperScript,
      '--wait-seconds',
      '0',
      '--lease-file',
      isolatedLease,
      '--',
      process.execPath,
      '-e',
      'console.log(process.env.FAKE_SCHEDULER_SEEN || "NO_SCHEDULER")',
    ],
    {
      encoding: 'utf8',
      env: {
        ...process.env,
        CI: '',
        HAXE_FAMILY_HEAVY_RUN_LEASE_OWNER_PID: '',
        HXHX_HEAVY_RUN_LEASE_OWNER_PID: '',
        HXHX_HEAVY_RUN_EXTERNAL_WRAPPER: JSON.stringify([process.execPath, fakeSchedulerPath]),
        HXHX_HEAVY_RUN_EXTERNAL_WRAPPER_ACTIVE: '',
      },
    }
  )
  assert.strictEqual(isolatedRun.status, 0, isolatedRun.stderr)
  assert.strictEqual(isolatedRun.stdout, 'NO_SCHEDULER\n')
  assert.strictEqual(fs.existsSync(schedulerLogPath), false)

  // Explicit --external-wrapper wraps once, forwards exit codes, and does not double-wrap nested calls.
  const delegatedLease = path.join(temp, 'delegated-wrapper.lease.json')
  const delegatedRun = spawnSync(
    process.execPath,
    [
      wrapperScript,
      '--wait-seconds',
      '0',
      '--lease-file',
      delegatedLease,
      '--external-wrapper',
      JSON.stringify([process.execPath, fakeSchedulerPath]),
      '--',
      process.execPath,
      wrapperScript,
      '--wait-seconds',
      '0',
      '--lease-file',
      delegatedLease,
      '--external-wrapper',
      JSON.stringify([process.execPath, fakeSchedulerPath]),
      '--',
      process.execPath,
      '-e',
      'console.log(process.env.FAKE_SCHEDULER_SEEN + ":" + process.env.HXHX_HEAVY_RUN_EXTERNAL_WRAPPER_ACTIVE)',
    ],
    {
      encoding: 'utf8',
      env: {
        ...process.env,
        CI: '',
        HAXE_FAMILY_HEAVY_RUN_LEASE_OWNER_PID: '',
        HXHX_HEAVY_RUN_LEASE_OWNER_PID: '',
        HXHX_HEAVY_RUN_EXTERNAL_WRAPPER: '',
        HXHX_HEAVY_RUN_EXTERNAL_WRAPPER_ACTIVE: '',
      },
    }
  )
  assert.strictEqual(delegatedRun.status, 0, delegatedRun.stderr)
  assert.strictEqual(delegatedRun.stdout, 'yes:1\n')
  assert.match(delegatedRun.stderr, /HAXE_FAMILY_HEAVY_RUN:EXTERNAL_WRAPPER/)
  assert.strictEqual(fs.readFileSync(schedulerLogPath, 'utf8').trim().split('\n').length, 1, 'external wrapper must run exactly once')
  assert.strictEqual(readLeaseSnapshot(delegatedLease).status, 'missing')

  console.log('LOCAL_HEAVY_RUN_LEASE_FIXTURE:PASS')
} finally {
  fs.rmSync(temp, { recursive: true, force: true })
}

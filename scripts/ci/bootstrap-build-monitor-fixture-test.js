#!/usr/bin/env node
'use strict'

// Exercise the real build wrapper without compiling the compiler. Long-lived
// timers must not retain its output pipe or survive a finished/failed build.
const assert = require('assert/strict')
const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawn, spawnSync } = require('child_process')

const root = path.resolve(__dirname, '../..')
const temporary = fs.mkdtempSync(path.join(os.tmpdir(), 'hxhx-build-monitors-'))
const fixture = path.join(temporary, 'repo')
const bin = path.join(temporary, 'bin')
const pids = path.join(temporary, 'pids')
const control = spawn('/bin/sleep', ['120'], { stdio: 'ignore' })

function active(pid) {
  const result = spawnSync('ps', ['-o', 'state=', '-p', String(pid)], { encoding: 'utf8' })
  return result.status === 0 && result.stdout.trim() !== '' && !result.stdout.trim().startsWith('Z')
}

function executable(name, text) {
  fs.writeFileSync(path.join(bin, name), text, { mode: 0o755 })
}

try {
  for (const directory of [bin, pids, path.join(fixture, 'scripts/hxhx'), path.join(fixture, 'packages/hxhx/bootstrap_out')]) {
    fs.mkdirSync(directory, { recursive: true })
  }
  for (const name of ['build-hxhx.sh', 'stage0-process-watchdog.sh']) {
    fs.copyFileSync(path.join(root, 'scripts/hxhx', name), path.join(fixture, 'scripts/hxhx', name))
  }
  assert.equal(spawnSync('git', ['init', '-q', fixture]).status, 0)
  fs.writeFileSync(path.join(fixture, 'packages/hxhx/bootstrap_out/dune'), '; fixture\n')
  executable('ocamlc', '#!/usr/bin/env bash\nexit 0\n')
  executable('sleep', `#!/usr/bin/env bash
printf '%s\\n' "$$" > "$MONITOR_PIDS/$$.pid"
exec /bin/sleep "$@"
`)
  executable('dune', `#!/usr/bin/env bash
set -euo pipefail
if [ "\${1:-}" = "--version" ]; then
  echo "3.21.0"
  exit 0
fi
if [ -n "\${MONITOR_DUNE_TRACE:-}" ]; then
  printf '%s\\n' "$*" >> "$MONITOR_DUNE_TRACE"
fi
if [ "$MONITOR_CASE" = timeout ]; then
  sleep 60 &
  wait
  exit 0
fi
/bin/sleep 0.2
if [ "$MONITOR_CASE" = failure ]; then exit 7; fi
target="\${!#}"
mkdir -p _build/default
touch "_build/default/$(basename "$target")"
`)

  const duneTrace = path.join(temporary, 'dune.trace')
  for (const name of ['success', 'failure', 'timeout']) {
    fs.writeFileSync(duneTrace, '')
    const started = Date.now()
    const result = spawnSync('bash', ['-c', 'set -euo pipefail; artifact="$(bash "$1")"; printf "%s\\n" "$artifact"', 'fixture', path.join(fixture, 'scripts/hxhx/build-hxhx.sh')], {
      encoding: 'utf8',
      timeout: 15000,
      env: {
        ...process.env,
        PATH: bin + path.delimiter + process.env.PATH,
        MONITOR_CASE: name,
        MONITOR_PIDS: pids,
        MONITOR_DUNE_TRACE: duneTrace,
        HXHX_DUNE_JOBS: name === 'success' ? '2' : 'auto',
        DUNE_JOBS: '',
        HXHX_FORCE_STAGE0: '0',
        HXHX_FORBID_STAGE0: '1',
        HXHX_BOOTSTRAP_BUILD_DIR: path.join(temporary, 'build-' + name),
        HXHX_BOOTSTRAP_BUILD_PRUNE: '0',
        HXHX_BOOTSTRAP_PREFER_NATIVE: '0',
        HXHX_BOOTSTRAP_HEARTBEAT: '60',
        HXHX_BOOTSTRAP_BUILD_TIMEOUT_SECS: name === 'timeout' ? '1' : '60',
      },
    })
    assert.ifError(result.error)
    assert.equal(result.status, name === 'success' ? 0 : name === 'failure' ? 7 : 124, result.stderr)
    assert.ok(Date.now() - started < 15000, 'build waited for an unused timer')
    if (name === 'success') {
      assert.equal(result.stdout.trim(), path.join(temporary, 'build-success/_build/default/out.bc'))
      assert.ok(fs.existsSync(result.stdout.trim()))
      assert.equal(fs.readFileSync(duneTrace, 'utf8').trim(), 'build -j 2 ./out.bc')
    } else {
      assert.equal(result.stdout, '')
    }
    const observed = fs.readdirSync(pids)
    assert.ok(observed.length >= 2, 'fixture did not observe the monitor timers')
    for (const file of observed) {
      assert.ok(!active(Number(fs.readFileSync(path.join(pids, file), 'utf8'))), 'owned timer or build child survived: ' + file)
    }
    assert.ok(active(control.pid), 'cleanup stopped the unrelated control process')
    console.log('BOOTSTRAP_BUILD_MONITORS:PASS ' + name)
  }

  // A quiet compiler must expose flushed phase records before it exits, keep
  // caller-owned files, and apply the same retention policy to owned logs.
  executable('haxe', `#!/usr/bin/env bash
set -euo pipefail
if [ "\${REFLAXE_OCAML_PROGRESS_FILE:-}" = /dev/stderr ]; then
  printf 'fixture_phase_begin\\n' >&2
elif [ -n "\${REFLAXE_OCAML_PROGRESS_FILE:-}" ]; then
  printf 'fixture_phase_begin\\n' >> "$REFLAXE_OCAML_PROGRESS_FILE"
fi
/bin/sleep 2
exit 7
`)
  for (const name of ['cleanup', 'retain', 'external', 'timeout', 'direct', 'disabled']) {
    const logDir = path.join(temporary, 'progress-' + name)
    fs.mkdirSync(logDir)
    const external = path.join(logDir, 'caller.log')
    if (name === 'external') fs.writeFileSync(external, 'caller record\n')
    const previousTimers = new Set(fs.readdirSync(pids))
    const result = spawnSync('bash', [path.join(fixture, 'scripts/hxhx/build-hxhx.sh')], {
      encoding: 'utf8', timeout: 15000,
      env: {
        ...process.env,
        PATH: bin + path.delimiter + process.env.PATH,
        MONITOR_PIDS: pids,
        HAXE_BIN: path.join(bin, 'haxe'), HAXE_CONNECT: '',
        HXHX_FORCE_STAGE0: '1', HXHX_FORBID_STAGE0: '0',
        HXHX_STAGE0_USE_REPO_SERVER: '0', HXHX_STAGE0_OCAML_BUILD: 'byte',
        HXHX_STAGE0_OUTPUT_DIR: path.join(temporary, 'source-' + name),
        HXHX_STAGE0_PROGRESS: name === 'disabled' ? '0' : '1',
        HXHX_STAGE0_TELEMETRY: '0',
        HXHX_STAGE0_HEARTBEAT: name === 'direct' ? '0' : '1',
        HXHX_STAGE0_FAILFAST_SECS: name === 'direct' ? '0' : name === 'timeout' ? '1' : '10',
        HXHX_KEEP_LOGS: name === 'retain' ? '1' : '0', HXHX_LOG_DIR: logDir,
        REFLAXE_OCAML_PROGRESS_FILE: name === 'external' ? external : '',
      },
    })
    assert.ifError(result.error)
    // The source watchdog reports 1 when it stops a timed-out compiler;
    // ordinary compiler failures retain their original exit status.
    assert.equal(result.status, name === 'timeout' ? 1 : 7, result.stderr)
    assert.equal(result.stdout, '', 'phase output polluted artifact stdout')
    const timers = fs.readdirSync(pids).filter(file => !previousTimers.has(file))
    if (name === 'direct') {
      assert.equal(timers.length, 0, 'direct execution unexpectedly started monitor timers')
    } else {
      assert.ok(timers.length > 0, 'fixture did not observe new source monitor timers')
    }
    for (const file of timers) {
      assert.ok(!active(Number(fs.readFileSync(path.join(pids, file), 'utf8'))), 'owned source timer survived: ' + file)
    }
    assert.ok(active(control.pid), 'source cleanup stopped the unrelated control process')
    if (name === 'disabled') {
      assert.ok(!result.stderr.includes('fixture_phase_begin'))
    } else {
      assert.match(result.stderr, /fixture_phase_begin/)
      if (!['timeout', 'direct'].includes(name)) {
        assert.match(result.stderr, /Stage0 latest progress:\nfixture_phase_begin/)
      }
    }
    const files = fs.readdirSync(logDir)
    if (name === 'retain') {
      assert.equal(files.length, 2)
      const progress = files.find(file => file.startsWith('hxhx-stage0-progress.'))
      assert.ok(progress)
      assert.equal(fs.readFileSync(path.join(logDir, progress), 'utf8'), 'fixture_phase_begin\n')
    } else if (name === 'external') {
      assert.deepEqual(files, ['caller.log'])
      assert.equal(fs.readFileSync(external, 'utf8'), 'caller record\nfixture_phase_begin\n')
    } else {
      assert.deepEqual(files, [])
    }
    console.log('STAGE0_BUILD_PROGRESS:PASS ' + name)
  }
} finally {
  for (const file of fs.existsSync(pids) ? fs.readdirSync(pids) : []) {
    try { process.kill(Number(fs.readFileSync(path.join(pids, file), 'utf8')), 'SIGTERM') } catch (_) {}
  }
  control.kill('SIGTERM')
  fs.rmSync(temporary, { recursive: true, force: true })
}

#!/usr/bin/env node
/** Contract tests for complete shard coverage and fail-closed aggregation. */

const childProcess = require('child_process')
const fs = require('fs')
const os = require('os')
const path = require('path')
const vm = require('vm')
const {
  evaluateAggregateResults,
  jobsRequiredAtTier,
  loadPlan,
  parseAggregateCommands,
  validateManifest
} = require('./core-test-shards')
const { loadPlan: loadMacroHostPlan } = require('./macro-host-test-artifact')

const repoRoot = process.cwd()

function fail(message) {
  console.error(`[core-test-shard-fixture-test] ERROR: ${message}`)
  process.exit(1)
}

function assert(condition, message) {
  if (!condition) fail(message)
}

function expectThrow(callback, snippet, label) {
  let error = null
  try {
    callback()
  } catch (caught) {
    error = caught
  }
  assert(error, `${label} unexpectedly passed`)
  assert(error.message.includes(snippet), `${label} did not report ${JSON.stringify(snippet)}: ${error.message}`)
}

function runScript(script, args, env = process.env) {
  return childProcess.spawnSync(process.execPath, [path.join(repoRoot, script), ...args], {
    cwd: repoRoot,
    encoding: 'utf8',
    env
  })
}

function requireIncludes(content, snippet, label) {
  assert(content.includes(snippet), `${label} must include ${JSON.stringify(snippet)}`)
}

/** Exercise the real runner without compiling products or starting external commands. */
function checkCommandFailureReporting() {
  const source = fs.readFileSync(path.join(__dirname, 'core-test-shard.js'), 'utf8')
  const commands = ['test:first', 'test:middle', 'test:last']
  function observe(outcomes, shared = false, corrupt = false, env = {}, extraArgs = []) {
    const invoked = []
    const options = []
    const lines = []
    const artifactResults = []
    const mkdirCalls = []
    const runtime = { argv: ['node', 'core-test-shard.js', '--shard', 'fixture', ...extraArgs], platform: 'linux', env, cwd: () => repoRoot }
    const artifact = {
      environment: {},
      verify: () => { if (corrupt) throw new Error('artifact changed') },
      failConsumer: command => artifactResults.push(`fail:${command}`),
      passConsumer: command => artifactResults.push(`pass:${command}`),
      finish: status => artifactResults.push(`finish:${status}`)
    }
    vm.runInNewContext(source, {
      process: runtime,
      console: { log: line => lines.push(line), error: line => lines.push(line) },
      require: name => {
        if (name === 'fs') return {
          mkdirSync: (target, mkdirOptions) => {
            assert(invoked.length === 0, 'shard must pre-create .tmp before spawning any command')
            mkdirCalls.push({ target, options: mkdirOptions })
          }
        }
        if (name === 'path') return path
        if (name === 'child_process') return {
          spawnSync: (executable, args, spawnOptions) => {
            assert(executable === 'npm' && args[0] === 'run', 'runner changed npm invocation')
            invoked.push(args[1])
            options.push(spawnOptions)
            return outcomes[invoked.length - 1] || { status: 0 }
          }
        }
        if (name === './core-test-shards') return { loadPlan: () => ({ shards: [{ id: 'fixture', commands }] }) }
        if (name === './macro-host-test-artifact') return { maybePrepareSharedArtifact: () => shared ? artifact : null }
        throw new Error(`unexpected runner dependency: ${name}`)
      }
    }, { filename: 'core-test-shard.js' })
    return { invoked, options, mkdirCalls, lines: lines.join('\n'), status: runtime.exitCode || 0, artifactResults }
  }
  const listed = observe([], false, false, {}, ['--list'])
  assert(listed.status === 0 && listed.invoked.length === 0 && listed.mkdirCalls.length === 0, '--list must stay read-only and skip .tmp creation')
  const success = observe([])
  assert(
    success.mkdirCalls.length === 1 &&
      success.mkdirCalls[0].target === path.join(repoRoot, '.tmp') &&
      success.mkdirCalls[0].options &&
      success.mkdirCalls[0].options.recursive === true,
    'shard runner must pre-create .tmp recursively before running commands'
  )
  assert(success.status === 0 && success.invoked.join() === commands.join(), 'successful commands must run once in order')
  requireIncludes(success.lines, 'PASS shard=fixture', 'successful shard')
  for (const outcomes of [[{ status: 0 }, { status: 7 }], [{ status: 3 }, { status: 0 }, { status: 9 }]]) {
    const failed = observe(outcomes)
    assert(failed.invoked.join() === commands.join(), 'ordinary failure must not hide later independent commands')
    assert(failed.status === 1 && !failed.lines.includes('PASS shard=fixture'), 'a failed shard must not report success')
    outcomes.forEach((outcome, index) => {
      if (outcome.status !== 0) requireIncludes(failed.lines, `${commands[index]} failed with exit ${outcome.status}`, 'failure summary')
    })
  }
  for (const outcome of [{ error: new Error('cannot launch') }, { status: null, signal: 'SIGTERM' }, { status: null }]) {
    const aborted = observe([{ status: 0 }, outcome])
    assert(aborted.status === 1 && aborted.invoked.join() === commands.slice(0, 2).join(), 'execution failure must abort immediately')
    assert(!aborted.lines.includes('PASS shard=fixture'), 'aborted shard must not report success')
  }
  // A per-command limit names the starved command instead of letting the job time out.
  const unbounded = observe([])
  assert(unbounded.options.every(option => option.timeout === undefined), 'commands must stay unbounded without a limit')
  const timedOut = observe(
    [{ status: 0 }, { status: null, signal: 'SIGKILL', error: Object.assign(new Error('spawnSync npm ETIMEDOUT'), { code: 'ETIMEDOUT' }) }],
    false,
    false,
    { CORE_TEST_COMMAND_TIMEOUT_SECONDS: '5' }
  )
  assert(timedOut.options[0].timeout === 5000 && timedOut.options[0].killSignal === 'SIGKILL', 'command limit must reach spawnSync')
  assert(timedOut.status === 1 && timedOut.invoked.join() === commands.slice(0, 2).join(), 'a timed-out command must stop the shard')
  requireIncludes(timedOut.lines, 'test:middle timed out after 5s', 'command timeout report')
  expectThrow(() => {
    const invalid = observe([], false, false, { CORE_TEST_COMMAND_TIMEOUT_SECONDS: 'soon' })
    if (invalid.status !== 0) throw new Error(invalid.lines)
  }, 'CORE_TEST_COMMAND_TIMEOUT_SECONDS must be a positive number', 'invalid command limit')
  const sharedFailure = observe([{ status: 4 }], true)
  assert(sharedFailure.status === 1 && sharedFailure.invoked.length === 1, 'shared-artifact failure must stop dependent commands')
  assert(sharedFailure.artifactResults.join() === 'fail:test:first,finish:failed', 'shared artifact must record failure')
  const corrupt = observe([], true, true)
  assert(corrupt.status === 1 && corrupt.invoked.length === 0, 'invalid shared artifact must not start a consumer')
  assert(corrupt.artifactResults.join() === 'fail:test:first,finish:failed', 'invalid artifact must finish as failed')
  expectThrow(() => {
    const badJobs = observe([], false, false, { CORE_SHARD_JOBS: '0' })
    if (badJobs.status !== 0) throw new Error(badJobs.lines)
  }, 'CORE_SHARD_JOBS must be a positive integer', 'invalid shard concurrency')
}

/** Exercise bounded parallel execution (`CORE_SHARD_JOBS > 1`), log isolation, and serial cleanup ordering. */
async function checkParallelShardExecution() {
  const source = fs.readFileSync(path.join(__dirname, 'core-test-shard.js'), 'utf8')
  const { EventEmitter } = require('events')
  async function observeParallel(commands, outcomesByCommand, env = { CORE_SHARD_JOBS: '3' }, options = {}) {
    const cwd = options.cwd || repoRoot
    const useRealFs = Boolean(options.useRealFs)
    const events = []
    const lines = []
    let active = 0
    let maxActive = 0
    let nextPid = 1000
    const runtime = { argv: ['node', 'core-test-shard.js', '--shard', 'fixture'], platform: 'linux', env, cwd: () => cwd }
    vm.runInNewContext(source, {
      process: runtime,
      console: { log: line => lines.push(line), error: line => lines.push(line) },
      setTimeout,
      clearTimeout,
      require: name => {
        if (name === 'fs') {
          if (useRealFs) return fs
          return {
            mkdirSync: (target, mkdirOptions) => {
              assert(mkdirOptions && mkdirOptions.recursive === true, 'parallel runner must create .tmp with { recursive: true }')
              events.push(`mkdir:${target}`)
            }
          }
        }
        if (name === 'path') return path
        if (name === 'child_process') return {
          spawnSync: (executable, args) => {
            assert(executable === 'npm' && args[0] === 'run', 'serial fallback changed npm invocation')
            assert(active === 0, `serial-only command ${args[1]} overlapped with active parallel commands`)
            events.push(`sync:${args[1]}`)
            const outcome = outcomesByCommand[args[1]] || { status: 0 }
            return outcome
          },
          spawn: (executable, args) => {
            assert(executable === 'npm' && args[0] === 'run', 'parallel runner changed npm invocation')
            if (useRealFs) {
              const tmpPath = path.join(cwd, '.tmp')
              assert(fs.existsSync(tmpPath) && fs.statSync(tmpPath).isDirectory(), '.tmp must already exist on disk before parallel workers spawn')
            }
            const command = args[1]
            events.push(`start:${command}`)
            active += 1
            if (active > maxActive) maxActive = active
            const child = new EventEmitter()
            child.pid = nextPid++
            child.stdout = new EventEmitter()
            child.stderr = new EventEmitter()
            child.kill = () => {
              events.push(`kill:${command}`)
              setImmediate(() => {
                active -= 1
                child.emit('close', null, 'SIGKILL')
              })
            }
            const outcome = outcomesByCommand[command] || { status: 0 }
            setTimeout(() => {
              if (outcome.stdout) child.stdout.emit('data', outcome.stdout)
              if (outcome.error) {
                active -= 1
                child.emit('error', outcome.error)
                return
              }
              active -= 1
              events.push(`done:${command}`)
              child.emit('close', outcome.status ?? 0, outcome.signal ?? null)
            }, outcome.delayMs || 5)
            return child
          }
        }
        if (name === './core-test-shards') return { loadPlan: () => ({ shards: [{ id: 'fixture', commands }] }) }
        if (name === './macro-host-test-artifact') return { maybePrepareSharedArtifact: () => null }
        throw new Error(`unexpected runner dependency: ${name}`)
      }
    }, { filename: 'core-test-shard.js' })
    await new Promise(resolve => setTimeout(resolve, 120))
    return { events, lines: lines.join('\n'), maxActive, status: runtime.exitCode || 0 }
  }

  const clean = await observeParallel(['test:a', 'test:clean-artifacts', 'test:b', 'test:c'], {
    'test:a': { status: 0, delayMs: 20, stdout: 'A_OK\n' },
    'test:b': { status: 0, delayMs: 20, stdout: 'B_OK\n' },
    'test:c': { status: 0, delayMs: 20, stdout: 'C_OK\n' }
  })
  assert(clean.status === 0, `parallel shard failed:\n${clean.lines}`)
  assert(clean.events[0] === `mkdir:${path.join(repoRoot, '.tmp')}`, `expected .tmp mkdir before parallel spawns, saw ${clean.events[0]}`)
  assert(clean.maxActive === 3, `expected 3 concurrent workers, saw ${clean.maxActive}`)
  assert(clean.events[clean.events.length - 1] === 'sync:test:clean-artifacts', 'test:clean-artifacts must run serially after parallel commands drain')
  requireIncludes(clean.lines, 'PASS shard=fixture', 'parallel shard pass')

  const realTmpCwd = fs.mkdtempSync(path.join(os.tmpdir(), 'hxhx-core-shard-tmp-'))
  try {
    assert(!fs.existsSync(path.join(realTmpCwd, '.tmp')), 'fresh temp cwd must start without .tmp')
    const realFsRun = await observeParallel(['test:a', 'test:b', 'test:c'], {
      'test:a': { status: 0, delayMs: 10 },
      'test:b': { status: 0, delayMs: 10 },
      'test:c': { status: 0, delayMs: 10 }
    }, { CORE_SHARD_JOBS: '3' }, { cwd: realTmpCwd, useRealFs: true })
    assert(realFsRun.status === 0, `parallel shard real-fs .tmp pre-creation check failed:\n${realFsRun.lines}`)
    assert(fs.existsSync(path.join(realTmpCwd, '.tmp')) && fs.statSync(path.join(realTmpCwd, '.tmp')).isDirectory(), 'parallel shard must leave .tmp created before workers spawn')
  } finally {
    fs.rmSync(realTmpCwd, { recursive: true, force: true })
  }

  const ordinaryFail = await observeParallel(['test:a', 'test:b', 'test:c'], {
    'test:a': { status: 0, delayMs: 10 },
    'test:b': { status: 5, delayMs: 10 },
    'test:c': { status: 0, delayMs: 15 }
  }, { CORE_SHARD_JOBS: '2' })
  assert(ordinaryFail.status === 1, 'ordinary failure in parallel shard must fail')
  requireIncludes(ordinaryFail.lines, 'test:b failed with exit 5', 'parallel failure summary')
  assert(ordinaryFail.events.includes('done:test:c'), 'ordinary failure must not hide remaining independent commands')
}

/** Independent runners consume routing outputs; final aggregation still owns guard enforcement. */
function checkIndependentJobStarts(workflow) {
  const lines = workflow.split('\n')
  const sharedNativeConsumers = new Set(['js-native-smoke', 'plugin-matrix', 'native-plugin-happy-path', 'hxhx-e2e'])
  for (const job of ['standalone-guards', 'stage0-free-smoke', 'build-hxhx-native', 'js-native-smoke', 'plugin-matrix', 'native-plugin-happy-path', 'test-shards', 'portable-shards', 'hxhx-e2e', 'reflaxe-self-compile']) {
    const start = lines.indexOf(`  ${job}:`)
    if (start < 0) throw new Error(`missing independent job ${job}`)
    let end = start + 1
    while (end < lines.length && !/^  [a-z][a-z0-9-]*:$/.test(lines[end])) end++
    const block = lines.slice(start, end).join('\n')
    const tier = job === 'standalone-guards' ? 'q1' : job === 'hxhx-e2e' ? 'q3' : 'q2'
    const expectedNeeds = sharedNativeConsumers.has(job) ? '    needs: [route, build-hxhx-native]\n' : '    needs: [route]\n'
    if (!block.includes(expectedNeeds) || block.includes('needs.guards')) {
      throw new Error(`${job} must start after routing without waiting for guards`)
    }
    const expectedCondition = job === 'portable-shards'
      ? "    if: ${{ needs.route.outputs.run_q2 == 'true' && needs.route.outputs.run_reflaxe_portable_surface == 'true' }}\n"
      : job === 'reflaxe-self-compile'
        ? "    if: ${{ needs.route.outputs.run_q2 == 'true' && needs.route.outputs.run_reflaxe_self_compile == 'true' }}\n"
        : "    if: ${{ needs.route.outputs.run_" + tier + " == 'true' }}\n"
    if (!block.includes(expectedCondition)) {
      throw new Error(`${job} lost its exact routing condition`)
    }
    if (sharedNativeConsumers.has(job)) {
      if (
        !block.includes('name: hxhx-bootstrap-native-${{ github.sha }}') ||
        !block.includes('echo "HXHX_REPO_ROOT=$GITHUB_WORKSPACE" >> "$GITHUB_ENV"') ||
        block.includes('build-hxhx.sh')
      ) {
        throw new Error(`${job} must download the shared native hxhx artifact and export HXHX_REPO_ROOT instead of rebuilding`)
      }
    }
  }
}

/** Keep the original serial command available while CI observes each C++ failure independently. */
function checkRuntimeTypeCoverage(packageJson, plan, expected) {
  const parent = 'test:m14:runtime-type-operands'
  const groups = parseAggregateCommands(packageJson, parent)
  if (plan.aggregateCommands.includes(parent)) throw new Error('serial runtime-type parent must not own a CI slot')
  const scheduled = plan.aggregateCommands.filter(command => groups.includes(command))
  if (groups.length !== 19 || JSON.stringify(scheduled) !== JSON.stringify(groups)) {
    throw new Error('runtime-type groups must run exactly once in their original order')
  }
  const expanded = groups.flatMap(group => {
    if (expected.includes(`npm run ${group}`)) return [`npm run ${group}`]
    const raw = packageJson.scripts[group]
    const parallelMatch = raw.match(/^node scripts\/ci\/run-parallel-group\.js\s+(scripts\/ci\/groups\/[A-Za-z0-9_.-]+\.json)$/)
    if (parallelMatch) {
      const manifest = JSON.parse(fs.readFileSync(path.join(repoRoot, parallelMatch[1]), 'utf8'))
      return manifest.commands
    }
    return raw.split(/\s*&&\s*/)
  })
  if (JSON.stringify(expanded) !== JSON.stringify(expected)) {
    throw new Error('runtime-type split changed original commands or order')
  }
  for (const command of expected.slice(34, 50)) {
    if (!groups.some(group => command === `npm run ${group}` || packageJson.scripts[group] === command)) {
      throw new Error('each C++ runtime-type check must own an independent CI command')
    }
  }
}

async function main() {
  checkCommandFailureReporting()
  await checkParallelShardExecution()
  const plan = loadPlan(repoRoot)
  assert(plan.aggregateCommands.length === 369, `expected 369 npm test commands, found ${plan.aggregateCommands.length}`)

  const expectedAggregateJobs = [
    'guards',
    'standalone-guards',
    'stage0-free-smoke',
    'build-hxhx-native',
    'js-native-smoke',
    'plugin-matrix',
    'native-plugin-happy-path',
    'test-shards',
    'portable-shards',
    'hxhx-e2e',
    'slow-test-shards',
    'reflaxe-self-compile'
  ]
  assert(
    JSON.stringify(plan.manifest.aggregateJobs) === JSON.stringify(expectedAggregateJobs),
    `required aggregate jobs changed: ${JSON.stringify(plan.manifest.aggregateJobs)}`
  )

  const expectedCounts = {
    'compiler-foundation': 42,
    'compiler-packaging': 15,
    'compiler-focused-1': 36,
    'compiler-focused-js': 9,
    'compiler-focused-call-arguments': 1,
    'compiler-focused-2': 71,
    'compiler-focused-neko-runtime': 2,
    'compiler-focused-neko-locals': 5,
    'compiler-focused-3': 12,
    'compiler-focused-4': 7,
    'compiler-focused-cpp-closure-storage': 2,
    'compiler-focused-5': 19,
    'compiler-focused-macro-plugins': 10,
    'compiler-focused-6': 13,
    'compiler-focused-7': 5,
    'compiler-focused-8': 14,
    'compiler-focused-audit': 76,
    'compiler-focused-m14-inference-1': 3,
    'compiler-focused-m14-inference-2': 3,
    'compiler-focused-audit-slow': 10,
    'compiler-focused-audit-slow-neko': 4,
    'compiler-focused-audit-slow-memory': 3,
    'macro-host-integration': 3,
    portable: 1,
    'target-packages': 2,
    'hxhx-targets': 1
  }
  const expectedShardMinimumTiers = {
    'compiler-foundation': 'Q2',
    'compiler-packaging': 'Q2',
    'compiler-focused-1': 'Q2',
    'compiler-focused-js': 'Q2',
    'compiler-focused-call-arguments': 'Q2',
    'compiler-focused-2': 'Q2',
    'compiler-focused-neko-runtime': 'Q2',
    'compiler-focused-neko-locals': 'Q2',
    'compiler-focused-3': 'Q2',
    'compiler-focused-4': 'Q2',
    'compiler-focused-cpp-closure-storage': 'Q2',
    'compiler-focused-5': 'Q2',
    'compiler-focused-macro-plugins': 'Q2',
    'compiler-focused-6': 'Q2',
    'compiler-focused-7': 'Q2',
    'compiler-focused-8': 'Q2',
    'compiler-focused-audit': 'Q2',
    'compiler-focused-m14-inference-1': 'Q2',
    'compiler-focused-m14-inference-2': 'Q2',
    'compiler-focused-audit-slow': 'Q3',
    'compiler-focused-audit-slow-neko': 'Q3',
    'compiler-focused-audit-slow-memory': 'Q3',
    'macro-host-integration': 'Q2',
    portable: 'Q2',
    'target-packages': 'Q2',
    'hxhx-targets': 'Q3'
  }
  const expectedJobMinimumTiers = {
    guards: 'Q1',
    'standalone-guards': 'Q1',
    'stage0-free-smoke': 'Q2',
    'build-hxhx-native': 'Q2',
    'js-native-smoke': 'Q2',
    'plugin-matrix': 'Q2',
    'native-plugin-happy-path': 'Q2',
    'test-shards': 'Q2',
    'portable-shards': 'Q2',
    'hxhx-e2e': 'Q3',
    'slow-test-shards': 'Q3',
    'reflaxe-self-compile': 'Q2'
  }
  assert(
    JSON.stringify(plan.manifest.aggregateJobMinimumTiers) === JSON.stringify(expectedJobMinimumTiers),
    `aggregate job tier ownership changed: ${JSON.stringify(plan.manifest.aggregateJobMinimumTiers)}`
  )
  for (const shard of plan.shards) {
    assert(shard.commands.length === expectedCounts[shard.id], `unexpected command count for ${shard.id}`)
    assert(
      shard.minimumTier === expectedShardMinimumTiers[shard.id],
      `unexpected minimum tier for ${shard.id}: ${shard.minimumTier}`
    )
    const listed = runScript('scripts/ci/core-test-shard.js', ['--shard', shard.id, '--list'])
    assert(listed.status === 0, `${shard.id} list command failed\n${listed.stderr}`)
    assert(
      listed.stdout.trim().split(/\r?\n/).join('\n') === shard.commands.join('\n'),
      `${shard.id} list order differs from npm test order`
    )
  }
  assert(!plan.shards.some(shard => shard.id === 'compiler'), 'the timed-out broad compiler shard still exists')
  assert(
    JSON.stringify(plan.shards.find(shard => shard.id === 'compiler-focused-4').commands) === JSON.stringify([
      'test:m14:cpp-int-sub-int64',
      'test:m14:cpp-int64-mul-int',
      'test:m14:cpp-int64-mod-int',
      'test:m14:cpp-int-div-int64',
      'test:m14:cpp-guarded-control',
      'test:m14:cpp-array-push-value',
      'test:m14:cpp-string-length'
    ]),
    'C++ arithmetic setup selection must preserve all seven commands and their order'
  )
  assert(
    JSON.stringify(plan.shards.find(shard => shard.id === 'portable').commands) === JSON.stringify(['test:portable']),
    'portable fixture ownership must remain isolated from snapshots and examples'
  )
  assert(
    JSON.stringify(plan.shards.find(shard => shard.id === 'target-packages').commands) ===
      JSON.stringify(['test:snapshot', 'test:examples']),
    'target-packages must retain snapshots and examples without rerunning portable fixtures'
  )
  const macroShard = plan.shards.find(shard => shard.id === 'macro-host-integration')
  const macroHostPlan = loadMacroHostPlan(repoRoot)
  assert(macroShard.preparation.kind === 'shared-macro-host', 'macro-host shard must prepare one shared host')
  assert(
    macroShard.preparation.plan === 'scripts/ci/macro-host-integration-plan.json',
    'macro-host shard must reference the reviewed entrypoint plan'
  )
  assert(
    JSON.stringify(macroShard.commands) === JSON.stringify(macroHostPlan.value.consumerIds),
    'macro-host shard commands differ from the shared-artifact consumers'
  )

  const packageJson = JSON.parse(fs.readFileSync(path.join(repoRoot, 'package.json'), 'utf8'))
  const runtimeCommands = JSON.parse(fs.readFileSync(path.join(repoRoot, 'test/fixtures/core_test_shards/runtime_type_commands.json'), 'utf8'))
  assert(runtimeCommands.length === 54, 'the runtime-type inventory must retain the original 53 commands and the Array boundary group')
  checkRuntimeTypeCoverage(packageJson, plan, runtimeCommands)
  for (const change of ['missing', 'duplicated']) {
    const invalid = structuredClone(packageJson)
    const group = 'test:m14:cpp-managed-map-type'
    invalid.scripts[group] = change === 'missing' ? '' : `${invalid.scripts[group]} && ${invalid.scripts[group]}`
    expectThrow(() => checkRuntimeTypeCoverage(invalid, plan, runtimeCommands),
      'changed original commands or order', `${change} runtime-type check`)
  }
  const missingRuntimeGroup = { ...plan, aggregateCommands: plan.aggregateCommands.filter(command => command !== 'test:m14:cpp-managed-object-map') }
  expectThrow(() => checkRuntimeTypeCoverage(packageJson, missingRuntimeGroup, runtimeCommands),
    'must run exactly once', 'runtime-type group omitted from CI')
  const repeatedRuntimeParent = { ...plan, aggregateCommands: [...plan.aggregateCommands, 'test:m14:runtime-type-operands'] }
  expectThrow(() => checkRuntimeTypeCoverage(packageJson, repeatedRuntimeParent, runtimeCommands),
    'parent must not own a CI slot', 'runtime-type parent repeated beside its children')
  assert(
    packageJson.scripts['test:ci:shard'].includes('scripts/hxhx/with-heavy-run-lease.js'),
    'package.json test:ci:shard must use the cooperative local lease wrapper'
  )
  requireIncludes(packageJson.scripts['ci:guards:core'], 'guard:core-test-shards', 'package.json scripts.ci:guards:core')
  assert(
    packageJson.scripts['ci:guards'] === 'npm run ci:guards:core && npm run ci:guards:standalone',
    'local guard aggregate must retain both required CI groups exactly once'
  )
  const standaloneCommands = [
    'test:reflaxe-ocaml:doctor',
    'test:reflaxe-ocaml:target-reuse-contract',
    'test:reflaxe-ocaml:complete-program-server'
  ]
  assert(JSON.stringify(parseAggregateCommands(packageJson, 'ci:guards:standalone')) === JSON.stringify(standaloneCommands),
    'local standalone aggregate must retain all three independent commands exactly once')
  for (const command of standaloneCommands) {
    assert(!packageJson.scripts['ci:guards:core'].split(/\s*&&\s*/).includes(`npm run ${command}`),
      `core guards must not repeat ${command}`)
  }

  const workflowSource = fs.readFileSync(path.join(repoRoot, '.github/workflows/ci.yml'), 'utf8')
  requireIncludes(workflowSource, 'Upload shared macro-host evidence', '.github/workflows/ci.yml')
  requireIncludes(workflowSource, '.artifacts/core-test/macro-host-integration', '.github/workflows/ci.yml')

  // Unmeasured partitions are explicit; malformed or invented zero timings remain invalid.
  const unmeasured = structuredClone(plan.manifest)
  unmeasured.shards[0].baselineSeconds = null
  validateManifest(unmeasured, plan.aggregateCommands)
  for (const invalidBaseline of [undefined, 0, -1, 'unmeasured']) {
    const invalidTiming = structuredClone(plan.manifest)
    invalidTiming.shards[0].baselineSeconds = invalidBaseline
    expectThrow(
      () => validateManifest(invalidTiming, plan.aggregateCommands),
      'needs a positive baselineSeconds value or explicit null until measured',
      'invalid shard timing baseline'
    )
  }

  const invalidAggregate = structuredClone(packageJson)
  invalidAggregate.scripts.test = 'npm run one && echo hidden'
  expectThrow(
    () => parseAggregateCommands(invalidAggregate, 'test'),
    'must be exactly "npm run <script>"',
    'non-inventoried aggregate command'
  )

  const missing = structuredClone(plan.manifest)
  delete missing.assignments['test:printer']
  expectThrow(
    () => validateManifest(missing, plan.aggregateCommands),
    'not assigned to a CI shard',
    'missing shard assignment'
  )

  const unknown = structuredClone(plan.manifest)
  unknown.assignments['test:printer'] = 'not-a-shard'
  expectThrow(
    () => validateManifest(unknown, plan.aggregateCommands),
    'references unknown shard',
    'unknown shard assignment'
  )

  const extra = structuredClone(plan.manifest)
  extra.assignments['test:not-in-npm-test'] = 'compiler'
  expectThrow(
    () => validateManifest(extra, plan.aggregateCommands),
    'not present in npm test',
    'extra shard assignment'
  )

  const missingJobTier = structuredClone(plan.manifest)
  delete missingJobTier.aggregateJobMinimumTiers['hxhx-e2e']
  expectThrow(
    () => validateManifest(missingJobTier, plan.aggregateCommands),
    'aggregate job hxhx-e2e needs a valid minimum tier',
    'missing aggregate job tier'
  )

  const invalidShardTier = structuredClone(plan.manifest)
  invalidShardTier.shards.find(shard => shard.id === 'hxhx-targets').minimumTier = 'Q1'
  expectThrow(
    () => validateManifest(invalidShardTier, plan.aggregateCommands),
    'minimumTier must be Q2 or higher',
    'invalid shard tier'
  )

  const misplacedPreparation = structuredClone(plan.manifest)
  misplacedPreparation.shards.find(shard => shard.id === 'compiler-foundation').preparation = {
    kind: 'shared-macro-host',
    plan: 'scripts/ci/macro-host-integration-plan.json'
  }
  expectThrow(
    () => validateManifest(misplacedPreparation, plan.aggregateCommands),
    'only the macro-host-integration shard',
    'misplaced shared macro-host preparation'
  )

  assert(
    JSON.stringify(jobsRequiredAtTier(plan.manifest, 'Q0')) === '[]',
    'Q0 unexpectedly requires a compiler job'
  )
  assert(
    JSON.stringify(jobsRequiredAtTier(plan.manifest, 'Q2')) ===
      JSON.stringify(['guards', 'standalone-guards', 'stage0-free-smoke', 'build-hxhx-native', 'js-native-smoke', 'plugin-matrix', 'native-plugin-happy-path', 'test-shards', 'portable-shards', 'reflaxe-self-compile']),
    'Q2 job boundary changed'
  )
  assert(
    JSON.stringify(jobsRequiredAtTier(plan.manifest, 'Q2', { surfaces: { 'reflaxe-portable': false } })) ===
      JSON.stringify(['guards', 'standalone-guards', 'stage0-free-smoke', 'build-hxhx-native', 'js-native-smoke', 'plugin-matrix', 'native-plugin-happy-path', 'test-shards', 'reflaxe-self-compile']),
    'Q2 hxhx-only surface routing did not scope portable-shards cleanly'
  )
  assert(
    JSON.stringify(jobsRequiredAtTier(plan.manifest, 'Q2', { surfaces: { 'reflaxe-self-compile': false } })) ===
      JSON.stringify(['guards', 'standalone-guards', 'stage0-free-smoke', 'build-hxhx-native', 'js-native-smoke', 'plugin-matrix', 'native-plugin-happy-path', 'test-shards', 'portable-shards']),
    'Q2 non-compiler surface routing did not scope reflaxe-self-compile cleanly'
  )
  assert(
    JSON.stringify(jobsRequiredAtTier(plan.manifest, 'Q3', { surfaces: { 'reflaxe-portable': false, 'reflaxe-self-compile': false } })) === JSON.stringify(expectedAggregateJobs),
    'Q3 must always require surface-scoped jobs even when surface flags are false'
  )
  assert(
    JSON.stringify(jobsRequiredAtTier(plan.manifest, 'Q3')) === JSON.stringify(expectedAggregateJobs),
    'Q3 does not require the complete Core job set'
  )

  const successNeeds = Object.fromEntries(plan.manifest.aggregateJobs.map(job => [job, { result: 'success' }]))
  assert(evaluateAggregateResults(plan.manifest.aggregateJobs, successNeeds).length === 0, 'all-success aggregate failed')
  for (const badResult of ['failure', 'cancelled', 'skipped']) {
    const needs = structuredClone(successNeeds)
    needs['test-shards'].result = badResult
    const failures = evaluateAggregateResults(plan.manifest.aggregateJobs, needs)
    assert(
      failures.length === 1 && failures[0].job === 'test-shards' && failures[0].result === badResult,
      `aggregate did not reject ${badResult}`
    )
  }
  const missingNeeds = structuredClone(successNeeds)
  delete missingNeeds['test-shards']
  const missingFailures = evaluateAggregateResults(plan.manifest.aggregateJobs, missingNeeds)
  assert(
    missingFailures.length === 1 && missingFailures[0].result === 'missing',
    'aggregate did not reject a missing required job'
  )

  const intentionalSkipNeeds = structuredClone(successNeeds)
  intentionalSkipNeeds['test-shards'].result = 'skipped'
  assert(
    evaluateAggregateResults(plan.manifest.aggregateJobs, intentionalSkipNeeds, {
      allowSkipped: ['test-shards']
    }).length === 0,
    'aggregate rejected an explicitly authorized skipped job'
  )

  const alwaysNeeds = {
    route: { result: 'success' },
    'secret-scan': { result: 'success' }
  }
  const aggregatePass = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...successNeeds }),
    CORE_TEST_QA_TIER: 'Q3'
  })
  assert(aggregatePass.status === 0, `aggregate CLI failed its pass case\n${aggregatePass.stderr}`)
  assert(aggregatePass.stdout.includes('CORE_TESTS_AGGREGATE:PASS'), 'aggregate pass marker is missing')
  const aggregateFailure = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...missingNeeds }),
    CORE_TEST_QA_TIER: 'Q2'
  })
  assert(aggregateFailure.status !== 0, 'aggregate CLI accepted a missing shard result')

  const q2Needs = structuredClone(successNeeds)
  q2Needs['hxhx-e2e'].result = 'skipped'
  q2Needs['slow-test-shards'].result = 'skipped'
  const aggregateQ2 = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q2Needs }),
    CORE_TEST_QA_TIER: 'Q2',
    CORE_TEST_RUN_REFLAXE_PORTABLE: 'true'
  })
  assert(aggregateQ2.status === 0, `aggregate CLI rejected the policy-authorized Q2 hxhx skip\n${aggregateQ2.stderr}`)
  assert(aggregateQ2.stdout.includes('required=10 skipped=2'), 'aggregate Q2 receipt omits its required/skip counts')

  const q2HxhxOnlyNeeds = structuredClone(q2Needs)
  q2HxhxOnlyNeeds['portable-shards'].result = 'skipped'
  const aggregateQ2HxhxOnly = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q2HxhxOnlyNeeds }),
    CORE_TEST_QA_TIER: 'Q2',
    CORE_TEST_RUN_REFLAXE_PORTABLE: 'false'
  })
  assert(aggregateQ2HxhxOnly.status === 0, `aggregate CLI rejected policy-authorized Q2 hxhx-only portable skip\n${aggregateQ2HxhxOnly.stderr}`)
  assert(aggregateQ2HxhxOnly.stdout.includes('required=9 skipped=3'), 'aggregate Q2 hxhx-only receipt omits its required/skip counts')

  const q2NoSelfCompileNeeds = structuredClone(q2Needs)
  q2NoSelfCompileNeeds['reflaxe-self-compile'].result = 'skipped'
  const aggregateQ2NoSelfCompile = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q2NoSelfCompileNeeds }),
    CORE_TEST_QA_TIER: 'Q2',
    CORE_TEST_RUN_REFLAXE_SELF_COMPILE: 'false'
  })
  assert(aggregateQ2NoSelfCompile.status === 0, `aggregate CLI rejected policy-authorized Q2 self-compile skip\n${aggregateQ2NoSelfCompile.stderr}`)
  assert(aggregateQ2NoSelfCompile.stdout.includes('required=9 skipped=3'), 'aggregate Q2 no-self-compile receipt omits its required/skip counts')

  const aggregateQ2MissingSelfCompile = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q2NoSelfCompileNeeds }),
    CORE_TEST_QA_TIER: 'Q2',
    CORE_TEST_RUN_REFLAXE_SELF_COMPILE: 'true'
  })
  assert(aggregateQ2MissingSelfCompile.status !== 0, 'aggregate CLI accepted skipped reflaxe-self-compile when self-compile surface was required')

  const aggregateQ3MissingSelfCompile = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q2NoSelfCompileNeeds }),
    CORE_TEST_QA_TIER: 'Q3',
    CORE_TEST_RUN_REFLAXE_SELF_COMPILE: 'false'
  })
  assert(aggregateQ3MissingSelfCompile.status !== 0, 'aggregate CLI accepted skipped reflaxe-self-compile at Q3')

  const aggregateQ2MissingPortable = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q2HxhxOnlyNeeds }),
    CORE_TEST_QA_TIER: 'Q2',
    CORE_TEST_RUN_REFLAXE_PORTABLE: 'true'
  })
  assert(aggregateQ2MissingPortable.status !== 0, 'aggregate CLI accepted skipped portable-shards when reflaxe portable surface was required')

  const aggregateQ3MissingPortable = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q2HxhxOnlyNeeds }),
    CORE_TEST_QA_TIER: 'Q3',
    CORE_TEST_RUN_REFLAXE_PORTABLE: 'false'
  })
  assert(aggregateQ3MissingPortable.status !== 0, 'aggregate CLI accepted skipped portable-shards at Q3')

  const aggregateQ3MissingHxhx = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q2Needs }),
    CORE_TEST_QA_TIER: 'Q3'
  })
  assert(aggregateQ3MissingHxhx.status !== 0, 'aggregate CLI accepted a skipped hxhx E2E at Q3')

  const q3MissingSlow = structuredClone(successNeeds)
  q3MissingSlow['slow-test-shards'].result = 'skipped'
  const aggregateQ3MissingSlow = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q3MissingSlow }),
    CORE_TEST_QA_TIER: 'Q3'
  })
  assert(aggregateQ3MissingSlow.status !== 0, 'aggregate CLI accepted skipped slow test shards at Q3')

  const q0Needs = Object.fromEntries(plan.manifest.aggregateJobs.map(job => [job, { result: 'skipped' }]))
  const aggregateQ0 = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q0Needs }),
    CORE_TEST_QA_TIER: 'Q0'
  })
  assert(aggregateQ0.status === 0, `aggregate CLI rejected policy-authorized Q0 skips\n${aggregateQ0.stderr}`)
  assert(aggregateQ0.stdout.includes('tier=Q0'), 'aggregate Q0 receipt omits the tier')

  const q1Needs = structuredClone(q0Needs)
  q1Needs.guards.result = 'success'
  q1Needs['standalone-guards'].result = 'success'
  const aggregateQ1 = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify({ ...alwaysNeeds, ...q1Needs }),
    CORE_TEST_QA_TIER: 'Q1'
  })
  assert(aggregateQ1.status === 0, `aggregate CLI rejected policy-authorized Q1 skips\n${aggregateQ1.stderr}`)

  // Shared native bootstrap build and both independent plugin workloads remain mandatory.
  for (const job of ['build-hxhx-native', 'plugin-matrix', 'native-plugin-happy-path']) {
    for (const tier of ['Q2', 'Q3']) {
      for (const result of ['failure', 'cancelled', 'skipped', 'missing']) {
        const needs = structuredClone({ ...alwaysNeeds, ...successNeeds })
        if (result === 'missing') delete needs[job]
        else needs[job].result = result
        const rejected = runScript('scripts/ci/core-test-aggregate.js', [], {
          ...process.env,
          CORE_TEST_NEEDS_JSON: JSON.stringify(needs),
          CORE_TEST_QA_TIER: tier
        })
        assert(rejected.status !== 0, `${tier} aggregate accepted ${job}=${result}`)
        assert(rejected.stderr.includes(`required job ${job} result=${result}`), `${tier} lost the plugin failure reason`)
      }
    }
  }

  // Every Q1 guard owner must succeed, even when all other independent jobs pass.
  for (const job of ['guards', 'standalone-guards']) {
    for (const tier of ['Q1', 'Q2', 'Q3', 'Q4']) {
      for (const result of ['failure', 'cancelled', 'skipped', 'missing']) {
        const needs = structuredClone({ ...alwaysNeeds, ...successNeeds })
        if (result === 'missing') delete needs[job]
        else needs[job].result = result
        const rejected = runScript('scripts/ci/core-test-aggregate.js', [], {
          ...process.env,
          CORE_TEST_NEEDS_JSON: JSON.stringify(needs),
          CORE_TEST_QA_TIER: tier
        })
        assert(rejected.status !== 0, `${tier} aggregate accepted ${job}=${result} with successful tests`)
        assert(rejected.stderr.includes(`required job ${job} result=${result}`), `${tier} lost the guard failure reason`)
      }
    }
  }

  const failedRouteNeeds = { ...alwaysNeeds, ...q0Needs, route: { result: 'failure' } }
  const failedRoute = runScript('scripts/ci/core-test-aggregate.js', [], {
    ...process.env,
    CORE_TEST_NEEDS_JSON: JSON.stringify(failedRouteNeeds),
    CORE_TEST_QA_TIER: 'Q0'
  })
  assert(failedRoute.status !== 0, 'aggregate CLI accepted a failed route job')

  const workflow = fs.readFileSync(path.join(repoRoot, '.github/workflows/ci.yml'), 'utf8')
  requireIncludes(workflow, '  route:\n    name: QA risk route', 'Core workflow')
  requireIncludes(workflow, '  test-shards:', 'Core workflow')
  const coreGuardBlock = workflow.slice(workflow.indexOf('  guards:'), workflow.indexOf('  standalone-guards:'))
  const serverGuardBlock = workflow.slice(workflow.indexOf('  standalone-guards:'), workflow.indexOf('  stage0-free-smoke:'))
  requireIncludes(coreGuardBlock, 'run: npm run ci:guards:core', 'core guard command')
  const matrixCommands = [...serverGuardBlock.matchAll(/- script: ([^\s]+)/g)].map(match => match[1])
  assert(JSON.stringify(matrixCommands) === JSON.stringify(standaloneCommands),
    'standalone guard matrix must execute every local standalone command exactly once')
  requireIncludes(serverGuardBlock, 'run: npm run "${{ matrix.script }}"', 'standalone matrix command')
  requireIncludes(serverGuardBlock, 'fail-fast: false', 'independent standalone matrix outcomes')
  requireIncludes(serverGuardBlock, 'timeout-minutes: 60', 'bounded server job')
  assert(!coreGuardBlock.includes('run: npm run ci:guards\n'), 'core CI must not repeat the local full aggregate')
  assert(!serverGuardBlock.includes('run: npm run ci:guards'), 'server job must not repeat core guards')
  checkIndependentJobStarts(workflow)
  const strictPluginBlock = workflow.slice(workflow.indexOf('  plugin-matrix:'), workflow.indexOf('  native-plugin-happy-path:'))
  const happyPluginBlock = workflow.slice(workflow.indexOf('  native-plugin-happy-path:'), workflow.indexOf('  test-shards:'))
  requireIncludes(strictPluginBlock, '    name: Plugin matrix (strict)\n', 'stable strict plugin check name')
  for (const [block, command, budget] of [
    [strictPluginBlock, 'npm run -s test:plugins:strict-matrix', 55],
    [happyPluginBlock, 'npm run -s test:hxhx:native-plugin-happy-path', 40]
  ]) {
    requireIncludes(block, `    timeout-minutes: ${budget}\n`, 'plugin job budget')
    requireIncludes(block, command, 'independent plugin command')
    assert(workflow.split(command).length === 2, `${command} must run exactly once in Core`)
  }
  expectThrow(
    () => checkIndependentJobStarts(workflow.replace(
      '  test-shards:\n    name: Tests / ${{ matrix.label }}\n    runs-on: ubuntu-24.04\n    needs: [route]',
      '  test-shards:\n    name: Tests / ${{ matrix.label }}\n    runs-on: ubuntu-24.04\n    needs: [route, guards]'
    )),
    'must start after routing',
    'restored guard dependency'
  )
  requireIncludes(workflow, '      fail-fast: false', 'Core test shard matrix')
  requireIncludes(workflow, 'npm run test:ci:shard -- --shard "${{ matrix.shard }}"', 'Core test shard runner')
  for (const shard of plan.shards.filter(shard => shard.minimumTier === 'Q2')) {
    requireIncludes(workflow, `shard: ${shard.id}`, 'Core test shard matrix')
  }
  const q2MatrixStart = workflow.indexOf('  test-shards:')
  const portableStart = workflow.indexOf('  portable-shards:')
  const q3HxhxStart = workflow.indexOf('  hxhx-e2e:')
  assert(q2MatrixStart >= 0 && portableStart > q2MatrixStart && q3HxhxStart > portableStart, 'Core workflow does not separate Q2, portable, and Q3 shards')
  assert(
    !workflow.slice(q2MatrixStart, q3HxhxStart).includes('shard: hxhx-targets'),
    'Q2 matrix still contains the large hxhx target shard'
  )
  const q2Matrix = workflow.slice(q2MatrixStart, portableStart)
  const portableBlock = workflow.slice(portableStart, q3HxhxStart)
  const expectedBoundedRows = [
    ['compiler-foundation', 'Compiler foundations and runtime', 80],
    ['compiler-packaging', 'OCaml packaging and metal profile'],
    ['compiler-focused-1', 'Focused compiler regressions (1/5)'],
    ['compiler-focused-js', 'JS expression and statement regressions'],
    ['compiler-focused-call-arguments', 'Native call arguments and inference'],
    ['compiler-focused-2', 'Focused compiler regressions (2/5)'],
    ['compiler-focused-neko-runtime', 'Neko runtime types and target admission', 60],
    ['compiler-focused-neko-locals', 'Neko local bindings and constructors'],
    ['compiler-focused-3', 'C++ constructor and instance regressions'],
    ['compiler-focused-4', 'C++ arithmetic and control regressions'],
    ['compiler-focused-cpp-closure-storage', 'C++ closures and inherited storage'],
    ['compiler-focused-5', 'C++ runtime type and Map regressions'],
    ['compiler-focused-macro-plugins', 'Project macro plugins and syntax wire'],
    ['compiler-focused-6', 'Consolidated Stage3 numeric and text regressions'],
    ['compiler-focused-7', 'Stage3 file system, reflection and structural methods'],
    ['compiler-focused-8', 'Consolidated Stage3 text, typing and runtime regressions'],
    ['compiler-focused-audit', 'Regressions found outside CI', 55],
    ['compiler-focused-m14-inference-1', 'Typed inference and capture regressions (1/2)'],
    ['compiler-focused-m14-inference-2', 'Typed inference and capture regressions (2/2)'],
    ['macro-host-integration', 'Macro-host integration'],
    ['target-packages', 'Snapshots and examples']
  ]
  for (const [shard, label, timeoutMinutes = 40] of expectedBoundedRows) {
    requireIncludes(
      q2Matrix,
      `          - shard: ${shard}\n            label: ${label}\n            timeout_minutes: ${timeoutMinutes}`,
      `Core bounded shard ${shard}`
    )
  }
  const sourceRuntimeStep = 'Ensure PHP, Mono and Lua are available for focused runtime tests'
  const sourceRuntimeCondition = "startsWith(matrix.shard, 'compiler-focused-') && matrix.shard != 'compiler-focused-4'"
  requireIncludes(q2Matrix, `      - name: ${sourceRuntimeStep}\n        if: \${{ ${sourceRuntimeCondition} }}`,
    'only C++ arithmetic may omit PHP, Mono and Lua setup')
  const actualSourceRuntimeCondition = q2Matrix.match(
    /- name: Ensure PHP, Mono and Lua are available for focused runtime tests\n        if: \$\{\{ (.+) \}\}/
  )[1]
  for (const shard of plan.shards) {
    const selected = vm.runInNewContext(actualSourceRuntimeCondition, {
      matrix: { shard: shard.id },
      startsWith: (value, prefix) => value.startsWith(prefix)
    })
    const expected = shard.id.startsWith('compiler-focused-') && shard.id !== 'compiler-focused-4'
    assert(selected === expected, `PHP, Mono and Lua setup changed for ${shard.id}`)
  }
  requireIncludes(q2Matrix,
    "      - name: Expose the Neko compiler for focused tests\n        if: ${{ startsWith(matrix.shard, 'compiler-focused-') }}",
    'all focused partitions must retain Neko compiler setup')
  assert(
    (portableBlock.match(/          - shard: portable\n/g) || []).length === 3,
    'Core workflow must run exactly three portable fixture partitions'
  )
  for (const index of [0, 1, 2]) {
    requireIncludes(
      portableBlock,
      `          - shard: portable\n            label: Portable fixtures (${index + 1}/3)\n            timeout_minutes: 60\n            portable_shard_index: "${index}"\n            portable_shard_count: "3"\n            portable_jobs: "4"\n            portable_fixture_timeout_seconds: "2100"`,
      `Core portable fixture partition ${index}`
    )
  }
  requireIncludes(q2Matrix, '    timeout-minutes: ${{ matrix.timeout_minutes }}', 'Core test shard timeout budget')
  requireIncludes(portableBlock, 'PORTABLE_SHARD_INDEX: ${{ matrix.portable_shard_index }}', 'Core portable shard index')
  requireIncludes(portableBlock, 'PORTABLE_SHARD_COUNT: ${{ matrix.portable_shard_count }}', 'Core portable shard count')
  requireIncludes(portableBlock, 'PORTABLE_JOBS: ${{ matrix.portable_jobs }}', 'Core portable worker budget')
  requireIncludes(
    portableBlock,
    'PORTABLE_FIXTURE_TIMEOUT_SECONDS: ${{ matrix.portable_fixture_timeout_seconds }}',
    'Core portable fixture deadline'
  )
  requireIncludes(workflow, '  hxhx-e2e:\n    name: Tests / hxhx target end-to-end', 'Q3 hxhx E2E job')
  const e2eJob = workflow.slice(q3HxhxStart, workflow.indexOf('\n  test:', q3HxhxStart))
  requireIncludes(e2eJob, "needs.route.outputs.run_q3 == 'true'", 'Q3 hxhx E2E condition')
  requireIncludes(e2eJob, '    timeout-minutes: 55', 'Q3 hxhx E2E budget')
  const e2eStepStart = e2eJob.indexOf('      - name: Run hxhx target end-to-end shard\n')
  assert(e2eStepStart >= 0, 'Q3 hxhx E2E step is missing')
  const e2eStep = e2eJob.slice(e2eStepStart)
  requireIncludes(e2eStep, 'HXHX_FORCE_STAGE0: "0"', 'Q3 snapshot compiler selection')
  requireIncludes(e2eStep, 'HXHX_BOOTSTRAP_PREFER_NATIVE: "1"', 'Q3 native bootstrap preference')
  requireIncludes(e2eStep, 'npm run test:ci:shard -- --shard hxhx-targets', 'Q3 hxhx E2E runner')
  const slowStart = workflow.indexOf('  slow-test-shards:\n')
  assert(slowStart > q3HxhxStart, 'Q3 slow test shard job is missing')
  const slowJob = workflow.slice(slowStart, workflow.indexOf('\n  test:', slowStart))
  requireIncludes(slowJob, "needs.route.outputs.run_q3 == 'true'", 'Q3 slow test shard condition')
  requireIncludes(slowJob, 'npm run test:ci:shard -- --shard "${{ matrix.shard }}"', 'Q3 slow test shard runner')
  for (const shard of plan.shards) {
    const row = `          - shard: ${shard.id}\n            label: ${shard.label}\n`
    if (shard.id === 'hxhx-targets' || shard.id === 'portable') continue
    if (shard.minimumTier === 'Q3') {
      requireIncludes(slowJob, row, `Q3 shard ${shard.id} row`)
      assert(!q2Matrix.includes(`- shard: ${shard.id}\n`), `Q3 shard ${shard.id} must not run in the Q2 matrix`)
    } else {
      requireIncludes(q2Matrix, row, `Q2 shard ${shard.id} row`)
    }
  }
  requireIncludes(workflow, '  test:\n    name: Tests\n    if: ${{ always() }}', 'stable Tests aggregate')
  requireIncludes(
    workflow,
    `    needs: [route, secret-scan, ${expectedAggregateJobs.join(', ')}]`,
    'Tests aggregate prerequisites'
  )
  requireIncludes(workflow, 'CORE_TEST_NEEDS_JSON: ${{ toJSON(needs) }}', 'Tests aggregate inputs')
  requireIncludes(workflow, 'CORE_TEST_QA_TIER: ${{ needs.route.outputs.tier }}', 'Tests aggregate tier input')
  requireIncludes(workflow, 'CORE_TEST_RUN_REFLAXE_PORTABLE: ${{ needs.route.outputs.run_reflaxe_portable_surface }}', 'Tests aggregate portable surface input')
  requireIncludes(workflow, 'CORE_TEST_RUN_REFLAXE_SELF_COMPILE: ${{ needs.route.outputs.run_reflaxe_self_compile }}', 'Tests aggregate self-compile surface input')
  requireIncludes(workflow, 'node scripts/ci/core-test-aggregate.js', 'Tests aggregate command')

  const ciList = childProcess.spawnSync('npm', ['run', 'test:ci:shard', '--', '--shard', 'hxhx-targets', '--list'], {
    cwd: repoRoot,
    encoding: 'utf8',
    env: { ...process.env, CI: 'true' }
  })
  assert(ciList.status === 0, `CI-bypass shard listing failed\n${ciList.stderr}`)
  assert(ciList.stderr.includes('HAXE_FAMILY_HEAVY_RUN:CI_BYPASS'), 'CI shard did not bypass the local lease')
  assert(ciList.stdout.includes('test:hxhx-targets'), 'wrapped shard did not receive its forwarded arguments')

  console.log(`[core-test-shard-fixture-test] commands=${plan.aggregateCommands.length} shards=${plan.shards.length}`)
  console.log('CORE_TEST_SHARD_CONTRACT:PASS')
}

main().catch(error => {
  console.error(`[core-test-shard-fixture-test] ERROR: ${error && error.message ? error.message : error}`)
  process.exit(1)
})

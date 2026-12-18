#!/usr/bin/env node
/**
 * Classifies one immutable change set into the Q0-Q4 QA tiers.
 *
 * The classifier is deliberately independent of GitHub APIs. Callers provide
 * an event name and a newline-delimited changed-path file, which makes the
 * result reproducible locally and in every CI host. Unknown code paths fail
 * safe to the bounded hxhx canary instead of silently skipping it.
 */

const crypto = require('crypto')
const fs = require('fs')
const path = require('path')

const POLICY_PATH = path.join(__dirname, 'qa-risk-policy.json')
const RESULT_SCHEMA = 'hxhx.qa-risk-classification.v3'
const TIERS = ['Q0', 'Q1', 'Q2', 'Q3', 'Q4']

function invariant(condition, message) {
  if (!condition) throw new Error(message)
}

function tierIndex(tier) {
  const index = TIERS.indexOf(tier)
  invariant(index !== -1, `unknown QA tier: ${tier}`)
  return index
}

function minTier(left, right) {
  return tierIndex(left) <= tierIndex(right) ? left : right
}

function maxTier(...tiers) {
  return tiers.reduce((highest, tier) => (
    tierIndex(tier) > tierIndex(highest) ? tier : highest
  ), 'Q0')
}

function normalizeChangedPath(value) {
  return value.trim().replaceAll('\\', '/').replace(/^\.\//, '')
}

function loadPolicy(policyPath = POLICY_PATH) {
  const raw = fs.readFileSync(policyPath, 'utf8')
  const policy = JSON.parse(raw)
  invariant(policy.schema === 'hxhx.qa-risk-policy.v2', `unexpected policy schema: ${policy.schema}`)
  tierIndex(policy.defaultUnknownTier)
  invariant(
    Array.isArray(policy.defaultUnknownSemanticOwners) && policy.defaultUnknownSemanticOwners.length > 0
      && policy.defaultUnknownSemanticOwners.every(owner => typeof owner === 'string' && owner !== ''),
    'defaultUnknownSemanticOwners must be a non-empty string array'
  )
  invariant(
    Array.isArray(policy.defaultUnknownProductSurfaces) && policy.defaultUnknownProductSurfaces.length > 0
      && policy.defaultUnknownProductSurfaces.every(surface => typeof surface === 'string' && surface !== ''),
    'defaultUnknownProductSurfaces must be a non-empty string array'
  )
  invariant(policy.eventMinimums && typeof policy.eventMinimums === 'object', 'eventMinimums must be an object')
  invariant(
    policy.eventMaximums === undefined || (policy.eventMaximums && typeof policy.eventMaximums === 'object'),
    'eventMaximums must be an object when present'
  )
  invariant(
    Array.isArray(policy.q0WorkflowIgnorePatterns) && policy.q0WorkflowIgnorePatterns.length > 0,
    'q0WorkflowIgnorePatterns must be a non-empty array'
  )
  invariant(
    Array.isArray(policy.q1HxhxWorkflowIgnorePatterns) && policy.q1HxhxWorkflowIgnorePatterns.length > 0,
    'q1HxhxWorkflowIgnorePatterns must be a non-empty array'
  )
  invariant(Array.isArray(policy.rules) && policy.rules.length > 0, 'rules must be a non-empty array')

  const ids = new Set()
  for (const rule of policy.rules) {
    invariant(rule && typeof rule.id === 'string' && rule.id !== '', 'every rule needs an id')
    invariant(!ids.has(rule.id), `duplicate rule id: ${rule.id}`)
    ids.add(rule.id)
    tierIndex(rule.tier)
    invariant(
      rule.terminal === undefined || typeof rule.terminal === 'boolean',
      `rule ${rule.id} terminal must be boolean when present`
    )
    invariant(typeof rule.description === 'string' && rule.description !== '', `rule ${rule.id} needs a description`)
    invariant(
      Array.isArray(rule.semanticOwners) && rule.semanticOwners.length > 0
        && rule.semanticOwners.every(owner => typeof owner === 'string' && owner !== ''),
      `rule ${rule.id} semanticOwners must be a non-empty string array`
    )
    invariant(
      Array.isArray(rule.productSurfaces)
        && rule.productSurfaces.every(surface => typeof surface === 'string' && surface !== ''),
      `rule ${rule.id} productSurfaces must be a string array`
    )
    const matchers = ['exact', 'prefixes', 'suffixes']
      .flatMap(field => Array.isArray(rule[field]) ? rule[field] : [])
    invariant(matchers.length > 0, `rule ${rule.id} needs at least one path matcher`)
  }
  for (const tier of Object.values(policy.eventMinimums)) tierIndex(tier)
  for (const tier of Object.values(policy.eventMaximums || {})) tierIndex(tier)

  return {
    policy,
    policyDigest: crypto.createHash('sha256').update(raw).digest('hex')
  }
}

function ruleMatches(rule, changedPath) {
  return (rule.exact || []).includes(changedPath)
    || (rule.prefixes || []).some(prefix => changedPath.startsWith(prefix))
    || (rule.suffixes || []).some(suffix => changedPath.endsWith(suffix))
}

function classify(options, loaded = loadPolicy()) {
  const event = String(options.event || 'local').trim()
  const requestedTier = options.requestedTier && options.requestedTier !== 'auto'
    ? String(options.requestedTier).toUpperCase()
    : 'Q0'
  tierIndex(requestedTier)

  const changedPaths = [...new Set((options.changedPaths || [])
    .map(normalizeChangedPath)
    .filter(Boolean))].sort()
  const matches = []
  const unknownPaths = []
  let pathTier = 'Q0'

  for (const changedPath of changedPaths) {
    const matchedRules = loaded.policy.rules.filter(rule => ruleMatches(rule, changedPath))
    if (matchedRules.length === 0) {
      unknownPaths.push(changedPath)
      pathTier = maxTier(pathTier, loaded.policy.defaultUnknownTier)
      continue
    }
    // A terminal rule owns the complete path classification. Documentation is
    // therefore Q0 even when its README lives below a compiler/source prefix.
    const terminalRules = matchedRules.filter(rule => rule.terminal === true)
    const effectiveRules = terminalRules.length > 0 ? terminalRules : matchedRules
    const matchedTier = effectiveRules.reduce((tier, rule) => maxTier(tier, rule.tier), 'Q0')
    pathTier = maxTier(pathTier, matchedTier)
    matches.push({
      path: changedPath,
      tier: matchedTier,
      rules: effectiveRules.map(rule => rule.id).sort(),
      semanticOwners: [...new Set(effectiveRules.flatMap(rule => rule.semanticOwners))].sort(),
      productSurfaces: [...new Set(effectiveRules.flatMap(rule => rule.productSurfaces))].sort()
    })
  }

  const semanticOwners = [...new Set([
    ...matches.flatMap(match => match.semanticOwners),
    ...(unknownPaths.length > 0 ? loaded.policy.defaultUnknownSemanticOwners : [])
  ])].sort()
  const productSurfaces = [...new Set([
    ...matches.flatMap(match => match.productSurfaces),
    ...(unknownPaths.length > 0 ? loaded.policy.defaultUnknownProductSurfaces : [])
  ])].sort()

  const eventMinimum = loaded.policy.eventMinimums[event] || 'Q0'
  const emptyChangeMinimum = changedPaths.length === 0 && ['push', 'pull_request'].includes(event) ? 'Q3' : 'Q0'
  // A push to main runs at most its event maximum: pull requests already proved each change,
  // and the 02:00 schedule runs the full cumulative route that gates releases.
  const eventMaximum = (loaded.policy.eventMaximums || {})[event] || null
  const routedTier = maxTier(pathTier, eventMinimum, requestedTier, emptyChangeMinimum)
  const tier = eventMaximum === null ? routedTier : minTier(routedTier, eventMaximum)
  const index = tierIndex(tier)
  const reasons = []
  if (tierIndex(pathTier) > 0) reasons.push(`changed paths require ${pathTier}`)
  if (tierIndex(eventMinimum) > 0) reasons.push(`${event} requires at least ${eventMinimum}`)
  if (tierIndex(requestedTier) > 0) reasons.push(`manual request requires at least ${requestedTier}`)
  if (tierIndex(emptyChangeMinimum) > 0) reasons.push(`missing ${event} change inventory escalates to ${emptyChangeMinimum}`)
  if (unknownPaths.length > 0) reasons.push(`${unknownPaths.length} unknown path(s) fail safe to ${loaded.policy.defaultUnknownTier}`)
  if (tier !== routedTier) {
    reasons.push(`${event} runs at most ${eventMaximum}; the routed ${routedTier} runs on pull requests and the scheduled full run`)
  }
  if (reasons.length === 0) reasons.push('all changed paths are Q0 documentation or tracking records')

  return {
    schema: RESULT_SCHEMA,
    policySchema: loaded.policy.schema,
    policySha256: loaded.policyDigest,
    producerSha: options.producerSha || null,
    event,
    requestedTier,
    tier,
    changedPathCount: changedPaths.length,
    changedPaths,
    matches,
    semanticOwners,
    productSurfaces,
    unknownPaths,
    runs: {
      routingAggregate: true,
      focusedTarget: index >= tierIndex('Q1'),
      standalonePackage: index >= tierIndex('Q1'),
      hxhxCanary: index >= tierIndex('Q2'),
      largeHxhxConsumer: index >= tierIndex('Q3'),
      authenticCompilerPromotion: index >= tierIndex('Q3'),
      hxhxReleaseEvidence: index >= tierIndex('Q4')
    },
    reasons
  }
}

function parseArgs(argv) {
  const options = { requestedTier: 'auto' }
  for (let index = 0; index < argv.length; index += 1) {
    const argument = argv[index]
    const next = () => {
      index += 1
      invariant(index < argv.length, `${argument} requires a value`)
      return argv[index]
    }
    if (argument === '--event') options.event = next()
    else if (argument === '--paths-file') options.pathsFile = next()
    else if (argument === '--requested-tier') options.requestedTier = next()
    else if (argument === '--producer-sha') options.producerSha = next()
    else if (argument === '--inventory-file') options.inventoryFile = next()
    else if (argument === '--repository') options.repository = next()
    else if (argument === '--workflow') options.workflow = next()
    else if (argument === '--run-id') options.runId = next()
    else if (argument === '--run-attempt') options.runAttempt = next()
    else if (argument === '--output') options.output = next()
    else if (argument === '--github-output') options.githubOutput = next()
    else throw new Error(`unknown argument: ${argument}`)
  }
  return options
}

function loadInventory(filePath, changedPaths, producerSha) {
  if (!filePath) return null
  const inventory = JSON.parse(fs.readFileSync(filePath, 'utf8'))
  invariant(inventory.schema === 'hxhx.qa-risk-change-inventory.v1', `unexpected inventory schema: ${inventory.schema}`)
  invariant(inventory.headSha === producerSha, 'inventory head does not match the QA producer')
  const normalized = [...new Set(changedPaths.map(normalizeChangedPath).filter(Boolean))].sort()
  const rendered = normalized.length === 0 ? '' : `${normalized.join('\n')}\n`
  const digest = crypto.createHash('sha256').update(rendered).digest('hex')
  invariant(inventory.changedPathCount === normalized.length, 'inventory changed-path count does not match its path file')
  invariant(inventory.changedPathsSha256 === digest, 'inventory changed-path digest does not match its path file')
  return inventory
}

function sourceIdentity(options) {
  if (!options.repository && !options.workflow && !options.runId && !options.runAttempt) return null
  const runId = Number(options.runId)
  const runAttempt = Number(options.runAttempt)
  invariant(options.repository, '--repository is required with a source identity')
  invariant(options.workflow, '--workflow is required with a source identity')
  invariant(Number.isInteger(runId) && runId > 0, '--run-id must be a positive integer')
  invariant(Number.isInteger(runAttempt) && runAttempt > 0, '--run-attempt must be a positive integer')
  return { repository: options.repository, workflow: options.workflow, runId, runAttempt }
}

const HXHX_OR_DOCS_EXACT = new Set([
  'AGENTS.md',
  'CHANGELOG.md',
  'CONTRIBUTING.md',
  'LICENSE',
  'PROVENANCE.md',
  'README.md',
  'RELEASING.md',
  'THIRD_PARTY_NOTICES.md'
])

const HXHX_OR_DOCS_PREFIXES = [
  'packages/hxhx/',
  'packages/hxhx-core/',
  'packages/hxhx-macro-host/',
  'test/m14',
  'test/M14',
  'test/fixtures/',
  'scripts/hxhx/',
  'docs/',
  '.beads/'
]

const MACRO_HOST_STAGE0_EXACT = new Set([
  'package.json',
  'package-lock.json',
  '.haxerc',
  'haxelib.json',
  'extraParams.hxml',
  'scripts/hxhx/build-hxhx-macro-host.sh'
])

const MACRO_HOST_STAGE0_PREFIXES = [
  'packages/hxhx-macro-host/src/',
  'packages/hxhx-macro-host/overrides/',
  'packages/hxhx-core/src/hxhxmacrohost/',
  'packages/reflaxe.ocaml/',
  '.github/',
  'haxe_libraries/'
]

const NON_SELF_COMPILE_PREFIXES = [
  'docs/',
  '.beads/',
  '.github/ISSUE_TEMPLATE/',
  'test/',
  'examples/',
  'packages/reflaxe.ocaml/examples/',
  'bench/',
  'workloads/',
  'scripts/bench/',
  'scripts/reflaxe-ocaml/',
  'scripts/stdlib/',
  'scripts/hxhx/probe-',
  'scripts/hxhx/run-upstream-'
]

function isHxhxOrDocsOnlyPath(changedPath) {
  const normalized = normalizeChangedPath(changedPath)
  if (!normalized) return false
  if (HXHX_OR_DOCS_EXACT.has(normalized) || normalized.endsWith('.md')) return true
  return HXHX_OR_DOCS_PREFIXES.some(prefix => normalized.startsWith(prefix))
}

function isNonSelfCompilePath(changedPath) {
  const normalized = normalizeChangedPath(changedPath)
  if (!normalized) return false
  if (HXHX_OR_DOCS_EXACT.has(normalized) || normalized.endsWith('.md')) return true
  return NON_SELF_COMPILE_PREFIXES.some(prefix => normalized.startsWith(prefix))
}

/**
 * Determines whether the reflaxe.ocaml portable-fixture surface must run.
 *
 * Pure hxhx/docs pull requests at Q2 do not execute reflaxe.ocaml's standalone
 * upstream-Haxe portable suite (`scripts/test-portable.sh`), which invokes only
 * upstream `haxe` + `packages/reflaxe.ocaml`. Any change outside the strict
 * hxhx/docs allowlist, any Q3/Q4 route, any empty/unknown path inventory, or
 * any scheduled/manual/release run fails closed to `true`.
 */
function needsReflaxePortableSurface(result) {
  if (!result || ['schedule', 'workflow_dispatch', 'release'].includes(result.event)) return true
  if (tierIndex(result.tier) >= tierIndex('Q3')) return true
  if (!Array.isArray(result.changedPaths) || result.changedPaths.length === 0) return true
  if (Array.isArray(result.unknownPaths) && result.unknownPaths.length > 0) return true
  return !result.changedPaths.every(isHxhxOrDocsOnlyPath)
}

/**
 * Determines whether the 60-minute `reflaxe-self-compile` stage0 emit/build job
 * must run. Any compiler, reflaxe.ocaml backend/stdlib, build-script, library,
 * workflow, Q3/Q4, scheduled/manual/release, empty, or unknown change fails
 * closed to `true`; only Q2 PRs limited to proven non-input surfaces (tests,
 * docs, examples, oracles, or upstream test probes/runners) may skip it.
 */
function needsReflaxeSelfCompile(result) {
  if (!result || ['schedule', 'workflow_dispatch', 'release'].includes(result.event)) return true
  if (tierIndex(result.tier) >= tierIndex('Q3')) return true
  if (!Array.isArray(result.changedPaths) || result.changedPaths.length === 0) return true
  if (Array.isArray(result.unknownPaths) && result.unknownPaths.length > 0) return true
  return !result.changedPaths.every(isNonSelfCompilePath)
}

/**
 * Determines whether plugin-matrix must rebuild the external macro host from
 * stage0 Haxe sources rather than reusing its committed bootstrap snapshot.
 */
function needsMacroHostStage0Rebuild(result) {
  if (!result || ['schedule', 'workflow_dispatch', 'release'].includes(result.event)) return true
  if (!Array.isArray(result.changedPaths) || result.changedPaths.length === 0) return true
  if (Array.isArray(result.unknownPaths) && result.unknownPaths.length > 0) return true
  return result.changedPaths.some(changedPath => {
    const normalized = normalizeChangedPath(changedPath)
    if (!normalized) return true
    if (MACRO_HOST_STAGE0_EXACT.has(normalized)) return true
    return MACRO_HOST_STAGE0_PREFIXES.some(prefix => normalized.startsWith(prefix))
  })
}

function writeGithubOutput(filePath, result) {
  const values = {
    tier: result.tier,
    run_q1: result.runs.standalonePackage,
    run_q2: result.runs.hxhxCanary,
    run_q3: result.runs.largeHxhxConsumer,
    run_authentic_compiler: result.runs.authenticCompilerPromotion,
    run_q4: result.runs.hxhxReleaseEvidence,
    run_reflaxe_portable_surface: needsReflaxePortableSurface(result),
    run_reflaxe_self_compile: needsReflaxeSelfCompile(result),
    rebuild_macro_host_stage0: needsMacroHostStage0Rebuild(result),
    policy_sha256: result.policySha256,
    reason: result.reasons.join('; ')
  }
  fs.appendFileSync(filePath, `${Object.entries(values).map(([key, value]) => `${key}=${value}`).join('\n')}\n`)
}

function main() {
  const options = parseArgs(process.argv.slice(2))
  const changedPaths = options.pathsFile
    ? fs.readFileSync(options.pathsFile, 'utf8').split(/\r?\n/)
    : []
  const result = classify({ ...options, changedPaths })
  result.inventory = loadInventory(options.inventoryFile, changedPaths, result.producerSha)
  result.source = sourceIdentity(options)
  const rendered = `${JSON.stringify(result, null, 2)}\n`
  if (options.output) {
    fs.mkdirSync(path.dirname(options.output), { recursive: true })
    fs.writeFileSync(options.output, rendered)
  }
  if (options.githubOutput) writeGithubOutput(options.githubOutput, result)
  process.stdout.write(rendered)
}

if (require.main === module) {
  try {
    main()
  } catch (error) {
    console.error(`[qa-risk-classifier] ERROR: ${error.message}`)
    process.exit(1)
  }
}

module.exports = {
  POLICY_PATH,
  RESULT_SCHEMA,
  TIERS,
  classify,
  loadInventory,
  loadPolicy,
  maxTier,
  needsMacroHostStage0Rebuild,
  needsReflaxePortableSurface,
  needsReflaxeSelfCompile,
  normalizeChangedPath,
  parseArgs,
  ruleMatches,
  sourceIdentity,
  tierIndex,
  writeGithubOutput
}

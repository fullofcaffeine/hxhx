#!/usr/bin/env node
/**
 * Deterministic 5-bucket classifier for the F2-0 upstream JS unit-suite probe.
 *
 * Pure Node.js (no shell execution, no environment reads/logging). Classifies
 * each probe case into one of five buckets:
 *   1. typing_or_macro_error
 *   2. js_emit_unsupported
 *   3. js_syntax_error
 *   4. js_runtime_error
 *   5. pass
 */

'use strict'

const fs = require('fs')
const path = require('path')

const BUCKETS = Object.freeze([
  'typing_or_macro_error',
  'js_emit_unsupported',
  'js_syntax_error',
  'js_runtime_error',
  'pass'
])

const BUCKET_SET = new Set(BUCKETS)

// Build host-home path sanitizers without embedding literal host paths in source.
const SANITIZE_RULES = Object.freeze([
  { re: /\x1b\[[0-9;]*[A-Za-z]/g, replacement: '' },
  { re: new RegExp('/' + 'Users/[^/\\s:"\')]+', 'g'), replacement: '<home>' },
  { re: new RegExp('/' + 'home/[^/\\s:"\')]+', 'g'), replacement: '<home>' },
  { re: new RegExp('[A-Za-z]:[/\\\\]' + 'Users[/\\\\][^/\\\\\\s:"\')]+', 'g'), replacement: '<home>' },
  { re: /\/var\/folders\/[^/\s:"')]+\/[^/\s:"')]+\/T/g, replacement: '<tmp>' },
  { re: /\/private\/tmp\b/g, replacement: '<tmp>' }
])

const HAXE_SOURCE_DIAG_LINE = /:\d+:[ \t]*characters[ \t]+\d+-\d+[ \t]*:/

const STRONG_JS_EMIT_PATTERNS = Object.freeze([
  /\[js-native:[^\]]+\]/,
  /\bhxhx\(stage3\):[ \t]*emit failed:/,
  /\bemit failed:/,
  /\b(?:JsTargetCore|JsExprEmitter|JsStmtEmitter|JsSwitchPatternLowering|JsBackend|JsFunctionScope|JsRuntimeTypePlan|JsClassInheritancePlan|JsExternBinding|Stage3JsPreparation)\b/,
  /\b(?:Unsupported|Conflicting)[ \t]+JavaScript\b/i,
  /\bbefore[ \t]+JavaScript[ \t]+emission\b/i
])

const SOFT_JS_EMIT_PATTERN =
  /\bJavaScript[ \t]+(?:method|capture|bare|core|runtime|repeats|presentation|superclass|inheritance|class|extern|enum|requires|named|emitter|emission|backend|target|lowering|unsupported)\b/i

const JS_EMIT_PATTERNS = Object.freeze([
  ...STRONG_JS_EMIT_PATTERNS,
  SOFT_JS_EMIT_PATTERN
])

const RUNTIME_FAILURE_PATTERNS = Object.freeze([
  /SOME TESTS FAILURES/,
  /\(success:[ \t]*false\)/i,
  /(?:^|\n)[ \t]*failures:[ \t]*[1-9]\d*\b/,
  /(?:^|\n)[ \t]*errors:[ \t]*[1-9]\d*\b/,
  /(?:^|\s)FAILED:/,
  /\bFAILURES\b/,
  /(?:^|\n)[ \t]+\S+:[ \t]+(?:ERROR|FAILURE)[ \t]/,
  /\b(?:UnhandledPromiseRejection|Uncaught)\b/
])

const NOISE_LINE_PATTERNS = Object.freeze([
  /^HAXE_FAMILY_HEAVY_RUN:/,
  /^==\s/,
  /^stage3_driver=/,
  /^route_/,
  /^macro_run\[\d+\]=ok$/,
  /^hook_[^=]+=ok$/
])

function usage() {
  console.log(`Usage:
  node scripts/hxhx/classify-upstream-unit-js.js \\
    --case <name> --compile-exit <n> --compile-log <file> \\
    [--js-file <file>] [--check-exit <n> --check-log <file>] \\
    [--run-exit <n> --run-log <file>] [--jsonl-out <file>]

  node scripts/hxhx/classify-upstream-unit-js.js \\
    --summarize <jsonl-file> [--json-out <file>] [--fail-on-error]

Buckets:
  typing_or_macro_error  compile failed before JS backend emission
  js_emit_unsupported    compile failed inside JS backend or emitted JS missing
  js_syntax_error        compile succeeded, node --check failed
  js_runtime_error       compile + check succeeded, node run failed or utest reported failures
  pass                   compile + check + run succeeded without utest failures`)
}

function fail(message) {
  throw new Error(message)
}

function readValue(argv, index, flag) {
  if (index + 1 >= argv.length) fail(`${flag} requires a value`)
  return argv[index + 1]
}

function parseExitCode(raw, flag) {
  if (!/^-?\d+$/.test(String(raw))) fail(`${flag} must be an integer`)
  const parsed = Number.parseInt(String(raw), 10)
  if (!Number.isSafeInteger(parsed)) fail(`${flag} must be a safe integer`)
  return parsed
}

function readLogText(filePath) {
  if (!filePath) return ''
  try {
    return fs.readFileSync(filePath, 'utf8')
  } catch (error) {
    fail(`failed to read log file: ${error.code || 'IO_ERROR'}`)
  }
}

function sanitizeDetail(raw) {
  if (!raw) return ''
  let text = String(raw)
  for (const rule of SANITIZE_RULES) {
    text = text.replace(rule.re, rule.replacement)
  }
  text = text.replace(/[\x00-\x1f\x7f]+/g, ' ').replace(/\s+/g, ' ').trim()
  if (text.length > 200) {
    return `${text.slice(0, 197)}...`
  }
  return text
}

function splitNonEmptyLines(text) {
  if (!text) return []
  return String(text)
    .split(/\r?\n/)
    .map(line => line.trim())
    .filter(Boolean)
}

function isNoiseLine(line) {
  return NOISE_LINE_PATTERNS.some(pattern => pattern.test(line))
}

function pickDetailLine(text, preferredPatterns) {
  const lines = splitNonEmptyLines(text)
  if (lines.length === 0) return ''
  for (const pattern of preferredPatterns) {
    const matched = lines.find(line => !isNoiseLine(line) && pattern.test(line))
    if (matched) return sanitizeDetail(matched)
  }
  const firstSignal = lines.find(line => !isNoiseLine(line))
  return sanitizeDetail(firstSignal || lines[0])
}

function isJsEmitError(compileLog) {
  if (!compileLog) return false
  if (STRONG_JS_EMIT_PATTERNS.some(pattern => pattern.test(compileLog))) {
    return true
  }
  const lines = splitNonEmptyLines(compileLog)
  return lines.some(line => !HAXE_SOURCE_DIAG_LINE.test(line) && SOFT_JS_EMIT_PATTERN.test(line))
}

function hasRuntimeFailureMarker(runLog) {
  if (!runLog) return false
  return RUNTIME_FAILURE_PATTERNS.some(pattern => pattern.test(runLog))
}

function classifyCase(input) {
  const caseName = sanitizeDetail(input.caseName || '')
  if (!caseName) fail('--case requires a non-empty name')

  const compileExit = input.compileExit
  const checkExit = input.checkExit === undefined ? null : input.checkExit
  const runExit = input.runExit === undefined ? null : input.runExit
  const compileLog = String(input.compileLog || '')
  const checkLog = String(input.checkLog || '')
  const runLog = String(input.runLog || '')
  const jsFileExists = input.jsFileExists === undefined ? true : Boolean(input.jsFileExists)

  let bucket
  let detail = ''

  if (compileExit !== 0) {
    if (isJsEmitError(compileLog)) {
      bucket = 'js_emit_unsupported'
      detail = pickDetailLine(compileLog, JS_EMIT_PATTERNS)
    } else {
      bucket = 'typing_or_macro_error'
      detail = pickDetailLine(compileLog, [
        /:\s*characters\s+\d+-\d+\s*:/,
        /\b(?:Error|error|Exception|Uncaught|Type not found|File not found|Unknown identifier|Unexpected|Invalid|Missing|Cannot|Failed)\b/,
        /^hxhx\(/
      ])
    }
    if (!detail) detail = `compile exited with code ${compileExit}`
  } else if (!jsFileExists) {
    bucket = 'js_emit_unsupported'
    detail = 'emitted JS output file missing'
  } else if (checkExit === null) {
    bucket = 'js_syntax_error'
    detail = 'missing node --check exit status'
  } else if (checkExit !== 0) {
    bucket = 'js_syntax_error'
    detail = pickDetailLine(checkLog, [/\bSyntaxError:/, /\bError:/])
    if (!detail) detail = `node --check exited with code ${checkExit}`
  } else if (runExit === null) {
    bucket = 'js_runtime_error'
    detail = 'missing node run exit status'
  } else if (runExit !== 0 || hasRuntimeFailureMarker(runLog)) {
    bucket = 'js_runtime_error'
    detail = pickDetailLine(runLog, [
      /SOME TESTS FAILURES/,
      /(?:^|\s)FAILED:/,
      /\bFAILURES\b/,
      /^\S+:\s+(?:ERROR|FAILURE)\s/,
      /\b(?:ReferenceError|TypeError|RangeError|SyntaxError|Error|Uncaught|UnhandledPromiseRejection)\b/,
      /^(?:failures|errors):[ \t]*[1-9]\d*\b/
    ])
    if (!detail) detail = runExit !== 0 ? `node exited with code ${runExit}` : 'utest reported failure'
  } else {
    bucket = 'pass'
    detail = ''
  }

  return {
    case: caseName,
    bucket,
    compileExit,
    checkExit,
    runExit,
    detail
  }
}

function summarizeRecords(records) {
  const counts = Object.create(null)
  for (const bucket of BUCKETS) counts[bucket] = 0

  const normalizedCases = []
  for (const record of records) {
    if (!record || typeof record !== 'object' || !BUCKET_SET.has(record.bucket)) {
      fail(`invalid record bucket: ${record && record.bucket}`)
    }
    counts[record.bucket] += 1
    normalizedCases.push({
      case: String(record.case || ''),
      bucket: record.bucket,
      compileExit: typeof record.compileExit === 'number' ? record.compileExit : null,
      checkExit: typeof record.checkExit === 'number' ? record.checkExit : null,
      runExit: typeof record.runExit === 'number' ? record.runExit : null,
      detail: sanitizeDetail(record.detail || '')
    })
  }

  const buckets = {}
  for (const bucket of BUCKETS) buckets[bucket] = counts[bucket]

  return {
    total: normalizedCases.length,
    buckets,
    cases: normalizedCases
  }
}

function formatSummary(summary) {
  const lines = [
    '=== Upstream JS Unit Probe Summary ===',
    `total: ${summary.total}`,
    `  pass:                  ${summary.buckets.pass}`,
    `  typing_or_macro_error: ${summary.buckets.typing_or_macro_error}`,
    `  js_emit_unsupported:   ${summary.buckets.js_emit_unsupported}`,
    `  js_syntax_error:       ${summary.buckets.js_syntax_error}`,
    `  js_runtime_error:      ${summary.buckets.js_runtime_error}`
  ]
  if (summary.cases.length > 0) {
    lines.push('')
    lines.push('Cases:')
    for (const entry of summary.cases) {
      const paddedBucket = `[${entry.bucket}]`.padEnd(23, ' ')
      const suffix = entry.detail ? ` :: ${entry.detail}` : ''
      lines.push(`  ${paddedBucket} ${entry.case}${suffix}`)
    }
  }
  return lines.join('\n')
}

function ensureParentDir(filePath) {
  const dir = path.dirname(path.resolve(filePath))
  fs.mkdirSync(dir, { recursive: true })
}

function parseArgs(argv) {
  const opts = {
    help: false,
    summarize: '',
    jsonOut: '',
    jsonlOut: '',
    failOnError: false,
    caseName: '',
    compileExit: null,
    compileLog: '',
    jsFile: '',
    checkExit: null,
    checkLog: '',
    runExit: null,
    runLog: ''
  }

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]
    if (arg === '-h' || arg === '--help') {
      opts.help = true
    } else if (arg === '--summarize') {
      opts.summarize = readValue(argv, i, arg)
      i += 1
    } else if (arg === '--json-out') {
      opts.jsonOut = readValue(argv, i, arg)
      i += 1
    } else if (arg === '--jsonl-out') {
      opts.jsonlOut = readValue(argv, i, arg)
      i += 1
    } else if (arg === '--fail-on-error') {
      opts.failOnError = true
    } else if (arg === '--case') {
      opts.caseName = readValue(argv, i, arg)
      i += 1
    } else if (arg === '--compile-exit') {
      opts.compileExit = parseExitCode(readValue(argv, i, arg), arg)
      i += 1
    } else if (arg === '--compile-log') {
      opts.compileLog = readValue(argv, i, arg)
      i += 1
    } else if (arg === '--js-file') {
      opts.jsFile = readValue(argv, i, arg)
      i += 1
    } else if (arg === '--check-exit') {
      opts.checkExit = parseExitCode(readValue(argv, i, arg), arg)
      i += 1
    } else if (arg === '--check-log') {
      opts.checkLog = readValue(argv, i, arg)
      i += 1
    } else if (arg === '--run-exit') {
      opts.runExit = parseExitCode(readValue(argv, i, arg), arg)
      i += 1
    } else if (arg === '--run-log') {
      opts.runLog = readValue(argv, i, arg)
      i += 1
    } else {
      fail(`unknown option: ${arg}`)
    }
  }
  return opts
}

function main(argv = process.argv.slice(2)) {
  const opts = parseArgs(argv)
  if (opts.help) {
    usage()
    return 0
  }

  if (opts.summarize) {
    if (!fs.existsSync(opts.summarize)) {
      fail('summary input file does not exist')
    }
    const raw = fs.readFileSync(opts.summarize, 'utf8')
    const records = []
    for (const line of raw.split(/\r?\n/)) {
      const trimmed = line.trim()
      if (!trimmed) continue
      records.push(JSON.parse(trimmed))
    }
    const summary = summarizeRecords(records)
    if (opts.jsonOut) {
      ensureParentDir(opts.jsonOut)
      fs.writeFileSync(opts.jsonOut, `${JSON.stringify(summary, null, 2)}\n`, 'utf8')
    }
    console.log(formatSummary(summary))
    if (opts.failOnError && summary.buckets.pass < summary.total) {
      return 1
    }
    return 0
  }

  if (!opts.caseName) fail('either --summarize <file> or --case <name> is required')
  if (opts.compileExit === null) fail('--compile-exit <n> is required')
  if (!opts.compileLog) fail('--compile-log <file> is required')

  const record = classifyCase({
    caseName: opts.caseName,
    compileExit: opts.compileExit,
    compileLog: readLogText(opts.compileLog),
    jsFileExists: opts.jsFile ? fs.existsSync(opts.jsFile) : true,
    checkExit: opts.checkExit,
    checkLog: readLogText(opts.checkLog),
    runExit: opts.runExit,
    runLog: readLogText(opts.runLog)
  })

  const encoded = JSON.stringify(record)
  if (opts.jsonlOut) {
    ensureParentDir(opts.jsonlOut)
    fs.appendFileSync(opts.jsonlOut, `${encoded}\n`, 'utf8')
  }
  console.log(encoded)
  return 0
}

if (require.main === module) {
  try {
    process.exitCode = main()
  } catch (error) {
    console.error(`classify-upstream-unit-js: ${error.message}`)
    process.exitCode = 2
  }
}

module.exports = {
  BUCKETS,
  classifyCase,
  formatSummary,
  hasRuntimeFailureMarker,
  isJsEmitError,
  sanitizeDetail,
  summarizeRecords
}

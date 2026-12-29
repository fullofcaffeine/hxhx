#!/usr/bin/env node
'use strict'

// Compare generator observations on one fixed, repo-owned module. Both passes run under eval.
const fs = require('fs')
const path = require('path')
const { run } = require('./parse-oracle.js')
const root = path.resolve(__dirname, '../..')
const corpus = 'test/fixtures/generator_input_oracle'
const baselinePath = path.join(__dirname, 'generator-input-oracle-baseline.json')

function read(file) {
  const { records } = JSON.parse(fs.readFileSync(file, 'utf8'))
  const rows = new Map()
  for (const row of records) {
    if (!row.key || typeof row.key !== 'string' || rows.has(row.key) ||
        (row.value !== null && typeof row.value !== 'string') ||
        ('error' in row && typeof row.error !== 'string')) throw new Error(`invalid or duplicate observation in ${file}: ${row.key}`)
    rows.set(row.key, row)
  }
  if (!rows.size) throw new Error(`empty snapshot: ${file}`)
  return rows
}

function compare(upstream, hxhx) {
  const matching = []
  const mismatches = []
  const counts = { match: 0, mismatch: 0, missing: 0, hxhxError: 0, hxhxOnly: 0 }
  const keys = [...new Set([...upstream.keys(), ...hxhx.keys()])].sort()
  for (const key of keys) {
    const expected = upstream.get(key)
    const actual = hxhx.get(key)
    if (expected && 'error' in expected) throw new Error(`upstream probe ${key} failed: ${expected.error}`)
    const kind = !expected ? 'hxhxOnly' : !actual ? 'missing' : 'error' in actual ? 'hxhxError'
      : expected.value === actual.value ? 'match' : 'mismatch'
    counts[kind]++
    if (kind === 'match') matching.push(key)
    else mismatches.push({ key, kind, upstream: expected?.value, hxhx: actual?.value, error: actual?.error })
  }
  return { corpus, target: 'interp', dce: 'no', observations: keys.length, counts, matching, mismatches }
}

// A new match cannot compensate for losing another. Keep unsupported and missing
// results separate so a readable mismatch cannot silently become a failed export.
function checkBaseline(report, baseline) {
  const current = new Map(report.matching.map(key => [key, 'match']))
  for (const { key, kind } of report.mismatches) current.set(key, kind)
  const lost = []
  const improved = []
  for (const key of new Set([...Object.keys(baseline), ...current.keys()])) {
    const before = baseline[key]
    const now = current.get(key)
    if (before === now) continue
    if (now === 'match' || (before === 'hxhxOnly' && !now) ||
        (now === 'mismatch' && ['missing', 'hxhxError'].includes(before))) improved.push(key)
    else lost.push(key)
  }
  if (lost.length) throw new Error(`generator input regressed or corpus changed: ${lost.join(', ')}`)
  if (improved.length) console.log(`[generator-input-oracle] improved: raise ${path.relative(root, baselinePath)} for ${improved.join(', ')}`)
  console.log('GENERATOR_INPUT_ORACLE_BASELINE:PASS')
}

async function collect(haxe, work, out) {
  const upstream = path.join(work, 'upstream.json')
  const std = path.join(work, 'std.txt')
  const hxhx = path.join(work, 'hxhx.json')
  await run(haxe, [
    '-cp', 'scripts/oracle/shared', '-cp', 'scripts/oracle/upstream', '-cp', corpus, '-main', 'Main',
    '--macro', `GeneratorInputOracleUpstream.install(${JSON.stringify(upstream)},${JSON.stringify(std)})`,
    '--interp', '--no-output', '-dce', 'no'
  ], 'upstream generator input')
  const stock = read(upstream)
  const pattern = stock.get('Main.static.unpack.expr')?.value
  if (!pattern?.includes('TEnumIndex') || !pattern.includes('TEnumParameter') ||
      stock.get('Main.crossMethodIds')?.value !== 'disjoint' ||
      stock.get('hooks.generate.constructor')?.value === stock.get('hooks.after.constructor')?.value) {
    throw new Error('stock fixture lost its enum, local identity or constructor phase distinction')
  }
  await run(haxe, [
    '-cp', 'packages/hxhx-core/src', '-cp', 'packages/reflaxe.ocaml/src', '-cp', 'packages/hxhx/src',
    '-cp', 'scripts/oracle', '-cp', 'scripts/oracle/shared', '--macro', 'GeneratorInputHost.install()',
    '--run', 'GeneratorInputOracleHxhx', corpus, std, hxhx
  ], 'hxhx generator input')
  const report = compare(stock, read(hxhx))
  fs.renameSync(upstream, path.join(out, 'upstream.json'))
  fs.renameSync(hxhx, path.join(out, 'hxhx.json'))
  return report
}

async function main(argv) {
  let out = path.join(root, '.tmp/generator-input-oracle')
  let check = false
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--check-baseline') check = true
    else if (argv[i] === '--out' && argv[i + 1] && !argv[i + 1].startsWith('-')) out = path.resolve(argv[++i])
    else if (argv[i] === '--help' || argv[i] === '-h') {
      console.log('Usage: node scripts/oracle/generator-input-oracle.js [--out DIR] [--check-baseline]')
      return
    } else throw new Error(`unknown or incomplete argument: ${argv[i]}`)
  }
  const haxe = process.env.HAXE_BIN || 'haxe'
  const version = (await run(haxe, ['--version'], 'Haxe version')).trim()
  if (version !== '4.3.7') throw new Error(`expected Haxe 4.3.7, got ${version}`)
  fs.mkdirSync(out, { recursive: true })
  // An absent callback must never reuse a previous run's dump.
  const work = fs.mkdtempSync(path.join(out, 'collect-'))
  const report = await collect(haxe, work, out).finally(() => fs.rmSync(work, { recursive: true, force: true }))
  fs.writeFileSync(path.join(out, 'report.json'), JSON.stringify(report, null, 2) + '\n')
  fs.writeFileSync(path.join(out, 'mismatches.txt'), report.mismatches.map(row =>
    `===== ${row.key} (${row.kind})\n  upstream ${JSON.stringify(row.upstream) ?? '<missing>'}\n` +
    `  hxhx     ${row.error ?? JSON.stringify(row.hxhx) ?? '<missing>'}\n`
  ).join('\n'))
  const c = report.counts
  const total = report.observations
  console.log(
    `GENERATOR_INPUT_ORACLE: observations=${total} match=${c.match} (${(100 * c.match / total).toFixed(1)}%) gaps=${total - c.match} ` +
    `mismatch=${c.mismatch} missing=${c.missing} hxhx_error=${c.hxhxError} hxhx_only=${c.hxhxOnly}`
  )
  if (check) checkBaseline(report, JSON.parse(fs.readFileSync(baselinePath, 'utf8')))
}

if (require.main === module) main(process.argv.slice(2)).catch(error => {
  console.error(`[generator-input-oracle] ERROR: ${error.message}`)
  process.exitCode = 1
})

module.exports = { compare, checkBaseline }

#!/usr/bin/env node
const fs = require('fs')

const files = {
  contract: 'docs/00-project/REFLAXE_PROMOTION_MATRIX_CONTRACT.md',
  tradeoffs: 'docs/00-project/REFLAXE_PROMOTION_MATRIX_TRADEOFFS.md',
  choose: 'docs/01-getting-started/CHOOSE_A_REFLAXE_PROMOTION_PATH.md',
  startHere: 'docs/01-getting-started/START_HERE.md',
  docsReadme: 'docs/README.md',
  packageJson: 'package.json',
}

function fail(message) {
  console.error(`[ci:guards] ERROR: ${message}`)
  process.exitCode = 1
}

function read(path) {
  if (!fs.existsSync(path)) {
    fail(`missing required file: ${path}`)
    return ''
  }
  return fs.readFileSync(path, 'utf8')
}

function requireIncludes(path, text, snippet) {
  if (!text.includes(snippet)) fail(`${path} must include: ${snippet}`)
}

function requireScriptTarget(pkg, key) {
  const script = pkg.scripts && pkg.scripts[key]
  if (!script) {
    fail(`package.json missing script: ${key}`)
    return
  }
  const match = script.match(/\b(?:bash|node)\s+([^\s;&|]+)/)
  if (!match) {
    fail(`package script ${key} must call a local bash/node target`)
    return
  }
  if (!fs.existsSync(match[1])) {
    fail(`package script ${key} points at missing file: ${match[1]}`)
  }
}

function main() {
  const contract = read(files.contract)
  const tradeoffs = read(files.tradeoffs)
  const choose = read(files.choose)
  const startHere = read(files.startHere)
  const docsReadme = read(files.docsReadme)
  const pkgText = read(files.packageJson)
  const pkg = pkgText ? JSON.parse(pkgText) : { scripts: {} }

  for (const [file, text] of [[files.contract, contract], [files.tradeoffs, tradeoffs], [files.choose, choose]]) {
    for (const marker of ['RPMX_CLI_PLUGIN_LOAD_SMOKE:PASS', 'RPMX_HXHX_HARNESS_SMOKE:PASS', 'RPMX_SMOKE_MATRIX:PASS']) {
      requireIncludes(file, text, marker)
    }
    requireIncludes(file, text, 'Native Reflaxe compiler promotion remains unverified')
    if (/RPMX_(HAXE|HXHX)_PLUGIN:PASS|REFLAXE_ELIXIR_PROMOTION_NATIVE:PASS|RO_PROMOTION_MATRIX:PASS/.test(text)) {
      fail(`${file} still advertises a retired promotion marker`)
    }
  }
  requireIncludes(files.tradeoffs, tradeoffs, '.artifacts/rpmx/haxe-plugin/')
  requireIncludes(files.tradeoffs, tradeoffs, '.artifacts/rpmx/hxhx-builtin/')
  requireIncludes(files.tradeoffs, tradeoffs, '.artifacts/rpmx/hxhx-plugin/')
  requireIncludes(files.tradeoffs, tradeoffs, 'RPMX_HXHX_BUILTIN:PASS')
  requireIncludes(files.choose, choose, 'Default recommendation')
  requireIncludes(files.choose, choose, 'upstream Haxe 4.3.7')
  requireIncludes(files.startHere, startHere, 'CHOOSE_A_REFLAXE_PROMOTION_PATH.md')
  requireIncludes(files.docsReadme, docsReadme, 'CHOOSE_A_REFLAXE_PROMOTION_PATH.md')
  requireIncludes(files.docsReadme, docsReadme, 'REFLAXE_PROMOTION_MATRIX_TRADEOFFS.md')

  requireScriptTarget(pkg, 'test:rpmx:haxe-plugin')
  requireScriptTarget(pkg, 'test:rpmx:hxhx-builtin')
  requireScriptTarget(pkg, 'test:rpmx:hxhx-plugin')
  requireScriptTarget(pkg, 'test:rpmx:hxhx-plugin-host-pilot')
  requireScriptTarget(pkg, 'test:rpmx:matrix-evidence')
  requireScriptTarget(pkg, 'test:hxhx:reflaxe-elixir-native-verify')

  if (process.exitCode) return
  console.log('[ci:guards] OK: promotion matrix docs and script targets are wired')
  console.log('RO_PROMOTION_MATRIX_DOCS:PASS')
}

main()

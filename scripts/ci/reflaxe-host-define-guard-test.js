#!/usr/bin/env node
const assert = require('assert')
const {spawnSync} = require('child_process')
const fs = require('fs')
const os = require('os')
const path = require('path')

const guard = path.join(__dirname, 'reflaxe-host-define-guard.js')
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reflaxe-host-'))
const file = path.join(dir, 'nested', 'Probe.hx')

function run(...args) {
	const result = spawnSync(process.execPath, [guard, ...args], {encoding: 'utf8'})
	assert.ifError(result.error)
	return result
}

try {
	fs.mkdirSync(path.dirname(file))
	fs.writeFileSync(file, [
		'#if ocaml_profile',
		'#elseif ocaml_build',
		'#elseif (macro && /* ignored */ (!debug ||',
		'    ocaml_runtime_mode == "portable"))',
		'#end',
		'var n = #if macro 1 #elseif dce 2 #else 3 #end;',
		'#if (haxe >= version("5.0.0") && ocaml_no_build) #end',
		'#if macro || !ocaml_output #end',
		'#if (macro || reflaxe_host) && ocaml_extra #end',
	].join('\n'))
	const bad = run('--check-dir', dir)
	assert.strictEqual(bad.status, 1, bad.stderr)
	const expected = [
		'1: ocaml_profile', '2: ocaml_build', '3: debug', '4: ocaml_runtime_mode',
		'6: dce', '7: ocaml_no_build', '8: ocaml_output', '9: ocaml_extra',
	]
	assert.deepStrictEqual(bad.stderr.trim().split('\n').map(line => line.split(file + ':')[1]?.split(' is ')[0]), expected)
	assert(!bad.stderr.includes('portable'), bad.stderr)

	fs.writeFileSync(file, [
		'/* #if ocaml_profile',
		'   #elseif ocaml_build */ // #if debug',
		'var text = "escaped \\" #if ocaml_profile";',
		"var other = '#elseif dce';",
		'var regex = ~/#if ocaml_build/;',
		'#if (macro || reflaxe_host)',
		'#elseif (haxe >= version("5.0.0"))',
		'#end',
		'var n = #if macro (enabled && detail) ? now() : 0 #else 0 #end;',
		'var ok = #if macro !Context.defined("ocaml_build") #else false #end;',
	].join('\n'))
	for (const result of [run('--check-dir', dir), run()])
		assert.strictEqual(result.status, 0, result.stderr)
	console.log('[ci:guards] OK: reflaxe host define fixtures and compiler sources')
} finally {
	fs.rmSync(dir, {recursive: true, force: true})
}

'use strict'

const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const {spawnSync} = require('node:child_process')
const {source, version} = require('./framework')

function run(command, args, options = {}) {
	const result = spawnSync(command, args, {maxBuffer: 96 * 1024 * 1024, ...options})
	if (result.error) throw result.error
	if (result.status !== 0) throw new Error(command + ' failed (' + (result.signal || result.status) + ')\n' + result.stdout.toString().slice(-1500) + result.stderr)
	return result.stdout
}

function execute(dir) {
	run('dune', ['build', '-j', '2', './app.exe'], {cwd: dir})
	return run('./_build/default/app.exe', [], {cwd: dir, env: {PATH: ''}})
}

function sources(dir) {
	return fs.readdirSync(dir, {recursive: true})
		.filter(name => name.endsWith('.ml') || ['dune', 'dune-project'].includes(path.basename(name))).sort()
}

function probe(buildNative) {
	const root = fs.mkdtempSync(path.join(os.tmpdir(), 'hxhx-reflaxe-'))
	try {
		// Compile the bridge in isolation first. HostLower links the standalone target only in the second graph.
		const host = ['-v', '-cp', 'packages/hxhx/src', 'test/reflaxe_host/host.hxml']
		const bridge = run('haxe', [...host, 'HxhxStandaloneHost', '--no-output']).toString()
		const forbidden = /\/(EmitterStage|Ocaml\w*TargetCore)\.hx/
		for (const module of ['ParserStage', 'TyperStage', 'MacroTypeServices', 'MacroTypedExprExport', 'MacroContextHostServices', 'MacroTypedExprWire'])
			assert(bridge.includes('/' + module + '.hx'), 'absent from bridge graph: ' + module)
		assert(!forbidden.test(bridge) && !bridge.includes('/reflaxe/ocaml/target/'), 'unexpected backend in frontend bridge')

		// Pass the fixture only to the running frontend, never to the compiler building the host.
		const framework = ['-cp', source, '-D', 'reflaxe=' + version]
		const native = buildNative && buildNative({run, framework, root})
		for (const filtered of [true, false])
			compare({root, host, framework, native, forbidden, filtered})
	} finally {
		fs.rmSync(root, {recursive: true, force: true})
	}
}

function compare({root, host, framework, native, forbidden, filtered}) {
	const main = filtered ? 'report.Main' : 'report.Full'
	const stock = path.join(root, main, 'stock/app')
	const actual = path.join(root, main, 'hxhx/app')
	const fixture = 'test/reflaxe_host/hxhx_fixture'
	const interp = process.env.HAXE_INTERP || 'haxe'
	const flags = filtered ? ['-D', 'reflaxe.only_generate=["report"]'] : ['-dce', 'full', '-D', 'no-inline']
	assert.equal(run('haxe', ['--version']).toString().trim(), '4.3.7')
	if (interp !== 'haxe') assert.equal(run(interp, ['--version']).toString().trim(), '4.3.7')
	const app = ['-cp', fixture, '-main', main]
	const expected = run(interp, [...app, '--interp'])
	assert.deepEqual(expected, Buffer.from(filtered ? 'total=17\nempty\n' : 'total=17\nempty\ndata\n'))
	const baseline = run('haxe', ['-v', ...app, '-lib', 'reflaxe.ocaml',
		'-D', 'ocaml_no_build', '-D', 'ocaml_output=' + stock, ...flags]).toString()
	const files = sources(stock)
	assert.deepEqual(execute(stock), expected)

	const request = {HOST_EMIT_OUTPUT: actual, HOST_SOURCE: fixture, HOST_MAIN: main, HOST_FILTERED: filtered ? '1' : '0'}
	const graph = native ? native.graph : run(interp, [...framework, ...host, '-main', 'HxhxProbe', '--interp'],
		{env: {...process.env, ...request}}).toString()
	for (const module of ['HxhxStandaloneHost', 'OcamlTargetDefinition', 'ReflectCompiler', 'HostLower'])
		assert(graph.includes('/' + module + '.hx'), 'absent from host graph: ' + module)
	assert(!forbidden.test(graph), 'unexpected Stage3 emitter or target core')
	// The standalone compiler itself still imports target/ modules. Compare the two live
	// graphs so a new dependency via hxhx cannot be mistaken for a shared compiler import.
	const shared = log => new Set([...log.matchAll(/^Parsed .*\/reflaxe\/ocaml\/target\/(\S+\.hx)/gm)].map(m => m[1]))
	const inherited = shared(baseline)
	assert.deepEqual(shared(graph), inherited, 'standalone compiler dependencies')
	console.log('HXHX_HOST_GRAPH_OK no Stage3 emitter or target/ in bridge, inherited target/ modules =', inherited.size)
	const env = {...request, HOME: os.homedir(), PATH: ''}
	if (process.env.HAXE_STD_PATH !== undefined) env.HAXE_STD_PATH = process.env.HAXE_STD_PATH
	const stdout = native ? run(native.exe, [], {env}).toString() : graph
	assert(stdout.includes('HXHX_HOST_TEARDOWN_OK'), 'missing host teardown marker')
	assert.deepEqual(sources(actual), files)
	for (const name of ['app.ml', 'report_Main.ml', 'report_Tally.ml', 'report_Inherited.ml', 'report_Adjustment.ml', 'dune', 'dune-project'])
		assert(files.includes(name), 'missing ' + name)
	for (const name of ['report_Full.ml', 'StringTools.ml', 'haxe_Exception.ml', 'haxe_ValueException.ml'])
		assert.equal(files.includes(name), !filtered, main + ' generation scope for ' + name)
	for (const file of files) {
		const bytes = fs.readFileSync(path.join(stock, file))
		assert(bytes.length && bytes.equals(fs.readFileSync(path.join(actual, file))), 'byte mismatch in ' + file)
	}
	assert.deepEqual(execute(actual), expected)
	console.log(native ? 'HXHX_NATIVE_STANDALONE_REFLAXE_OK' : 'HXHX_STANDALONE_REFLAXE_OK', files.filter(f => f.endsWith('.ml')).length,
		'.ml files + Dune byte-identical, stdout =', JSON.stringify(expected.toString()))
}

module.exports = probe
if (require.main === module) probe()

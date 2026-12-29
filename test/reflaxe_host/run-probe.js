'use strict'

const fs = require('node:fs')
const path = require('node:path')
const {spawnSync} = require('node:child_process')
const assert = require('node:assert/strict')

const {source, version} = require('./framework')

fs.mkdirSync('.tmp', {recursive: true})
const directory = fs.mkdtempSync(path.resolve('.tmp/reflaxe-host-'))
const file = path.join(directory, 'request.js')
// The output basename determines the executable module's name.
const output = host => path.join(directory, host, 'app')
const stock = output('stock')
function run(command, args, destination, {cwd, env = process.env} = {}) {
	const result = spawnSync(command, args, {
		cwd, stdio: 'inherit', env: {...env, HOST_EMIT_OUTPUT: destination}
	})
	if (result.error) throw result.error
	assert.equal(result.status, 0, `${command} failed (${result.signal || result.status})`)
}

function compare(host, target) {
	const files = dir => fs.readdirSync(dir, {recursive: true}).sort()
	const expected = files(stock)
	const actual = output(host)
	assert.deepEqual(files(actual), expected, target + ' output tree')
	// Compare every emitted OCaml source and Dune build descriptor byte-for-byte.
	// JSON diagnostic reports are excluded because they record host-specific replay and timing metadata.
	const checked = expected.filter(name => name.endsWith('.ml') || path.basename(name) === 'dune' || path.basename(name) === 'dune-project')
	const sources = checked.filter(name => name.endsWith('.ml'))
	assert(sources.some(name => name.startsWith('runtime/')), 'no runtime sources')
	assert(checked.some(name => path.basename(name) === 'dune'), 'no dune file')
	assert(checked.some(name => path.basename(name) === 'dune-project'), 'no dune-project file')
	for (const name of checked) {
		const bytes = fs.readFileSync(path.join(stock, name))
		assert(bytes.length > 0, 'empty stock file ' + name)
		assert(bytes.equals(fs.readFileSync(path.join(actual, name))), target + ' byte mismatch in ' + name)
	}
	console.log('HOST_EMIT_OK ' + target + ' ' + sources.length + ' .ml files + dune')
}

try {
	// Capture only the fixture package. Keep the normal runtime copier and entrypoint.
	run('haxe', [
		'-cp', 'test/reflaxe_host/fixture', '-cp', 'test/reflaxe_host', '-main', 'sample.Main',
		'-lib', 'reflaxe.ocaml', '-D', 'ocaml_no_build', '-D', 'ocaml_output=' + stock,
		'-D', 'reflaxe.only_generate=["sample"]', '-D', 'host_fixture=' + path.join(directory, 'Captured.hx'),
		'--macro', 'CaptureFixture.register()'
	], stock)
	const read = name => fs.readFileSync(path.join(stock, name), 'utf8')
	const main = read('sample_Main.ml')
	assert.match(main, /let rows =/)
	assert.match(main, /let next = fun \(value : int\) -> \(HxInt\.add value 1 : int\)/)
	assert.match(main, /let label = fun \(text : string\) -> \(HxString\.toStdString text \^ "!" : string\)/)
	assert.match(main, /let main = fun \(\) ->[\s\S]+Sample_Result\.Ready \(/)
	assert.match(read('sample_Result.ml'), /type result =\s*\| Empty\s*\| Ready of int \* string/)
	assert.match(read('app.ml'), /ignore \(Sample_Main\.main \(\)\)/)

	run('haxe', [
		'-cp', source, '-cp', directory, '-D', 'reflaxe=' + version, 'test/reflaxe_host/standalone.hxml', '-js', file
	], output('eval'))
	console.log('HOST_REQUEST_OK --interp')
	compare('eval', '--interp')
	run(process.execPath, [file], output('node'))
	console.log('HOST_REQUEST_OK -js')
	compare('node', '-js')
	// Exercise the same sample over IPC when given the matrix executable.
	// Keep the original self-contained HostRequest probe available independently.
	if (process.argv.includes('--native') && process.env.REFLAXE_WIRE_COMPILER) {
		run(process.execPath, [
			'test/reflaxe_host/wire-matrix.js', '--native-compiler', process.env.REFLAXE_WIRE_COMPILER,
			'--emit', output('native'), '-cp', 'test/reflaxe_host/fixture', '-main', 'sample.Main',
			'-D', 'reflaxe.only_generate=["sample"]'
		], output('native'))
		compare('native', 'compiler.exe')
	} else if (process.argv.includes('--native')) {
		const compiler = path.join(directory, 'compiler')
		const target = require('../../packages/reflaxe.ocaml/haxelib.json')
		run('haxe', [
			'-cp', source, '-cp', directory, '-D', 'reflaxe=' + version, '-D', 'reflaxe.ocaml=' + target.version,
			'test/reflaxe_host/native.hxml', '-D', 'ocaml_output=' + compiler
		], compiler)
		run('dune', ['build', '-j', '2', './compiler.exe'], compiler, {cwd: compiler})
		run('./_build/default/compiler.exe', [], output('native'), {cwd: compiler, env: {PATH: ''}})
		compare('native', 'compiler.exe')
	}
	console.log('HOST_EMIT_BYTE_IDENTICAL:PASS')
	require('./hxhx-probe')()

	// Verify relative/absolute class-path ownership normalization under nullSafety("reflaxe.ocaml").
	run('haxe', ['test/reflaxe_host/class_paths.hxml'], directory)

	// Verify runtime WireHost peer & client protocol invariants (recursive TVar.extra, unbound TMono cache,
	// TAnonymousInline reconstruction, '-'/'_' define normalization, and catchable positioned Expr.Error frames).
	run('haxe', [
		'-cp', 'packages/hxhx-core/src',
		'-cp', 'test/reflaxe_host',
		'-cp', 'test/reflaxe_host/wire_fixture',
		'-cp', 'packages/reflaxe.ocaml/src',
		'-cp', source,
		'-D', 'reflaxe=' + version,
		'-main', 'Main',
		'--macro', 'wire.ProtocolTest.runPeer()',
		'--no-output'
	], directory)
	run('haxe', [
		'-cp', 'packages/hxhx-core/macro_plugin_std',
		'-cp', 'packages/hxhx/src',
		'-cp', 'packages/hxhx-core/src',
		'-cp', 'packages/reflaxe.ocaml/src',
		'-cp', source,
		'-cp', 'test/reflaxe_host',
		'-D', 'reflaxe=' + version,
		'-D', 'reflaxe_host',
		'-D', 'reflaxe_runtime',
		'-D', 'reflaxe_wire_host',
		'-main', 'wire.ProtocolTest',
		'--interp'
	], directory)

	// Verify the three planner modules type cleanly against reflaxe.ocaml's OCaml stdlib (StringMap, etc.).
	run('haxe', [
		'-cp', source,
		'-cp', 'packages/reflaxe.ocaml/std/ocaml/_std',
		'-cp', 'packages/reflaxe.ocaml/std',
		'-cp', 'packages/reflaxe.ocaml/src',
		'-cp', 'packages/hxhx-core/src',
		'--macro', 'addClassPath("packages/hxhx-core/macro_plugin_std")',
		'-D', 'reflaxe=' + version,
		'-D', 'ocaml',
		'-D', 'reflaxe_host',
		'-D', 'reflaxe_runtime',
		'--no-output',
		'reflaxe.ocaml.lowered.OcamlEnumIdentityPlan',
		'reflaxe.ocaml.lowered.OcamlStaticStoragePlan',
		'reflaxe.ocaml.reports.OcamlCallableViewInventory'
	], directory)
	console.log('HOST_PLANNER_OCAML_TYPING:PASS')

	// Build and execute HostMapReaders natively via dune to typecheck and run all 9 NativeHxMapDyn readers + MacroContextMakeExpr.
	const mapDir = path.join(directory, 'host_map_readers')
	run('haxe', ['test/reflaxe_host/map_readers.hxml', '-D', 'ocaml_no_build', '-D', 'ocaml_output=' + mapDir], mapDir)
	run('dune', ['build', '-j', '2', './host_map_readers.exe'], mapDir, {cwd: mapDir})
	const mapExe = path.join(mapDir, '_build', 'default', 'host_map_readers.exe')
	assert(fs.existsSync(mapExe), 'missing native binary ' + mapExe)
	const mapRun = spawnSync(mapExe, [], {encoding: 'utf8', env: {PATH: ''}})
	if (mapRun.error) throw mapRun.error
	assert.equal(mapRun.status, 0, 'host_map_readers.exe failed: ' + mapRun.stderr)
	assert(mapRun.stdout.includes('HOST_MAP_READERS:PASS'), 'unexpected HostMapReaders output: ' + mapRun.stdout)
	process.stdout.write(mapRun.stdout)

	// Each standalone entry must diagnose a missing runtime before dependency lookup.
	for (const target of [['--interp'], ['-js', file]]) {
		for (const name of [
			'CompilerInit', 'OcamlTargetDefinition', 'OcamlTargetFactory', 'OcamlCompiler',
			'CompilationContext', 'artifacts.OcamlArtifactConfigurationRevision',
			'lowered.OcamlCatchRuntimeUseModel', 'lowered.OcamlClassIdentityMarkerPlan',
			'lowered.OcamlGenericCallConversion', 'lowered.OcamlGenericInstanceCallContract'
		]) {
			const result = spawnSync('haxe', [
				'-cp', 'packages/reflaxe.ocaml/src', '-D', 'reflaxe_host',
				...target, '--no-output', 'reflaxe.ocaml.' + name
			], {encoding: 'utf8'})
			if (result.error) throw result.error
			if (result.status !== 1 || !result.stderr.includes('reflaxe_host requires -D reflaxe_runtime'))
				throw new Error(`Expected host-only compile error for ${name} on ${target[0]}, got ${result.status}: ${result.stderr}`)
		}
		console.log('HOST_NEGATIVE_OK ' + target[0])
	}
} finally {
	fs.rmSync(directory, {recursive: true, force: true})
}

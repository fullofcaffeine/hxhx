'use strict'

// Internal Proof #1a. Run from the repository root with the scoped Haxe shim.
// Each arm gets a fresh output tree. No Dune build starts until byte parity passes.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const {spawn, spawnSync} = require('node:child_process')
const {VALUES, BOUNDARIES, program} = require('../../scripts/reflaxe-ocaml/representation-matrix')
const haxe = process.env.HAXE_BIN || 'haxe'
const host = 'test/reflaxe_host'
const target = path.resolve('packages/reflaxe.ocaml')
const targetVersion = require(target + '/haxelib.json').version
const targetArgs = [
	'-cp', target + '/src', '-cp', target + '/std', '-cp', target + '/std/ocaml/_std',
	'-lib', 'reflaxe', '-D', 'reflaxe.ocaml=' + targetVersion, '-D', 'ocaml', '-D', 'retain-untyped-meta'
]

function run(command, args, cwd = '.') {
	const result = spawnSync(command, args, {cwd, encoding: 'utf8', timeout: 600000})
	if (result.error) throw result.error
	if (result.status !== 0) throw new Error(command + ' failed ' + (result.signal || result.status) + '\n' + result.stdout + result.stderr)
	return result.stdout
}

function build(dir) {
	const {source, version} = require('./framework')
	// Self-compilation can outlast the per-row timeout. Keep the build
	// attached to its scheduler and stream diagnostics throughout.
	function step(command, args, cwd = '.') {
		const result = spawnSync(command, args, {cwd, stdio: 'inherit'})
		if (result.error) throw result.error
		assert.equal(result.status, 0, command + ' failed ' + (result.signal || result.status))
	}
	const progress = process.env.REFLAXE_OCAML_PROGRESS_FILE ? ['-D', 'reflaxe_ocaml_progress'] : []
	step(haxe, ['-cp', source, '-D', 'reflaxe=' + version, '-D', 'reflaxe.ocaml=' + targetVersion,
		host + '/wire.hxml', ...progress, '-D', 'ocaml_output=' + dir])
	step('dune', ['build', '-j', '2', './compiler.exe'], dir)
	return path.resolve(dir, '_build/default/compiler.exe')
}

// The stock compiler owns the live refs. The native child can only ask it
// typed questions over the pipes. Keep diagnostics off the protocol streams.
async function lower(exe, args) {
	const started = performance.now()
	// The application must take precedence over hxhx-core's own Main.
	// Mirror the scoped library's absolute paths without registering an eval target.
	const frontend = spawn(haxe, [
		'-cp', 'packages/hxhx-core/src', '-cp', host, ...args, ...targetArgs,
		'--macro', 'wire.Capture.register()'
	])
	const native = spawn(exe, [], {env: {PATH: ''}})
	let errors = ''
	const completion = child => new Promise((resolve, reject) => {
		child.stderr.on('data', data => { errors += data })
		child.on('error', reject)
		child.stdin.on('error', error => { if (error.code !== 'EPIPE') reject(error) })
		child.on('close', (code, signal) => resolve(signal || code))
	})
	const children = [frontend, native]
	const finished = children.map(completion)
	frontend.stdout.pipe(native.stdin)
	native.stdout.pipe(frontend.stdin)
	const timer = setTimeout(() => children.forEach(child => child.kill()), 120000)
	try {
		const codes = await Promise.all(finished)
		if (codes.some(Boolean)) throw new Error('WireHost failed (' + codes + ')\n' + errors)
		const [, total, ipc] = errors.match(/WIRE_LOWER seconds=([\d.e+-]+) ipc=([\d.e+-]+)/) || []
		assert(Number(total) > 0 && Number(ipc) >= 0 && Number(ipc) <= Number(total), errors)
		return {nativeMs: Number(total) * 1000, ipcMs: Number(ipc) * 1000, nativePipelineMs: performance.now() - started}
	} finally {
		clearTimeout(timer)
		for (const child of children) if (child.exitCode === null && child.signalCode === null) child.kill()
	}
}

function compare(stock, native) {
	const files = dir => fs.readdirSync(dir, {recursive: true})
		.filter(file => file.endsWith('.ml') || ['dune', 'dune-project'].includes(path.basename(file))).sort()
	const expected = files(stock)
	assert.deepEqual(files(native), expected)
	assert(expected.includes('out.ml') && expected.includes('dune') && expected.includes('dune-project'))
	assert(expected.some(file => file.startsWith('runtime/') && file.endsWith('.ml')))
	for (const file of expected) {
		const bytes = fs.readFileSync(path.join(stock, file))
		const actual = fs.readFileSync(path.join(native, file))
		assert(bytes.length > 0, 'empty stock ' + file)
		if (!bytes.equals(actual)) {
			const diff = spawnSync('diff', ['-u', path.join(stock, file), path.join(native, file)], {encoding: 'utf8'})
			throw new Error(file + ' differs\n' + diff.stdout.slice(0, 2400))
		}
	}
	const ml = expected.filter(file => file.endsWith('.ml')).length
	return {ml, dune: expected.length - ml}
}

async function verify(exe, dir, base, want) {
	const stock = path.join(dir, 'stock/out')
	const native = path.join(dir, 'native/out')
	const args = [...base, '-D', 'reflaxe_measure', '--no-output', '-D', 'no-traces', '-D', 'ocaml_no_build']
	const start = performance.now()
	const log = run(haxe, [
		...args, ...targetArgs,
		'--macro', 'nullSafety("reflaxe.ocaml")', '--macro', 'reflaxe.ocaml.CompilerInit.Start()',
		'-D', 'ocaml_output=' + stock
	])
	const evalPipelineMs = performance.now() - start
	const evalMs = Number(log.match(/Reflaxe target compiled in ([\d.]+) milliseconds/)?.[1])
	assert(evalMs > 0, 'missing stock lowering time ' + log)
	const times = await lower(exe, [...args, '-D', 'ocaml_output=' + native])
	const counts = compare(stock, native)
	const beforeBuild = performance.now()
	run('dune', ['build', '-j', '2', './out.exe'], native)
	const buildMs = performance.now() - beforeBuild
	assert.equal(run(path.resolve(native, '_build/default/out.exe'), [], dir), want)
	return {...counts, evalMs, ...times, evalPipelineMs, buildMs}
}

async function row(exe, dir, value) {
	const src = path.join(dir, 'src')
	fs.mkdirSync(src)
	fs.writeFileSync(path.join(src, 'Main.hx'), program(value, BOUNDARIES))
	const base = ['-cp', src, '-main', 'Main']
	const want = run(haxe, [...base, '--interp'])
	const ids = BOUNDARIES.filter(b => !b.skip?.(value)).map(b => b.id)
	assert.deepEqual(want.trimEnd().split('\n').map(line => line.split('=')[0]), ids)
	return {cells: ids.length, ...await verify(exe, dir, base, want)}
}

async function smoke(exe, dir) {
	// A valid header and empty class paths, defines and resources, then an invalid Type.
	const invalid = spawnSync(exe, [], {
		input: 'hxhx-macro-context.v1%0AR[0;[0;[0;[1;S7:Unknown_\n',
		env: {PATH: ''}, encoding: 'utf8', timeout: 10000
	})
	if (invalid.error) throw invalid.error
	assert.equal(invalid.stdout, 'reflaxe-wire.v1/program\n')
	assert(invalid.status > 0 && !invalid.signal, 'malformed request must be rejected without a crash')
	assert.match(invalid.stderr, /unknown type tag `Unknown`/)
	const resource = path.join(dir, 'bytes.bin')
	fs.writeFileSync(resource, Buffer.from([0, 10, 13, 37, 255]))
	const base = ['-cp', host + '/wire_fixture', '-main', 'Main', '-resource', resource + '@payload']
	const want = run(haxe, [...base, '--interp'])
	assert.equal(want, '[café\n%0D\r%25]:ok|5\n')
	console.log('WIRE_SMOKE_OK', await verify(exe, dir, base, want))
}

async function main() {
	const [mode, location, only, output, ...args] = process.argv.slice(2)
	assert(['--build', '--native-compiler'].includes(mode) && location, 'use --build DIR or --native-compiler PATH [ROW|--smoke|--emit DIR HAXE_ARGS...]')
	assert.equal(run(haxe, ['--version']).trim(), '4.3.7')
	if (mode === '--build') {
		console.log(build(location))
		return
	}
	const exe = fs.realpathSync(location)
	if (only === '--emit') {
		assert(output && args.length, 'expected output directory and Haxe inputs')
		console.log('WIRE_EMIT_OK', await lower(exe, [...args, '--no-output', '-D', 'ocaml_no_build', '-D', 'ocaml_output=' + output]))
		return
	}
	fs.mkdirSync('.tmp', {recursive: true})
	if (only === '--smoke') {
		const dir = fs.mkdtempSync('.tmp/wire-smoke-')
		try {
			await smoke(exe, dir)
		} finally {
			fs.rmSync(dir, {recursive: true, force: true})
		}
		return
	}
	const rows = VALUES.filter(v => !only || v.id === only)
	assert(rows.length > 0, 'unknown matrix row')
	const totals = {}
	for (const value of rows) {
		const dir = fs.mkdtempSync('.tmp/wire-' + value.id + '-')
		try {
			const result = await row(exe, dir, value)
			console.log(value.id, JSON.stringify(result))
			for (const [key, count] of Object.entries(result)) totals[key] = (totals[key] || 0) + count
		} finally {
			fs.rmSync(dir, {recursive: true, force: true})
		}
	}
	if (!only) {
		assert.equal(rows.length, 16)
		assert.equal(totals.cells, 239)
	}
	console.log('WIRE_MATRIX_OK', JSON.stringify({rows: rows.length, ...totals}))
}

main().catch(error => {
	console.error(error)
	process.exitCode = 1
})

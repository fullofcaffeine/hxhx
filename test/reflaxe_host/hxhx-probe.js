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

const backend = '--hxhx-ocaml-backend=reflaxe'
// The package shim also parses -cp after --run, where it belongs to the application.
// Prefer the SDK's own interpreter while keeping the shim for -lib builds.
const sdk = process.env.HAXE_STD_PATH
const haxeExe = process.platform === 'win32' ? 'haxe.exe' : 'haxe'
const raw = [
	sdk && path.resolve(sdk, '..', haxeExe),
	path.join(process.env.HAXE_ROOT || path.join(os.homedir(), 'haxe'), 'versions', '4.3.7', haxeExe)
].find(file => file && fs.existsSync(file))
const interp = process.env.HAXE_INTERP || raw || 'haxe'
const interpEnv = {...process.env}
if (!sdk && path.isAbsolute(interp)) interpEnv.HAXE_STD_PATH = path.join(path.dirname(interp), 'std')
const minimal = ['-D', 'hxhx_stage0_no_stage3', '-D', 'hxhx_stage0_no_internal_tools', '-D', 'hxhx_stage0_no_external_macro_host']

function checkDisabled() {
	const args = ['-cp', 'packages/hxhx/src', '-cp', 'packages/hxhx-core/src', '-cp', 'packages/reflaxe.ocaml/src',
		...minimal, '--run', 'hxhx.Main']
	const rejected = spawnSync(interp, [...args, backend, '-main', 'report.Full'], {env: interpEnv, encoding: 'utf8'})
	if (rejected.error) throw rejected.error
	assert.equal(rejected.status, 1, rejected.stdout + rejected.stderr)
	assert.match(rejected.stderr + rejected.stdout, /requires a compiler built with -D reflaxe_host/)
	assert.deepEqual(run(interp, [...args, '--hxhx-ocaml-backend=stage3'], {env: interpEnv}), run(interp, args, {env: interpEnv}))
	console.log('HXHX_OCAML_BACKEND_DISABLED_OK explicit stage3 = default, unavailable host rejected')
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
		checkDisabled()
		const native = buildNative && buildNative({run, framework, root, minimal})
		if (process.argv.includes('--module-values')) return checkModuleValues(root, framework, native)
		if (process.argv.includes('--records')) return checkRecords(root, framework, native)
		// The full parser pulls in the typer and macro reification. Keep its
		// slow differential explicit until both compilers can build it in CI.
		if (process.argv.includes('--parser')) {
			return checkComponent(root, framework, native, {
				name: 'parser', main: 'ParserProbe', modules: ['ParserStage', 'HxParser', 'HxLexer'],
				stdout: 'orchard.Pear.count\nargs=1 statements=2\n'
			})
		}
		checkNestedCallPositions(root, framework, native)
		for (const mode of ['filtered', 'full', 'std']) {
			const start = Date.now()
			compare({root, host, framework, native, forbidden, mode})
			console.log('HXHX_REFLAXE_ELAPSED_MS', mode, Date.now() - start)
		}
		checkStandaloneCli(root, framework, native)
		checkComponent(root, framework, native, {
			name: 'component', main: 'SourceProbe', modules: ['HxSourceOffsetCursor', 'HxSourceRange'],
			stdout: 'Demo.hx:8-13 end=21\nsource offset cursor requires increasing boundaries within its source\n'
		})
		checkComponent(root, framework, native, {
			name: 'tokens', main: 'TokenProbe', modules: ['HxToken', 'HxPos', 'HxTokenKind'],
			stdout: 'line 1, col 7\n0\n'
		})
		checkComponent(root, framework, native, {
			name: 'lexer', main: 'LexerProbe', modules: ['HxLexer', 'HxToken', 'HxTokenKind'],
			// Stock optimizes branches, unrolls short loops and inlines more helpers.
			runtimeOnly: ['HxIntegerLiteral.ml', 'HxLexer.ml', 'HxStringEscape.ml'],
			stdout: 'line 1, col 1 TIdent(pear)\nline 1, col 5 TDot\nline 1, col 7 TInt(42)\nline 1, col 10 TOther(64)\n'
				+ 'line 1, col 12 TFloat(0.5)\nline 1, col 15 TRegex(ab,i)\nline 1, col 22 TOther(126)\nline 1, col 24 string=ABC double\nline 1, col 42 TEof\n'
		})
	} finally {
		fs.rmSync(root, {recursive: true, force: true})
	}
}

function checkRecords(root, framework, native) {
	const combined = ['-cp', 'test/fixtures/record_branch_storage', '-main', 'Main']
	const runtime = run(interp, [...combined, '--interp'], {env: interpEnv})
	assert.equal(runtime.toString(), '7\n8\n6\n9\n7\n7\n2\nnull\n3\n2\n3\n3\n2\n')
	const app = path.join(root, 'combined/app')
	emitCli(framework, native, [...combined, '--ocaml-output', app])
	assert.deepEqual(execute(app), runtime)

	// Isolate both field orders from stock switch and inline optimizations.
	fs.writeFileSync(path.join(root, 'Main.hx'), `class Main {
		static function choose(flag:Bool):Void {
			final first = flag ? {x:1,y:null} : {x:2,y:3};
			final other = if (flag) {x:3,y:"yes"} else {x:4,y:null};
			Sys.println(first.x); Sys.println(first.y); Sys.println(other.x); Sys.println(other.y);
		}
		static function main():Void { choose(true); choose(false); }
	}`)
	const flags = ['-cp', root, '-main', 'Main']
	const expected = run(interp, [...flags, '--interp'], {env: interpEnv})
	const out = path.join(root, 'app')
	emitCli(framework, native, [...flags, '--ocaml-output', out])
	const stock = path.join(root, 'stock/app')
	run('haxe', [...flags, '-lib', 'reflaxe.ocaml', '-D', 'ocaml_no_build', '-D', 'ocaml_output=' + stock])
	const files = sources(stock)
	assert.deepEqual(execute(stock), expected)
	verify(stock, files, out, expected, 'records')

	fs.writeFileSync(path.join(root, 'Main.hx'), `class Main {
		static extern inline function read(row:{final size:Int;}):Int return row.size;
		static function main() { var r:{var size:Int;}={size:7}; read(r); }
	}`)
	assert.throws(() => run(interp, [...flags, '--interp'], {env: interpEnv}), /Cannot unify final and non-final fields/)
	assert.throws(() => emitCli(framework, native, [...flags, '--ocaml-output', out]), /No compatible method signature for read/)
	console.log('HXHX_RECORD_STORAGE_OK', files.length, 'ML and Dune files byte-identical', JSON.stringify(expected.toString()))
}

// The second constructor starts below its enclosing call. A statement line
// alone cannot recover its PosInfos, and the two callbacks must still replay once.
function checkNestedCallPositions(root, framework, native) {
	const dir = path.join(root, 'positions')
	fs.mkdirSync(dir)
	const file = path.join(dir, 'Main.hx')
	fs.writeFileSync(file, `class Main {
	static function wrap(s:String):String return s;

	static function main():Void {
		Sys.println(new haxe.exceptions.NotImplementedException().toString());
		Sys.println(wrap(
			new haxe.exceptions.NotImplementedException().toString()
		));
		final xs = [1, 2];
		final key = xs.filter(n -> n > 0).map(n -> n + 1);
		Sys.println(key.join(","));
	}
}`)
	// Match the standalone host's class path spelling in stock PosInfos.
	const flags = ['-cp', dir, '-main', 'Main', '-D', 'absolute-path']
	const expected = run(interp, [...flags, '--interp'], {env: interpEnv}).toString()
	const message = 'Not implemented in Main.main at ' + file
	assert.equal(expected, message + ':5\n' + message + ':7\n2,3\n')
	const out = path.join(dir, 'app')
	emitCli(framework, native, [...flags, '--ocaml-output', out])
	assert.equal(execute(out).toString(), expected)
	console.log('HXHX_NESTED_CALL_POSITIONS_OK lines 5 and 7, chained callbacks')
}

// Use a real expression macro and a target branch in the same module. A
// leaked macro define or a runtime syntax tree changes the observed output.
function checkModuleValues(root, framework, native) {
	const dir = path.join(root, 'values')
	fs.mkdirSync(dir)
	const write = (name, body) => fs.writeFileSync(path.join(dir, name + '.hx'), body)
	write('Token', `enum Token { Empty; Slot(n:Int); }
		function create():Token return Slot(7);
		var count:Int = 4;`)
	write('Rules', `function ok(n:Int):Bool return n > 0;
		private class Local { public static function positive(n:Int):Bool return ok(n); }
		function again(n:Int):Bool return Local.positive(n);`)
	const provider = `#if macro
		import haxe.macro.Expr;
		#end
		class Factory {
			public static macro function make():Expr {
				final items = new Array<Expr>();
				function add():Void { items.push(macro 3); }
				add();
				return items[0];
			}
			public static function mode():String return #if macro "macro" #else "target" #end;
		}`
	write('Factory', provider)
	write('Values', `class Values {
		static function take(x:Token) Sys.println(x);
		static function main() {
			take(Token.create());
			take(Token.Slot(Token.count));
			final all = Type.allEnums(Token);
			Sys.println(all);
			Sys.println(Type.enumConstructor(all[0]));
			switch 2 {
				case n if (Rules.ok(n) && Rules.again(n)): Sys.println(n);
				case _:
			}
			Sys.println(Factory.make());
			Sys.println(Factory.mode());
		}
	}`)
	const flags = ['-cp', dir, '-main', 'Values']
	const expected = run(interp, [...flags, '--interp'], {env: interpEnv})
	assert.equal(expected.toString(), 'Slot(7)\nSlot(4)\n[Empty]\nEmpty\n2\n3\ntarget\n')
	const out = path.join(dir, 'app')
	emitCli(framework, native, [...flags, '--ocaml-output', out])
	assert.deepEqual(execute(out), expected)
	write('Factory', provider.replace('push(macro 3)', 'push(3)'))
	assert.throws(() => run(interp, [...flags, '--interp'], {env: interpEnv}), /Int should be haxe.macro.Expr/)
	assert.throws(() => emitCli(framework, native, [...flags, '--ocaml-output', out]), /No compatible method signature for push/)
	console.log('HXHX_MODULE_VALUES_OK', JSON.stringify(expected.toString()))
}

// Use a real executable to observe both the argument boundary and the effects of full DCE.
function checkStandaloneCli(root, framework, native) {
	const command = native ? native.exe : interp
	const prefix = native ? [] : [...framework, ...minimal, 'packages/hxhx/reflaxe-host.hxml', '--run', 'hxhx.Main']
	const env = {...interpEnv, HXHX_FORBID_STAGE0: '1', HXHX_REPO_ROOT: ''}
	function reject(args, reason) {
		const result = spawnSync(command, [...prefix, ...args], {env, encoding: 'utf8'})
		if (result.error) throw result.error
		const text = result.stdout + result.stderr
		assert.equal(result.status, 1, text)
		assert(text.includes(reason), text)
	}
	reject(['--hxhx-strict-cli', '--hxhx-ocaml-backend=stage3'], 'strict CLI mode rejects non-upstream flag: --hxhx-ocaml-backend=stage3')
	for (const option of ['--unknown', '--hxhx-unknown'])
		reject([backend, option, '--', '-main', 'Main'], 'unsupported shim option ' + option)
	for (const flag of ['--run', '-x'])
		reject([backend, flag], 'missing value after ' + flag)

	const dir = path.join(root, 'effects')
	fs.mkdirSync(dir)
	// Bind the method before the callback. Stock 4.3.7's direct inline call can
	// reread the reassigned local, so use the bound call as the receiver oracle.
	fs.writeFileSync(path.join(dir, 'InlineReference.hx'), `
class InlineReference {
	static function main() {
		var worker = new InlineCases.Worker(1);
		final bound = worker.runAfter;
		Sys.println(bound(function() { worker = new InlineCases.Worker(999); }));
		Sys.println(InlineCases.omitted());
		Sys.println(InlineCases.assigned(0));
		Sys.println(InlineCases.conditional(true, 4));
		Sys.println(Patterns.examples());
	}
}`)
	const flags = ['-cp', 'test/fixtures/macro_generation', '-cp', dir, '-dce', 'full']
	const reference = run(interp, [...flags, '-main', 'InlineReference', '--interp'], {env: interpEnv}).toString()
	assert.equal(reference, '1\nnull\nnull\n5\nmiss/pear/miss/a/-1/4/first/c/4/-1/3/10/20/Local/Standard/read,guard=1/7/0\n')
	fs.writeFileSync(path.join(dir, 'Main.hx'), `
class Main {
	static function main() {
		final err = new haxe.Exception("observed", null, null);
		Sys.println(StringTools.startsWith(err.details(), "Exception: observed"));
		Sys.println(Effects.render("first", "second"));
		Sys.println(Effects.choose(3));
		Sys.println(Effects.receiver(4, 8));
		Sys.println(Effects.defaults());
		Sys.println(Effects.loop(true, 4));
		Sys.println(InlineCases.ordered(2));
		Sys.println(InlineCases.repeated(2));
		Sys.println(InlineCases.rebound());
		Sys.println(InlineCases.omitted());
		Sys.println(InlineCases.assigned(0));
		Sys.println(InlineCases.conditional(true, 4));
		Sys.println(Patterns.examples());
		Sys.println(Patterns.guarded(1, false));
		Sys.println(Patterns.guarded(2, true));
		Sys.println(Patterns.guarded(3, false));
		Sys.println(Patterns.parcels());
		Sys.println(Patterns.count([1, 0, 2, 1]));
		Sys.println(Sys.args().join("|"));
	}
}`)
	for (const flag of ['--run', '-x']) {
		const shim = flag === '--run' ? [backend] : [backend, '--ocaml', '--']
		const runtime = flag === '--run' ? ['--', '-D', 'bogus', '--hxhx-strict-cli', 'not-a-file.hxml']
			: ['-cp', 'missing', '--foo', '-D', 'ocaml_no_build', '--hxhx-ocaml-backend=stage3', '--']
		const out = path.join(dir, flag === '--run' ? 'long' : 'short', 'app')
		const output = run(command, [...prefix, ...shim, ...flags, '--ocaml-output', out, flag, 'Main', ...runtime], {env})
		assert.equal(output.toString(), 'true\nx=second/label\n3\n4\n7\n6\n2\n17\n' + reference
			+ '11\n2\n13\nlong:pear/a/plum/missing/missing/other\n2\n' + runtime.join('|') + '\n')
		const methods = fs.readFileSync(path.join(out, 'InlineCases.ml'), 'utf8').split(/^let /m)
		for (const name of ['omitted', 'assigned']) {
			const body = methods.find(method => method.startsWith(name + ' ='))
			assert.match(body, /HxString\.hx_null_string/)
			assert.doesNotMatch(body, /HxRuntime\.hx_null/)
		}
	}
	console.log('HXHX_STANDALONE_CLI_EFFECTS_OK --run, -x, full DCE, inline order, defaults and control flow')
}

function isolatedEnv() {
	const env = {HXHX_FORBID_STAGE0: '1', HOME: os.homedir(), PATH: ''}
	if (interpEnv.HAXE_STD_PATH) env.HAXE_STD_PATH = interpEnv.HAXE_STD_PATH
	return env
}

function emitCli(framework, native, args) {
	if (native)
		run(native.exe, [backend, ...args, '-D', 'ocaml_no_build'], {env: isolatedEnv()})
	else
		run(interp, [...framework, ...minimal, 'packages/hxhx/reflaxe-host.hxml', '--run', 'hxhx.Main', backend, ...args, '-D', 'ocaml_no_build'],
			{env: {...interpEnv, HXHX_FORBID_STAGE0: '1'}})
}

function verify(stock, files, dir, expected, mode, runtimeOnly = []) {
	assert.deepEqual(sources(dir), files)
	const differences = []
	for (const file of files) {
		const bytes = fs.readFileSync(path.join(stock, file))
		const generated = fs.readFileSync(path.join(dir, file))
		assert(bytes.length && generated.length, mode + ' empty file ' + file)
		if (!bytes.equals(generated)) {
			assert(runtimeOnly.includes(file), mode + ' byte mismatch in ' + file)
			differences.push(file)
		}
	}
	assert.deepEqual(execute(dir), expected)
	return differences
}

// Run each compiler component with ordinary inlining and default DCE.
function checkComponent(root, framework, native, {name, main, modules, stdout, runtimeOnly}) {
	const start = Date.now()
	const stock = path.join(root, name, 'stock/app')
	const actual = path.join(root, name, 'cli/app')
	const app = ['-cp', 'packages/hxhx-core/src', '-cp', 'test/reflaxe_host/component', '-main', main]
	const expected = run(interp, [...app, '--interp'], {env: interpEnv})
	assert.equal(expected.toString(), stdout)
	emitCli(framework, native, [...app, '--ocaml-output', actual])
	run('haxe', [...app, '-lib', 'reflaxe.ocaml', '-D', 'ocaml_no_build', '-D', 'ocaml_output=' + stock])
	const files = sources(stock)
	for (const file of [...modules, main].map(module => module + '.ml').concat(['dune', 'dune-project']))
		assert(files.includes(file), 'missing ' + file)
	assert.deepEqual(execute(stock), expected)
	const differences = verify(stock, files, actual, expected, name, runtimeOnly)
	const count = files.filter(f => f.endsWith('.ml')).length
	if (differences.length) console.log('HXHX_REFLAXE_RUNTIME_ONLY', name, differences.join(', '))
	console.log('HXHX_REFLAXE_' + name.toUpperCase() + '_OK', native ? 'compiler.exe PATH=""' : 'interpreter',
		differences.length ? (count - differences.length) + '/' + count : count, '.ml files + Dune byte-identical, stdout =', JSON.stringify(stdout), Date.now() - start, 'ms')
}

function compare({root, host, framework, native, forbidden, mode}) {
	const filtered = mode === 'filtered'
	const main = filtered ? 'report.Main' : 'report.Full'
	const stock = path.join(root, mode, 'stock/app')
	const actual = path.join(root, mode, 'hxhx/app')
	const fixture = 'test/reflaxe_host/hxhx_fixture'
	const flags = filtered ? ['-D', 'reflaxe.only_generate=["report"]']
		: mode === 'full' ? ['-dce', 'full'] : []
	assert.equal(run('haxe', ['--version']).toString().trim(), '4.3.7')
	if (interp !== 'haxe') assert.equal(run(interp, ['--version'], {env: interpEnv}).toString().trim(), '4.3.7')
	const app = ['-cp', fixture, '-main', main]
	const expected = run(interp, [...app, '--interp'], {env: interpEnv})
	assert.deepEqual(expected, Buffer.from(filtered ? 'total=17\nempty\n' : 'total=17\nempty\ndata\n'))
	const baseline = run('haxe', ['-v', ...app, '-lib', 'reflaxe.ocaml',
		'-D', 'ocaml_no_build', '-D', 'ocaml_output=' + stock, ...flags]).toString()
	const files = sources(stock)
	assert.deepEqual(execute(stock), expected)

	if (!filtered) {
		// Default DCE keeps ordinary classpath code, including target overrides,
		// but still prunes unreferenced members of the Haxe SDK.
		const stockText = file => fs.readFileSync(path.join(stock, file), 'utf8')
		assert.equal(/^let main =/m.test(stockText('report_Main.ml')), mode === 'std')
		assert.equal(/^let details__impl =/m.test(stockText('haxe_Exception.ml')), mode === 'std')
		assert.doesNotMatch(stockText('haxe_iterators_ArrayIterator.ml'), /mutable array :/)
	}
	const request = {HOST_DCE: mode, HOST_EMIT_OUTPUT: actual, HOST_SOURCE: fixture, HOST_MAIN: main, HOST_FILTERED: filtered ? '1' : '0'}
	const graph = native ? native.graph : run(interp, [...framework, ...host, '-main', 'HxhxProbe', '--interp'],
		{env: {...interpEnv, ...request}}).toString()
	for (const module of ['HxhxStandaloneHost', 'StandaloneReflaxeOcamlHost', 'OcamlTargetDefinition', 'ReflectCompiler', 'HostLower'])
		assert(graph.includes('/' + module + '.hx'), 'absent from host graph: ' + module)
	assert(!forbidden.test(graph), 'unexpected Stage3 emitter or target core')
	// The standalone compiler itself still imports target/ modules. Compare the two live
	// graphs so a new dependency via hxhx cannot be mistaken for a shared compiler import.
	const shared = log => new Set([...log.matchAll(/^Parsed .*\/reflaxe\/ocaml\/target\/(\S+\.hx)/gm)].map(m => m[1]))
	const inherited = shared(baseline)
	assert.deepEqual(shared(graph), inherited, 'standalone compiler dependencies')
	console.log('HXHX_HOST_GRAPH_OK no Stage3 emitter or target/ in bridge, inherited target/ modules =', inherited.size)
	const env = isolatedEnv()
	const stdout = native ? run(native.exe, [], {env: {...env, ...request}}).toString() : graph
	assert(stdout.includes('HXHX_HOST_TEARDOWN_OK'), 'missing host teardown marker')
	for (const name of ['app.ml', 'report_Main.ml', 'report_Tally.ml', 'report_Inherited.ml', 'report_Adjustment.ml', 'dune', 'dune-project'])
		assert(files.includes(name), 'missing ' + name)
	for (const name of ['report_Full.ml', 'StringTools.ml', 'haxe_Exception.ml', 'haxe_ValueException.ml'])
		assert.equal(files.includes(name), !filtered, main + ' generation scope for ' + name)
	verify(stock, files, actual, expected, mode)
	if (!filtered) {
		const cli = path.join(root, mode, 'cli/app')
		const out = mode === 'std' ? ['--ocaml-output', cli] : ['-D', 'ocaml_output=' + cli]
		emitCli(framework, native, [...app, ...flags, ...out])
		verify(stock, files, cli, expected, mode)
		console.log('HXHX_REFLAXE_CLI_OK', mode, native ? 'compiler.exe PATH=""' : 'interpreter')
	}
	console.log(native ? 'HXHX_NATIVE_STANDALONE_REFLAXE_OK' : 'HXHX_STANDALONE_REFLAXE_OK', mode, files.filter(f => f.endsWith('.ml')).length,
		'.ml files + Dune byte-identical, stdout =', JSON.stringify(expected.toString()))
}

module.exports = probe
if (require.main === module) probe()

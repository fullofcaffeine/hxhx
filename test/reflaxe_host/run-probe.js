'use strict'

const fs = require('node:fs')
const path = require('node:path')
const {spawnSync} = require('node:child_process')

const {loadCommittedReflaxeIdentity, validateReflaxeFramework} = require('../../scripts/ci/run-reflaxe-ocaml-package-install')

// The stock macro test uses -lib reflaxe. A standalone compiler needs the same
// pinned sources without the stock macro registration and recursive package hooks.
const identity = loadCommittedReflaxeIdentity()
const os = require('node:os')
const cache = process.env.HAXE_LIBCACHE
	|| process.env.HAXESHIM_LIBCACHE
	|| (process.env.HAXE_ROOT ? path.join(process.env.HAXE_ROOT, 'haxe_libraries') : path.join(os.homedir(), 'haxe', 'haxe_libraries'))
const source = path.resolve(identity.classpathTemplate.replaceAll('${HAXE_LIBCACHE}', cache))
const root = path.dirname(source)
if (!fs.existsSync(path.join(root, 'Run.hx'))) {
	throw new Error(`pinned Reflaxe framework is not downloaded at ${root}; run npx lix download`)
}
validateReflaxeFramework(root, identity)
const {version} = JSON.parse(fs.readFileSync(path.join(root, 'haxelib.json'), 'utf8'))
console.log('HOST_REFLAXE_PIN_OK ' + identity.commit)

fs.mkdirSync('.tmp', {recursive: true})
const directory = fs.mkdtempSync(path.resolve('.tmp/reflaxe-host-'))
const file = path.join(directory, 'request.js')
try {
	const build = spawnSync('haxe', [
		'-cp', source, '-D', 'reflaxe=' + version, 'test/reflaxe_host/standalone.hxml', '-js', file
	], {stdio: 'inherit'})
	if (build.error) throw build.error
	if (build.status !== 0) throw new Error(`Standalone compilation failed with status ${build.status}`)
	console.log('HOST_REQUEST_OK --interp')
	require(file)
	console.log('HOST_REQUEST_OK -js')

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

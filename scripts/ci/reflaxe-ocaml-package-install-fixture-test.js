#!/usr/bin/env node
const assert = require('assert')
const fs = require('fs')
const os = require('os')
const path = require('path')

const {
	findNekoLibraryDirectories,
	loadCommittedReflaxeIdentity,
	parseCommittedReflaxeIdentity,
	performanceEnvironment,
	sha256Directory,
	validateInstalledDoctor,
	validateReflaxeFramework
} = require('./run-reflaxe-ocaml-package-install')

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'reflaxe-ocaml-package-install-fixture-'))
try {
	const versionRoot = path.join(root, 'versions/2.4.0-linux64')
	fs.mkdirSync(versionRoot, { recursive: true })
	fs.writeFileSync(path.join(versionRoot, 'libneko.so.2'), '')

	assert.deepStrictEqual(findNekoLibraryDirectories(root), [root, versionRoot])

	const digestRootA = path.join(root, 'digest-a')
	const digestRootB = path.join(root, 'digest-b')
	fs.mkdirSync(path.join(digestRootA, 'src'), { recursive: true })
	fs.mkdirSync(path.join(digestRootB, 'src'), { recursive: true })
	fs.writeFileSync(path.join(digestRootA, 'Run.hx'), 'class Run {}\n')
	fs.writeFileSync(path.join(digestRootA, 'src/Value.hx'), 'class Value {}\n')
	fs.writeFileSync(path.join(digestRootB, 'src/Value.hx'), 'class Value {}\n')
	fs.writeFileSync(path.join(digestRootB, 'Run.hx'), 'class Run {}\n')
	assert.strictEqual(sha256Directory(digestRootA), sha256Directory(digestRootB))
	fs.appendFileSync(path.join(digestRootB, 'Run.hx'), '// changed\n')
	assert.notStrictEqual(sha256Directory(digestRootA), sha256Directory(digestRootB))

	assert.deepStrictEqual(performanceEnvironment({
		HAXELIB_PATH: '/isolated/haxelib',
		HAXE_STD_PATH: '/compiler/std',
		PATH: '/compiler/bin',
		GITHUB_TOKEN: 'must-not-leak',
		UNRELATED_VALUE: 'must-not-leak'
	}), {
		HAXELIB_PATH: '/isolated/haxelib',
		HAXE_STD_PATH: '/compiler/std',
		PATH: '/compiler/bin'
	})
	assert.deepStrictEqual(validateInstalledDoctor({
		schemaVersion: 1,
		packageName: 'reflaxe.ocaml',
		packageVersion: '1.2.3',
		summary: {requestedCapability: 'native', ready: true, exitCode: 0},
		capabilities: {sourceGeneration: true, nativeBuild: true}
	}, '1.2.3'), {
		doctorPassed: true,
		doctorSchemaVersion: 1,
		sourceGenerationReady: true,
		nativeBuildReady: true
	})
	assert.throws(() => validateInstalledDoctor({
		schemaVersion: 1,
		packageName: 'reflaxe.ocaml',
		packageVersion: '1.2.3',
		summary: {requestedCapability: 'native', ready: false, exitCode: 1},
		capabilities: {sourceGeneration: true, nativeBuild: false}
	}, '1.2.3'), /did not confirm native capability/)

	// Committed Reflaxe identity parsing & fail-closed mismatch checks (haxe_ocaml-s7jry.6).
	const committed = loadCommittedReflaxeIdentity()
	assert.match(committed.commit, /^[0-9a-f]{40}$/)
	assert.match(committed.contentSha256, /^[0-9a-f]{64}$/)
	assert.ok(committed.classpathTemplate.includes(committed.commit))

	const commitA = '1'.repeat(40)
	const commitB = '2'.repeat(40)
	const digestA = 'a'.repeat(64)
	assert.deepStrictEqual(parseCommittedReflaxeIdentity([
		`# @reflaxe-content-sha256: ${digestA}`,
		`# @install: lix --silent download "gh://github.com/fullofcaffeine/reflaxe#${commitA}" into reflaxe/4.0.0-beta/github/${commitA}`,
		`-cp \${HAXE_LIBCACHE}/reflaxe/4.0.0-beta/github/${commitA}/src/`
	].join('\n')), {
		commit: commitA,
		contentSha256: digestA,
		classpathTemplate: `\${HAXE_LIBCACHE}/reflaxe/4.0.0-beta/github/${commitA}/src/`
	})
	assert.throws(() => parseCommittedReflaxeIdentity(`# @install: lix --silent download "gh://github.com/fullofcaffeine/reflaxe#${commitA}" into reflaxe/4.0.0-beta/github/${commitA}\n-cp \${HAXE_LIBCACHE}/reflaxe/4.0.0-beta/github/${commitA}/src/`),
		/must declare exactly one @reflaxe-content-sha256 header/)
	assert.throws(() => parseCommittedReflaxeIdentity(`# @reflaxe-content-sha256: not-a-sha\n# @install: lix --silent download "gh://github.com/fullofcaffeine/reflaxe#${commitA}" into reflaxe/4.0.0-beta/github/${commitA}\n-cp \${HAXE_LIBCACHE}/reflaxe/4.0.0-beta/github/${commitA}/src/`),
		/malformed @reflaxe-content-sha256/)
	assert.throws(() => parseCommittedReflaxeIdentity(`# @reflaxe-content-sha256: ${digestA}\n# @install: lix --silent download "gh://github.com/fullofcaffeine/reflaxe#${commitA}" into reflaxe/4.0.0-beta/github/${commitB}\n-cp \${HAXE_LIBCACHE}/reflaxe/4.0.0-beta/github/${commitA}/src/`),
		/@install commit mismatch/)
	assert.throws(() => parseCommittedReflaxeIdentity(`# @reflaxe-content-sha256: ${digestA}\n# @install: lix --silent download "gh://github.com/fullofcaffeine/reflaxe#${commitA}" into reflaxe/4.0.0-beta/github/${commitA}\n-cp \${HAXE_LIBCACHE}/reflaxe/4.0.0-beta/github/${commitB}/src/`),
		/commit mismatch: @install/)

	const fakeReflaxe = path.join(root, 'fake-reflaxe')
	const implPath = path.join(fakeReflaxe, 'src/reflaxe/preprocessors/implementations/RemovePureExpressionsImpl.hx')
	fs.mkdirSync(path.dirname(implPath), { recursive: true })
	fs.writeFileSync(path.join(fakeReflaxe, 'Run.hx'), 'class Run {}\n')
	fs.writeFileSync(implPath, 'class RemovePureExpressionsImpl {}\n')
	const fakeDigest = sha256Directory(fakeReflaxe)
	const verified = validateReflaxeFramework(fakeReflaxe, {
		commit: commitA,
		contentSha256: fakeDigest,
		classpathTemplate: `\${HAXE_LIBCACHE}/reflaxe/4.0.0-beta/github/${commitA}/src/`
	})
	assert.strictEqual(verified.commit, commitA)
	assert.strictEqual(verified.contentSha256, fakeDigest)
	assert.strictEqual(verified.hasRemovePureExpressions, true)
	assert.throws(() => validateReflaxeFramework(fakeReflaxe, {
		commit: commitA,
		contentSha256: 'b'.repeat(64),
		classpathTemplate: `\${HAXE_LIBCACHE}/reflaxe/4.0.0-beta/github/${commitA}/src/`
	}), /Reflaxe framework content mismatch/)
	console.log('REFLAXE_OCAML_PACKAGE_INSTALL_FIXTURE:PASS')
} finally {
	fs.rmSync(root, { recursive: true, force: true })
}

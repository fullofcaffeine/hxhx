'use strict'

const fs = require('node:fs')
const path = require('node:path')
const {loadCommittedReflaxeIdentity, validateReflaxeFramework} = require('../../scripts/ci/run-reflaxe-ocaml-package-install')

// The stock macro test uses -lib reflaxe. A standalone compiler needs the same
// pinned sources without the stock macro registration and recursive package hooks.
const identity = loadCommittedReflaxeIdentity()
const os = require('node:os')
const cache = process.env.HAXESHIM_LIBCACHE
	|| process.env.HAXE_LIBCACHE
	|| (process.env.HAXE_ROOT ? path.join(process.env.HAXE_ROOT, 'haxe_libraries') : path.join(os.homedir(), 'haxe', 'haxe_libraries'))
const source = path.resolve(identity.classpathTemplate.replaceAll('${HAXE_LIBCACHE}', cache))
const root = path.dirname(source)
if (!fs.existsSync(path.join(root, 'Run.hx'))) {
	throw new Error(`pinned Reflaxe framework is not downloaded at ${root}; run npx lix download`)
}
validateReflaxeFramework(root, identity)
const {version} = JSON.parse(fs.readFileSync(path.join(root, 'haxelib.json'), 'utf8'))
console.log('HOST_REFLAXE_PIN_OK ' + identity.commit)

module.exports = {source, version}

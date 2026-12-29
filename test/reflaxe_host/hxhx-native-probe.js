'use strict'

const path = require('node:path')
const {version} = require('../../packages/reflaxe.ocaml/haxelib.json')
const probe = require('./hxhx-probe')

// Build one executable from the frontend and standalone target. The shared
// probe runs it with an empty PATH and supplies the application at that point.
probe(({run, framework, root, minimal}) => {
	const dir = path.join(root, 'compiler')
	const progress = process.env.REFLAXE_OCAML_PROGRESS_FILE ? ['-D', 'reflaxe_ocaml_progress'] : []
	console.log('Compiling HxhxProbe and the standalone OCaml target')
	const graph = run('haxe', ['-v', ...framework, ...minimal, '-D', 'reflaxe.ocaml=' + version,
		'test/reflaxe_host/hxhx-native.hxml', ...progress, '-D', 'ocaml_output=' + dir]).toString()
	for (const name of ['hxhx/Main', 'hxhx/backend/StandaloneOcamlCli', 'hxhx/backend/StandaloneOcamlTarget'])
		if (!graph.includes('/' + name + '.hx')) throw new Error('missing native CLI module ' + name)
	console.log('Building compiler.exe with Dune')
	run('dune', ['build', '-j', '2', './compiler.exe'], {cwd: dir})
	return {graph, exe: path.join(dir, '_build/default/compiler.exe')}
})

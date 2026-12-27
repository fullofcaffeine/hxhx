#!/usr/bin/env node
const fs = require('fs')
const path = require('path')
const {executableText} = require('./no-dynamic-check')

// A compiled host serves multiple requests. Read user options through Context
// per request so the options used to build the host cannot freeze its behavior.
const allowed = new Set([
	'macro', 'reflaxe_runtime', 'reflaxe_host', // compiler API surfaces
	'eval', 'neko', // platform-specific primitives
	'haxe', 'version', // Haxe 5 custom-target API
	'reflaxe_lifecycle_test', 'reflaxe_ocaml_enum_result_test', // test hooks
])

// A bare condition ends before the inline Haxe expression that follows it.
// Within parentheses inspect every operand, including nested version checks.
function checkFile(file) {
	const code = executableText(fs.readFileSync(file, 'utf8'), '0')
	const tokens = /[a-zA-Z_]\w*(?:\.\w+)*|0x[\da-f]+|\d+(?:\.\d+)?|&&|\|\||[!=<>]=|\S/g
	function report(index, problem) {
		const line = code.slice(0, index).split('\n').length
		console.error(`[ci:guards] ERROR: ${file}:${line}: ${problem}`)
		process.exitCode = 1
	}
	for (const directive of code.matchAll(/#(?:if|elseif)\b/g)) {
		tokens.lastIndex = directive.index + directive[0].length
		let depth = 0
		let needOperand = true
		let match
		while ((match = tokens.exec(code))) {
			const token = match[0]
			const binary = /^(?:&&|\|\||==|!=|[<>]=?)$/.test(token)
			if (!depth && !needOperand && !binary) break
			if (token === '#' || (!depth && token === ')')) break
			if (token === '(') depth++
			if (token === ')') depth--
			if (/^[a-zA-Z_]/.test(token) && !allowed.has(token))
				report(match.index, token + ' is not a host compile-time symbol')
			needOperand = binary || token === '!' || token === 'version'
		}
		if (depth || needOperand) report(directive.index, 'unfinished conditional')
	}
}

function walk(dir) {
	for (const entry of fs.readdirSync(dir, {withFileTypes: true})) {
		const file = path.join(dir, entry.name)
		if (entry.isDirectory()) walk(file)
		else if (entry.name.endsWith('.hx')) checkFile(file)
	}
}

const args = process.argv.slice(2)
if (args.length && (args.length !== 2 || args[0] !== '--check-dir'))
	throw new Error('Usage: reflaxe-host-define-guard.js [--check-dir <dir>]')
walk(args[1] || path.resolve(__dirname, '../../packages/reflaxe.ocaml/src'))
if (!process.exitCode) console.log('[ci:guards] OK: reflaxe host compile-time defines')

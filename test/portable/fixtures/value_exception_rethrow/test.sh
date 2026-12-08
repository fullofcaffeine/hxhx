#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd ../../../.. && pwd)"
REPORT_FILE="out/ocaml_lowering_report.json"
REQUIREMENTS_FILE="out/ocaml_runtime_requirement_report.json"
INSPECTION_COPY="$(mktemp)"
trap 'rm -f "$INSPECTION_COPY"' EXIT

if [ ! -f "$REPORT_FILE" ] || [ ! -f "$REQUIREMENTS_FILE" ]; then
	echo "Missing value_exception_rethrow lowering or runtime-requirement report" >&2
	exit 1
fi

node - "$REPORT_FILE" "$REQUIREMENTS_FILE" <<'NODE'
const fs = require('fs')
const report = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'))
const requirements = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'))

if (report.controlModel !== 'typed-ocaml-function-loop-throw-and-catch-control-v29'
	|| report.controlCatchModel !== 'typed-ocaml-represented-value-catch-chain-v8') {
	throw new Error(`unexpected control model: ${report.controlModel} / ${report.controlCatchModel}`)
}

const mainCatches = report.controlCatches.filter(chain => chain.functionId.startsWith('Main|Main|'))
const allClauses = mainCatches.flatMap(chain => chain.clauses)

const subExnClauses = allClauses.filter(clause => clause.semanticTypeId.endsWith('SubExn'))
if (subExnClauses.length < 3 || subExnClauses.some(clause => clause.matchPolicy !== 'exact-exception-runtime-tag')) {
	throw new Error('SubExn catch clauses did not seal exact-exception-runtime-tag')
}

const customErrClauses = allClauses.filter(clause => clause.semanticTypeId.endsWith('CustomErr'))
if (customErrClauses.length < 3 || customErrClauses.some(clause => clause.matchPolicy !== 'exact-runtime-tag')) {
	throw new Error('CustomErr catch clauses did not seal exact-runtime-tag')
}

const catchById = new Map(report.controlCatches.map(chain => [chain.id, chain]))
const catchRequirements = requirements.requirements.filter(req =>
	req.semanticCapability === 'hxhx-runtime:typed-haxe-catch-chain-v1' && catchById.has(req.decisionId))
if (catchRequirements.length !== report.controlCatches.length) {
	throw new Error('missing runtime requirement for one or more catch chains')
}
for (const req of catchRequirements) {
	const chain = catchById.get(req.decisionId)
	const expectsUnwrap = chain.clauses.some(clause => clause.matchPolicy === 'exact-runtime-tag')
	const expectedRoots = expectsUnwrap ? 'HxRuntime,HxType' : 'HxRuntime'
	if (req.rootModules.join(',') !== expectedRoots) {
		throw new Error(`catch chain ${chain.id} expected rootModules ${expectedRoots}, got ${req.rootModules.join(',')}`)
	}
}
NODE

haxe -cp "$ROOT/packages/reflaxe.ocaml/src" \
	--macro 'nullSafety("reflaxe.ocaml")' \
	--run reflaxe.ocaml.tooling.ReflaxeOcamlRun \
	inspect --project "$PWD" --output out --require-lowering --json >"$INSPECTION_COPY"

node - "$INSPECTION_COPY" <<'NODE'
const fs = require('fs')
const report = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'))
if (report.summary.valid !== true) {
	throw new Error(`inspection failed: ${JSON.stringify(report.lowering.message || report.consistencyErrors)}`)
}
NODE

echo "REFLAXE_OCAML_VALUE_EXCEPTION_RETHROW_FIXTURE:PASS"

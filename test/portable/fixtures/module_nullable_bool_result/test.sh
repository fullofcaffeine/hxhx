#!/usr/bin/env bash
set -euo pipefail
diff -u expected.stdout <("${HAXE_BIN:-haxe}" -cp src -main Main --interp)
node - <<'JS'
const assert = require('node:assert/strict')
const report = require('./out/ocaml_lowering_report.json')
for (const name of ['classify', 'checkThreshold', 'tailTrue', 'straightFalse', 'straightTrue', 'straightExpr', 'privateCheck']) {
  const boundary = report.functionResultBoundaries.find(value => value.sourceFieldName === name)
  assert(boundary, `module-level function ${name} must retain its checked Null<Bool> result boundary`)
  assert.equal(boundary.source, 'non-generic-static-all-return-nullable-bool-declaration')
  assert.equal(boundary.result.conversion, 'box-exact-bool-to-nullable-bool')
  assert.equal(boundary.result.outputSemanticTypeId, 'Null<Bool>')
  assert.equal(boundary.result.outputCarrierTypeId, 'Obj.t')
}
JS
echo "MODULE_NULLABLE_BOOL_RESULT:PASS"

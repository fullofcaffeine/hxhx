# M14 Typed-Inference, Parser, and Macro-Syntax Drop-In Suite

Place new M14 regression `.hxml` entry points directly in this directory (one file per test, no subdirectories) so pull requests do not conflict on a shared test list.

## How it works

- `scripts/test-m14-typed-inference-and-capture.js` automatically discovers every direct `*.hxml` file in this directory along with the legacy entries in `scripts/test-m14-typed-inference-and-capture.sh`, rejects subdirectories so tests cannot be silently skipped, sorts the combined list deterministically, and bin-packs it by recorded CI durations (`scripts/ci/m14-typed-inference-durations.json`) across six CI commands (`test:m14:typed-inference-and-capture:1` through `:6`, split across two parallel CI jobs).
- `npm run guard:test-entry-reachability` tracks every `*.hxml` file here and verifies that all six shard commands remain wired into CI.
- Changes limited to tests in this directory route at Q2 (`target-or-compiler-contract`), matching `test/fixtures/`.

## Adding a new test

1. Create your test class (for example `test/M14MyFeatureTest.hx`).
2. Add a single `.hxml` entry point here, for example `test/m14-typed-inference-suite/m14_my_feature_test.hxml`:

```hxml
-cp packages/hxhx-core/src
-cp test
-main M14MyFeatureTest
--interp
```

3. Run your test directly or run the whole suite:

```bash
haxe test/m14-typed-inference-suite/m14_my_feature_test.hxml
npm run test:m14:typed-inference-and-capture
```

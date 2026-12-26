# Check the hxhx backend plugin loader with JavaScript

The command retains its original todo pilot name. It exercises the built-in
JavaScript backend (`backend.js.JsBackend`, target `js-native`). It never
compiles the todo app or runs the `reflaxe.elixir` compiler.

## What runs

1. The script adds the external todo source directory to the classpath.
   It records a hash of `server/services/MockOAuthIdentity.hx` for identification.
2. It builds a plugin and manifest for the built-in provider.
3. With upstream fallback disabled, `hxhx` selects `provider/js-native-wrapper`
   and compiles the script's own `Main.hx`.
4. Node runs the generated JavaScript. The program adds 1, 2 and 3.

## One-command run (clean checkout)

```bash
npm run test:hxhx:reflaxe-elixir-todo-pilot
```

Optional pinned reference:

```bash
REFLAXE_ELIXIR_REF=<40-character-commit-sha> npm run test:hxhx:reflaxe-elixir-todo-pilot
```

`REFLAXE_ELIXIR_REF` must be a full commit SHA. Branches, tags, and symbolic refs such as `main`
fail before any checkout is created so CI evidence cannot drift.

Look for these lines on a successful run.

```text
backend_selected_impl=provider/js-native-wrapper
TODO_PILOT:sum=6
compiler_under_test=hxhx_builtin_js_backend_harness_only
reflaxe_elixir_executed=false
HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:PASS
```

`REFLAXE_ELIXIR_PINNED:PASS` only confirms the fetched revision.
The source hash and classpath do not establish which modules ran.

## Evidence artifacts

Local runs delete temporary build output by default. To retain the small evidence bundle without keeping the
full temporary build tree, provide an artifact directory:

```bash
HXHX_PILOT_ARTIFACT_DIR=.artifacts/xbnp/reflaxe-elixir-todo-pilot/manual \
  npm run test:hxhx:reflaxe-elixir-todo-pilot
```

The artifact bundle contains promotion and load evidence:

- `backend-plugin.json`
- `backend-plugin.sha256`
- `plugin-artifact.sha256`
- `promotion.env`
- `compile.stdout.log`
- `node.stdout.log`
- `todo_pilot.js`
- `hxhx-backend-plugin-harness-smoke.summary.json`

The JSON summary records the same marker, `compiler_under_test` and
`reflaxe_elixir_executed: false`. The matrix wrapper requires the marker
and the summary before it emits `RPMX_HXHX_HARNESS_SMOKE:PASS`.

## Report-only blocker mode

If Stage3 emits:

- `[js-native:unsupported_expr] kind=EUnsupported detail=function`

the script reports:

- `pilot_blocker=...`
- `HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:BLOCKED`

and fails by default (`HXHX_PILOT_STRICT=1`).

To keep report-only behavior for investigation:

```bash
HXHX_PILOT_STRICT=0 npm run test:hxhx:reflaxe-elixir-todo-pilot
```

A report-only exit without the success marker fails both wrappers.

## External source integration decision

We evaluated three options for referencing `reflaxe.elixir/examples/todo-app/src_haxe`:

| Option | Pros | Cons | Decision |
| --- | --- | --- | --- |
| Git submodule | Pinned ref, discoverable in tree | Extra clone/init steps; easy to drift in contributor workflows; keeps external history wiring in main repo | Not selected |
| Git subtree | Single-repo checkout UX | Copies external code into this repo; high update friction; poor provenance boundary for this monorepo | Not selected |
| Scripted fetch (commit-SHA pin required) | Clean provenance boundary, no vendored code, deterministic CI/manual inputs | Requires network access and fetch time | **Selected default** |

Selected default implementation:

- `scripts/vendor/fetch-reflaxe-elixir-upstream.sh`
- `scripts/hxhx/run-reflaxe-elixir-todo-promotion-pilot.sh`

The fetched checkout is kept under `vendor/reflaxe-elixir` (git-ignored by default) unless `REFLAXE_ELIXIR_DIR` is provided.
The default pilot source pin is `5b322236e0627f8322394e819cf28ba6c1271a83`.

## CI mode

This pilot is intentionally **non-required** for PR merges.

- Local/manual lane: `npm run test:hxhx:reflaxe-elixir-todo-pilot`
- GitHub scheduled/manual lane: `.github/workflows/reflaxe-elixir-pilot.yml`
- CI uploads the evidence bundle as `reflaxe-elixir-promotion-native-<run-id>` with 14-day retention.

The workflow and upload still use historical names. Read the harness JSON
inside the upload to identify what ran.

## License/provenance boundary

The external `reflaxe.elixir` repository remains outside this monorepo’s tracked source tree.
Do not vendor/copy external repository sources into this repository as part of this pilot.

Important licensing posture:

- `reflaxe.elixir` is copyleft-licensed (see that repo's license docs for exact terms/version).
- This monorepo remains MIT-focused, so `reflaxe.elixir` is integrated as an **external fetched input**, not a bundled tracked source.
- The pilot checks the JavaScript harness and it does not change distribution licensing for this repository.

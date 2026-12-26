# reflaxe.elixir Native Path Decision

This April 2026 decision records the original host-adapter proposal.
The December 2026 evidence correction below limits what its commands prove.
Native Reflaxe compiler promotion remains unverified.

This note records the architecture decision for `haxe.ocaml-xbnp.1`:

- when `reflaxe.elixir` is pressure-tested from this monorepo,
- should we keep the external macro-host / promoted host-adapter path,
- or should we pursue a native target-core migration path inside this repo?

## Decision

The April decision chose the external host-adapter/plugin path for investigation.

Do **not** pursue a `reflaxe.elixir` target-core migration inside this monorepo as the default or near-term path.

In practical terms:

- the plugin checks exercise host infrastructure only
- raw source-host native verification remains diagnostic only
- a native `reflaxe.elixir` target-core migration is a non-goal for this repo unless the provenance, ownership, and acceptance constraints change materially

## Evidence correction, December 2026

The external checkout serves two different purposes.

- `npm run test:hxhx:reflaxe-elixir-todo-pilot` puts todo sources on the
  classpath and hashes a sample file. It runs a small sum with the built-in
  JavaScript backend. `HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:PASS` covers only
  that harness.
- `bash scripts/ci/run-rpmx-haxe-plugin-proof.sh` builds the `Run` CLI without
  `-D reflaxe_runtime`. It excludes `ElixirCompiler`.
  `RPMX_CLI_PLUGIN_LOAD_SMOKE:PASS` requires a successful eval host load.
  A skipped load fails the command.

Neither check executes the Elixir compiler. The
[promotion contract](REFLAXE_PROMOTION_MATRIX_CONTRACT.md) requires a real
compiler workload before a native compiler claim.

## Why the compiler stays external

`reflaxe.elixir` is intentionally treated as an external fetched input in this repo.

Current repo posture already says:

- do not vendor external `reflaxe.elixir` sources here
- keep the MIT-focused monorepo boundary explicit
- use external fetched inputs for the pilot instead of subtree/submodule coupling by default

That posture fits the promoted host-adapter/plugin path well:

- the external compiler remains external
- this repo tests the loader boundaries
- we do not blur interoperability with ownership

A target-core migration would pressure us toward one of these less-safe shapes:

- vendoring or semi-vendoring backend logic,
- a clean-room rewrite of Elixir backend behavior inside this repo,
- or a long-lived hybrid where ownership is ambiguous.

That is a worse fit for the current repo boundary.

### Backend ownership

The backend-layering work in this repo is real:

- shared `ITargetCore`
- `ReflaxeTargetAdapter`
- builtin/provider wrapper equivalence for current native backends

But that layering is a framework for targets we own here.

It does **not** automatically imply that every external Reflaxe compiler should be migrated into this repo's target-core boundary.

For `reflaxe.elixir`, using that layering as a future option is acceptable.
Using it as the required current path is not.

## Rejected path

Rejected as the default path:

- native `reflaxe.elixir` target-core migration inside this monorepo

That path is rejected because it would require materially broader commitments:

- backend ownership inside this repo,
- stronger provenance/legal posture around external semantics,
- new acceptance gates for a built-in or semi-built-in Elixir backend,
- and likely a much larger long-term maintenance surface.

## Concrete non-goals

These are explicitly out of scope for this decision:

1. Do not add a builtin `elixir-native` backend to `hxhx`.
2. Do not treat `reflaxe.elixir` as a target-core migration candidate that must land in `packages/hxhx-core`.
3. Do not vendor `reflaxe.elixir` sources into this repo.
4. Do not claim that raw source-host native verification is the official path.
5. Do not redefine the promotion matrix so that external compiler parity requires target-core ownership here.
6. Do not blur external workload pressure testing into semantic authority; upstream Haxe remains the semantics authority.

## Diagnostic commands

`npm run test:hxhx:reflaxe-elixir-native-verify` separates the JavaScript
harness from source-host diagnostics. Even if all commands succeed,
the summary keeps native compiler status `unverified`.
See [Testing](../01-getting-started/TESTING.md) for lane selection.

Use `npm run test:plugins:strict-matrix` and `npm run -s ci:guards` for
general plugin and repository checks.

## Pass/fail rule for future reconsideration

We may revisit target-core migration later, but only if all of the following become true:

1. There is a clear reason the promoted host-adapter/plugin path is structurally insufficient.
2. A clean-room ownership/provenance plan exists for any backend logic that would move here.
3. Acceptance gates are updated to prove the new path without weakening current evidence.
4. The maintenance cost of owning an Elixir backend in this repo is explicitly accepted.

If those are not true, this decision stands.

## Related docs

- `docs/00-project/REFLAXE_PROMOTION_MATRIX_CONTRACT.md`
- `docs/01-getting-started/REFLAXE_ELIXIR_TODO_PROMOTION_PILOT.md`
- `docs/02-user-guide/HXHX_PROMOTION_HOST_ADAPTERS.md`
- `docs/02-user-guide/HXHX_BACKEND_LAYERING.md`

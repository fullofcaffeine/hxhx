# Reflaxe Promotion Matrix Contract

Native Reflaxe compiler promotion remains unverified. The current checks cover
plugin loading, a JavaScript sample and a command-line executable build.
The product paths below describe requirements for future acceptance.

This page is the canonical contract for building Reflaxe compilers to native OCaml through `reflaxe.ocaml`.

It is deliberately separate from:

- `docs/00-project/REFLAXE_OCAML_1_0_CONTRACT.md`
  - standalone target-product readiness
- `docs/00-project/FULL_1_0_CONTRACT.md`
  - strict `hxhx` compiler-equivalence claim

## Goal

The promotion matrix exists to prove which host/runtime paths are officially supported when a Reflaxe compiler is built through `reflaxe.ocaml`.

The goal is not only packaging viability. The long-term bar is that compiler or
backend logic authored in Haxe can be promoted through `reflaxe.ocaml` into a
native artifact that is competitive with direct OCaml compiler code, while
preserving the Haxe-first authoring workflow that makes Reflaxe targets easy to
prototype and maintain. For `hxhx`, this means the Haxe-authored compiler can
use `reflaxe.ocaml` for native compilation/bootstrap artifacts; it does not mean
`hxhx` itself is authored in Reflaxe. Reflaxe-specific target/plugin APIs should
remain a seam, not a hidden dependency of the compiler core, unless a future
architecture bead deliberately changes that boundary.

The accepted Oracle checkpoint for this boundary is
`docs/00-project/ORACLE_CHECKPOINT_REFLAXE_HXHX_FRAMEWORK_BOUNDARY_2026_07_03.md`.
The exact-host and native-container correction is recorded in
`docs/00-project/ORACLE_CHECKPOINT_NATIVE_HAXE_PLUGIN_HOST_APIS_2026_07_29.md`.
Promotion evidence should therefore stay focused on native plugin/builtin
artifacts, target-core reuse, activation parity, and native artifact latency;
it should not imply Reflaxe owns `hxhx` compiler-core semantics.

The required product paths are:

1. `one semantic reflaxe.ocaml target core -> exact stock-Haxe native shell`
2. `the same semantic target core -> hxhx native plugin shell`
3. `the same target core -> built-in hxhx target`

The current repository has an upstream eval-host adapter and a separate
experimental `hxhx` native plugin loader. Those are predecessor evidence, not
the final shared product. M22 requires one versioned semantic request/result
contract and one target-core identity across both hosts. It also runs a bounded
one-container feasibility experiment, but tiny exact-host shells are an
accepted product shape when they contain activation and transport only.

This contract owns:

- the terminology for those paths,
- the proof workloads,
- the evidence markers,
- and the performance/operational tradeoff document that tells users which path to choose.

## Ownership boundary

This contract owns:

- multi-host promotion proofs for real Reflaxe compiler workloads,
- the host/path comparison,
- the shared stock-Haxe/`hxhx` semantic ABI and target-core identity
  requirement,
- exact host-shell and one-container experiment evidence,
- canonical recommendation docs for choosing between promotion paths.

This contract does not own:

- standalone `reflaxe.ocaml` target-product readiness
- strict `hxhx Full 1.0` equivalence claims
- adding semantics that upstream `haxe 4.3.7` does not support

## Canonical terms

### Shared native Reflaxe plugin (planned M22 product)

- Host compilers: stock upstream Haxe `4.3.7` and `hxhx`
- ABI expectation: one versioned backend-facing ABI with the same immutable
  program/facts schema, lifecycle, diagnostics, resources, outputs, and
  capability negotiation
- Core expectation: one Haxe-authored semantic source/core identity across
  every activation form
- Packaging expectation: exact generated host shells are permitted; the
  reference toolchain still compares them with one combined-container build
- Semantic rule: loaders adapt host ABI and packaging only; target behavior
  cannot fork by host

### Current upstream-Haxe eval-host adapter

- Host compiler: upstream `haxe 4.3.7`
- `reflaxe.ocaml` role: build a plugin-shaped artifact for
  `eval.vm.Context.loadPlugin`
- Output expectation: a host-specific current-v1 artifact and manifest
- Status: useful predecessor path, but not the future stock-Haxe native target
  plugin ABI and not interchangeable with the current `hxhx` artifact

### `hxhx + reflaxe.ocaml -> built-in target`

- Host compiler: `hxhx`
- `reflaxe.ocaml` role: built-in target path inside `hxhx`
- Output expectation: the resulting compiler logic is shipped through the built-in target mode, not as a runtime dynlink plugin

### Current `hxhx + reflaxe.ocaml -> plugin`

- Host compiler: `hxhx`
- `reflaxe.ocaml` role: part of the build chain for a runtime-loadable plugin path
- Output expectation: plugin artifact plus manifest, loaded through the supported `hxhx` host path
- Status: experimental current-v1 path that must migrate to the shared M22 ABI

## Built-in vs plugin

| Mode | Meaning | Primary upside | Primary cost |
| --- | --- | --- | --- |
| Built-in | Target/compiler logic ships inside the `hxhx` binary or distribution build | Simpler runtime deployment, lower dynlink/ABI exposure | Requires tighter repo/distribution coupling |
| Plugin | Target/compiler logic ships as a runtime-loaded artifact plus manifest | Better iteration and external distribution | More ABI/toolchain/runtime-host coupling |

## Proof workload policy

The promotion matrix must be proven with at least one real Reflaxe compiler workload.

Current pressure-test workload:

- `reflaxe.elixir`

Rules:

- sibling repos are pressure tests, not semantics authorities
- upstream `haxe 4.3.7` remains the semantics authority
- a path is not considered proven just because a toy example works
- a path is not considered production-ready just because a single manual session succeeded once

## Required evidence

The current checks have narrower success criteria.

- `RPMX_CLI_PLUGIN_LOAD_SMOKE:PASS` requires an actual upstream eval load of
  the `Run` plugin. The summary must record `scope: "cli_run_without_reflaxe_runtime"`
  and `elixir_compiler_included: false`. If neither artifact loads, even
  `skip_host_abi` fails the command.
- `RPMX_HXHX_HARNESS_SMOKE:PASS` requires `HXHX_BACKEND_PLUGIN_HARNESS_SMOKE:PASS`.
  The harness records `compiler_under_test: "hxhx_builtin_js_backend_harness_only"`
  and `reflaxe_elixir_executed: false`. It compiles a sum with the built-in
  JavaScript backend and runs it in Node.
- `RPMX_HXHX_BUILTIN:PASS` covers a native build of the `Run` entry point.

`RPMX_SMOKE_MATRIX:PASS` combines these three checks for one checkout.
None of them establishes that the native Elixir compiler ran.
See the [historical measurements](REFLAXE_PROMOTION_MATRIX_TRADEOFFS.md)
for the skipped load that invalidated the earlier comparison.

A promotion claim still requires all paths to execute a real compiler workload,
a performance and operational comparison, and a recommendation based on it.
The separate M22 proposal requires `M22_REFLAXE_NATIVE_COMPILER_SDK:PASS`
to compare both host proofs, payloads and loader shells.

## Required comparison dimensions

The matrix is not complete without a decision document.

The comparison must cover:

- startup cost
- steady-state compile throughput
- native build/runtime cost where relevant
- comparison against a direct OCaml/native baseline where one is meaningful
- debugging ergonomics
- deployment complexity
- host coupling
- plugin/binary ABI exposure
- payload identity and loader-shell identity
- the exact OCaml runtime/compiler/linker reason for any packaging divergence
- when to choose each path

## Host-adapter references

Implementation-level references live here:

- beginner guide:
  - `docs/01-getting-started/PROMOTE_REFLAXE_TO_NATIVE.md`
- reflaxe.elixir native-path decision:
  - `docs/00-project/REFLAXE_ELIXIR_NATIVE_PATH_DECISION.md`
- upstream-Haxe decision boundary:
  - `docs/00-project/REFLAXE_OCAML_UPSTREAM_PLUGIN_INTEGRATION_DECISION.md`
- host-adapter ABI/layout:
  - `docs/02-user-guide/HXHX_PROMOTION_HOST_ADAPTERS.md`
- plugin system behavior:
  - `docs/02-user-guide/COMPILER_PLUGIN_SYSTEM.md`
- backend layering / builtin backends:
  - `docs/02-user-guide/HXHX_BACKEND_LAYERING.md`
  - `docs/02-user-guide/HXHX_BUILTIN_BACKENDS.md`

This contract sits above those docs and decides what must be proven, not how every adapter is implemented.

## Non-goals

These are explicitly out of scope for this contract:

- assuming binary compatibility without building and loading the artifact in
  both reference hosts
- separate stock-Haxe and `hxhx` target implementations or semantic forks
- using host loader shells to hide different target behavior
- supporting every possible Reflaxe compiler before proving one real workload
- redefining `reflaxe.ocaml` standalone target readiness
- redefining `hxhx` Full 1.0 release criteria
- undocumented host permutations

## Recommendation rule

The public recommendation doc must end with a concrete default, not a neutral catalog.

It must say:

- which path is the default for performance-sensitive users,
- which path is the default for lowest operational complexity,
- and when users should switch from one path to another.

If the data is not strong enough to make that recommendation, the matrix is not done.

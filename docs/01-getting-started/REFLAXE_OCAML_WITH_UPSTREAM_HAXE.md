# Using `reflaxe.ocaml` with upstream Haxe

This guide is for users who want to keep using upstream Haxe while targeting OCaml through `reflaxe.ocaml`.

Canonical product contract:

- `docs/00-project/REFLAXE_OCAML_1_0_CONTRACT.md`
- `docs/01-getting-started/REFLAXE_OCAML_PRODUCTION.md`

## What this gives you

- Upstream Haxe CLI/workflow.
- `reflaxe.ocaml` code generation/runtime.
- Native OCaml build path via dune.

Important boundary:

- for plugin-shaped native artifacts under upstream Haxe, the supported path is the explicit eval-host adapter lane
- this repo does not currently claim a true upstream compiler-target/native-target plugin ABI

Decision note:

- `docs/00-project/REFLAXE_OCAML_UPSTREAM_PLUGIN_INTEGRATION_DECISION.md`
- `docs/00-project/REFLAXE_OCAML_UPSTREAM_COMPILER_TARGET_PLUGIN_PROBE.md`

## Prerequisites

- Haxe `4.3.7` (pinned in this repo by `.haxerc` via Lix; run `npx haxe` inside the repo)
- Node.js + npm (for local repo tooling/lix workflows)
- OCaml `5.2+`, `dune`, and `ocamlfind` (to build and run emitted OCaml)

macOS:

```bash
brew install ocaml dune ocaml-findlib
```

Linux (opam — recommended for OCaml 5.2+):

```bash
sudo apt-get update
sudo apt-get install -y opam m4 pkg-config libgmp-dev
opam init -a --disable-sandboxing
opam switch create 5.2.1
eval "$(opam env)"
opam install -y dune ocamlfind
```

Linux (Debian/Ubuntu system packages, if your distro ships OCaml 5.2+):

```bash
sudo apt-get update
sudo apt-get install -y ocaml dune ocaml-findlib
```

After installing `reflaxe.ocaml`, check the whole path from Haxe resolution to
native OCaml tools:

```bash
haxelib run reflaxe.ocaml doctor --require native
```

The default requirement is only `source`, so a machine that intentionally
emits OCaml for another builder can still receive an honest successful report.
Use `--require compiler` when the project needs `compiler-libs`, or `--json`
when CI or an editor needs the stable schema. An absent hxhx executable does
not break the upstream-Haxe workflow.

## Create an application or library

An installed package can create either tested starter layout:

```bash
haxelib run reflaxe.ocaml new app my-app --name "My App"
haxelib run reflaxe.ocaml new library my-library --name "My Library"
```

The command refuses an existing destination and commits a newly rendered
directory only after every template file is ready. The app produces a native
executable. The library produces a Haxe package and a library-only Dune build,
without claiming that current inferred `.mli` files are a curated public ABI.

Binding and handwritten-adapter scaffolds are intentionally withheld until the
typed OCaml interface, native-source ownership, and dependency manifests exist.
Plugin/target scaffolding remains with the shared stock-Haxe/hxhx plugin SDK.
Those unsupported kinds fail before creating files.

## Daily build and watch workflow

From an installed-package project that has a `build.hxml`, use:

```bash
haxelib run reflaxe.ocaml build
haxelib run reflaxe.ocaml build --run .out.reflaxe-ocaml-dune-build/default/out.exe
haxelib run reflaxe.ocaml watch --run .out.reflaxe-ocaml-dune-build/default/out.exe
```

Fresh Haxe processes remain the default. For an explicitly warm local workflow,
start Haxe 4.3.7 separately with `haxe --wait 6000`, then run:

```bash
haxelib run reflaxe.ocaml build --connect 6000
haxelib run reflaxe.ocaml watch --connect 6000 \
  --run .out.reflaxe-ocaml-dune-build/default/out.exe
```

The authoring command accepts only loopback endpoints and does not own the
external server process. Omit `--connect` for a clean comparison; restart the
server when you need to discard its in-memory frontend cache.

The one-shot command runs the HXML in the project directory. The watch command
discovers classpaths and included HXML files, groups rapid edits into one stable
batch, rebuilds, and runs the artifact only after a successful build. Add
`--watch-path <path>` for native adapters or other inputs outside the discovered
roots.

Earlier Reflaxe behavior treated only the modules rebuilt by a warm Haxe-server
request as the whole target program, so target output could be incomplete. The
pinned framework candidate now reconstructs the complete current program and
publishes a complete tree through a private output transaction. The
fresh-process route remains the default while the explicit `--connect` route
provides opt-in frontend reuse. The real-server matrix covers
add/delete/move/shadow, define/profile, DCE, build-macro, failure,
A-to-B-to-A, and restart behavior; representative compiler-scale timing remains
a separate evidence gate.

Fast native iteration keeps source and compiled state separate. Reflaxe
atomically replaces generated `out/` only after source generation succeeds.
Dune then builds that public tree and stores compiled state in the stable
sibling `.out.reflaxe-ocaml-dune-build/`. An unchanged request reuses the
existing native artifacts; a failed Reflaxe request leaves both the prior
public source and Dune state usable. Generated output and normal cache/build
directories do not trigger rebuild loops.

For the original measured failure, current defaults, server/editor/CI
scenarios, and the criteria for any future default change, read
`docs/01-getting-started/COMPILATION_SERVER.md`.

Each authoring build requests a receipt-linked native timing report. Console
output separates the total Haxe child from measured target subprocesses and the
Dune build itself. Dune typechecking, compilation, and linking remain one
combined phase; cache hits, loading, startup, and workload runtime are not
guessed. Pass `--output <directory>` when the HXML emits somewhere other than
`out/`.

## Inspect what the build decided

Run inspection after a successful build:

```bash
haxelib run reflaxe.ocaml inspect
haxelib run reflaxe.ocaml inspect --require-lowering
haxelib run reflaxe.ocaml inspect --json
```

Each successful build writes `ocaml_artifact_manifest.json`, which covers every
compiler-owned non-cache file with its producer, role, byte count, SHA-256
digest, and source-bundle status. Inspection validates that complete inventory
as well as the narrower generated-module receipt, optional native timing,
compile profile, and current runtime module selection. A missing, changed, or
unattributed output file fails validation. Add
`-D ocaml_lowering_report` to a custom HXML to expose the
migrated typed place assignment/update plans; the starter templates already do
this. Those entries explain source positions, semantic-to-carrier types,
representation reasons, effect schedules, and runtime requirements.

The authority boundary is part of the output. The generated-file inventory is
valid, but it explicitly says source-bundle packaging is blocked until every
runtime need and native dependency has a locked explanation. Runtime-enabled
builds now explain runtime support used by typed assignments and updates, the
compiler-generated type registry, the declared `HxStdio`, `HxBacktrace`, and
`HxFPHelper` extern boundaries, and core packaging in
`ocaml_runtime_requirement_report.json`. The report shows which observed module
names are directly selected by at least one recorded compiler reason and which
are not, without treating name overlap as proof that every use site is
explained. It is therefore not presented as a complete whole-program
explanation, and the typed place report covers only assignments and updates
rather than every compiler operation. Representation
registries, native dependencies, raw/unsafe proofs, bindings, and curated export
ABIs stay marked unavailable until their typed owners land. Inspection is
read-only and does not guess behavior by scanning generated OCaml or Dune files.

The output directory is compiler-owned. Keep handwritten OCaml sources outside
it for now; otherwise the build rejects them as unattributed rather than letting
them silently enter a package. The planned adapter/dependency workflow will
provide the explicit supported path for those files.

## Option A: use repo-local wiring in this monorepo

Inside this repo, `haxe_libraries/reflaxe.ocaml.hxml` already points to the
source layout used during development:

- `packages/reflaxe.ocaml/src/`
- `packages/reflaxe.ocaml/std/`
- `packages/reflaxe.ocaml/std/ocaml/_std/`
- `reflaxe.ocaml.CompilerInit.Start()`

That means local examples/tests can use `-lib reflaxe.ocaml` directly. No
`haxelib dev` step is needed for normal monorepo work.

The matching source-checkout diagnostic command is:

```bash
npm run doctor:reflaxe-ocaml -- --require native
```

Use that command in the monorepo rather than `haxelib run`: the source checkout
intentionally exposes target `_std` roots directly, while a published package
contains their flattened `.cross.hx` form.

Compile from the repository root (`haxe_libraries/reflaxe.ocaml.hxml` maps `-lib reflaxe.ocaml` to the checkout sources, so run `npx haxe` from the root):

```bash
npx haxe -cp src -main Main -lib reflaxe.ocaml -D ocaml_output=out --no-output
```

Build and run the emitted native OCaml executable:

```bash
npx haxe -cp src -main Main -lib reflaxe.ocaml -D ocaml_output=out -D ocaml_build=native --no-output
out/_build/default/out.exe
```

When `dune` and `ocamlc` are on `PATH`, `reflaxe.ocaml` builds the generated OCaml automatically and stops with an error if the build fails. Add `-D ocaml_build=native` (or `byte`) to also fail when `dune` or `ocamlc` is missing from `PATH`. Add `-D ocaml_no_build` to emit OCaml sources without running Dune.

## Option B: use a released or locally built package outside this repo

Outside this monorepo, prefer the released haxelib package when available:

```bash
haxelib install reflaxe.ocaml
```

For unreleased checkout testing only, point an external app at this repo root
explicitly:

```bash
cd /path/to/my-haxe-app
haxelib dev reflaxe.ocaml /absolute/path/to/haxe.ocaml
haxe -cp src -main Main -lib reflaxe.ocaml -D ocaml_output=out --no-output
```

That override is useful when `my-haxe-app` needs to validate a local
`reflaxe.ocaml` fix before a package is built or published. Use the repo root,
because its dev `extraParams.hxml` supplies `packages/reflaxe.ocaml/std` and
`packages/reflaxe.ocaml/std/ocaml/_std` directly. Do not point `haxelib dev` at
`packages/reflaxe.ocaml` unless you first build a flattened package; raw package
source keeps overrides in `_std`, and haxelib itself will not convert them to
`.cross.hx`.

Published or locally built packages are different: the Reflaxe package build
copies `std/ocaml/_std/*.hx` into the package classpath as `.cross.hx`, so the
package no longer needs the source `_std` classpath.

Why this is not the default recommendation:

- `haxelib dev` changes your local/global haxelib resolution state, so examples
  can start depending on an unchecked-out path by accident.
- pointing it at raw `packages/reflaxe.ocaml` skips Reflaxe's flattening step, so
  `_std` overrides are not converted to `.cross.hx`.
- pointing it at the repo root uses monorepo-only dev wiring that can hide bugs
  in the distributable package shape.
- release validation should exercise the flattened package zip, not only a dev
  checkout.

Prefer these instead:

- inside this repo: use `-lib reflaxe.ocaml` through
  `haxe_libraries/reflaxe.ocaml.hxml`
- for external pre-release validation: run
  `npm run test:reflaxe-ocaml:package-install`; it builds the deterministic ZIP,
  rejects checkout resolution, installs into a disposable haxelib repository,
  and builds/runs an external application with stock Haxe 4.3.7
- for normal users: install the released haxelib package

The proof writes `RO_PACKAGE_INSTALL_SMOKE:PASS` evidence under
`.artifacts/reflaxe-ocaml/package-install`. It records the exact host/toolchain;
one passing host does not silently become a cross-platform support claim.

CI additionally builds one immutable source ZIP and passes that exact download
to Ubuntu and macOS through
`.github/workflows/reflaxe-ocaml-package-matrix.yml`. Its aggregate
`RO_PACKAGE_ARTIFACT_MATRIX:PASS` marker is stronger than two independent
rebuilds because both host receipts must name the producer's commit and package
SHA. It records verified hosts only; Windows and a broader support policy remain
explicit follow-up work.

Those same installed-package jobs also run the six clean-build scenarios plus
the copied cold-output, unchanged-warm, and one-file-change authoring workload,
then upload raw per-host receipts. The aggregate
`RO_TARGET_PERF_PLATFORM_MATRIX:PASS` marker proves both hosts measured the
same clean ZIP outside the checkout, completed every raw sample, and matched
expected behavior. It does not compare Linux and macOS absolute speed because
the hosted runners have different hardware and scheduling conditions. See
`docs/00-project/REFLAXE_OCAML_PERF_CREDIBILITY.md` for the method, artifact
names, freshness policy, and current results.

## Common required define

`reflaxe.ocaml` expects:

```bash
-D ocaml_output=<output-dir>
```

Without it, target output is not selected.

## Relationship to `hxhx`

- `reflaxe.ocaml` 1.0 on upstream Haxe 4.3.7 is the first product in this repository.
- `hxhx` compiles itself to a native binary through `reflaxe.ocaml`.
- Both stay in one repository while active development remains coupled.

## Next doc

For the production-oriented install/use/troubleshooting path, use:

- `docs/01-getting-started/REFLAXE_OCAML_PRODUCTION.md`

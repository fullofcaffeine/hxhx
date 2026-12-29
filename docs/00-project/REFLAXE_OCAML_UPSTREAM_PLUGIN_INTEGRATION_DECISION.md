# reflaxe.ocaml Upstream Haxe Native Plugin Integration Decision

Last reviewed: 2026-07-29

This note records what the current manifest-v1 integration actually supports.
It also identifies the planned M22 hard cutover; current evidence must not be
mistaken for the future shared native-plugin product.

## Decision

The supported upstream-Haxe integration path remains:

- explicit upstream eval-host adaptation through `eval.vm.Context.loadPlugin`

The following is **not** a supported path today:

- a true upstream compiler-target/native-target plugin path where upstream Haxe exposes a first-class backend/plugin ABI comparable to `hxhx` native backend loading

In short:

- upstream Haxe support means `haxe + reflaxe.ocaml + explicit eval-host adapter`
- it does **not** mean `haxe + reflaxe.ocaml + true native compiler-target plugin`

## Future M22 product decision

M22 requires stock Haxe and `hxhx` to expose one versioned semantic target
contract and run the same Haxe-authored semantic target core. It does not
require one byte-identical native container.

OCaml compiler/runtime identity, compilation-unit interface digests, linked
modules, and loader behavior can constrain Dynlink packaging. M22 therefore
permits tiny exact-host shells for preflight, loading, registration,
schema/value conversion, request lifecycle, and error translation. The
supported reference toolchain still runs a bounded one-container experiment,
but a successful dual-shell proof is not a degraded product.

This is not permission to keep two semantic ABIs, two target implementations,
or host-specific target behavior. Both shells must invoke the same canonical
request/result contract and prove the same target-core source identity,
diagnostics, generated artifacts, and runtime behavior.

The accepted redesign and its exact-host/provenance rules are recorded in
`docs/00-project/ORACLE_CHECKPOINT_NATIVE_HAXE_PLUGIN_HOST_APIS_2026_07_29.md`.

This future contract does not make the capability available today. Until its
hard cutover and conformance evidence land, the current eval-host adapter below
remains the only supported stock-Haxe plugin-shaped lane.

## Why this decision is correct

### 1. It matches the real upstream host seam that exists today

The documented upstream-host loading contract in this repo is:

- `eval.vm.Context.loadPlugin(pluginPath)`

That is a macro/eval host seam. It is not the same thing as a backend-target plugin ABI.

Current repo contracts already reflect this:

- `docs/02-user-guide/HXHX_PROMOTION_HOST_ADAPTERS.md`
- `docs/00-project/REFLAXE_PROMOTION_MATRIX_CONTRACT.md`

### 2. It matches the proof we actually have

The proven upstream-host path today is the explicit host-adapter/plugin workflow:

- `RPMX_CLI_PLUGIN_LOAD_SMOKE:PASS`
- `REFLAXE_OCAML_PLUGIN_UPSTREAM_HOST_ADAPTER:PASS`

Upstream Haxe and `reflaxe.ocaml` build the `Run` command-line entry point
without `-D reflaxe_runtime`. The summary records
`scope: "cli_run_without_reflaxe_runtime"` and `elixir_compiler_included: false`.
The eval host must load a built plugin. This leaves the Elixir compiler untested.

### 3. It keeps the repo honest about ABI and packaging

The current upstream host-adapter lane is intentionally Level-1 compatible only:

- workflow/contract compatibility
- no shared cross-host binary ABI claim
- no present promise that one `.cmxs` works unchanged across `hxhx` and upstream eval hosts

That remains an honest statement about manifest v1. It is not the M22
architecture target.

### 4. It preserves MIT clean-room discipline

Claiming a true upstream compiler-target plugin path would require a stable upstream extension boundary and a clean-room implementation plan around it. We do not have that today. Pretending otherwise would create misleading product evidence and provenance risk.

## Compared options

| Option | Status | Why |
| --- | --- | --- |
| Explicit upstream eval-host adapter (`loadPlugin`) | Supported | Real host seam exists, already documented, already has proof lanes, and keeps packaging/ABI claims narrow. |
| True upstream compiler-target/native-target plugin path | Not supported | No repo evidence today that upstream Haxe exposes a stable backend/plugin ABI for this use case. Treat as research only. |

## Supported path: packaging shape and constraints

The supported upstream-host packaging shape is the eval-host adapter lane:

- generated host glue stays separate from reusable target core
- upstream host entrypoint is `plugin/haxe/entry.ml`
- generated upstream-host manifest is `eval-plugin.json`
- manifest kind is `haxe-eval`
- manifest load API is `eval.vm.Context.loadPlugin`
- `crossHostBinaryCompatibility` must remain `false` for the current v1
  manifest; M22 replaces this contract rather than relabeling the artifact

Operational constraints:

- host compiler is upstream Haxe `4.3.7`
- OCaml artifact loading is host/toolchain-sensitive
- ABI mismatches between the upstream host and local OCaml toolchain can legitimately fail dynlink loading
- those failures must stay explicit; they are not license/provenance problems and they are not evidence of a hidden compiler-target plugin seam

## Non-goals

These are explicitly out of scope for the upstream-Haxe path today:

- claiming that upstream Haxe has a first-class backend-target plugin ABI
- claiming that the current v1 native artifacts are portable across both
  upstream Haxe and `hxhx`
- documenting or advertising a new upstream CLI/backend flag that does not exist
- adding semantics or extension behavior that upstream Haxe `4.3.7` does not define
- blurring the supported eval-host adapter lane into a broader “upstream native target plugin” promise

## Release and documentation rule

Public docs must use this wording boundary:

- supported: “upstream Haxe host-adapter path”
- unsupported: “true upstream compiler-target plugin path”

If docs need a short version, use:

- “upstream Haxe supports plugin-shaped reflaxe.ocaml artifacts through the eval-host adapter path”

Do not use:

- “upstream Haxe supports native backend plugins”

That wording is too broad and implies a host/plugin ABI we have not proven.

## Test plan

The supported upstream path should continue to be validated with:

1. upstream-host build/provenance proof
   - `bash scripts/ci/run-rpmx-haxe-plugin-proof.sh`
2. Full 1.0 upstream-host adapter proof
   - `bash scripts/ci/run-full1-plugin-upstream-host-adapter-proof.sh`
3. eval-host adapter smoke
   - `bash scripts/hxhx/run-promotion-eval-smoke.sh`
4. docs/contracts guardrails
   - `npm run -s ci:guards`

When the upstream host is built in a non-system OCaml toolchain, the proof lane
must record and use that exact host/toolchain pairing rather than silently
falling back to the system OCaml stack. The proof script supports that via:

- `RPMX_HAXE_PLUGIN_HOST`
- `RPMX_HAXE_PLUGIN_OCAML_ENV=opam`
- `RPMX_HAXE_PLUGIN_DYLD_LIBRARY_PATH` on macOS when host-linked dylibs live
  outside the system search path

Success criteria for the supported path:

- the build proof records exact host/compiler/artifact provenance
- the eval host must load one built artifact. A final `skip_host_abi` or any other failed load exits nonzero without a pass marker
- no workflow or doc claims a true upstream compiler-target plugin path

For matched-host proofs, the lane now supports explicit environment selection instead of relying on whatever
compiler/toolchain happens to be on `PATH`:

```bash
RPMX_HAXE_PLUGIN_HOST=/path/to/upstream/haxe \
RPMX_HAXE_PLUGIN_OCAML_ENV=opam \
RPMX_HAXE_PLUGIN_DYLD_LIBRARY_PATH="<host-required-lib-paths>" \
bash scripts/ci/run-rpmx-haxe-plugin-proof.sh
```

Use this when the successful proof depends on:

- an exact upstream Haxe host binary,
- the same `opam` OCaml toolchain used to build the plugin artifacts,
- or macOS dynamic-library paths that would otherwise be stripped when spawning a fresh shell.

## Phased plan

### Phase 1: qualify the supported upstream path

Keep improving the supported eval-host adapter path until:

- supported hosts/toolchains are explicit
- ABI-sensitive environments fail clearly instead of ambiguously
- recommendation docs separate upstream-host plugin support from `hxhx` native plugin support

### Phase 2: implement the M22 shared ABI behind explicit evidence

Do not claim support until M22 proves:

- a real, maintainable stock-Haxe extension seam for backend invocation;
- the same versioned semantic ABI and target-core source identity in stock Haxe
  and `hxhx`;
- exact host/toolchain/interface preflight, generated shell identities, and a
  recorded one-container feasibility experiment;
- same-fixture diagnostics, emitted artifacts, and runtime behavior;
- a packaging model that does not depend on undocumented compiler patching.

Until then, the true compiler-target path remains planned work, not a hidden
beta.

## Follow-up tasks

Supported eval-host adapter lane:

1. `haxe.ocaml-f1cl.8.4` (`P1`)

Shared stock-Haxe/`hxhx` native plugin product:

1. `haxe_ocaml-c4czv` (`P0`, thinking:xhigh)
   - Explicit upstream Haxe host-adapter proof for reflaxe.ocaml artifacts
   - dependencies already tracked under `haxe.ocaml-f1cl.8`
2. `haxe.ocaml-rpmx.2a` (`P2`)
   - Eliminate host ABI skip in upstream Haxe eval-plugin proof lane
   - depends on the promotion-matrix proof lane, not on a new compiler-target claim

Research-only compiler-target lane:

3. `haxe.ocaml-anoy.4.1` (`P3`)
   - Probe whether upstream Haxe exposes a real compiler-target plugin seam
   - result recorded in:
     - `docs/00-project/REFLAXE_OCAML_UPSTREAM_COMPILER_TARGET_PLUGIN_PROBE.md`
   - depends on this decision note staying explicit about the path being unsupported today

## Related docs

- `docs/00-project/REFLAXE_PROMOTION_MATRIX_CONTRACT.md`
- `docs/00-project/REFLAXE_OCAML_UPSTREAM_COMPILER_TARGET_PLUGIN_PROBE.md`
- `docs/01-getting-started/REFLAXE_OCAML_WITH_UPSTREAM_HAXE.md`
- `docs/02-user-guide/HXHX_PROMOTION_HOST_ADAPTERS.md`

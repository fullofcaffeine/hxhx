# North-Star Goals

This page records the long-term product direction for this repository. It is a planning contract, not a release claim.

The short version:

1. Make `reflaxe.ocaml` a stable OCaml target that works well with both upstream
   Haxe and `hxhx`, gives ordinary Haxe applications, libraries, tools, and
   plugins a source-preserving path to native OCaml, and makes Haxe the best
   practical compiler-authoring choice for developers who want OCaml as their
   runtime and ecosystem.
2. Make `hxhx` a stable, MIT-licensed Haxe-in-Haxe compiler with strict Haxe
   `4.3.7` compatibility for an explicit public scope, or better where
   compatibility allows, including compiler performance and developer
   iteration speed. Broader targets may follow, but omitted surfaces are never
   implied.
3. Make Haxe easier to hack by implementing the compiler in Haxe: the compiler should be readable, editable, testable, and approachable to Haxe developers.
4. Make Haxe easy to bend without breaking Haxe: extensions should be pluggable, removable, and isolated from the baseline compiler contract.
5. Make it practical to create full Haxe-family compiler variations in Haxe when a project needs a real fork or dialect.
6. Make Reflaxe compilers easy to prototype as Reflaxe targets and then promote
   one semantic target core through a versioned native contract usable by both
   upstream Haxe and `hxhx`, or as a builtin `hxhx` target, without rewriting
   target semantics.

## Goal 1: Stable `reflaxe.ocaml`

`reflaxe.ocaml` should be usable as a production OCaml target from two host paths:

- upstream Haxe `4.3.7` plus `-lib reflaxe.ocaml`, and
- `hxhx` native lanes once the relevant `hxhx` compatibility evidence is green.

Current planning owners:

- standalone upstream-Haxe product: `haxe_ocaml-s7jry`
  (completed foundation/proof: `haxe.ocaml-ro10`; completed isolated package
  and same-ZIP host proofs: `haxe_ocaml-s7jry.1` and `.2`; active installed
  package performance owner: `haxe_ocaml-s7jry.3`; completed semantic
  foundations: place/evaluation `haxe_ocaml-9v1va`,
  representation/storage/capture `haxe_ocaml-9bome`, and calls/conversions
  `haxe_ocaml-taef5`; remaining release-safety owners: control effects
  `haxe_ocaml-w32h3` and fail-closed runtime ownership
  `haxe_ocaml-0uwin`)
- `hxhx + reflaxe.ocaml` product route: `haxe_ocaml-38gsp`
  (completed definition foundation: `haxe.ocaml-n5ae`; authentic shared-target
  hard cut: `haxe_ocaml-38gsp.1`; bounded two-generation native
  self-promotion: `haxe_ocaml-38gsp.2`)
- repository extraction decision: `haxe_ocaml-ipm6h`; keep the monorepo for
  now, prepare an artifact-based boundary, and split only after the technical
  gates and a measured product/maintenance trigger pass. After a split,
  `hxhx` remains a pinned downstream QA/E2E consumer rather than the target's
  sole release gate. See
  `docs/00-project/REFLAXE_OCAML_REPOSITORY_EXTRACTION_GATE.md`.
- native OCaml capability and target-lowering architecture:
  `haxe_ocaml-1cixm`; the accepted design keeps `OcamlExpr` as target syntax and
  introduces a small typed OCaml-specific lowered model through bounded
  vertical slices, beginning with place/evaluation/assignment behavior under
  `haxe_ocaml-9v1va`. It rejects both a C-shaped whole-program CFG and a shared
  cross-target representation IR. The typed
  `ocaml.*`/binding/adapter/raw ladder remains target-owned. The local inventory,
  independent-review request, and accepted checkpoint live in
  `docs/00-project/REFLAXE_OCAML_NATIVE_POWER_IR_LOCAL_AUDIT.md` and
  `docs/00-project/GPT_5_6_PRO_REFLAXE_OCAML_NATIVE_POWER_IR_REVIEW_PROMPT.md`,
  and
  `docs/00-project/ORACLE_CHECKPOINT_REFLAXE_OCAML_NATIVE_POWER_IR_2026_07_18.md`.
  This planning work adds no current capability or readiness.
- public status board: README `Goals status` table

Native incremental compilation is owned by `haxe_ocaml-850ii.32`. The accepted
architecture keeps one long-lived server and reusable immutable facts while
creating fresh mutable compiler state for each request. Stdio and socket must
first share one cache-free request compiler; later evidence-gated slices add
source/parser reuse, dependency observation, sealed typed modules, display,
macro/plugin workers, target units, and bounded memory. The product goal is an
edit-to-runnable-result loop competitive with or better than mature
TypeScript/Go-style workflows on representative workloads, measured together
with Dune's native artifact reuse. Architecture and cache hits alone do not
move readiness. See
`docs/00-project/ORACLE_CHECKPOINT_NATIVE_INCREMENTAL_SERVER_2026_07_22.md`.

### Current convergence priorities and product boundaries

The six-month architecture checkpoint found one critical ownership problem:
native `hxhx` currently reaches an OCaml target wrapper that calls the
independent Stage3 `EmitterStage`; it does not yet run the standalone
`reflaxe.ocaml` implementation. A shared identifier is not proof of one target.
The checked disposition is in
`docs/00-project/ORACLE_CHECKPOINT_SIX_MONTH_ARCHITECTURE_2026_07_23.md`.

The 2026-11-16 architecture review found that this ownership problem has grown:
the Stage3 OCaml path more than doubled after July, and the planned shared core
is still a small subset. It also found that conversions in `reflaxe.ocaml` lack a
single owner, that checks passed without compiling the generated compiler, and
that the Beads plan no longer showed active work. The owner accepted its main
decisions on 2026-11-16. See `docs/00-project/ARCHITECTURE_REVIEW_2026_11_16.md`.

The 2026-12-26 architecture amendment (`docs/00-project/ARCHITECTURE_AMENDMENT_2026_12_26.md`)
ratifies the closures of decisions D3, D5, and D8 and organizes post-F2 delivery around compiling
macro-based Haxe compilers to standalone native executables via `reflaxe.ocaml` (Mode A), followed
by proving the same pure-Haxe compiler core and macro engine on JS/Node (Gear 3) before any Rust
compiler-host port:

1. **`reflaxe.ocaml` 1.0 on upstream Haxe 4.3.7, for a declared scope** (`haxe_ocaml-s7jry`,
   `haxe_ocaml-0uwin`), serving as the first product and Gear-2 native compiler engine.
2. **F1, `hxhx` frontend parity, measured.** Parse (`scripts/oracle`), typed signature, and
   Generator-Input (`haxe_ocaml-8hpia`) oracles compare `hxhx` with upstream 4.3.7; D5 closes as
   evolve-in-place with strict typing as the default.
3. **F2, the upstream unit suite on JavaScript,** stage0-free with real macros (`haxe_ocaml-9sj5p.8`).
4. **F3 / Proof #1, one OCaml lowering, self-hosting, and Tier-2 macro interpreter.** D3 closes on
   `haxe.macro.Type` + `TypedExpr` over unified `IMacroHost`/`TypedProgramGraph`
   (`haxe_ocaml-kofb4`), deleting `packages/reflaxe.ocaml/src/reflaxe/ocaml/target/`. Self-compiled
   `reflaxe.ocaml` is proved via stock-Haxe `WireHost` first (`haxe_ocaml-qld4p`), then driven
   in-memory by `hxhx` (`haxe_ocaml-38gsp.1`) across two stage0-free native generations
   (`haxe_ocaml-38gsp.2`). D8 closes as Two-Tier Hybrid: AOT-linked native compiler packages
   (One-Tier Rule) plus a clean-room pure-Haxe `TypedExpr` interpreter (`haxe_ocaml-bkooh`) for
   arbitrary user macros, allowing Stage3 OCaml deletion.
5. **F4 / Proofs #2–#3, external native macro compilers and portable JS/Node host.** Sequentially
   promote external `reflaxe.elixir` (`haxe_ocaml-h88vg`) and `genes` (`haxe_ocaml-0xhvr`) to
   standalone AOT native binaries, then compile the same pure-Haxe `hxhx` + `IMacroHost` +
   `TypedExpr` interpreter to JS/Node (`haxe_ocaml-c0z0x`) before any Rust/WASM host port.
6. **Full1** stays the unchanged long-term contract. Further non-JS builtin `hxhx` targets join
   one at a time after F4, each with its upstream target suite.

Kept frozen: non-JS `hxhx` builtin application backends (regressions only until F4), broad `.cmxs`
cross-host plugin SDK / manifest v2 / `loadPlugin` ABI, compiler customization / Haxe-family
dialects (`haxe_ocaml-h5jta`), Bend2 research, and Rust/WASM host ports of `hxhx` prior to JS/Node
Proof #3.

No more than three implementation fronts / editing lanes are active at once (`frontend-lane`,
`reflaxe-lane`, `tooling-lane` in `caf/workspace.cml.json`).
The frozen Stage3 emitter keeps only fixes that keep the bootstrap and the
macro-plugin path working; such a repair cannot earn readiness. An unsafe OCaml
boundary is not forbidden merely because it uses `Obj.magic`; it must have an
explicit typed representation reason, validation, and tests rather than serving
as a placeholder or silent fallback.

Full1 is not a technical cache-key input. Typed-reuse implementation may start
before Full1 closes once lexical identity, request isolation, dependency
observation, source/parser reuse, clean-versus-warm comparison, failure/reset
behavior, and memory bounds pass. It cannot imply Full1 readiness, and default
use in Full1 evidence still needs the same-candidate differential matrix.

### AI-assisted native promotion for any Haxe software

The broader product thesis is not limited to compilers. A Haxe application,
library, command-line tool, server, plugin, or compiler should be able to keep
its ordinary Haxe sources and tests as the source of truth while a mature
Reflaxe target supplies most of the native implementation mechanically. An AI
agent then works on the smaller target-specific remainder: closing a missing
language or standard-library lowering, adding a typed native binding or
adapter, fixing packaging, and tuning measured hot paths. Generated target
files remain disposable output; durable fixes belong in the Haxe program, the
Reflaxe compiler/runtime, or a checked native boundary.

This changes the economics of a native port. A ground-up rewrite has to
re-express and revalidate nearly every program decision in the target language,
then maintain a second implementation. Source-preserving promotion lets Haxe
carry the program structure, types, reusable libraries, and tests, while an
agent concentrates on the gaps that Haxe and the selected target cannot yet
cover. A reusable target fix can then benefit the rest of the codebase and
later projects instead of paying the same translation cost again. Compilers are
the demanding proof case because they stress typed trees, control flow,
plugins, native libraries, performance, and incremental builds; they are not
the limit of the model.

The informal idea that “Haxe does most of the work” is a design objective, not
an unmeasured percentage or a portability guarantee. Each promotion pilot
should report:

- how much application source stayed target-neutral Haxe;
- how much target-specific Haxe, handwritten native adapter code, and raw
  escape-hatch code was required;
- which gaps were fixed once in the compiler/runtime rather than locally in the
  application;
- behavior parity, generated-code quality, native performance, build latency,
  and ongoing maintenance cost compared with a credible rewrite baseline.

Future mature Haxe-to-Go, Haxe-to-Rust, or Haxe-to-C routes could provide the
same source-preserving leverage for their ecosystems. Each target still needs
its own semantic, runtime, interop, packaging, and performance evidence. AI
does not remove those proof obligations; it makes the bounded adaptation and
validation work more feasible and helps improvements compound around one typed
Haxe codebase.

### Compiler-authoring product contract

The intended advantage is the combination of three capabilities, not any one
of them in isolation:

1. **Quick Haxe/Reflaxe iteration.** Compiler and target authors work in Haxe
   with completion-friendly typed APIs, focused tests, incremental generation,
   and warm native rebuilds. An ordinary edit must not require a full `hxhx`
   rebuild, bootstrap regeneration, or every-backend gate.
2. **First-class access to the OCaml ecosystem.** Ordinary OCaml modules and
   packages are exposed through typed `ocaml.*` facades and generated bindings.
   Advanced compiler-libs or OCaml type-system surfaces use small checked
   `.ml`/`.mli` adapters when Haxe cannot express the boundary faithfully.
   Scoped low-level escape hatches remain available, but are explicit,
   inspectable, and never a silent fallback.
3. **Native, direct-implementation-class output.** `reflaxe.ocaml` should emit
   readable, idiomatic, efficient OCaml and compile it to native artifacts with
   runtime support only where Haxe semantics require it. On equivalent compiler
   workloads, those artifacts should compete with well-designed direct OCaml,
   Go, or Rust implementations in the dimensions that are actually comparable.

The compiler architecture must be as powerful as these goals require. It may
grow typed lowering, stable program identities, explicit pass and analysis
contracts, incremental caches, validators, and low-level target facilities when
they establish a real correctness, interop, performance, or tooling invariant.
"Modern" does not mean copying another compiler's pass count or IR; it means the
result has the semantic ownership, observability, determinism, extensibility,
and performance expected from a carefully designed native compiler.

This remains a planning contract. Proof requires an authentic compiler or
target workload, typed use of a nontrivial OCaml package or compiler-libs
surface, cold/warm/one-file author-loop measurements, generated-code and runtime
inventories, and behavior-correct native comparisons. The owning work is split
deliberately: `haxe_ocaml-1hd2w`, `haxe_ocaml-850ii`, and the focused
`haxe_ocaml-850ii.21` receipt own iteration;
`haxe_ocaml-taef5` owns the represented ordinary-Haxe call foundation, while
`haxe_ocaml-v8a9b` owns target-native labels, imported OCaml call shapes, typed
adapters, and native dependencies;
`haxe_ocaml-9bome`, `haxe_ocaml-h5jta.1`, and `haxe_ocaml-i69n4` own generated
representation/quality and comparable native evidence; `haxe_ocaml-bxwut`
owns an authentic promoted compiler workload. Goal 6 and M22 own the shared
stock-Haxe/`hxhx` plugin and builtin delivery paths.

## Public Progress Tracking

The README "Status" section is the public progress board. It gives the measured
numbers and the milestone states. The per-goal table is in [Goals status table](#goals-status-table)
below. Its ASCII bars are coarse editorial production-readiness indicators, not computed completion
percentages. Capability state, declared scope, strongest nonstale evidence,
active owner, and next blocker control the wording.

Update the bars only when evidence changes readiness for an intended use case:

- a bead closes or opens a material release/compatibility gap,
- a local or CI gate changes the production-readiness picture,
- a release-contract document changes,
- or a user-facing workflow becomes more or less suitable for real projects.

Evidence is not interchangeable. Use these levels when interpreting a marker
or closure note:

1. policy/schema guard or synthetic evaluator fixture,
2. focused repo-owned regression or generated-output snapshot,
3. runtime and stage0-forbidden native evidence,
4. strict upstream Haxe `4.3.7` suite/target evidence,
5. authentic plugin/promotion workload and measured performance evidence,
6. same-candidate release aggregate with provenance and freshness.

Lower levels can be prerequisites but cannot substitute for the higher level
required by a product claim. Evidence records should identify scope, SHA,
workflow run/attempt, artifact identity, timestamp/freshness, and owner bead
where those fields exist.

If a checkpoint advances an internal burn-down blocker but does not change a
user-facing readiness claim, keep the bars unchanged and record that decision in
the relevant bead/checkpoint note.

### Readiness review log

The README keeps only the current readiness review. Older reviews move here so
their evidence links stay findable. Newest entries come first.

#### 2026-11-08: progress bars unchanged

Evidence since 2026-11-01:

- PR #122 closes `haxe_ocaml-tcf2h` (virtual dispatch for overrides) and `haxe_ocaml-37rs6` (`super.method()`) in Stage3 native output. PRs #127, #131, #136, #151, #154, #157, #161, #168, and #179 fix further Stage3 native behaviors with focused upstream-compared fixtures. Silent wrong results and crashes remain open, for example `haxe_ocaml-a57y5`, `haxe_ocaml-w89g9`, `haxe_ocaml-9sa52`, and `haxe_ocaml-z473l`.
- PRs #125 and #133 lower macro reification before backend emission; the deferred forms are the open children of `haxe_ocaml-9sj5p.5`. PR #111 makes a selected macro that cannot run a compile error. `haxe.macro.Context` (`haxe_ocaml-9sj5p.6`) and `--macro` init macros (`haxe_ocaml-9sj5p.7`) remain open.
- PR #119 (`haxe_ocaml-e9mgv`) adds the `hxhx self-compile through reflaxe.ocaml` pull-request job. Regeneration run 41480160788 from `498b75981` is imported in #173. The committed snapshot does not carry compiler changes merged after that commit, including #133 and #122.
- PRs #138, #140, #144, #163, #165, #170, #172, #175, #176, and #180 align individual parser and typer decisions with upstream Haxe 4.3.7. PRs #124, #146, #164, #174, and #177 fix `reflaxe.ocaml` lowering and runtime behavior. The private runtime reference inventory stays at 207 legacy helper sites.
- The Gate 1 Lite upstream macro unit smoke still fails at `TestMain.hx:122` (run 42556613940 on `9b87795fe`), and the latest Full1 strict matrix run failed (run 42392845615 on `37d0cd80a`).

Why no bar changes: reification and the override fixes remove named blockers, but no owner Bead that controls a user-facing claim closed. `haxe_ocaml-9sj5p`, `haxe_ocaml-38gsp.1`, `haxe.ocaml-f1cl.3`, and `haxe_ocaml-u6esu` are still unfinished.

#### 2026-11-01: progress bars unchanged

Evidence since 2026-10-30:

- PRs #112, #114, #115, and #116 route `.length`, `String` methods, `Map` types, and interface-typed calls in Stage3 native output to the runtime instead of empty generated stubs, with emit-time errors for unsupported shapes. Open: virtual dispatch for overrides (`haxe_ocaml-tcf2h`) and `super.method()` (`haxe_ocaml-37rs6`).
- PRs #108, #113, and #110 add the macro compilation context, receipt v3 bound to the compiler binary and OCaml toolchain (`haxe_ocaml-kokp8`), and the in-process project macro plugin build and cache driver.
- Bootstrap regeneration from `main` at `c7c67c570` (run 41333694128) failed: `reflaxe.ocaml` rejected a `Null<Map>` receiver added in #116 (`haxe_ocaml-f5jcm`). PR #118 fixes it; run 41337445958 regenerated the snapshot from the fix commit `f1ae9aaaa`, with verified digests, matching source and compiler-input fingerprints, a native build, and a local `hxhx` end-to-end run whose only failures were the expected negative checks. The snapshot is imported in #118. Follow-ups: `haxe_ocaml-4zcbt` (support or diagnose `Null<Map>` receivers) and `haxe_ocaml-e9mgv` (catch such sources before merge).
- The Gate 1 Lite upstream macro unit smoke still fails at `TestMain.hx:122`; the weekly Gate 1 confirmation of #101 (`haxe_ocaml-fdq0p`) is still pending.

#### 2026-10-30: progress bars unchanged

Evidence since 2026-10-29:

- PR #106 (`abf659c48`, `haxe_ocaml-tl2yx`) routes `sys.io.File` and
  `sys.FileSystem` calls in Stage3 native output by their typed owner, so
  qualified spellings no longer reach the empty generated stub, and adds an
  emit-time error for any bodiless static call that would. It also fixes
  `.length` on String/Array call results and two `HxFileSystem` parity gaps.
  Its final revision passed every check except the known Gate 1 Lite failure.
  The bootstrap snapshot generated from `abf659c48` (bootstrap-regen-bench run
  41096208886) carries #103 and #106; a local continue-on-failure run of
  `test:hxhx-targets` with the hxhx built from it finished `OK: hxhx lanes`.
  Bars unchanged: these are focused correctness fixes and the macro limits
  below still apply.

- Macro PR1 landed as a stack: PR #104 (`e0feec923`), PR #105 (`913d25e4a`),
  and PR #103 (`e75488203`). An in-process `hxhx` compile now runs the
  project's own `Identity.preserve` expression macro from a native plugin
  compiled by the Stage3 emitter. Arguments and results cross the plugin
  boundary as a versioned `haxe.macro.Expr` payload (plugin ABI version 2; old
  plugins are rejected). The fixture output matches upstream Haxe 4.3.7. The
  final PR #103 revision passed every check except the known Gate 1 Lite
  failure
  ([Core run 41050415800](https://github.com/fullofcaffeine/hxhx/actions/runs/41050415800)).
  The full project-module smoke ran locally, not in CI. Limits: only static
  macro methods with `Expr` parameters and an `Expr` result; no
  `haxe.macro.Context` API and no reification; the plugin is built by the
  smoke script, not by a normal compile; the external macro host loads the
  plugin but does not run the declaration. `haxe_ocaml-9sj5p` and
  `haxe_ocaml-9sj5p.3` are in progress, and `.4` to `.8` are open. PR #104
  fixes only part of `haxe_ocaml-fikpj`, which stays open.
- PR #101 (`2b1996985`) makes every bodiless standard `Array` method in Stage3
  output use the `HxArray` runtime. Before, `sort`, `reverse`, `pop`, `shift`,
  `unshift`, `insert`, `remove`, `contains`, `toString`, and `resize` compiled
  to an empty stub and silently did nothing. Any other bodiless `Array` method
  now stops emission with a named error. The PR also makes the bootstrap
  `Reflect.compare` shim polymorphic, which fixes the `ocamlopt` error
  (`b : Obj.t` used as `string`) that stopped the weekly Gate 1 run
  [40336060521](https://github.com/fullofcaffeine/hxhx/actions/runs/40336060521)
  and M7 run
  [40197685380](https://github.com/fullofcaffeine/hxhx/actions/runs/40197685380)
  (`haxe_ocaml-fdq0p`, closed). No Gate 1 weekly or M7 run has happened since,
  so the fix is not yet confirmed there. A local probe in the PR suggests the
  next Gate 1 stop is the Stage3 `Map` stub (`haxe_ocaml-iww70`).
- PR #97 (`5c0afc428`) makes local compound assignments used as values produce
  the stored value for `Int`, `Float`, `String`, `Null<Int>`, `Null<Float>`,
  and `Dynamic` locals, reading the old value before the right operand as
  upstream does (`haxe_ocaml-u0j9w`, closed).
- PRs #99 (`217d6d3f2`, `haxe_ocaml-4yp4z`) and #102 (`66bab53ff`,
  `haxe_ocaml-2e1vw`) import checked bootstrap regenerations for `dc456f001`
  ([run 40908213154](https://github.com/fullofcaffeine/hxhx/actions/runs/40908213154))
  and `2b1996985`
  ([run 40994837200](https://github.com/fullofcaffeine/hxhx/actions/runs/40994837200)).
  PR #102 also updates an end-to-end assertion that had pinned a generated
  temporary name. The committed snapshot predates PR #103's plugin ABI
  version 2, so the snapshot-built weekly macro runtime job is expected to
  fail until the next import.
- PR #98 (`085b87d57`, `haxe_ocaml-urw70`) records an owner for each current
  weekly CI failure and lets an incident own a known red required check across
  commits when its job, step, and fatal log line match. The evidence ownership
  audit, red on `main` since 2026-08-16, passes again (for example
  [run 41030387107](https://github.com/fullofcaffeine/hxhx/actions/runs/41030387107)).
- PR #100 (`0c4a83a89`, `haxe_ocaml-w22te`, closed) moves four commands
  between test shards. The `compiler-focused-1` job took 38–40 minutes against
  its 40-minute limit. It took 17m51s on PR #100, 18m36s on PR #103, and about
  27 minutes on three later `main` runs.
- On `main` at `913d25e4a`, every Core job passed, including the `hxhx`
  end-to-end job
  ([run 41033464232](https://github.com/fullofcaffeine/hxhx/actions/runs/41033464232)).
  Gate 1 Lite still fails at `TestMain.hx:122:3: value loop requires a
  resolved iterator protocol`
  ([run 41033464229](https://github.com/fullofcaffeine/hxhx/actions/runs/41033464229)).

Why no bar changes: the first executed project macro is real progress, but it
does not yet change what a user can do. It covers one macro shape in one
compile mode. It needs a plugin built outside the normal compile, and it has
none of the `Context` API or reification that real macro libraries use. Gate 1
Lite is still red, and `haxe_ocaml-9sj5p` stays in progress. The `Array` and
compound-assignment results are correctness fixes with focused regressions
(evidence levels 2 and 3 above), and the weekly Gate 1 and M7 runs have not
yet confirmed the comparator fix. `haxe_ocaml-38gsp.1` is still in progress
and `haxe_ocaml-38gsp.2`, `haxe_ocaml-s7jry`, and `haxe_ocaml-u6esu` are
still open, so the target, plugin, builtin, and replacement rows stay where
they are. The only table change is a plain note in the replacement row on
what project macros can do now.

#### 2026-10-29: progress bars unchanged

Evidence since 2026-09-13:

- PR #92 (`16a8ed595`) combined 69 branches. Its final revision `4c0972c80`
  passed every required workflow, including all 28 Core jobs
  ([run 40837469333](https://github.com/fullofcaffeine/hxhx/actions/runs/40837469333)).
  The committed bootstrap snapshot is the checked regeneration of the PR's own
  compiler source
  ([run 40826113652](https://github.com/fullofcaffeine/hxhx/actions/runs/40826113652),
  source `950421720`, `haxe_ocaml-7zpge`). The `hxhx` end-to-end job, which
  failed with the older committed snapshot, now passes.
- PR #93 (`66ffff571`) selects project expression-macro calls by declaration
  before typing. It does not execute them. Gate 1 Lite still fails at
  `TestMain.hx:122` with `value loop requires a resolved iterator protocol`
  ([run 40896078456](https://github.com/fullofcaffeine/hxhx/actions/runs/40896078456)
  on `main`). Execution stays with `haxe_ocaml-9sj5p`.
- PR #94 (`4f4047ff6`) adds writer and inspector tests for corrupted or missing
  `Void` return coverage (`haxe_ocaml-eu7fj.9`, closed). Its final revision
  passed all Core jobs
  ([run 40864936887](https://github.com/fullofcaffeine/hxhx/actions/runs/40864936887)).
- PR #95 (`dc456f001`) types `++`/`--` on nullable `Int`/`Float` locals as the
  plain number, as upstream Haxe 4.3.7 does, and keeps nullable updates in the
  native carrier. A null update raises Null Access before anything is stored,
  and both operands are evaluated before the null check (`haxe_ocaml-eu7fj.32`,
  closed). Its final revision passed all Core jobs; Gate 1 failed as on `main`.
  Using a compound assignment as a value is still wrong for every local type
  (`haxe_ocaml-u0j9w`). The committed bootstrap snapshot predates this PR.
- The shared OCaml target subset grew. Both compiler hosts now share primitive
  parameters, returned values, conditional values, comparisons, Boolean
  operations, nullable integers, and instance method bodies. Calls are still
  limited to same-class static functions. Object construction and receiver
  calls (`haxe_ocaml-i1c2c`) remain open.
- The private runtime reference inventory fell from 209 to 207 legacy helper
  sites.

Why no bar changes: these results are focused regressions, a regenerated
bootstrap, and green Core checks (evidence levels 2 and 3 above). They remove
earlier blockers, but none of them closes an owner Bead that controls a
user-facing claim. `haxe_ocaml-38gsp.1` is still in progress and
`haxe_ocaml-38gsp.2` is open, so the `hxhx` integration, plugin, and builtin
rows stay where they are. Macro execution and Gate 1 are still red, so the
replacement row stays. `haxe_ocaml-s7jry`, `haxe_ocaml-0uwin`,
`haxe.ocaml-f1cl.3`, `haxe.ocaml-f1cl.3.1`, and `haxe_ocaml-u6esu` are still
open or in progress, and no new release aggregate exists.

#### 2026-09-13 review (archived from the README)

This is the earlier README text, kept as written. Some items are now superseded.
For example, the committed-bootstrap end-to-end failure was fixed by PR #92.

- Focused exception-transport and runtime-report checks pass. Native-surface validation now completes for the macro host.
- [Hosted checks for PR #29](https://github.com/fullofcaffeine/hxhx/actions/runs/34499566098) passed formatting, guardrails, package installation, plugin checks, macro-host integration, and all portable tests.
- The fresh PR #43 native compiler now passes the focused imported-call runtime regression with stage0 delegation forbidden.
- Typed map access preserves the wildcard-imported call and its optional-argument positions. The normal type-import control also runs through its generated module alias.
- The full-standard-library fixture and retained local-identity workload still fail dependency sorting, so their runtime acceptance remains open.
- [Fresh bootstrap verification](https://github.com/fullofcaffeine/hxhx/actions/runs/34634224140) passed: full source generation took 2,763 seconds, followed by a successful bytecode build.
- The literal-support module cycle and unused callback result bindings are fixed. Local native linking also passes.
- Focused source fixes now preserve bodies under `std/` directories and exact instance-call owners (`haxe_ocaml-xmf73.5`, `haxe_ocaml-xmf73.6`).
- [PR #32 bootstrap verification](https://github.com/fullofcaffeine/hxhx/actions/runs/34699106971) also passed after the full-body fix; source generation took 2,387 seconds.
- [PR #33 bootstrap verification](https://github.com/fullofcaffeine/hxhx/actions/runs/34699909729) passed with the exact-call fix; source generation took 2,877 seconds.
- The fresh PR #33 compiler linked natively in 257 seconds. With stage0 forbidden, the retained workload now reaches a standard-library module dependency cycle.
- The authored compiler reaches the same cycle. Standalone `reflaxe.ocaml` now passes a focused function-only recursion test using two classes.
- Eager initialization in recursive groups is rejected before module publication. The broader standard-library cycle remains open (`haxe_ocaml-xmf73.7`).
- The focused Dynamic operator test passes with explicit diagnostic and full-body return modes, including its native runtime comparisons.
- A focused source fix preserves Boolean variables when selecting strings; native regression output matches upstream Haxe for both Boolean values and a mutable local.
- [PR #39 bootstrap verification](https://github.com/fullofcaffeine/hxhx/actions/runs/34705519363) passed: generation took 2,782 seconds, and local native linking took 245 seconds.
- [PR #43 bootstrap verification](https://github.com/fullofcaffeine/hxhx/actions/runs/34719122793) passed: source generation took 2,827 seconds, followed by bytecode verification. Local native linking took 275 seconds.
- [PR #44 checks](https://github.com/fullofcaffeine/hxhx/actions/runs/34719215118) passed guardrails, focused regressions, all portable fixtures, packaging, and macro-host integration.
- The end-to-end job still fails with the committed bootstrap, which predates the imported-call fix. The fresh compiler has separate focused native evidence above.
- Runtime acceptance and release checks remain open, so overall and integration percentages remain unchanged.
- The supported `--ocaml` route uses the standalone target core for a small revision-one subset.
- The fresh PR #43 compiler rejects the reduced cycle example before output: `OCaml target program revision 1 cannot lower function "main"`.
- The native adapter currently accepts only empty static functions with no arguments and a `Void` result.
- The dependency-sort failures above occur in the explicit Stage3 diagnostic route. They do not prove recursive-module support through the shared target.
- Control-effects owner `haxe_ocaml-w32h3` closed on September 6. Runtime-requirement owner `haxe_ocaml-0uwin` remains open.
- The complete inspector fixture passed locally in 38 minutes 32 seconds; 29 CLI invocations consumed about 91% of that time.
- A disposable compiled CLI failed valid-report digest checks because JSON field order differs between Eval and Neko.
- The schema 88 [portable report digest contract](../02-architecture/OCAML_REPORT_JSON.md) now passes independent Eval/Neko byte checks, fresh compiled inspection, and six corrupt-report checks locally.
- All six lowering snapshots regenerated deterministically and passed native fixture checks; their semantic collections are unchanged.
- The complete inspector fixture also passed through a compiled Neko CLI, including old-schema rejection.
- Eight corrected map corruption cases reached semantic diagnostics. Haxe formatting passed with a 600-second task limit; the default 240-second run timed out.
- The digest change (`haxe_ocaml-1hd2w.1`) awaits review. The startup optimization (`haxe_ocaml-t1io4`) has no accepted speedup yet; readiness percentages remain unchanged.
- [PR #46 checks](https://github.com/fullofcaffeine/hxhx/actions/runs/34755436379) passed all three portable shards, compiler foundations, focused regressions, packaging, examples, macro-host integration, plugins, and smoke checks.
- The early-return fixture now compiles its inspector once and retains all 40 inspections in fresh processes. It passed on CI in 901.5 seconds within the unchanged 2,100-second limit (`haxe_ocaml-ogsdv`).
- The committed-bootstrap end-to-end check still fails at the imported-call runtime marker. Overall workflow acceptance, review, and release checks remain open; these results do not increase the readiness percentages.


## Goals status table

This table moved here from the README on 2026-11-18, without changes to its rows. The README
now shows a short status with the measured numbers (parse oracle, typed oracle, and
representation matrix). This table keeps the per-goal detail.

This table is the short, public-facing status board for the main goals. It is
about production usability, not internal compiler milestones.

For the longer planning contract behind these rows, see
`docs/00-project/NORTH_STAR_GOALS.md`.

Progress bars and percentage ranges are coarse editorial readiness estimates.
One block is roughly ten percentage points. A range is used when the available
routes have materially different maturity or the next unresolved gate could
change the estimate. The values are not computed by adding unlike evidence
such as contract guards, focused regressions, upstream suites, packaged
products, and release candidates. The words beside each estimate, the strongest
current evidence, its freshness, the active owner Bead, and the "Not ready yet"
column control the claim.

Overall north-star readiness: `[###-------]` about 30–35% (coarse; not
additive).

Current priorities (owner decision, 2026-11-16): first, `reflaxe.ocaml` 1.0 on
upstream Haxe 4.3.7 for a declared scope. Then three nearer `hxhx` milestones:
F1, frontend parity measured against upstream; F2, the upstream unit suite on
JavaScript; and F3, two native generations without upstream Haxe. Full1 stays
the long-term contract. The plugin SDK (M22), customization, and new features on
non-JavaScript `hxhx` backends wait until F2. See
`docs/00-project/ARCHITECTURE_REVIEW_2026_11_16.md`.

Readiness review, 2026-11-08. These changes reached `main` since the
2026-11-01 review:

- Programs that native `hxhx` compiles to OCaml (its Stage3 route) now behave
  like upstream Haxe in more places. PR #122 closes both gaps listed in the
  last review: an overridden method called through a superclass-typed value now
  runs the override, and `super.method()` works. PR #131 stores writes to
  static fields, PRs #136 and #161 fix `Int32`, `Int64`, and `UInt` values,
  PR #154 lowers `++` and `--` on array elements and fields, and PR #179 binds
  recursive local functions. Known gaps: some programs still compile and then
  misbehave. A bitwise compound update such as `b.bit |= 3` on an instance
  field is silently dropped (`haxe_ocaml-a57y5`), and a `Dynamic` call of a
  class method crashes the program (`haxe_ocaml-9sa52`).
- Project macros can now use reification, the `macro { ... }` quoting syntax
  that most real macro bodies are written with. PR #125 adds `macro`, `$v{}`,
  `$i{}`, `$e{}`, `$a{}`, `$b{}`, and `@:pos`, and PR #133 stops local names
  from capturing the generated code. `$p{}`, `macro class`, and quoted `switch`
  stop the compile with a named error (`haxe_ocaml-9sj5p.5`). PR #111 also
  makes a macro call that `hxhx` cannot run a compile error; before, it was
  compiled as an ordinary call. The `haxe.macro.Context` API is still open
  (`haxe_ocaml-9sj5p`).
- PR #119 adds a pull-request check that compiles `hxhx` through
  `reflaxe.ocaml`, so a source change that breaks bootstrap regeneration is
  caught before merge. PR #173 imports the snapshot generated from `498b75981`.
  The default `hxhx` build uses that snapshot, so it includes #125 and #111 but
  not later compiler changes such as #122 and #133 until the next import.

Strongest current evidence: the bootstrap regeneration
[run 41480160788](https://github.com/fullofcaffeine/hxhx/actions/runs/41480160788)
rebuilt `hxhx` from its own sources through `reflaxe.ocaml` and verified the
result. The Gate 1 Lite upstream macro unit smoke still fails at
`TestMain.hx:122`
([run 42556613940](https://github.com/fullofcaffeine/hxhx/actions/runs/42556613940)).

Broader macro execution, the shared OCaml target work, the upstream suite
matrix, performance evidence, and release checks remain open. The progress
bars are unchanged; `docs/00-project/NORTH_STAR_GOALS.md` explains why and
keeps the earlier reviews.

| Goal | Progress | Production usability today | What to use now | Not ready yet |
| --- | --- | --- | --- | --- |
| `reflaxe.ocaml` with upstream `haxe` | `[#######---]` about 65–70% | **Advanced preview.** This remains the most usable route. The declared example/runtime matrix, deterministic source package, and isolated macOS/Ubuntu native application proofs exist. | Use upstream Haxe `4.3.7` plus `-lib reflaxe.ocaml`. Package `build` and `watch` use a fresh Haxe process by default; explicit local `--connect <port>` is an experimental frontend-reuse lane. Start with `docs/01-getting-started/REFLAXE_OCAML_WITH_UPSTREAM_HAXE.md`. | Representation/storage/capture (`9bome`), calls/conversions (`taef5`), and control effects (`w32h3`) are closed within their admitted scopes. Product owner `haxe_ocaml-s7jry` still needs fail-closed runtime ownership (`0uwin`), complete artifact/native-dependency authority, and fresh release evidence. Runtime ownership now checks typed String equality, direct standard String methods and fields, String null checks in typed `Reflect.compare`, typed String conversion, and seven standard `Reflect` field operations with Haxe's left-to-right evaluation order. Calls to the exact generic identity shape now preserve concrete `String`, `Int`, and `Bool` values without `Obj.t`. However, 207 legacy helper sites remain, so the readiness range is unchanged. Opt-in exact unchanged-request replay has passed compiler-scale qualification, but it is not yet a documented, supported, or default server feature; reuse after edits remains open. |
| `reflaxe.ocaml` with `hxhx` | `[##--------]` about 20–25% | **Experimental integration.** The supported OCaml wrapper now calls the standalone target core for a small subset. It admits primitive locals and parameters, blocks, returned values, conditional values, comparisons, Boolean operations, nullable integers, instance method bodies, and same-class static calls. | Use it for native compiler and host integration experiments. Keep upstream Haxe plus standalone `reflaxe.ocaml` as the practical target baseline. | `haxe_ocaml-38gsp.1` still owns the broader shared-target prerequisites. Object construction, instance receiver calls (`i1c2c`), cross-class calls, early returns, and broader control flow remain unfinished in this subset. `38gsp.2` must prove two native generations with stage0 forbidden. Interpreter-hosted adapter tests and generated application execution do not establish full native compiler acceptance. |
| `reflaxe.ocaml` as a native `hxhx` plugin | `[###-------]` about 25–30% | **Experimental promotion path.** Loader, registry, manifest, plugin-safe output, and scoped same-candidate route proofs exist. The current artifact still packages a Stage3 backend provider rather than the standalone target core. | Use the promotion workflow as loader/ABI evidence, not as the final native target product. | Complete `38gsp.1`, then `38gsp.2`; prove exact typed OCaml dependencies, lifecycle cleanup, target-core identity, evaluated/native equivalence, and phase-separated speed. |
| One native Reflaxe target core for stock Haxe and `hxhx` | `[#---------]` about 5–10% | **Reviewed planning contract only; deferred until F2 (2026-11-16).** Stock Haxe has an exact-version eval-plugin seam and `hxhx` has an experimental native loader, but no supported shared semantic ABI/core exists. | Use the current host-specific lanes. Do not assume their `.cmxs`/`.cma` files are interchangeable. | M22 waits for Full1, `38gsp.1`, and `38gsp.2`. It must then prove exact stock profiles, typed capability parity, one semantic core through stock and `hxhx` shells plus builtin, lifecycle/reset safety, packaging/trust, and performance. A byte-identical container is an experiment, not the invariant. |
| `reflaxe.ocaml` as a builtin/native `hxhx` target | `[##--------]` about 15–20% | **Architecture proof.** The builtin `ocaml-native` adapter invokes the standalone target core for the same small subset. The separate `ocaml-stage3` target retains the old emitter for diagnostics. | Use the small shared-target fixtures to inspect native host integration. Use the promotion matrix to understand the intended plugin/builtin composition. | Expand supported inputs and finish the runtime prerequisites of `38gsp.1`. Prove that the plugin and builtin consume the same canonical request/service contract; direct calls may optimize transport only. |
| `hxhx` as a MIT Haxe replacement | `[###-------]` about 25–30% | **Scoped replacement preview, not production-ready.** Stage0-forbidden Macro/JavaScript/Neko/plugin and macro/eval evidence exists for bounded lanes. The declared Full1 product still requires Haxe `4.3.7` suite and target compatibility, performance, and one candidate-bound release proof. | Use `hxhx` for scoped native lanes, experiments, and subprocess embedding where its documented surface matches your project. Read `docs/02-user-guide/compat/FULL1_TARGET_SCOPE.md`. | Project expression macros run only in a one-shot in-process compile, which builds and caches their native plugin itself (it needs `dune` and the matching `ocamlopt`). Macro bodies can use reification except for the forms that stop with a named error (`haxe_ocaml-9sj5p.5`), there is no `haxe.macro.Context` API, and a macro call that cannot run now stops the compile. `haxe_ocaml-9sj5p` owns the rest, including the Gate 1 Lite macro smoke. `haxe.ocaml-f1cl.3` and `.3.1` remain active; C++/Cppia and both HashLink forms are required. `haxe_ocaml-u6esu` still owns credible compiler performance evidence, and the aggregate release handoff remains a correct no-go. |
| `hxhx` as a hackable Haxe-in-Haxe compiler | `[####------]` about 35–40% | **Strong design intent with mixed implementation.** Package, phase, typed-body, request, and backend seams are real, while several very large mixed-purpose files and the Stage3 emitter still make routine changes harder than the north star. | Make changes through the focused package/test seams and preserve behavior-driven upstream-oracle coverage. | Retire duplicate Stage3 target semantics, keep extracting only real ownership boundaries, and continue the mega-file guard. A whole-compiler rewrite or speculative universal IR is not planned. |
| Pluggable Haxe customization and Haxe-family variants | `[#---------]` about 5–10% | **Architecture foundation only; deferred until F2 (2026-11-16).** This is deliberately not an active supported product while baseline compatibility and one authentic target core are unfinished. | Use existing macro libraries, Reflaxe targets, and explicitly excluded experiments. Keep vanilla Haxe compatibility as the default. | Post-Full1 owners `haxe_ocaml-h5jta` and `.1` remain deferred. The future transform profile must stay separate from backend-target authority and reuse the same identity/packaging substrate. |
| Declared Full1 source/native target matrix | `[###-------]` about 30–40% | **Uneven target bring-up. New features on non-JavaScript `hxhx` backends wait until F2 (2026-11-16); regressions are still fixed.** The required matrix is explicit and several lanes work, but the same-candidate aggregate is not green. | Use OCaml through standalone `reflaxe.ocaml`; treat other native/source targets per their individual scope and current evidence. | Matrix owners `haxe.ocaml-f1cl.3.1` and `.3.11` still require authentic per-target evidence. C++/Cppia and both HashLink forms remain blockers. JVM, Flash/SWF, and XML/JSON type descriptions are outside the first Full1 claim. |

## Goal 2: Stable `hxhx` parity

`hxhx` should become a practical replacement for upstream Haxe `4.3.7` within
its declared compatibility scope while staying MIT-compatible and clean-room
in implementation. The first Full1 scope is listed in
`docs/02-user-guide/compat/FULL1_TARGET_SCOPE.md`; it is not an all-target
claim.

The bar is not “passes our local smoke tests.” The bar is upstream-derived behavioral evidence:

- upstream suite gates for the declared compatibility scope,
- macro and plugin parity,
- no required stage0 fallback for correctness,
- performance parity or better for compiler workloads,
- materially faster edit-compile-test loops once `hxhx + reflaxe.ocaml` is native and stage0-free by default,
- faster Reflaxe-compiler promotion loops once stable Reflaxe targets can be compiled to native OCaml-backed plugin/builtin artifacts instead of repeatedly paying the full stage0/delegated path,
- release enforcement that blocks misleading public `1.0` claims.

Current planning owners:

- Full 1.0 closure: `haxe.ocaml-f1cl`
- required/release-evidence failure ownership: `haxe_ocaml-145dn`
- exact target/generator scope: completed decision `haxe_ocaml-rttuj`;
  machine-readable contract and plain-language table:
  `docs/02-user-guide/compat/full-1.0-scope.json` and
  `docs/02-user-guide/compat/FULL1_TARGET_SCOPE.md`
- Scoped profile versus semantic-version decision: `haxe_ocaml-ftrhr`
- prepublication RC provenance and release handoff: completed foundation
  `haxe_ocaml-7c1ke`; authentic candidate outcome remains under
  `haxe.ocaml-f1cl`
- completed one-candidate macro/eval outcome: `haxe_ocaml-vhk47`, backed by
  artifact-verified run `29353274632` at `243f9801`; ongoing freshness remains
  part of scheduled Gate Full1 evidence
- active performance outcome: `haxe_ocaml-u6esu`
- completed macro-host lifecycle child: `haxe_ocaml-vhk47.1`, backed by
  same-commit two-mode run `29334023225`
- completed first project-defined Haxe macro child: `haxe_ocaml-vhk47.3`,
  backed by exact-commit run `29349360051` at `3806c611`; the run generated,
  authenticated, loaded, and executed one repo-owned Haxe macro through both
  native modes and emitted `FULL1_MACRO_PARITY:PASS`. This proves the loading
  seam, not arbitrary project-macro coverage or the complete macro/eval goal.
- completed macro/eval artifact-trust child: `haxe_ocaml-vhk47.4`, backed by
  exact-commit run `29353274632`; its combined artifact `8319351564` opened and
  hashed the macro and eval summaries before emitting
  `FULL1_MACRO_EVAL_PARITY:PASS`
- completed same-candidate Full1 plugin outcome: `haxe_ocaml-gskz9`
  (artifact-backed run `29281925684` at `31eaa7e5`)
- native iteration latency regression loop: `haxe_ocaml-850ii`
  (completed policy foundation: `haxe.ocaml-5rjl`)
- fresh bounded replacement-bundle evidence: strict/full M7 run
  `29321576340` passed at commit `30a0b371` in about 102 minutes and emitted
  `M7_STRICT_STAGE0:PASS` plus `M7_REPLACEMENT_READY:PASS`; artifact
  `8309183633` has digest
  `sha256:ee827a40371ce72ca36fe90cc13ea2b93296f6cc4e6ce9a4946415286c8fff33`.
  This advances the scoped native replacement route, but it is not the broader
  Full1 suite/target/performance/release aggregate.
- native iteration latency measurement contract:
  `docs/00-project/NATIVE_ITERATION_LATENCY_CONTRACT.md`
- strict upstream suite and target outcomes: `haxe.ocaml-f1cl.3`,
  `haxe.ocaml-f1cl.3.1`, `haxe.ocaml-f1cl.3.11`
- Full 1.0 release go/no-go: `docs/00-project/FULL1_RELEASE_GO_NO_GO.md`
  (completed contract foundation: `haxe.ocaml-f1cl.6`; completed
  candidate-bound provenance correction: `haxe_ocaml-7c1ke`)
- release enforcement: `scripts/release/full1-release-enforcement.js`
  (`haxe.ocaml-f1cl.7`)

Cpp Gate3 execution checkpoint:

- Strict Cpp Gate3, including Cppia, is a mandatory Full1 target obligation.
  The matrix work is P1 release work; an individual profiling leaf may remain
  P2 until evidence shows that it is the next high-leverage blocker.
- Bounded, non-semantic Cpp render/cache/inference optimizations may
  continue when they have focused smoke evidence and strict timing validation.
- New broad stdlib/runtime semantics must not be added directly to the Cpp
  emitter path or unclassified runtime support without a helper
  reachability/body-rendering policy, runtime-helper invariants, and
  behavior-oracle evidence where applicable.
- The current abstract-operator frontier follows the staged core ownership
  decision in
  `docs/00-project/CPP_ABSTRACT_OPERATOR_ARCHITECTURE_DECISION_2026_07_15.md`:
  preserve syntax, index semantic declarations, carry typed function bodies,
  lower the selected operation in the typer, and leave only representation
  plus emission to C++. Target-local helper-name or carrier guesses are not an
  accepted shortcut.
- Internal Cpp frontier movement does not change README/North Star
  production-readiness bars until strict gates and public usability evidence
  change.

Iteration-speed note:

- Today, small compiler fixes can still pay heavy validation costs: stage0-based bootstrap regeneration, dune verification of large generated snapshots, repo-wide format checks, and aggregated guard scripts.
- The native `hxhx + reflaxe.ocaml` path should reduce the expensive stage0/reflaxe bootstrap loop over time, but full upstream-derived gates will remain heavier by design.
- Fully native Reflaxe compiler artifacts should make the normal "edit target -> build native plugin/builtin -> run focused smoke" loop faster than the current delegated bootstrap path. Do not assume this automatically: measure it separately from target-language compile time and from full upstream oracle gates.
- Treat latency as a product quality metric: measure focused local loops, snapshot regeneration, stage0-free rebuilds, native Reflaxe artifact loops, and Full 1.0 gates separately so "faster" is evidence-based rather than vibes-based.
- The machine-checked contract for those buckets is
  `docs/00-project/NATIVE_ITERATION_LATENCY_CONTRACT.md`.

## Goal 3: Hackable Haxe-in-Haxe compiler

One reason to build `hxhx` in Haxe is to make Haxe itself easier to understand and change.

The compiler should feel like a Haxe project, not a sealed artifact:

- compiler concepts should be documented in Haxe-facing terms,
- implementation seams should be small enough to edit without spelunking giant files,
- tests should make behavior changes safe to attempt,
- contributors should be able to prototype compiler changes without learning the upstream OCaml implementation first,
- architectural choices should optimize for clarity and maintainability as well as parity.

Haxe `4.3.7` is the **behavior floor**, not an **architecture ceiling**. In
plain language, the same supported Haxe program must keep doing the same thing,
but `hxhx` does not have to inherit every internal file boundary, global state,
large module, or historical phase relationship from the upstream compiler.

When a clean-room design preserves observable behavior, `hxhx` should aim to
be better organized and easier to work on:

- each important compiler decision has a clear owner and typed inputs/outputs,
- reusable facts are immutable and carry exact revisions when incremental
  correctness depends on them,
- phase and validation boundaries are visible instead of hidden in printing or
  process-wide state,
- diagnostics and tests explain failures without requiring contributors to
  reverse-engineer the pipeline, and
- cold, warm, incremental, end-to-end latency and retained memory are measured
  on representative workloads.

Well-designed compiler implementations in Rust, Go, OCaml, and other systems
languages are useful comparison classes for architecture, tooling, and
performance. They are not blueprints to copy. More passes, more intermediate
representations, or a lower-level implementation language do not by themselves
make a compiler modern; the evidence is clear ownership, reliable tooling,
correct incremental behavior, and competitive measured results.

This does not weaken compatibility. The default compiler still has to behave
like Haxe `4.3.7`; hackability is how we make that behavior easier to evolve and
verify. Upstream suites prove compatibility, while repo-local architecture
tests, benchmarks, and memory reports prove that the newer design is actually
clearer and faster rather than merely described that way.

Current planning owners:

- Full 1.0 parity and release contract: `haxe.ocaml-f1cl`
- bounded bridge inventory, CI guard, and exit criteria (completed):
  `haxe_ocaml-slobw`, documented in
  `docs/00-project/BOOTSTRAP_BRIDGE_RETIREMENT.md`
- grouped source/Cpp smoke retry foundation (completed): `haxe_ocaml-o2udb`
- customization/variation product lifecycle after Full1: `haxe_ocaml-h5jta`
  (completed architecture/toggle foundation: `haxe.ocaml-vary`)
- customization and variation architecture note:
  `docs/00-project/HXHX_CUSTOMIZATION_AND_VARIATION_ARCHITECTURE.md`
- mega-file gravity watch: `docs/00-project/MEGA_FILE_GRAVITY_WATCH.md`

## Goal 4: Pluggable compiler customization

We want a supported way to bend Haxe to project needs without turning baseline `hxhx` into an unreviewable fork.

The preferred model is:

- baseline `hxhx` stays Haxe-compatible by default,
- extensions are explicit and removable,
- extension hooks are stable enough for real users,
- plugin behavior is auditable in CI,
- custom behavior cannot silently weaken Haxe `4.3.7` compatibility claims.

Candidate mechanisms include compiler plugins, native target plugins, macro/runtime hooks, and explicit feature-gated extension points. The exact API surface should be designed under a dedicated architecture bead before being promoted as a public platform.

The current design work distinguishes two native profiles over shared
artifact/tooling machinery. `compiler-transform` belongs to Stage4 and can
perform validated typed-program rewrites before optimization. `backend-target`
belongs to M22 and emits from the frozen backend program. A Coro-class plugin
is an advanced proof for the former; a promoted Reflaxe compiler is the real
proof for the latter. Neither profile receives a mutable general compiler
context.

Current planning owners:

- post-Full1 customization/variation platform: `haxe_ocaml-h5jta`
  (completed architecture/toggle foundation: `haxe.ocaml-vary`)
- Haxe-authored native compiler-transform SDK review:
  `haxe_ocaml-h5jta.1`
- architecture note:
  `docs/00-project/HXHX_CUSTOMIZATION_AND_VARIATION_ARCHITECTURE.md`
- combined plugin/target SDK review candidate:
  `docs/00-project/HAXE_AUTHORED_NATIVE_PLUGIN_TARGET_SDK_PLAN.md`
- Haxe-family variation workflow:
  `docs/00-project/HXHX_HAXE_FAMILY_VARIATION_WORKFLOW.md`

The architecture remains accepted, but `haxe_ocaml-h5jta` and
`haxe_ocaml-h5jta.1` implementation are deferred until Full1 and the authentic
shared-target hard cut. Their documents remain planning inputs, not current
product capability.

A first research consumer of this model is the opt-in, Bend2-inspired "hxb"
dialect: a checked subset of Haxe for solver-proved laws and explicit parallel
execution. It is lower priority than all compiler-foundations work and changes
no baseline behavior. See
`docs/00-project/BEND2_INSPIRED_DIALECT_DECISION_2026_11_16.md` (epic
`haxe_ocaml-frrmo`).

## Goal 5: Haxe-family compiler variations

Sometimes a project needs more than a plugin: it may need a custom Haxe-family language, policy set, target bundle, or distribution.

Because upstream Haxe language evolution has often been deliberately gradual,
`hxhx` should offer a faster, well-governed lane for modern Haxe features. The
goal is not fragmentation: `hxhx` should remain behaviorally compatible with
all source accepted by each supported vanilla Haxe baseline while allowing
additional `hxhx` forms to mature sooner. In that sense, the intended language
is a strict behavioral superset: vanilla programs keep their behavior; new
`hxhx` syntax adds accepted programs rather than changing existing ones.

The repo should make that practical in Haxe by keeping the compiler understandable and modular:

- frontend, typer, macro host, backend, and target-runtime boundaries should be separable,
- variation points should be explicit instead of accidental edits to large files,
- forks/dialects should be able to reuse the baseline compiler while making intentional differences visible,
- the default `hxhx` release must remain Haxe-compatible unless a variation is explicitly selected.

This is related to plugin extensibility, but not identical: plugins should cover pluggable changes; compiler variations cover deliberate alternate compiler products.

One intended post-Full1 use is a carefully controlled Haxe-superset language:
every supported upstream Haxe program must keep compiling with the same
behavior, while `hxhx` may accept additional source forms that upstream Haxe
does not. The first candidate is object-field shorthand:

```haxe
var callee = resolve();
var call = {callee}; // Equivalent to {callee: callee}.
```

This is a language-extension goal, not current syntax. The design must first
decide whether the `hxhx` superset is the default product or an explicitly
selected profile, while preserving a baseline profile whose Haxe compatibility
and evidence remain unambiguous.

Prefer the smallest extension seam that can express a feature safely. Ordinary
and typed macros run after parsing and therefore cannot accept new grammar by
themselves. Future work should compare macros, typed transforms, a structured
pre-parse token/syntax transform, a versioned parser extension, and built-in
profile-specific syntax. Raw source-text replacement is not a supported
compiler-extension model.

The same work should investigate a deterministic `dehxhxify` source-to-source
tool that rewrites supported `hxhx` extensions to ordinary Haxe, for
interoperability, experiments, and easier migration. Such output is a
translation artifact, not proof by itself that behavior was preserved.

Separately, a future `ts2hx` research product may use `hxhx` as the host for an
optional TypeScript-oriented frontend/plugin. This is not the direction for
ordinary `hxhx` syntax: modern `hxhx` additions should stay close to Haxe,
whereas the optional frontend may pursue broad or eventual full TypeScript
source compatibility. TypeScript grammar and TypeScript-specific semantic
policy remain outside baseline `hxhx` core.

The earlier Oracle-brainstormed skeleton in the sibling
`../tshx-codex-starter` checkout is a future research input, not accepted
architecture. After `hxhx` and `reflaxe.ocaml` reach production 1.0 quality,
`haxe_ocaml-h5jta.3` must inventory that exact candidate and ask Oracle to
compare a standalone translator, a versioned optional frontend/plugin, and
tighter host integration. The review should determine whether `ts2hx` is a good
consumer of `hxhx`, whether its requirements improve the general extension
seam, and where the products should remain independent.

Compatibility growth beyond 4.3.7, including a future Haxe 5.x baseline, should
use periodic clean-room upstream intake: black-box behavior checks, suite
updates, and explicit compatibility decisions. It must not copy, translate, or
mechanically merge upstream compiler implementation.

Current planning owner:

- post-Full1 customization/variation platform: `haxe_ocaml-h5jta`
  (completed architecture/toggle foundation: `haxe.ocaml-vary`)
- superset syntax, extension-seam, and standard-Haxe translation investigation:
  `haxe_ocaml-h5jta.2`
- optional TypeScript-compatible frontend/plugin research:
  `haxe_ocaml-h5jta.3`
- architecture note:
  `docs/00-project/HXHX_CUSTOMIZATION_AND_VARIATION_ARCHITECTURE.md`
- Haxe-family variation workflow:
  `docs/00-project/HXHX_HAXE_FAMILY_VARIATION_WORKFLOW.md`

## Goal 6: Reflaxe-to-native promotion

Reflaxe should stay the fast prototyping layer for compiler targets. Once a target is stable, there should be a clear path to promote it into native forms:

- one shared semantic target contract and target core for stock Haxe and
  `hxhx`,
- an `hxhx` builtin target path,
- a reusable target core that can be packaged in more than one host shape
  without rewriting the backend.

The supported reference toolchain must test one combined native container, but
container identity is not the product invariant. OCaml interface digests,
linked modules, runtime identity, and loader behavior may require exact
host-specific shells. Those shells are activation and transport adapters only:
they must not contain target lowering, printing, runtime selection, mutation,
output repair, or other target semantics. The shared Haxe source/core identity,
semantic request/result contract, diagnostics, artifacts, and behavior are the
required convergence proof.

Typed access to ordinary OCaml libraries is an orthogonal
`reflaxe.ocaml`-owned capability. Exact stock-Haxe eval bindings and `hxhx`
compiler services are host profiles; neither is the target's semantic core.
See
`docs/00-project/ORACLE_CHECKPOINT_NATIVE_HAXE_PLUGIN_HOST_APIS_2026_07_29.md`.

The product bet is Haxe-first compiler authoring with native deployment. A
target author should be able to write compiler/backend logic in Haxe, keep the
tooling approachable to Haxe developers, and promote that logic through
`reflaxe.ocaml` into an OCaml-backed native artifact instead of rewriting the
compiler by hand in OCaml. `hxhx` follows the same Haxe-first principle: it is
not authored in Reflaxe, but its Haxe sources should be able to leverage
`reflaxe.ocaml` for native compilation and bootstrap loops. The shorthand is
"create `hxhx` with Reflaxe," not "author `hxhx` in Reflaxe": Reflaxe-specific
APIs belong naturally at target/backend/plugin seams unless an explicit
architecture decision moves them into compiler-core code.

Promotion is therefore more than a packaging feature. It is the point where
the quick Haxe/Reflaxe authoring loop, typed OCaml ecosystem access, and native
direct-implementation-class output meet in one workflow. Losing any of those
properties would weaken the product rather than merely defer an optimization.

There are three distinct levels of Reflaxe usage for `hxhx`:

- compile the ordinary Haxe-authored `hxhx` sources through `reflaxe.ocaml`
  into native artifacts; this is a desired bootstrap/native-compilation route,
- host or implement `hxhx` target backends/plugins with Reflaxe-style APIs;
  this is a natural extension point when it preserves the baseline Haxe
  contract,
- build the compiler core itself around the Reflaxe framework; this is possible
  as research, but not the default architecture because Reflaxe normally assumes
  a compiler has already parsed, typed, and exposed the Haxe AST.

The 2026-07-03 Oracle checkpoint accepted this boundary. Treat deeper
Reflaxe-shaped compiler-core work as quarantined research until a dedicated
architecture bead proves typed-AST ownership, macro/plugin lifecycle, bootstrap,
parity, and performance risks are controlled:
`docs/00-project/ORACLE_CHECKPOINT_REFLAXE_HXHX_FRAMEWORK_BOUNDARY_2026_07_03.md`.

The performance bar is intentionally ambitious:

- promoted Haxe-authored compiler artifacts should beat the delegated/stage0
  prototype loop for normal compiler and target-development work,
- where a direct OCaml implementation is a meaningful comparison, promoted
  artifacts should aim for the same performance class or better,
- `hxhx` and Reflaxe optimization work should be allowed to make generated
  compiler artifacts faster than a straightforward hand-written implementation
  when specialization or whole-pipeline knowledge makes that possible,
- and any "native is fast" recommendation must be backed by measured artifact
  build, load, compile, and focused-smoke timings rather than assumed from the
  packaging mode.

Current planning owners:

- promotion product: `haxe_ocaml-bomhr`
  (completed matrix/hardening foundations: `haxe.ocaml-rpmx`,
  `haxe.ocaml-anoy`)
- completed actual Full1 plugin outcome: `haxe_ocaml-gskz9`
  (artifact-backed run `29281925684`; completed contract/workflow foundation:
  `haxe.ocaml-f1cl.8`)
- native Reflaxe artifact-loop latency:
  `docs/00-project/NATIVE_ITERATION_LATENCY_CONTRACT.md`

### Planned M22 Native Reflaxe Compiler SDK

Post-Full1 milestone M22 is owned by `haxe_ocaml-bomhr`. Its purpose is to
turn the existing promotion proofs into a supported Haxe-first target-authoring
SDK. `reflaxe.ocaml` supplies native execution for ordinary Haxe-authored target
code. Stock Haxe and `hxhx` must expose one versioned semantic target contract
and run one target-core source identity. Exact host shells may differ in
preflight, activation, schema conversion, and lifecycle, but they may not own
target semantics. `hxhx` may additionally advertise typed, versioned
privileged backend facts and services through capability negotiation on that
same contract.

M22 keeps four dimensions separate:

- evaluated versus native target-core execution;
- host-neutral versus capability-integrated service access;
- stock-Haxe plugin, `hxhx` plugin, or `hxhx` builtin activation;
- the existing independent `ocaml_profile=portable|metal` output policy.

Both plugin hosts provide the host-neutral baseline. A target that requires an
additional service which one host does not provide must fail before execution;
it must not select a different target implementation. One combined native
container remains a required feasibility experiment, not the product
definition. Exact generated host shells do not relax semantic ABI, target-core,
diagnostic, artifact, or behavior parity.

Host conditionals and native externs stay in composition roots and adapters.
They do not spread through semantic lowering or printers. The accepted
Reflaxe/`hxhx` compiler-core boundary remains unchanged: M22 starts only after
the supported frontend and macro lifecycle have frozen the backend-facing
program.

This is distinct from `haxe_ocaml-h5jta`. M22 owns backend/target facts and
actions after that boundary. `haxe_ocaml-h5jta` owns general compiler policy
hooks, diagnostics customizations, variations, reversibility, and baseline
evidence exclusion. A need to influence typing, macros, or reachability before
the backend program is frozen goes to that owner or Stage4, not into an M22
service bag.

Canonical planning contract:
`docs/00-project/REFLAXE_NATIVE_COMPILER_SDK_M22_PLAN.md`.

Shared artifact, author-tooling, generated-OCaml, and cross-profile terminology
are coordinated with the separate Stage4 compiler-transform plan in
`docs/00-project/HAXE_AUTHORED_NATIVE_PLUGIN_TARGET_SDK_PLAN.md`. M22 does not
gain typed-program mutation authority from that shared substrate.

M22 is planning only today. Current stock-Haxe eval-host and `hxhx` native
plugin artifacts remain host-specific and are not interchangeable. The new
shared ABI requirement adds no present SDK capability or support statement.
Implementation is explicitly deferred until Full1,
`haxe_ocaml-38gsp.1` proves that native `hxhx` can use the real standalone
target implementation, and `haxe_ocaml-38gsp.2` proves bounded two-generation
native self-promotion. This prevents the SDK from freezing a second target
input, service model, or artifact contract around the temporary Stage3
semantic path or an unproven native core.

The exact-host package, raw-plugin parity, lifecycle, and provenance decision
is recorded in
`docs/00-project/ORACLE_CHECKPOINT_NATIVE_HAXE_PLUGIN_HOST_APIS_2026_07_29.md`.

## Operating Rule

When a task changes compatibility scope, plugin architecture, target promotion, release claims, or production-readiness wording, update this page or explicitly record why it remains unchanged. Keep the README `Goals status` table aligned with this document, but keep the README focused on what users can do today.

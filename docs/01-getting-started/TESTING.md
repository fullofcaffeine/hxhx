# Testing Strategy

This repo’s tests are intentionally split into **fast compiler checks** and **behavioral checks** that require an OCaml toolchain.

The goal is to:

- keep focused test commands fast enough for tight iteration while retaining
  one canonical complete `npm test` aggregate
- still have realistic “this actually builds and runs under dune” coverage
- provide at least one **compiler-shaped acceptance workload** (not just unit tests / golden output)

## Behavior-first change workflow

Before multiplying tests for meaningful new or changed behavior, write one
concrete scenario. Record the input and preconditions, the compilation or
runtime action, the observable result, the important error or edge behavior,
the product surface that owns the behavior, and the public claim the scenario
protects. Bead acceptance criteria, a small fixture manifest, or plain
Given/When/Then prose are sufficient; this repository does not require a
Gherkin framework.

For a bug fix or behavior change:

1. Identify the **lowest faithful** observer: the smallest test that still
   crosses the boundary where the bug exists.
2. Run it before the fix and record the command plus a concise failure showing
   that it is red for the intended reason. A separate red commit is optional.
3. Name an **independent oracle** for the expected result. This may be a
   specification, a manually authored minimal expectation, the pinned upstream
   Haxe 4.3.7 behavior oracle, an invariant, a reviewed golden with provenance,
   or a real consumer. Do not generate the answer with the code under test.
4. Make the focused owner green, refactor, then run the next broader contract.
5. Establish one **tracer bullet** for a new capability: a narrow real path from
   authored Haxe through the compiler/target and package boundary to the actual
   runtime or system observer. Expand permutations only after that path works.
6. Keep the **double lock** when a high-level test finds a stable lower-level
   compiler bug: retain one representative real-boundary test and add a focused
   deterministic regression for quick diagnosis.

Compiler representation, runtime, ABI, package, security, migration, and
public-claim changes also require a review pass distinct from implementation.
That review checks test sensitivity, oracle provenance, missing negative cases,
mocked boundaries, affected-test routing, and accidental claim expansion.

The independent scorecards and bootstrap oracles are documented in
[`TESTING_PRODUCT_SURFACE_SCORECARDS.md`](../00-project/TESTING_PRODUCT_SURFACE_SCORECARDS.md).
A green scorecard must not advance another product surface's status.

## Quick start

From the repo root:

```bash
npm test
```

`npm test` is the complete serialized regression inventory, not the command to
rerun after every small edit. Core CI routes that inventory by change risk and
then reports one `Tests` result that fails when any required check fails or is
incomplete. The inventory has 363 named commands. Q2 target/compiler changes
run compiler foundations, packaging, five focused groups, two dedicated Neko groups,
a group of fast tests that CI did not run before the reachability audit
(`compiler-focused-audit`), two parallel M14 typed-inference jobs
(`compiler-focused-m14-inference-1` and `compiler-focused-m14-inference-2`,
running six round-robin partitions so no single command exceeds 900 seconds),
macro-host integration, portable fixtures, and
snapshots/examples, plus native/plugin smoke checks.
Core CI also runs once each night on `main` (02:00 UTC). A push to `main` cancels
the previous push run, so this scheduled run is the one that checks the merged
result of the day's pull requests; pushes cannot cancel it. Only runs on `main`
save the weekly apt package cache; pull requests restore it.
Q3 high-risk, scheduled, manual, and release work also runs `hxhx-targets`,
which treats the compiler as a large application, and
the `compiler-focused-audit-slow*` shards, the slow tests from that audit (dune-building
`reflaxe.ocaml` checks, long Neko, JS and call-conversion runs, and the target-reuse memory modes). The
semantic-diff tool tests run in the scheduled `Stdlib / Semantic Diff`
workflow instead. A shard row may set `command_timeout_seconds`; a command
that runs longer is stopped and reported by name, before the job limit. To reproduce a group locally:

```bash
npm run test:ci:shard -- --shard compiler-foundation
npm run test:ci:shard -- --shard compiler-focused-1
npm run test:ci:shard -- --shard compiler-focused-js
npm run test:ci:shard -- --shard compiler-focused-5
npm run test:ci:shard -- --shard compiler-focused-macro-plugins
npm run test:ci:shard -- --shard compiler-focused-6
npm run test:ci:shard -- --shard compiler-focused-7
npm run test:ci:shard -- --shard compiler-focused-8
npm run test:ci:shard -- --shard compiler-focused-m14-inference-1
npm run test:ci:shard -- --shard compiler-focused-m14-inference-2
npm run test:ci:shard -- --shard compiler-focused-neko-runtime
npm run test:ci:shard -- --shard compiler-focused-neko-locals
npm run test:ci:shard -- --shard macro-host-integration
npm run test:ci:shard -- --shard target-packages
npm run test:ci:shard -- --shard hxhx-targets
```

The two Neko groups run separately because real-provider compilation can consume
most of a general compiler job's budget. Runtime-type and target-admission tests
have a 60-minute ceiling; local-binding and constructor tests have a 40-minute
ceiling. These limits include setup and do not represent measured completion times.
Every original command remains required once, and a timeout still fails `Tests`.
The five project-macro and syntax-wire commands run in their own
`compiler-focused-macro-plugins` group. They used to share
`compiler-focused-5` with the C++ runtime-type checks, and that job needed
28-39 minutes of its 40-minute limit.
Similarly, the nine JS expression and statement commands that used to share
`compiler-focused-1` now run in `compiler-focused-js`, because `compiler-focused-1`
exceeded its 40-minute limit across 45 commands on PRs #344 and #346.

The November 2026 consolidation (PR #193) added eleven Stage3 numeric, text
and EReg commands to `compiler-focused-2` and three structural-method commands
to `compiler-focused-1`, which then reached their 40-minute limits. Those
commands, plus the two slowest original `compiler-focused-2` commands
(`test:m14:python-runtime-type-operands` and `test:m14:stage3-interface-calls`),
run in `compiler-focused-6`, and `compiler-focused-7` holds the three
structural-method commands plus `test:m14:stage3-sys-file-ops`, which grew when
the Stage3 Reflect and Type checks joined it.
The fourteen Stage3 text, typing and runtime commands that the consolidation
added to `compiler-foundation` run in `compiler-focused-8`, so the foundation
group stays within its 60-minute limit.

`test:m14:runtime-type-operands` remains the full serial command for its 52
checks. CI schedules its shared and Neko groups separately and gives each C++
runtime-type check its own command. A failed Map test therefore does not hide
the later class, array, or enum tests. For example, use
`npm run test:m14:cpp-managed-map-type` to reproduce only the Map type program.
The inventory guard compares this split with the original command list and
rejects missing, duplicated, or reordered checks. New runner durations remain
unmeasured until a complete hosted run finishes; every focused job keeps its
40-minute limit.

### Every test must be reachable from CI

A test that CI never runs breaks without anyone noticing. `npm run
guard:test-entry-reachability` lists every test entry point: each top-level
`test/*.hxml` file, each drop-in `test/m14-typed-inference-suite/*.hxml` file,
each `test:*` npm script, each `scripts/ci/*-test.js` file, and each portable
fixture directory. It then follows references from the CI
starting points: the `npm test` commands, and the scripts and files that the
`.github/workflows/*.yml` jobs name. A reference is an `npm run <name>` call, a
quoted script name, or a repository path such as `test/foo.hxml`. A wrapper
script counts as reachable only when CI runs its exact commands: a copy that
adds an environment variable, define, or argument is a variant CI never runs.

When you add a test, do one of these:

- for M14 typed-inference, parser, or macro-syntax tests, add a single `.hxml`
  file under `test/m14-typed-inference-suite/` (auto-discovered and sharded
  across `test:m14:typed-inference-and-capture:1..6` without touching a shared
  test list);
- add its `npm run <script>` to the `npm test` aggregate and assign it to a
  shard in `scripts/ci/core-test-shards.json`;
- run it from another reachable script, runner, or `.hxml` file; or
- if it must stay out of CI (for example, it needs a sibling checkout, hxcpp,
  or a full upstream suite), list it in
  `scripts/ci/test-entry-reachability.json` with a reason and an owning Bead.
  A file that only a listed script runs, such as its `.hxml` file, shares that
  entry and needs no entry of its own. A script always needs its own entry.

The guard also fails when a listed test becomes reachable, when a listed test
no longer exists, and when an npm script runs a `test/` or `scripts/` file that
does not exist. Run `node scripts/ci/test-entry-reachability.js
--list-unreachable` to print the current unreachable entries.

For the ordinary inner loop, prefer the narrow `test:*` or `guard:*` command
that owns the behavior you changed, then broaden to its shard and finally to
`npm test` when the change is ready for complete local evidence.

### Native compiler promotion

Run `npm run test:reflaxe-ocaml:native-program-host` to compile the Haxe-authored
frontend into a native executable, then use it to compile a small application.
The gate builds and runs that application and compares its shared-target
reports, manifests, generated source bytes, diagnostics, and behavior with
the stock-Haxe route. It excludes the independent Stage3 emitter.

The Reflaxe OCaml package workflow runs this compiler-scale gate in its
`native_program_host` job on the weekly schedule and manual dispatches.
Ordinary push and pull-request runs skip this job. The command has a 75-minute
limit inside a 90-minute job. Failures fail the workflow.
For an isolated manual validation, select the `native_only` input. This skips
the package producer and its dependent jobs; scheduled runs retain the whole
matrix. For example:

```bash
gh workflow run reflaxe-ocaml-package-matrix.yml --ref <branch> -f native_only=true
```

The job retains its exact commit, validation log, generation progress,
diagnostics, generated sources, and reports as
`reflaxe-ocaml-native-program-host-<commit>`. Native build directories are
excluded from the upload. A manual run proves the configured job; a scheduled
run remains separate execution evidence.

This gate proves the admitted revision-one application through the native
frontend and the shared standalone target. It does not prove general target
compatibility, native Genes, compiler self-promotion, or a performance gain.
Its elapsed time includes compiler preparation and background scheduling.

### Abstract method declarations

Run `npm run test:m14:typer-abstract-catalog` when you change abstract declaration
parsing or operator indexing. The command checks ordinary abstracts and enum
abstracts, both as primary types and as additional types in a module.

The original `test/enum_abstract_catalog` fixture runs with upstream Haxe 4.3.7.
The catalog test checks method signatures, generic constraints, modifiers,
operator metadata, bodies, source ranges, enum values, and loading order.
The native test generates OCaml and executes branching static methods against
the upstream result. These checks do not establish full target compatibility
or prove a freshly rebuilt native compiler.

### Runtime-use process cleanup

Run `node scripts/ci/reflaxe-ocaml-runtime-use-authority-runner-fixture-test.js`
to check timeout and process-tree cleanup without compiling Haxe fixtures.
The test observes parent and grandchild readiness before advancing its test
clock. It covers delayed startup and startup failure with real child processes.
A separate real-clock case checks the production timeout path without readiness.

This fixture belongs to `npm run test:reflaxe-ocaml:runtime-use-authority`.
The production runner still measures its phase deadline from process creation.

### Function bodies after return types

Run `npm run test:m14:parser-stage-scan-expression-body` to check function body
boundaries in the parser and helper scanner. The test checks call expressions,
nested return types, and preservation of the following method. Static methods
with a structured body must retain that body without an explicit final `return`.

The Python static-member test below also runs a helper with a single-expression
body. It compares the generated program with upstream Haxe behavior.

### Python static members

Run `npm run test:m14:python-entry-members` to check static calls and fields on
the program's entry class. The test also checks local-name collisions and
references to the entry function during static initialization.
It compares authored output with upstream Haxe and generated Python execution.
See the [fixture guide](../../test/python_entry_members/README.md) for prerequisites
and the limits of this evidence.

### Array membership

Use this command when you change OCaml `Array.contains` lowering or runtime
behavior:

```bash
npm run test:m6:array
```

Input: `test/ArrayMain.hx` calls `Array.contains` with matching, missing, and
equal-looking object values. It also records receiver and argument evaluation
order.

Behavior: upstream Haxe 4.3.7 supplies the independent result. The OCaml target
must emit `HxArray.contains`, build the generated program, and preserve the same
observations.

Output: the command exits successfully only when generated syntax and native
runtime behavior both pass. Core CI owns this command in the
`compiler-foundation` shard.

The older `npm run test:m14:hih-array-contains` name delegates to this canonical
test. There is no separate Stage3 fixture because Stage3 does not own the
Reflaxe OCaml array call or runtime operation.

To check how the native OCaml emitter selects local variables, run:

```bash
npm run test:m14:stage3-typed-local-projection
```

The fixture combines nested shadowing, OCaml keyword collisions, unknown local
types, instance members, and a static lambda. It builds and runs generated OCaml
and compares the output with upstream Haxe 4.3.7. It also rejects stale types,
foreign function bindings, and reordered parameters. This focused check does
not replace current-source compiler builds or the upstream compatibility suites.

To check stored callback conversions in the native OCaml emitter directly, run:

```bash
haxe test/m14_native_stored_callback_views_test.hxml
```

The complete source fixture must match upstream Haxe output after native
compilation. It checks converted calls, aliases, higher-order arguments, returned
callbacks, captured values, and function identity. The ownership check also runs
in eval and compiled Neko:

```bash
haxe test/m14_ocaml_callable_ownership_test.hxml
```

The Neko build uses full dead-code elimination so the request-reset check does
not generate unrelated emitter methods. All ownership and reset assertions still run.

To check parenthesized static calls and returned callback conversions, run:

```bash
haxe test/m14_native_callback_call_paths_test.hxml
```

Both reduced programs must match upstream output after native compilation.
The return case also checks native compilation through the bootstrap direct-return
route. That route omits ordinary statements, so this extra check proves the
returned function type rather than whole-program runtime behavior.

The combined callback command remains the acceptance check:

```bash
haxe test/m14_dynamic_callable_conversion_test.hxml
```

It also builds the standalone target fixtures and checks their reports. The
direct native test does not replace those checks or establish shared-target
production readiness. Test configurations that compile the native emitter include
`packages/reflaxe.ocaml/src` because callback layouts and conversions belong to
that shared target. Parser-only configurations do not need this dependency.

To check shared variable identities and catch types, run:

```bash
npm run test:m14:typed-local-identity
```

Catch variables must keep their declared types in statement and expression
forms. An omitted type selects `haxe.Exception`. The fixtures also check nested
catches, captured variables, and ordinary lambda parameters. These checks prove
the facts supplied to targets; target runtime checks must also prove exception
wrapping, handler selection, and rethrow behavior.

The default `npm test` loop intentionally excludes a small number of unusually heavy single-regression
compiler checks when they materially slow iteration. Run those targeted heavy checks separately:

```bash
npm run test:m14:heavy
```

The heavy compiler ring includes a stage0-free numeric-literal test. It builds
the committed bootstrap compiler, generates JavaScript twice, and compares
runtime behavior with upstream Haxe 4.3.7. Run the slower current-source form
only when you need to qualify a freshly generated native compiler:

```bash
npm run test:m14:hih-complete-numeric-literals:current-source
```

Before running deeper compatibility gates, read:

- `docs/02-user-guide/concepts/execution_modes.md`
- `docs/02-user-guide/concepts/what_delegates_today.md`

If you have `ocamlc` + `dune` installed, this also runs:

- portable conformance fixtures (`test/portable/**`)
- example apps in both roots:
  - `examples/**`
  - `packages/reflaxe.ocaml/examples/**`
  (except acceptance-only examples)

To run heavier acceptance checks:

```bash
npm run test:acceptance
```

By default this uses `WORKLOAD_PROFILE=fast` (developer-friendly) and skips marked heavy workloads.
Use the full profile when you need full compiler-shaped coverage:

```bash
npm run test:acceptance:full
```

## Tools for the full test suite

The [README](../../README.md#prerequisites) lists the tools that you need to compile with
`reflaxe.ocaml` and to build `hxhx`. The full test suite needs more tools:

- `flock` on Linux or `lockf` on macOS. The repository server helper uses them to serialize
  server ownership updates and cleanup.
- PHP, Neko, and Mono (`mcs` and `mono`) for the focused compiler runtime tests. CI installs
  PHP and Mono if they are missing, and gives the Neko compiler from the pinned Lix toolchain.
- The pinned `hxcs` and `hxjava` libraries for the C# and Java build support of upstream Haxe.
  `npx lix download` installs them with the other repository libraries.

Projects that call expression macros also need `dune` and `ocamlopt` on `PATH`. Read the
[toolchain requirement](../02-user-guide/HXHX_EXPRESSION_MACROS.md#toolchain-requirement).

## Install the repository Git hooks

Run this once after cloning, and again after upgrading or reinstalling `bd`:

```bash
npm run hooks:install
```

The installer keeps the repository pre-commit checks. Checkout and post-commit
hooks run only preserved custom user hooks. They never invoke Beads, import a
JSONL export, or require a Dolt remote. This includes new branches at the same
commit, changed commits, file checkouts, and linked-worktree creation.

The live Dolt database owns task state. A checked-out `.beads/issues.jsonl` can
be older than that database. Importing it during checkout could overwrite newer
work or collide with an ephemeral task ID. The installer archives the obsolete
Beads checkout delegate as `post-checkout.bd.retired`; no installed repository
hook executes that file. The former branch-state cache is no longer used.

Use the reviewed Beads client for explicit task synchronization or recovery.
Ordinary checkouts do not trigger either operation. Continue to export tracked
issue data before commits:

```bash
bd-toolchain check
bd --readonly info --json
bd export -o .beads/issues.jsonl
```

To verify the installer and user-hook behavior in temporary repositories:

```bash
npm run test:hooks:post-checkout
```

Maintainers can also test a real temporary Dolt database. This requires the
reviewed wrapper and toolchain paths. The test copies the repository pin and
checks compatibility before creating the fixture database:

```bash
HXHX_REVIEWED_BD_BIN="$(command -v bd)" \
HXHX_REVIEWED_BD_TOOLCHAIN="$(command -v bd-toolchain)" \
npm run test:hooks:post-checkout:real
```

The real test keeps newer live tasks beside an older tracked export, including
an ID already stored as an ephemeral task. Branch creation and checkout must
preserve the live export and ephemeral task. The fixture needs no Dolt remote.

If another installer replaces these hooks, rerun `npm run hooks:install`.
Reinstallation preserves custom hooks and the retired delegate. Conflicting
custom hooks or archive contents cause an error rather than an overwrite.

## Diagnose slow Beads commands

If `bd show`, `bd ready`, or `bd export` takes more than a few seconds, inspect
the local embedded database layout before assuming the issue count is the
problem:

```bash
npm run doctor:beads-storage
```

This diagnostic is read-only. It reports the database named by local Beads
metadata, any visible sibling databases, retained dropped-database and backup
storage, approximate disk use, filesystem space, and conservative maintenance
headroom. A fresh clone without a local database reports `SKIP`. A normal-sized
active database reports `PASS`; sibling/dropped storage, an active database at
or above 256 MiB, or total local Beads storage at or above 512 MiB reports
`WARN` and exits with status 2. The command never removes or compacts data.

Beads keeps local version history for issue changes. This can grow quickly even
when there is only one active database: the July 2026 checkout grew from about
67 MiB of active database storage after reviewed maintenance to more than 550
MiB, while the old duplicate-database-only check still reported `PASS`. Treat
the size warning as time to inspect `bd compact --dry-run`, verify a restorable
backup, and make enough working space—not as permission to delete database
files. The displayed headroom is deliberately conservative because compaction
rewrites history before old storage can be reclaimed.

Embedded Dolt opens every visible database in its data directory. In July 2026,
an old database named `beads` contained zero issues but made a 1,910-issue
checkout spend 26.25 seconds and about 2.74 GB maximum resident memory on one
`bd show`. Removing that verified-empty sibling through Dolt's supported
database lifecycle reduced the same command to 1.44 seconds and about 161 MB.
The complete export remained byte-for-byte identical.

Treat a warning as data maintenance, not permission to delete a directory. The
maintainer recovery sequence is:

1. Export all records to a path outside the checkout:

   ```bash
   bd export --all -o <external-path>/issues-before-maintenance.jsonl
   ```

2. Create a full-history Dolt backup and sync it:

   ```bash
   bd backup init <external-path>/beads-full-backup
   bd backup sync
   ```

3. Restore that backup into a disposable Git repository with `bd init`, then
   run `bd backup restore --force <backup-path>`. Export again and compare the
   complete file and record counts. JSONL alone is not a full-history backup.
4. Identify the Dolt dependency embedded in the installed Beads binary with
   `go version -m "$(command -v bd)"`. Use that exact standalone Dolt version
   against the disposable copy first. Verify each sibling database's contents;
   a name that merely looks old is not enough evidence.
5. Only after the backup restore and empty-sibling proof, use the matching Dolt
   CLI to `DROP DATABASE` for that exact legacy database. Dolt keeps a reversible
   dropped copy. Re-run the export/hash/count checks and ordinary `bd` commands.
6. After those checks pass, `CALL dolt_purge_dropped_databases()` reclaims the
   reversible copies. This last step is permanent, so retain the external backup
   until the repository has been committed, pushed, and re-verified.

Do not remove `.beads/embeddeddolt` by hand. Do not use `bd gc` as a generic
storage fix: its default lifecycle includes deleting old closed issues, which is
not appropriate for this project's retained engineering record. A Beads version
upgrade is also a separate migration because it can rewrite tracker schema and
the tracked JSONL representation.

## Diagnose slow or noisy Git maintenance

If ordinary Git commands print an automatic-cleanup warning, or `.git` has grown
unexpectedly, inspect the local object store first:

```bash
npm run doctor:git-storage
```

This diagnostic is read-only. It reports loose objects, pack count and size,
the configured automatic-maintenance thresholds, cruft-pack policy, and any
retained `.git/gc.log`. A non-repository directory reports `SKIP`; a healthy
checkout reports `PASS`; a failed maintenance log, disabled automatic cleanup,
too many loose objects or packs, more than 256 MiB of loose objects, or
Git-reported garbage reports `WARN` and exits with status 2. It never runs
`gc`, `repack`, `prune`, or `git config`.

Git normally decides when to pack new history by estimating the **number** of
loose objects. That can miss a smaller number of very large generated-file
versions. The project therefore adds the byte-based review threshold above and
reports a conservative amount of free working space for backup and packing.
The 256 MiB threshold is intentionally below the observed recurrence: after a
reviewed cleanup the complete Git store was about 196 MiB, while the later
count-based false `PASS` retained more than 500 MiB of loose objects by itself.
When the report says that headroom is unavailable, free space through a
different owner before attempting Git maintenance; do not delete files from
`.git/objects` by hand.

Large snapshot rewrites and rebases can create many valid but unreachable Git
objects. Git 2.40.1 normally starts automatic maintenance at about 6,700 loose
objects. In July 2026, this checkout had 15,462 loose objects using 1.41 GiB.
A full object scan found 15,713 objects unreachable even from reflogs, while
`.git/gc.log` showed that automatic cleanup had stopped. Commits and pulls then
repeatedly printed the same warning.

The reviewed recovery used **cruft packs**. They compress unreachable objects
into a separate pack with their original modification times, so recent recovery
data does not have to remain as thousands of loose files. The standard two-week
prune grace remained in place; `--prune=now` was not used.

Use this backup-first sequence only when no other Git process is writing to the
checkout:

1. Require a clean status. Record `HEAD`, refs, reflogs, stashes, and worktrees;
   create an all-refs `git bundle`; and make a raw copy-on-write clone or full
   copy of `.git` outside the checkout. `git bundle` alone does not contain
   reflogs or unreachable recovery objects.
2. Verify the bundle with `git bundle verify`. Compare the copied refs and
   reflogs with the checkout and run `git fsck --full --no-dangling` against the
   raw copy.
3. Trial the exact maintenance command against another disposable copy first.
   Confirm refs, reflogs, reachable objects, index, worktrees, stashes, and
   working-tree status are unchanged.
4. Enable cruft packs for this checkout and preserve every reflog entry during
   the one-time repair:

   ```bash
   git config --local gc.cruftPacks true
   git -c gc.reflogExpire=never -c gc.reflogExpireUnreachable=never \
     gc --cruft --prune=2.weeks.ago
   ```

5. Re-run the semantic comparisons and a full `git fsck`. Verify
   `git gc --auto` is now a quiet no-op and `.git/gc.log` is absent. Keep the raw
   backup until the repository changes, tracker export, pull, and push are all
   verified.

Do not delete files below `.git/objects` by hand. Do not use immediate pruning
(`git prune --expire=now`), and do not use `git gc --aggressive` for routine
recovery. The installed Git manual warns that immediate pruning raises
corruption risk when a writer is concurrent, while aggressive repacking costs
much more and is usually the wrong tradeoff without dedicated benchmarks.

## Formatting Haxe code

Use the pinned Haxe Formatter build. After installing npm dependencies and
Haxe 4.3.7 through Lix, run `npm run setup:formatter`.
The [local validation guide](FAST_LOCAL_VALIDATION.md#haxe-formatting) explains
the source pin, lexer performance repair, and artifact verification.

For files you just changed:

```bash
npm run format:hx:changed
npm run guard:hx-format:changed
```

For the repo-wide formatting guard:

```bash
npm run guard:hx-format
```

`npm run guard:hx-format` runs `scripts/lint/hx_format_guard.sh`. That shell
script is only the stable npm/CI entrypoint: it moves to the repo root and calls
`scripts/lint/hx-format-guard.js`.

The Node helper does not define its own style rules. It still delegates to
the pinned formatter with `--check`. It isolates files large enough to dominate one
formatter process, line-balances the remaining files, and feeds those deterministic
tasks to a bounded worker queue because Haxe Formatter does not provide a built-in
jobs flag. A free worker can start the next task without waiting for the slowest
file, while every tracked Haxe file is still checked exactly once. The default
`auto` mode caps at four concurrent formatter processes. Use
`HX_FORMAT_JOBS=1 npm run guard:hx-format` when you want serial debug output, or set
`HX_FORMAT_JOBS=<n>` to choose a specific concurrency limit.

For the fast-vs-full validation map, current-source `hxhx` build reuse, and
timeout helper policy, see:
`docs/01-getting-started/FAST_LOCAL_VALIDATION.md`

## Portable semantic-diff seed lane

Run the first shared family semantic-diff slice (repo-authored fixtures only):

```bash
npm run test:stdlib:semantic-diff:seed
```

Notes:

- Slice source: `test/portable/semantic_diff/corpus_v1.json` (`core_seed_v1`)
- Fixture contribution rules: `test/portable/semantic_diff/CONTRIBUTING.md`
- Deterministic typed generator smoke:
  - `npm run test:stdlib:semantic-diff:generator`
- Comparator + normalized-output smoke:
  - `npm run test:stdlib:semantic-diff:comparator`
- Minimizer + exporter smoke:
  - `npm run test:stdlib:semantic-diff:minimizer`
- CI lane driver (profile via env: `SEMANTIC_DIFF_PROFILE=pr|nightly`):
  - `npm run test:stdlib:semantic-diff:lane`
- CI scoped PR canary (`.github/workflows/semantic-diff.yml`):
  - runs only when scoped files change (`packages/reflaxe.ocaml/std/**`, `packages/reflaxe.ocaml/src/reflaxe/ocaml/runtimegen/**`, runtime-plan hooks in `OcamlCompiler.hx` / `OcamlRuntimeMode.hx`)
  - markers: `SEMANTIC_DIFF_LITE_SCOPE:RUN` then `SEMANTIC_DIFF_LITE:PASS`
  - artifact bundle: `semantic-diff-pr-artifacts`

## reflaxe.ocaml representation matrix

`reflaxe.ocaml` carries some Haxe values as native OCaml values and others as `Obj.t`. A value
that crosses from one kind of place to another may need a conversion. This matrix checks those
crossings directly. Each value type (for example `Int`, `Null<Bool>`, an enum, a class, or a
function) passes through each kind of boundary (for example a field, an argument, a generic
class, `Dynamic`, or a method value). The native result is compared with `haxe --interp`.

```bash
node scripts/reflaxe-ocaml/representation-matrix.js --jobs 3
node scripts/reflaxe-ocaml/representation-matrix.js --only null_bool --boundary dynamic_observed
```

- It writes `.tmp/representation-matrix/matrix.md` and `report.json`.
- A row that does not build is split into one program per cell, so one failure does not hide
  the others.
- A full run compiles many programs and takes about an hour on a loaded machine, so it is not
  part of the pull-request checks.
- The current result is in `scripts/reflaxe-ocaml/representation-matrix-baseline.md`. It is
  the acceptance measure for the typed conversion authority (`haxe_ocaml-9cqxj`).

## Cleanup after heavy runs

Long upstream/gate/bootstrap runs can leave sizeable temp/build artifacts.

From repo root:

```bash
npm run clean:dry-run
npm run clean
npm run clean:emergency:dry-run
npm run clean:emergency
npm run clean:tmp
npm run clean:deep
```

Bootstrap smoke failures now bundle compact diagnostics into `.artifacts/bootstrap-smoke-failures/`
by default instead of retaining the full `.tmp` build root. Set `HXHX_KEEP_TMP_ON_FAIL=1`
only when you explicitly need the entire failing temp tree.

If the disk is so full that normal cleanup cannot create its candidate list,
the emergency command can reclaim only stale, unprotected `.artifacts`
evidence without allocating that list. It explains recent, explicitly retained,
and live-PID-owned evidence before leaving it untouched.

Details and retention knobs (`HXHX_KEEP_LOGS`, `HXHX_LOG_DIR`) are documented in:
`docs/01-getting-started/CLEANUP_AND_CACHE_POLICY.md`

## Upstream Haxe acceptance gates (Haxe-in-Haxe path)

These are **not** part of `npm test` because they depend on:

- a local checkout of the upstream Haxe compiler repo
- extra toolchains / deps (`haxelib`, network for pinned libs, etc.)

Plain-English gate map:

- **Gate 1**: “core compatibility” — upstream unit macro suite.
- **Gate 2**: “bigger macro workflow” — upstream `runci` Macro target.
- **Gate 3**: “target matrix” — staged target workflows (`Macro`, `Js`, `Neko`, opt-in extras).

Mainstream compatibility quick command set:

```bash
npm run test:upstream:unit-macro-stage3-no-emit
npm run test:upstream:runci-macro-stage3-direct
npm run test:upstream:display-stage3-no-emit
npm run test:upstream:replacement-ready:strict
```

Macro runtime mode default/rollback for these lanes:

- default is `inproc` (no external macro-host spawn)
- emergency fallback is `external-host`

```bash
# Force fallback mode for triage if needed:
HXHX_MACRO_RUNTIME_MODE=external-host npm run test:upstream:unit-macro-stage3-no-emit
```

Gate 1 (unit macro suite) uses the upstream file:

- `tests/unit/compile-macro.hxml`

Run it via the `hxhx` harness:

```bash
bash scripts/vendor/fetch-haxe-upstream.sh
npm run test:upstream:unit-macro
```

Notes:

- Today `npm run test:upstream:unit-macro` is a **native/non-delegating bring-up rung**:
  it routes the upstream `compile-macro.hxml` through `hxhx --hxhx-stage3` to exercise
  resolver + typer + macro-host plumbing plus OCaml emit/build wiring without invoking a stage0 `haxe` binary.
  - The historical stage0-shim baseline remains available as:
    `npm run test:upstream:unit-macro-stage0`
  - CI cadence:
    - per-push/PR macro smoke in `.github/workflows/gate1-lite.yml` (`test:upstream:unit-macro-stage3-no-emit`)
    - weekly full Linux baseline in `.github/workflows/gate1.yml`, plus manual `workflow_dispatch` override (`run_upstream_unit_macro=true`).
  - Gate1 unit-macro rungs now fail fast across hosts (including macOS), and all Stage3 rungs (`no-emit`, `type-only`, `emit`) run with `HXHX_RESOLVE_IMPLICIT_PACKAGE_TYPES=1`.
  - The Stage3 `emit` rung fails on OCaml warning classes `20` (`ignored-extra-argument`), `21` (`nonreturning-statement`), and `26` (`unused-var`).
- By default, upstream gate runners look for `vendor/haxe`; override with `HAXE_UPSTREAM_DIR=/path/to/haxe`.
- “Replacement-ready” acceptance is defined in `docs/02-user-guide/HAXE_IN_HAXE_ACCEPTANCE.md:1`.
  That document also clarifies what we mean by “compile Haxe” and how Stage0→Stage2 bootstrapping works.

Gate 2 (runci Macro target) runs the upstream `tests/runci/targets/Macro.hx` suite:

```bash
bash scripts/vendor/fetch-haxe-upstream.sh
npm run test:upstream:runci-macro
```

Notes:

- The **full upstream Gate 2** run is not part of PR/push CI (it is network-heavy and relies on external toolchains).
  It runs weekly in `.github/workflows/gate2.yml` and remains manually triggerable via `workflow_dispatch` + `run_upstream_macro=true`.
- PR/push CI gets a lightweight Gate 2 signal from `.github/workflows/gate2-lite.yml` (fast workloads via `npm run test:workloads`).
- Host toolchain requirements and macOS sys-stage caveats are documented in `docs/02-user-guide/HAXE_IN_HAXE_ACCEPTANCE.md:1`.
- Debugging: set `HXHX_GATE2_MISC_FILTER=<pattern>` to run only a subset of `tests/misc` fixtures.
- By default this uses a **non-delegating** Gate 2 mode (`HXHX_GATE2_MODE=stage3_no_emit_direct`): it runs the same stage
  sequence as upstream runci Macro, but routes every `haxe` invocation through `hxhx --hxhx-stage3 --hxhx-no-emit`.
  - To run the historical “stage0 shim” harness instead, set `HXHX_GATE2_MODE=stage0_shim`.
  - `HXHX_GATE2_MODE=stage3_emit_runner` is an experimental rung: it tries to compile+run the upstream RunCi runner under the
    Stage3 bootstrap emitter (intended to run upstream `tests/RunCi.hx` unmodified once Stage3 is ready).
    - This runner now defaults to bootstrap snapshots for faster iteration.
    - This runner treats OCaml warning classes `20` (`ignored-extra-argument`), `21` (`nonreturning-statement`), and `26` (`unused-var`) as hard failures.
    - Set `HXHX_FORCE_STAGE0=1` if you explicitly want to rebuild `hxhx` from source before running it.
    - Timeout/heartbeat knobs:
      - `HXHX_GATE2_RUNCI_TIMEOUT_SEC` (default `600`; set `0` to disable timeout)
      - `HXHX_GATE2_RUNCI_HEARTBEAT_SEC` (default `20`; set `0` to disable heartbeat lines)
      - Heartbeat line format: `gate2_stage3_emit_runner_heartbeat elapsed=<sec>s subinvocations=<n> last="<command>"`
      - Gate2 summary now prints `subinvocations=<n>` and `last_subinvocation=<cmd>` for direct/runner modes.
- `HXHX_GATE2_MODE=stage3_emit_runner_minimal` is a bring-up rung that patches `tests/RunCi.hx` *in the temporary worktree*
  to a minimal harness so we can at least prove sub-invocation spawning.
- `HXHX_GATE2_MACRO_STOP_AFTER=<stage>` (direct mode only) stops the Macro sequence after a named stage and prints explicit markers.
  - Supported: `unit`, `display`, `sourcemaps`, `nullsafety`, `misc`, `resolution`, `sys`, `compiler_loops`, `threads`, `party`.
  - Useful for targeted iteration without running the full Gate2 matrix.

Focused display rung (non-delegating, direct Macro sequence up to display):

```bash
bash scripts/vendor/fetch-haxe-upstream.sh
npm run test:upstream:runci-macro-stage3-display
```

Success markers:
- `macro_stage=display status=ok`
- `gate2_display_stage=ok`
- `gate2_stage3_no_emit_direct=ok stop_after=display`

Notes:
- This focused rung sets `HXHX_GATE2_SKIP_UNIT=1` so it can isolate display semantics
  without being blocked by unrelated `tests/unit` bring-up gaps.
- The focused display rung is fail-fast (no Darwin-specific retry/skip fallback path).
- Current baseline (2026-02-21): `unsupported_exprs_total=0`, `unsupported_files=0`.

### Bootstrap stage map (quick reference)

Use this when you want the repo to function as a compiler-bootstrap example:

- Plain-language self-hosting status/checklist (includes a pass/partial/not-yet matrix):
  - `docs/01-getting-started/HXHX_SELF_HOSTING_CHECKLIST.md`

- Stage0-free native refresh prototype:
  - Command: `npm run hxhx:probe:stage0-free-refresh`
  - Scope: builds `hxhx` from committed snapshots with `HXHX_FORBID_STAGE0=1`, then runs Stage3
    `--hxhx-no-run` on the repo-owned `demo.A` fixture.
  - Scaling probe: set `HXHX_STAGE0_FREE_REFRESH_SCOPE=hxhx-type-only` to target the real
    `packages/hxhx/src` + `packages/hxhx-core/src` graph in Stage3 type-only mode without writing
    `packages/hxhx/bootstrap_out`.
  - Full-emission dry-run: set `HXHX_STAGE0_FREE_REFRESH_SCOPE=hxhx-full-emit` to run the same
    real source graph through Stage3 full-body emit/build without promoting snapshots.
  - Timeout guard: `HXHX_STAGE0_FREE_REFRESH_STAGE3_TIMEOUT_SEC` bounds the Stage3 probe
    (defaults: demo `120`, hxhx type-only `900`, hxhx full-emit `1800`; set `0` to disable).
  - Output: `.tmp/stage0-free-bootstrap-refresh-probe/summary.txt`
  - Artifact hygiene: the probe removes the temporary `hxhx` bootstrap build and Stage3 compiled
    byproducts by default; set `HXHX_STAGE0_FREE_REFRESH_KEEP_BUILD=1` or
    `HXHX_STAGE0_FREE_REFRESH_KEEP_DUNE_BUILD=1` only when you need local diagnostics.

- Full 1.0 performance policy:
  - Policy doc: `docs/00-project/FULL1_PERF_PARITY_POLICY.md`
  - Guard: `npm run guard:full1-perf-policy`
  - Contract marker: `FULL1_PERF_POLICY:PASS`
  - Measured evidence marker: `FULL1_PERF_PARITY:PASS`
  - Boundary: Full 1.0 performance evidence compares stage0-free `hxhx` runtime lanes against
    upstream Haxe 4.3.7. Stage0 bootstrap regeneration memory is maintenance-only evidence.

- **Stage0**: external `haxe` compiles repo Haxe sources to OCaml.
  - Main maintainer command: `bash scripts/hxhx/regenerate-hxhx-bootstrap.sh`
  - Stage0 haxe binary selection policy (regen lane):
    - default: `HXHX_BOOTSTRAP_STAGE0_HAXE_POLICY=prefer-native`
    - optional strict mode: `HXHX_BOOTSTRAP_STAGE0_HAXE_POLICY=require-native`
    - wrapper baseline mode: `HXHX_BOOTSTRAP_STAGE0_HAXE_POLICY=warn`
    - explicit native candidate override: `HXHX_STAGE0_NATIVE_HAXE_BIN=/abs/path/to/haxe`
    - optional lower-memory compile knob: `HXHX_STAGE0_NO_OPT=1` (adds `--no-opt`)
    - optional lower-memory compile knob: `HXHX_STAGE0_NO_INLINE=1` (adds `--no-inline`)
    - optional OCaml GC tuning for stage0 process: `HXHX_STAGE0_OCAMLRUNPARAM=s=4M`
  - Regen report JSON (`--report-json`) includes deterministic selection fields:
    - `haxe_bin_requested`, `haxe_bin_resolved`, `haxe_bin_mode`, `haxe_bin_policy`, `haxe_bin_switched`
    - `stage0_disable_prepasses`, `stage0_no_opt`, `stage0_no_inline`, `stage0_no_expr_macros`, `stage0_no_external_macro_host`, `stage0_no_stage3`, `stage0_no_internal_tools`, `stage0_no_display`, `stage0_ocaml_only`, `stage0_no_line_directives`, `stage0_ocamlrunparam`
    - `stage0_observability.heartbeat_peak_rss_mb`, `stage0_observability.heartbeat_peak_tree_rss_mb`, and `stage0_observability.heartbeat_trace_file` (plus heartbeat samples/interval)
    - `stage0_observability.heartbeat_peak_tree_cpu_pct` sums unique observed client/server PIDs at each sample, then reports the largest sample.
    - The heartbeat trace and its summary distinguish the attached client from the observed server worker. See [resource field meanings](../00-project/STAGE0_POLICY.md#read-client-and-server-resource-reports).
    - watchdog configuration and outcome: `stall_timeout_seconds`, `hard_timeout_seconds`,
      `progress_poll_seconds`, `timeout_kind`, `timeout_elapsed_seconds`,
      `last_progress_elapsed_seconds`, `last_progress_reason`, and `timeout_cleanup`
  - Selection-only probe (no emit/copy/verify): `bash scripts/hxhx/regenerate-hxhx-bootstrap.sh --stage0-selection-only`
  - Self-compile check (emit only): `npm run hxhx:check:reflaxe-self-compile`
    - What it answers: does `reflaxe.ocaml` still accept every `hxhx` source file? Most CI jobs
      build `hxhx` from the committed `packages/hxhx/bootstrap_out` snapshot, so they cannot see
      `hxhx` code that `reflaxe.ocaml` would reject. PR #116 merged such code (a `.get` call on a
      `Null<Map<String, String>>` field), and the next bootstrap regeneration failed after 34
      minutes with `[ocaml-imap-interface:missing-conversion]`.
    - What it runs: `regenerate-hxhx-bootstrap.sh --emit-only --emit-build`. This is the same
      stage0 emit as a regeneration: Haxe types all of `hxhx`, then `reflaxe.ocaml` lowers and
      prints every class into `packages/hxhx/out`. It then runs `dune build ./out.bc` on that
      output, because the emit cannot see OCaml type errors in the generated compiler (PR #168
      broke regeneration that way). It does not change `bootstrap_out` or the regen fingerprint.
      It prints `HXHX_REFLAXE_SELF_COMPILE_BUILD:PASS` and `HXHX_REFLAXE_SELF_COMPILE:PASS` on
      success. It needs `dune` and an OCaml 5 compiler on the path.
    - Cost: about an hour and about 10 GB of memory on a GitHub-hosted runner. Typing takes about
      4 minutes; the OCaml build about 80 seconds; the rest is per-class lowering. Run it locally only when no other heavy stage0
      build is running.
    - In CI: the `hxhx self-compile through reflaxe.ocaml` job in `CI / Core PR Checks` runs it
      for every Q2-or-higher change, beside the test shards, and the `Tests` aggregate requires it.
      On failure, the `reflaxe-self-compile-<commit>` artifact keeps the stage0 log tail and the
      per-class progress log, which names the class that was being lowered.
  - Wrapper-vs-native benchmark utility (policy compare + RSS summary):
    - `HXHX_BOOTSTRAP_BENCH_SCENARIOS=warm HXHX_BOOTSTRAP_BENCH_DUNE_JOBS=auto,2,4 HXHX_BOOTSTRAP_BENCH_COMPARE_STAGE0_POLICIES=1 npm run hxhx:bench:bootstrap-regen`
    - Set `upload_snapshot=1` in the manual `Utility / Bootstrap Regen Benchmark` workflow to upload the generated `packages/hxhx/bootstrap_out` tree.
    - The workflow keeps that snapshot for 14 days. Use it only to review or recover the exact source-generated output from that run.
    - Set `stage0_failfast_secs` when the complete source graph needs more than the default 3,600-second emit limit.
    - The benchmark report remains the timing and provenance record.
    - `warm` reuses generated output, not compiler-server state: every measured sample gets a fresh server matched to the selected upstream-Haxe wrapper/direct-binary policy.
    - Both policy labels still describe upstream Haxe stage0; neither is native `hxhx`. The peak-RSS column now describes the observed focus process, including an owned server worker. It is not total job memory.
    - Bootstrap regeneration asks Reflaxe to keep its generated-file metadata ID at zero. That ID is normally only a compile counter; fixing it at zero prevents two otherwise identical snapshot refreshes from looking different.
    - The benchmark report lists every changed path under `packages/hxhx/bootstrap_out`, including untracked generated files, with before/after SHA-256 digests. This makes it clear whether the committed snapshot is behind the Haxe source or the generator itself is changing unpredictably.
    - include compile knobs in benchmark runs:
      `HXHX_BOOTSTRAP_BENCH_STAGE0_NO_OPT=1`, `HXHX_BOOTSTRAP_BENCH_STAGE0_NO_INLINE=1`, `HXHX_BOOTSTRAP_BENCH_STAGE0_DISABLE_PREPASSES=1`, and/or `HXHX_BOOTSTRAP_BENCH_STAGE0_OCAMLRUNPARAM=s=4M`
    - benchmark evidence artifact (local + CI-like worker/policy matrix):
      `docs/benchmarks/STAGE0_BOOTSTRAP_THROUGHPUT_2026_03_05.md`
    - stage0 memory knob matrix evidence (native lane probe family):
      `docs/benchmarks/STAGE0_MEMORY_KNOB_MATRIX_2026_03_05.md`
  - Stage0 contributor profiling helper (telemetry + summary):
    - `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20`
    - Before regeneration begins, the profiler runs the same local-capacity preflight as other heavyweight gates. Saturated local runs stop with retryable exit code `75`; use `--capacity-policy warn` to retain a warning-only sample or `--capacity-policy off` only when deliberately accepting contaminated timing conditions.
    - optional OCaml runtime tuning: `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20 --ocamlrunparam s=4M`
    - optional Stage3 expression-macro graph trimming: `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20 --no-expr-macros`
    - optional external macro-host runtime-path trimming: `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20 --no-external-macro-host`
    - optional Stage3 native-lane path trimming: `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20 --no-stage3`
    - optional internal bring-up CLI path trimming (profiling-only lane): `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20 --no-internal-tools`
    - optional Stage3 display synthesis path trimming (profiling-only lane): `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20 --no-display`
    - optional stage0 compile-graph minimization (OCaml-only backend graph): `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20 --ocaml-only`
    - optional generated-output metadata trimming: `npm run hxhx:profile:stage0-regen -- --failfast 65 --heartbeat 20 --no-line-directives`
    - repeated baseline-vs-mitigation memory A/B runner:
      `npm run hxhx:profile:stage0-regen-ab -- --reps 3 --failfast 120 --mitigation-args "--disable-prepasses"`
    - The parser extraction comparisons are retired. The profiler rejects `--no-parser-scan-extract` and `--no-native-decode-extract`. Both duplicate implementations are gone. See [the stage0 policy](../00-project/STAGE0_POLICY.md) for the current parser ownership and historical measurement limits.
    - optional parity gate for equivalent baseline/mitigation outcomes (exit code `4` on mismatch):
      `npm run hxhx:profile:stage0-regen-ab -- --reps 3 --failfast 120 --mitigation-args "--disable-prepasses" --parity-mode status-exit --require-status-parity`
    - enforce a reduction threshold in CI/local scripts (exit code 3 on miss):
      `npm run hxhx:profile:stage0-regen-ab -- --reps 3 --failfast 120 --mitigation-args "--disable-prepasses" --min-reduction-pct 20 --reduction-metric median`
    - emits `.hxhx/profile/stage0-regen/<timestamp>/summary.txt` with top class contributors (`peak_rss_source=report|stdout_fallback`, `peak_tree_rss_mb`, and heartbeat trace path).
    - emits `.hxhx/profile/stage0-regen/<timestamp>/stage0_heartbeat_trace.jsonl` with compact driver-side samples for runs that do not reach Reflaxe progress hooks.
    - emits `.hxhx/profile/stage0-regen/<timestamp>/heartbeat_summary.json` with sample count, invalid lines, elapsed/log growth, peak focus RSS, peak process-tree RSS, and top samples from the heartbeat trace.
    - emits `.hxhx/profile/stage0-regen/<timestamp>/progress_summary.json` for deterministic class/checkpoint aggregation.
    - emits `.hxhx/profile/stage0-regen/<timestamp>/capacity_report.json` so every timing sample records whether host capacity passed, warned, or was explicitly disabled.
    - `--out-dir` accepts relative or absolute paths. The runner resolves the path before its nested build changes directories and rejects a successful run when the required progress telemetry is missing, so an incomplete measurement cannot look green.
    - summarize any existing progress log: `node scripts/hxhx/summarize-stage0-progress.js --input <reflaxe_ocaml_progress.log> --top 15 --json-out <out.json>`
    - summarize any existing heartbeat trace: `npm run hxhx:profile:stage0-heartbeat-summary -- --input <stage0_heartbeat_trace.jsonl> --top 10 --json-out <out.json>`
    - compare multiple run summaries: `npm run hxhx:profile:stage0-compare -- --summary-dir <run1> --summary-dir <run2> --summary-dir <run3> --min-presence 2 --sort median --json-out <compare.json>`
    - print baseline-vs-latest regression table from latest N summaries: `npm run hxhx:profile:stage0-hotspot-baseline -- --root .hxhx/profile/stage0-regen --samples 5 --min-presence 2 --sort median --json-out .hxhx/profile/stage0-regen/compare.latest.json`
  - Script preflight checks for stale `haxe --wait` / `--server-connect` processes before emit.
    - Detection checks the process executable as well as its arguments. A shell or test command that merely
      mentions `haxe --wait` is not treated as a server and is never signalled by global cleanup.
    - Opt-in safe cleanup (repo-owned only): `bash scripts/hxhx/regenerate-hxhx-bootstrap.sh --kill-repo-server`
    - Opt-in global cleanup (unsafe): `bash scripts/hxhx/regenerate-hxhx-bootstrap.sh --kill-all-haxe-servers`
  - Repo-owned server process-lifecycle diagnostics:
    - Direct helper: `bash scripts/hxhx/haxe-server.sh start|status|owned-pids|stop`
    - The helper records the launcher and descendants with stable process-start identities. `stop`, failed startup, launcher exit, and interrupted startup terminate the complete recorded tree, including a native Haxe child whose Node/Lix wrapper used a different internal port.
    - `owned-pids` also saves identities for newly observed descendants before returning them.
      This keeps those children stoppable after their launcher exits.
    - `start`, `stop`, and `owned-pids` serialize changes with `flock` on Linux or `lockf` on macOS.
      Lock acquisition waits at most 15 seconds. The kernel releases the lock when the helper exits.
      The server does not inherit it. The retained `haxe-server.lock` file does not indicate a running server.
    - `npm run test:hxhx:haxe-server-identity` includes a deterministic late-child regression and a concurrent observation/stop check.
      It also interrupts startup before PID publication, before the first process-tree snapshot, and during readiness checks.
      Each interruption must remove owned processes and saved state while preserving an unrelated server on the same port.
    - Warm Reflaxe generation through `--use-repo-server` is temporarily blocked
      because a measured cached request lost complete target-wide state. See
      `docs/01-getting-started/COMPILATION_SERVER.md`.
  - Optional skip-if-unchanged:
    - `bash scripts/hxhx/regenerate-hxhx-bootstrap.sh --skip-if-unchanged --incremental --no-verify`
    - Regeneration reads every selected input again before it compares the saved fingerprint.
      Checksum batches contain at most 128 paths and about 16 KiB of path arguments.
      Batching preserves the input order and digest format. A failed checksum stops regeneration.
    - `npm run test:hxhx:bootstrap-fingerprint` verifies the complete manifest, all 24 configuration fields,
      file changes, both installed checksum tools, and the real skip/force branches with a fake compiler.
  - Faster local iteration (reuse previous emit output + skip verify):
    - `bash scripts/hxhx/regenerate-hxhx-bootstrap.sh --fast`
    - Equivalent env knobs:
      - `HXHX_BOOTSTRAP_CLEAN_OUT=0` (incremental emit)
      - `HXHX_BOOTSTRAP_VERIFY=0` (skip snapshot verify)
  - If heartbeat is disabled (`HXHX_STAGE0_HEARTBEAT=0`), optional diagnostics are available via
    `HXHX_STAGE0_DIAG_EVERY=<seconds>` (or `--diag-every <seconds>`).
  - Stage0 emit has two different safety limits. This watchdog exists because a full bootstrap can
    be silent for more than 15 minutes while still doing useful compiler work. A single elapsed-time
    limit used to mistake that healthy work for a hang, while removing the limit entirely would let
    a genuinely stuck process consume a runner indefinitely.
    - `HXHX_STAGE0_STALL_TIMEOUT_SECS=900` stops a compiler only after 15 minutes with no
      observed CPU-time change, log growth, or process-tree change. A quiet compiler that is
      still using CPU is therefore allowed to finish. “CPU-time change” means the operating system's
      accumulated CPU time increased; a process does not have to remain at a particular instantaneous
      CPU percentage.
    - `HXHX_STAGE0_FAILFAST_SECS=3600` is the absolute one-hour ceiling. It still stops a
      compiler that keeps using CPU forever. Existing profiling commands that set
      `HXHX_STAGE0_FAILFAST_SECS` retain their absolute-duration meaning.
    - `HXHX_STAGE0_PROGRESS_POLL_SECS=5` controls how often the script checks those progress
      signals. Both timeout paths report which limit fired, the last observed progress, the
      process identity, and whether the complete process tree was stopped.
    - Set either timeout to `0` only when deliberately disabling that limit. Disabling the stall
      limit does not disable the absolute limit, and disabling the absolute limit does not disable
      stall detection.
  - Example: allow up to 10 quiet minutes, retain a 30-minute absolute ceiling, and preserve the
    result as a machine-readable report:

    ```bash
    HXHX_STAGE0_STALL_TIMEOUT_SECS=600 \
    HXHX_STAGE0_FAILFAST_SECS=1800 \
      bash scripts/hxhx/regenerate-hxhx-bootstrap.sh \
        --full --force \
        --report-json .tmp/bootstrap-report.json
    ```

    A timeout exits with status `124`. The report distinguishes `timeout_kind: "stall"` from
    `timeout_kind: "hard"`, records elapsed time and the last progress reason, and records whether
    descendant cleanup completed. This makes a real hang distinguishable from a slow successful
    compile in local logs and CI evidence.
  - With `--use-repo-server`, the watchdog also observes the server PIDs that
    `haxe-server.sh owned-pids` verifies. Server CPU and memory therefore count as the work of the
    connected request. The report sets `connected_server_observed` when those PIDs were present.
    A manual `--connect` endpoint has no repository ownership record, so the watchdog does not
    inspect or stop it.
  - A connected timeout stops both the client and the exact repository-owned server. This rule also
    applies with `--keep-repo-server`, because the script cannot safely detach a timed-out request
    from the single server. A normal success or compiler error still follows the requested keep
    policy.
  - Implementation ownership:
    - `scripts/hxhx/regenerate-hxhx-bootstrap.sh` owns configuration, starts and waits for Haxe,
      supplies verified server PIDs, prints heartbeat diagnostics, stops an owned server after a
      timeout, and writes the final report.
    - `scripts/hxhx/stage0-process-watchdog.sh` owns progress observation and client-tree cleanup. It
      takes one fixed process-table snapshot per observation so monitoring a busy compiler cannot
      itself become an unbounded process walk.
    - `scripts/ci/bootstrap-regen-watchdog-fixture-test.sh` checks a silent CPU-active compiler, a
      stalled compiler with descendants, the absolute ceiling, cleanup, reports, and a high-fan-out
      process tree.
    - `scripts/ci/bootstrap-regen-server-lifecycle-fixture-test.sh` checks busy and idle connected
      servers, combined memory telemetry, exact owned-server cleanup, and keep-alive behavior.
- **Stage1**: build `hxhx` from committed bootstrap snapshot (`out.bc` / native fallback).
  - Command: `bash scripts/hxhx/build-hxhx.sh`
  - Autocreated `.tmp/hxhx-bootstrap-build.*` workdirs are pruned on later runs; tune with `HXHX_BOOTSTRAP_BUILD_RETAIN=<n>` or disable with `HXHX_BOOTSTRAP_BUILD_PRUNE=0`.
  - Stage0 source lane server reuse is an explicit supported option when
    `HXHX_FORCE_STAGE0=1`: set `HAXE_CONNECT=<port>` for a user-owned local
    Haxe 4.3.7 server, or set `HXHX_STAGE0_USE_REPO_SERVER=1` for the
    repository-owned helper. Omit both for the fresh-process default and clean
    comparison.
  - `npm run test:reflaxe-ocaml:complete-program-server` compares complete
    generated trees and executable behavior across the real clean/warm edit
    matrix. `npm run test:hxhx:reflaxe-server-routing` separately checks that
    the stage0 build forwards the explicit endpoint without a hidden override.
  - Observability knobs: `HXHX_BOOTSTRAP_HEARTBEAT=20` (default; set `0` to disable) and `HXHX_BOOTSTRAP_BUILD_TIMEOUT_SECS=0` (optional timeout).
  - Dune worker knob: `HXHX_DUNE_JOBS=auto|<N>` (defaults to `auto`; set `HXHX_DUNE_JOBS=4` for a fixed worker cap when tuning memory/throughput).
- **Stage2**: stage1 builds stage2; compare behavior/codegen stability.
  - Command: `npm run test:upstream:stage2`
- **Gate checks**: validate against upstream behavior oracles.
  - Gate1: `npm run test:upstream:unit-macro`
  - Gate2: `npm run test:upstream:runci-macro`
  - Display end-to-end smoke: `npm run test:upstream:display-stage3-emit-run-smoke`

Dedicated display smoke rung (non-delegating Stage3 no-emit):

```bash
bash scripts/vendor/fetch-haxe-upstream.sh
npm run test:upstream:display-stage3-no-emit
```

Notes:

- This validates `--display <file@mode>` request handling directly through `hxhx --hxhx-stage3 --hxhx-no-emit`.
- It also includes a `--wait stdio` framed-protocol smoke check (non-delegating server lifecycle).
- It intentionally does **not** require full upstream display semantic parity yet.
- Socket server/client protocol regression coverage lives in `npm run test:hxhx-targets`
- Source, exact module-lookup, and parser cache invalidation coverage lives in
  `npm run test:m14:compilation-server-source-cache`. It includes same-byte
  rewrites, A-to-B-to-A edits, failed requests, reset, changed defines,
  class-path shadowing, cancellation, parser-tree mutation, exact-key boundary
  checks, and eviction. The public native client fixture also prints direct,
  cold, warm, stability, and post-reset request timings as report-only evidence.
- Stage3 receiver-call over-application regression (`other.add(n)` should not become `add (this_) (other) (n)`) is covered by `npm run test:m14:hih-emitter-receiver-call` (source-level, no Stage0 rebuild needed).
- Backend registry descriptor/selection regression coverage is in `npm run test:m14:backend-registry`.
- Neko native backend smoke coverage is in `npm run test:m14:neko-native-backend-smoke`.
- `npm run test:m14:neko-typed-local-projection` includes native String construction with the real Neko standard library.
  The fixture compares both output layouts with upstream Haxe. It checks argument effects and an ordinary qualified class also named `String`.
  The core String constructor must use its native primitive without emitting an unused object implementation.
- The same Neko group covers inherited construction, field order, default arguments, virtual calls, and receiver identity across three class levels.
  It also loads the real `haxe.ValueException` provider and checks its inherited message and `unwrap()` result in both output layouts.
- Neko standard-library selection coverage is in `npm run test:m14:neko-standard-library-paths`.
  It checks that project sources take precedence, then Neko implementations in `std/neko/_std`, then common declarations in `std`.
  For example, ordinary Neko lookup selects `std/neko/_std/haxe/Exception.hx` before `std/haxe/Exception.hx`.
  The test also checks that the last explicit `-cp` wins and that other targets exclude the Neko directory.
  This test proves source selection. Complete exception compilation and runtime behavior require separate coverage.
- HashLink native backend boundary smoke coverage is in `npm run test:m14:hashlink-native-backend-smoke`.
- OCaml target-core wrapper wiring regression coverage is in `npm run test:m14:target-core-wiring`.
- JS target-core wrapper wiring regression coverage is in `npm run test:m14:js-target-core-wiring`.
- Statement-level parser coverage for try/catch + throw is in `npm run test:m14:hih-try-throw-stmt`.
- `npm run test:m14:neko-startup-try` compiles and runs successful and caught-failure try expressions, including local and static-field assignments.
  `npm run test:m14:typed-body-boundary` checks that assignment operands retain their calls, result types, and source lines without opaque executable syntax.
  The startup command also compares stack primitives with upstream Haxe in both Neko output layouts. It preserves ordinary class-member calls and rejects invalid primitive argument counts.
  The same runtime fixture checks calls to later functions, mutual recursion, and constructor references across generated definitions.
- Module declaration coverage is in `npm run test:m14:hih-module-type-declaration-skip`.
  It checks final class modifiers, class metadata, and module-level final fields, plus complete typedef, enum, and abstract declaration boundaries.
- `npm run test:m14:hih-expr-text-parser` also checks dollar-prefixed expressions through the complete module parser.
  Ordinary expressions retain Neko primitive names such as `$new`. Inside macro quotations, dollar expressions insert an existing expression into the quoted syntax.
  The parser restores this context across nested quotations and rejects braced reification outside a quotation.
- JS statement lowering coverage for try/catch + throw is in `npm run test:m14:js-stmt-try-throw`.
- JS statement multi-catch dispatch lowering coverage is in `npm run test:m14:js-stmt-multi-catch`.
- JS expression lowering regressions are covered by `npm run test:m14:js-expr-new-array` and
  `npm run test:m14:js-expr-range` and `npm run test:m14:js-expr-array-comprehension` and
  `npm run test:m14:js-expr-switch`.
- `npm run test:hxhx-targets` validates runtime delegation guard behavior when the current
  `hxhx` binary exposes `HXHX_FORBID_STAGE0` shim enforcement.
- For quicker local reruns after a successful build, you can reuse an existing binary:
  `HXHX_BIN=packages/hxhx/out/_build/default/out.bc npm run test:hxhx-targets`.
- `npm run test:hxhx-targets` defaults to stage0 lane builds (`HXHX_FORCE_STAGE0=1`);
  set `HXHX_FORCE_STAGE0=0` to run against stage0-free bootstrap snapshots.
- Stage0 build-lane observability defaults:
  - default heartbeat is bounded (`HXHX_STAGE0_HEARTBEAT=30`)
  - default failfast is bounded (`HXHX_STAGE0_FAILFAST_SECS=7200`)
  - optional RSS guard (`HXHX_STAGE0_MAX_RSS_MB=<limit>`) hard-stops runaway stage0 builds.
  - optional lower-memory compile mode (`HXHX_STAGE0_NO_INLINE=1`) adds `--no-inline` to stage0 source builds.
  - override defaults for this test lane with:
    - `HXHX_TARGETS_STAGE0_HEARTBEAT_DEFAULT=<sec>`
    - `HXHX_TARGETS_STAGE0_FAILFAST_DEFAULT=<sec>`
- CI split for stability:
  - `Stage0-free smoke` runs `bash scripts/hxhx/check-stage0-policy.sh release`
    (runtime delegation guard + macro-host selftest + dist stage0 policy check).
  - `Tests` runs `npm run test:hxhx-targets` with `HXHX_FORCE_STAGE0=0` (stage0-free bootstrap path).
  - `Gate 1 Lite` workflow (`.github/workflows/gate1-lite.yml`) runs the upstream macro smoke rung (`test:upstream:unit-macro-stage3-no-emit`) on every push/PR.
  - `Gate 2 Lite` workflow (`.github/workflows/gate2-lite.yml`) runs fast workloads on every push/PR.
  - `Plugin matrix (strict)` job in `.github/workflows/ci.yml` runs `npm run test:plugins:strict-matrix`
    on every push/PR:
    - native backend plugin build smoke (`npm run test:hxhx:native-plugin-build-smoke`) producing native plugin artifact (`.cmxs`/`.cma`) + manifest
    - plugin init scaffold smoke (`npm run test:hxhx:plugin-init-scaffold-smoke`) proving one-command generated scaffolds stay buildable through `hxhx plugin build` / `hxhx plugin test`
    - promotion backend smoke (`npm run test:hxhx:promotion-backend-smoke`) proving promoted provider flow emits a native plugin artifact and compiles/runs through Stage3 backend selection
    - promotion eval smoke (`npm run test:hxhx:promotion-eval-smoke`) proving generated eval adapter artifacts load through `eval.vm.Context.loadPlugin`
      (if local `haxe` and local OCaml toolchain ABI differ, the smoke emits `PROMOTION_EVAL_SMOKE:SKIP_HOST_ABI` and keeps the lane non-blocking)
    - macro-module dynlink smoke (`npm run test:hxhx:macro-module-dynlink-smoke`) proving a native macro module that registers a
      macro declaration (plugin ABI version 2) loads via Stage4 RPC (`macro.loadNativeModule`), with a negative diagnostic for
      plugin-ID mismatch; project macro bodies run in-process (`npm run test:macro-runtime:project-module`, which needs a
      native hxhx built from the current sources, for example
      `HXHX_FORCE_STAGE0=1 HXHX_STAGE0_OCAML_BUILD=native bash scripts/hxhx/build-hxhx.sh`, passed as `HXHX_BIN`, plus
      `HXHX_MACRO_HOST_EXE` from `bash scripts/hxhx/build-hxhx-macro-host.sh`; hxhx builds, caches, and rebuilds the
      plugin by itself, and the focused interpreter checks are `npm run test:m14:project-macro-plugin-cache`,
      `npm run test:m14:macro-compilation-context`, `npm run test:m14:macro-reification-lowering` (quotations lower to
      ordinary `haxe.macro.Expr` construction) and `npm run test:m14:project-macro-reification` (a macro written with
      reification builds as a plugin and computes upstream's expression natively))
    - native backend plugin runtime smoke (`npm run test:hxhx:native-plugin-runtime-smoke`) for load + emit + run + negative diagnostics
      (required in strict plugin matrix; runs `.cma` artifact when `HXHX_BIN` is bytecode and `.cmxs` when native)
    - macro-library smoke (`reflaxe.ocaml` build fixture + Stage3 `--library` activation from `haxe_libraries/*.hxml`)
    - eval.vm plugin API smoke (`eval.vm.Context.loadPlugin`)
    - Stage3 plugin fixture (`hxhxmacros.PluginFixtureMacros.init()`) with hook/classpath/module emission checks.
  - external official plugin-hosted proof lane (manual/non-required):
    - `npm run test:hxhx:reflaxe-elixir-todo-pilot`
    - fetches external todo-app Haxe sources, promotes a native plugin artifact, and compiles/runs a deterministic marker sample through Stage3 backend selection.
    - this is the current official native `hxhx` surface for external `reflaxe-elixir` pressure testing.
    - local runs clean temporary build output by default; set `HXHX_PILOT_ARTIFACT_DIR=.artifacts/xbnp/reflaxe-elixir-todo-pilot/manual` to retain the small evidence bundle
    - the scheduled/manual GitHub lane uploads `reflaxe-elixir-promotion-native-<run-id>` with `reflaxe-elixir-promotion-native.summary.json`, promotion checksums, compile log, and node output
    - detailed guide: `docs/01-getting-started/REFLAXE_ELIXIR_TODO_PROMOTION_PILOT.md`
  - external repo-harness verifier (manual/non-required):
    - `npm run test:hxhx:reflaxe-elixir-native-verify`
    - runs upstream-vs-native verification against the real `vendor/reflaxe-elixir` harness entrypoints and writes retained evidence under `.artifacts/pybm/reflaxe-elixir-native-verify/<run-id>/`
    - this runner is currently a diagnostic baseline for raw source-based `hxhx-as-haxe` workflows, not the official native promotion contract
    - the official native contract for external `reflaxe-elixir` pressure tests is the promoted host-adapter/plugin path documented in `docs/01-getting-started/REFLAXE_ELIXIR_TODO_PROMOTION_PILOT.md`
    - summary JSON now separates those lanes explicitly:
      - `proof.officialNativePath`
      - `proof.diagnosticSourceHostBaseline`
    - supports lane narrowing with `PYBM_LANES=<csv>`; useful first lanes are:
      - `ci-guards`
      - `runtime-smoke`
      - `todo-build-tests`
      - `todo-mix-test`
      - `qa-sentinel`
    - current verifier artifacts include:
      - `ci-guards`: `.artifacts/pybm/reflaxe-elixir-native-verify/20260320-015843/reflaxe-elixir-native-verify.summary.json`
      - `npm-test`: `.artifacts/pybm/reflaxe-elixir-native-verify/20260319-172613/reflaxe-elixir-native-verify.summary.json`
      - `qa-sentinel`: `.artifacts/pybm/reflaxe-elixir-native-verify/20260318-220339/reflaxe-elixir-native-verify.summary.json`
      - `todo-mix-test`: `.artifacts/pybm/reflaxe-elixir-native-verify/20260320-015723/reflaxe-elixir-native-verify.summary.json`
      - `todo-build-tests`: `.artifacts/pybm/reflaxe-elixir-native-verify/20260318-220548/reflaxe-elixir-native-verify.summary.json`
    - current official native promoted path result:
      - `proof.officialNativePath.status = pass`
      - the promoted host-adapter/plugin path compiles, selects `provider/js-native-wrapper`, and the todo pilot runtime passes
    - current diagnostic source-host split:
      - `ci-guards`: upstream and native both pass
      - `npm-test`: upstream now passes after verifier Mix preflight; native source-host baseline classifies as `native_source_target_unimplemented`
      - `todo-mix-test`: upstream now passes after verifier Mix preflight; native source-host baseline classifies as `no_target_selected`
      - `todo-build-tests`: upstream passes; native source-host baseline classifies as `no_target_selected`
      - `qa-sentinel`: upstream passes; native source-host baseline classifies as `no_target_selected`
      - this means the official promoted native path is green, while the remaining raw source-host gaps are either:
        - the already-tracked source-host adapter gap for ordinary source-based Reflaxe Elixir HXML workflows, or
        - narrower host-routing failures such as `no_target_selected`
  - `Stage0 Source Smoke` workflow (`.github/workflows/stage0-source-smoke.yml`) separately validates
    stage0 source-build behavior (`HXHX_FORCE_STAGE0=1`) on a nightly/manual lane
    (tuned with `HXHX_STAGE0_OCAML_BUILD=byte`, `HXHX_STAGE0_DISABLE_PREPASSES=1`, and `HXHX_STAGE0_NO_INLINE=1`; the lane enforces `>=8GB` swapfile capacity on ubuntu runners to reduce OOM kills).
  - each Stage0 Source Smoke run emits `stage0_peak_tree_rss_mb=<n>` and uploads
    `stage0_source_build.log` plus stage0 profile/hotspot artifacts as workflow artifacts.
  - local telemetry helpers:
    - parse one build log: `bash scripts/ci/extract-stage0-peak-rss.sh <stage0_source_build.log>`
    - aggregate recent GitHub samples (default 5): `bash scripts/ci/stage0-source-rss-baseline.sh --allow-partial`
    - include failed runs in the sample set for early diagnosis: `bash scripts/ci/stage0-source-rss-baseline.sh --include-failures --allow-partial`
    - aggregate recent stage0 hotspot summaries from workflow artifacts: `npm run hxhx:profile:stage0-hotspot-gh-baseline -- --allow-partial --current-summary <progress_summary.json>`
  - current ubuntu-latest success baseline (5 samples, 2026-02-20): `min=15028MB`, `median=15103MB`, `avg=15134.4MB`, `max=15253MB`; CI policy keeps `HXHX_STAGE0_MAX_RSS_MB=0` (cap disabled) to avoid false-positive kills near runner limits.
  - local stage0 policy checks:
    - `npm run test:stage0-policy` (runtime guard)
    - `npm run test:stage0-policy:release` (runtime + release/dist strict-mode checks)
- `npm run test:hxhx-targets` also validates request-scoped Stage3 provider loading:
  `HXHX_BACKEND_PROVIDERS=backend.js.JsBackend` must override `js-native` backend selection
  (`backend_selected_impl=provider/js-native-wrapper`) while fallback stays `builtin/js-native`.
- If the current `hxhx` binary does not expose native JS lane `--js <file>`, `npm run test:hxhx-targets` skips
  native-JS-only checks and prints explicit skip markers (dedicated JS smoke CI still enforces the lane).
  (`--wait <host:port>` + `--connect <host:port>` roundtrip).

Dedicated display full-emit warm-output stress rung:

```bash
bash scripts/vendor/fetch-haxe-upstream.sh
npm run test:upstream:display-stage3-emit-stress
```

Notes:

- This runs upstream `tests/display/build.hxml` repeatedly under
  `hxhx --hxhx-stage3 --hxhx-no-run`.
- It intentionally reuses the same `--hxhx-out` directory across iterations to catch
  warm-output determinism/linking regressions.
- Tune iteration count with `HXHX_DISPLAY_EMIT_STRESS_ITERS=<n>` (default: `10`).

Dedicated display full-emit + run smoke rung:

```bash
bash scripts/vendor/fetch-haxe-upstream.sh
npm run test:upstream:display-stage3-emit-run-smoke
```

Notes:

- This runs upstream `tests/display/build.hxml` with execution enabled
  (`hxhx --hxhx-stage3`, no `--hxhx-no-run`).
- It now requires successful execution (`run=ok`) and fails on any non-zero exit.
- It also explicitly fails hard on segfault-shaped regressions (`Segmentation fault` / `EXC_BAD_ACCESS` / rc `139`).
- On success it emits `display_utest_suite=ok` after validating this is the utest workload
  and that `resolved_modules` meets a minimum threshold (default `80`, configurable via
  `HXHX_DISPLAY_EMIT_RUN_MIN_RESOLVED`).

### Stage 2 reproducibility rung (Stage1 builds Stage2)

This is a local bootstrap sanity check:

- Build stage1 `hxhx` (native OCaml binary).
- Use that stage1 binary to build stage2.
- Compare behavior and (best-effort) emitted `.ml` output hashes.

Run:

```bash
npm run test:upstream:stage2
```

### Gate 3 (runci matrix for selected targets)

Gate 3 runs additional upstream `tests/runci` targets beyond `Macro`.

Select targets via `HXHX_GATE3_TARGETS` (comma-separated) or pass them as args:

```bash
HXHX_GATE3_TARGETS="Macro,Js,Neko" npm run test:upstream:runci-targets
```

Run a lightweight JS runtime oracle comparison (upstream `haxe` vs linked `hxhx --js <file>`):

```bash
npm run test:upstream:js-oracle-smoke
```

Notes:

- This uses repo-local fixtures and compares runtime behavior (stdout + exit code) by compiling each fixture with both compilers.
- Default fixture set covers loop arithmetic, switch expressions, enum reflection helpers, try/catch rethrow, array comprehensions, range expressions, `new Array(...)`, and multi-catch dispatch.
- Optional controls:
  - `HXHX_JS_ORACLE_FIXTURES=JsOracleLoopMain,JsOracleTryCatchMain` to run a subset.
  - `HXHX_JS_ORACLE_REQUIRE_HAXE_437=0` to bypass strict `haxe --version` enforcement.
  - `HXHX_FORBID_STAGE0=1` (default in this runner) to block delegation while compiling with `hxhx`.

CI subset reproduction (matches `.github/workflows/ci.yml` `js-native-smoke` job):

```bash
HXHX_JS_ORACLE_FIXTURES=JsOracleLoopMain,JsOracleSwitchExprMain,JsOracleTryCatchMain,JsOracleRangeExprMain,JsOracleNewArrayMain,JsOracleMultiCatchMain \
  npm run test:upstream:js-oracle-smoke
```

Run the linked builtin target smoke (delegated `--ocaml-eval` vs native `--ocaml`):

```bash
npm run test:hxhx:builtin-target-smoke
```

Run the native JS emit+run lane only (no OCaml timing compare):

```bash
HXHX_BUILTIN_SMOKE_OCAML=0 HXHX_BUILTIN_SMOKE_JS_NATIVE=1 npm run test:hxhx:builtin-target-smoke
```

Notes:

- Full delegated-vs-builtin OCaml timing smoke is **not** part of PR/push CI by default (toolchain/runtime cost).
- Gate 3 CI workflow (`.github/workflows/gate3.yml`) runs weekly on Linux with deterministic defaults (`targets=Macro,Js,Neko`, `macro_mode=direct`, `allow_skip=0`).
  It is also manually triggerable with `workflow_dispatch` inputs for `targets`, `allow_skip`, and `macro_mode`.
- Builtin target smoke CI (`.github/workflows/gate3-builtin.yml`) runs on push/PR, weekly schedule, and manual trigger (`reps` only). It now always runs native JS smoke plus full JS oracle fixtures.
- PR/push CI (`.github/workflows/ci.yml`) includes a dedicated native-JS smoke job (`HXHX_BUILTIN_SMOKE_OCAML=0`, `HXHX_BUILTIN_SMOKE_JS_NATIVE=1`) and a JS-oracle subset in the same job.
- PR/push CI also includes dedicated `JS oracle smoke (upstream vs hxhx)` via `.github/workflows/js-oracle-smoke.yml`, which runs the full fixture set.
- By default, missing target toolchains fail the run; set `HXHX_GATE3_ALLOW_SKIP=1` to skip missing deps.
- Flaky-target retry policy defaults to one retry for `Js` (`HXHX_GATE3_RETRY_COUNT=1`, `HXHX_GATE3_RETRY_TARGETS=Js`, `HXHX_GATE3_RETRY_DELAY_SEC=3`); set `HXHX_GATE3_RETRY_COUNT=0` to disable.
- Before Gate 3 resolves packages, builds a compiler, or creates its temporary upstream worktree, `scripts/hxhx/check-local-capacity.js` prints `HXHX_LOCAL_CAPACITY:<PASS|WARNING|BLOCKED|OFF>`. With the default `HXHX_HEAVY_RUN_CAPACITY_POLICY=auto`, sustained CPU load or reliable available memory below the larger of 4 GiB and 10% of total memory stops a local run with retryable exit code `75`, while CI records a warning and continues. macOS uses `memory_pressure`, Linux uses `MemAvailable`, and Windows uses available physical memory; raw free pages are diagnostic only when they are not a trustworthy availability signal. Use `require` to enforce the check everywhere, `warn` to observe it without stopping, or `off` to deliberately accept the slowdown. `HXHX_HEAVY_RUN_MAX_LOAD_PER_CPU`, `HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_GIB`, and `HXHX_HEAVY_RUN_MIN_AVAILABLE_MEMORY_FRACTION` change only capacity thresholds, while `HXHX_HEAVY_RUN_CAPACITY_REPORT=/path/report.json` retains a redacted JSON report. Set `HXHX_HEAVY_RUN_WAIT_SECONDS=900` to keep one attached Gate 3 command queued for up to 15 minutes. A queued local gate also holds the user-scoped cooperative Haxe-family lease; it reports only blocking-state changes, never kills foreign work, safely recovers stale owner identities, and releases its own lease on success, failure, or shell exit. Nested participating gates reuse the outer owner, while CI never acquires the lease. These controls never change targets, retries, timeouts, stage0 rules, or pass criteria.
- Long-run observability/guardrails: `HXHX_GATE3_TARGET_HEARTBEAT_SEC=20` prints periodic progress (set `0` to disable) and `HXHX_GATE3_TARGET_TIMEOUT_SEC=0` controls the default per-target timeout (set a non-zero value to fail hard hangs). Use `HXHX_GATE3_TARGET_TIMEOUT_<TARGET>_SEC` for a target-specific override, for example `HXHX_GATE3_TARGET_TIMEOUT_CPP_SEC=5400` in the strict extended Cpp burn-down lane. When a target attempt times out, the runner stops the attempt process tree so stale child processes cannot keep mutating the result. The weekly CI baseline sets `HXHX_GATE3_TARGET_TIMEOUT_SEC=4200`.
- Treat the attached command output as the source of truth for long local Gate 3 runs. Each target attempt now prints `gate3_target_attempt_start`, periodic `gate3_target_heartbeat` lines, and `gate3_target_attempt_end status=<pass|fail|timeout> exit=<code> elapsed=<sec>s`; do not infer completion from stale `ps` polling alone.
- To force a fresh full-profile current-source compiler instead of the committed bootstrap snapshot, run `npm run -s hxhx:build-current-source`, then `source packages/hxhx/out/hxhx-current-source.env` and pass `HXHX_REQUIRE_CURRENT_SOURCE_BIN=1 HXHX_BIN="$HXHX_BIN"` to the Gate 3 command. The faster `hxhx:current-source-bin:fast` profile is intentionally rejected by this proof lane.
- On macOS, the upstream `Js` server stage remains enabled, but Gate 3 relaxes async timeouts (`HXHX_GATE3_JS_SERVER_TIMEOUT_MS=60000` by default). Set `HXHX_GATE3_FORCE_JS_SERVER=1` to run without timeout patches (debug mode).
- Python target runs default to no-install mode (`HXHX_GATE3_PYTHON_ALLOW_INSTALL=0`): both `python3` and `pypy3` must already be on `PATH`. Set `HXHX_GATE3_PYTHON_ALLOW_INSTALL=1` to allow upstream installer/network fallback.
- Java is validated as an opt-in Gate3 target (`HXHX_GATE3_TARGETS=Java`), including the forced sys-suite lane (`HXHX_RUNCi_FORCE_SYS=1`), and intentionally kept out of the default set (`Macro,Js,Neko`) to keep routine runs faster.
- `HXHX_GATE3_MACRO_MODE` controls how Gate 3 executes the `Macro` target:
  - `direct` (default): route `Macro` through the non-delegating Gate 2 direct runner (`--hxhx-stage3 --hxhx-no-emit`).
  - `stage0_shim`: use the historical stage0 RunCi harness path.
- For the `Macro` target, the runner applies the same stability knobs as Gate 2:
  - `HXHX_GATE2_SKIP_PARTY=1` (default) skips `tests/party` (network-heavy).
  - `HXHX_GATE2_SEED_UTEST_FROM_GLOBAL=1`, `HXHX_GATE2_SEED_HAXESERVER_FROM_GLOBAL=1`, `HXHX_GATE2_SEED_SOURCEMAP_FROM_GLOBAL=1`
    seed the local `.haxelib` repo from globally installed libs to avoid network installs when possible.

### M7 replacement-ready bundle

Use one command to run a curated replacement-readiness bundle with a clear PASS/FAIL summary:

```bash
npm run test:upstream:replacement-ready
```

Important: this bundle serves two different claim scopes:

- Oracle replacement-ready scope (broad compatibility):
  - `docs/02-user-guide/compat/scoped-1.0-targets.json`
- Native stage0-forbidden scope (strict non-delegating runtime):
  - `docs/02-user-guide/compat/native-scope-targets.json`
  - selected by default when strict mode is enabled (`HXHX_M7_STRICT=1`)

Profiles:

- `fast` (default): `ci:guards`, `test:hxhx-targets`, focused Gate2 display rung, builtin target smoke.
- `full`: includes `fast` plus Gate1 unit-macro, Gate2 runci Macro, and Gate3 runci targets.
  - In strict mode (`HXHX_M7_STRICT=1`), full profile also enables plugin matrix checks by default
    (`HXHX_M7_REQUIRE_PLUGIN_MATRIX=1`).
  - Host-aware default for Gate3 targets in this bundle: Linux=`Macro,Js,Neko`, macOS=`Macro,Neko` (override with `HXHX_GATE3_TARGETS=...`).

Examples:

```bash
# Full bundle
HXHX_M7_PROFILE=full npm run test:upstream:replacement-ready

# Full bundle, strict mode (fails on skipped upstream checks)
HXHX_M7_PROFILE=full HXHX_M7_STRICT=1 npm run test:upstream:replacement-ready

# Full bundle, strict + stage0-forbidden runtime guard
npm run test:upstream:replacement-ready:strict
```

Claim mapping:

- Use `npm run test:upstream:replacement-ready` for oracle replacement-ready statements.
- Use `npm run test:upstream:replacement-ready:strict` for stage0-forbidden native-scope statements.
- Override scope manifest explicitly with `HXHX_M7_SCOPE_FILE=/path/to/scope.json` when needed.

CI cadence:

- `.github/workflows/gate-m7.yml` runs weekly on Linux in strict/full mode (`HXHX_M7_PROFILE=full`, `HXHX_M7_STRICT=1`).
- The same workflow also runs on published releases in strict/full mode.
- The same workflow remains manually triggerable (`workflow_dispatch`) with `profile` and `strict` inputs.

## Layers

### 1) “Build the backend” checks (fast, no dune required)

These checks run `haxe` compilations and/or compare emitted `.ml` text:

- **Printer tests**: ensure OCaml AST printing stays stable/valid.
- **Integration compile tests**: ensure the backend can compile representative Haxe code.
- **Snapshot tests** (`test/snapshot/**`): golden `.ml` output comparisons (compile-to-OCaml only; no dune build).

The snapshot checker and updater both accept `HXHX_SNAPSHOT_DIR` to select one fixture or a fixture group.
For example, regenerate only the enum fixture with the repository compiler wrapper:

```sh
HXHX_SNAPSHOT_DIR="$PWD/test/snapshot/core/enums_basic" npm exec -- bash scripts/update-snapshots.sh
```

Review generated changes before committing them. Snapshot comparisons and OCaml parsing do not prove runtime behavior.

These catch regressions in:

- TypedExpr lowering (`OcamlBuilder`)
- printing/formatting (`OcamlASTPrinter`)
- module scheduling/ordering (`OcamlCompiler`)

### 2) “Runs under dune” checks (requires OCaml toolchain)

If `dune` and `ocamlc` are available, we additionally run:

- **Portable fixtures** (`test/portable/fixtures/**`): compile → dune build → run → diff stdout.
- **Examples** (both roots): compile → dune build → run → diff stdout.
  - `examples/**`
  - `packages/reflaxe.ocaml/examples/**`

`EXAMPLE_COVERAGE_CONTRACT:PASS` is emitted by `npm run guard:example-coverage`.
That guard inventories both example roots and fails if a buildable example has no
`expected.stdout`, no README, or is not wired into the documented example runner
contract.

The intended split is:

- normal buildable examples: `npm run test:examples`
- heavier or host-tool-dependent examples: `npm run test:acceptance`
- non-`build.hxml` fixtures: a dedicated command documented in the fixture README

Every example should prove what the compiler alone cannot prove. For pure compile
smokes, this can be a tiny `expected.stdout`; for behavior examples, assert the
observable runtime result in stdout so CI catches stale examples after compiler or
runtime changes. If an example needs checks beyond stdout, add `test.hxml` or
`test.sh`; `scripts/test-examples.sh` runs those example-specific checks after the
compile/build/run/stdout-diff step.

Do not snapshot every example's generated output by default. The normal example
contract is stronger for user-facing confidence: compile the example, build the
artifact, run it, and compare behavior. Add targeted snapshots only when generated
code shape is itself the contract, when runtime output cannot expose the bug, or
when a compiler/lowering seam needs a stable golden artifact.

These catch regressions that pure snapshot tests can’t, like:

- OCaml type errors caused by ordering/dependencies
- missing runtime shims or incorrect OCaml stdlib usage
- runtime-level behavioral differences (null semantics, string handling, sys APIs)

### 3) Acceptance workloads (explicitly heavier)

`npm run test:acceptance` runs two heavier layers:

- acceptance-only examples under:
  - `examples/`
  - `packages/reflaxe.ocaml/examples/`
  (flagged with `ACCEPTANCE_ONLY`)
- compiler-shaped workloads under `workloads/`

Current workload set:

- `workloads/hih-workload` — Stage 1 multi-file "project compiler" workload
- `workloads/hih-compiler` — Stage 2/3 compiler-skeleton workload (marked heavy)

Profiles:

- `fast` (default): runs non-heavy workloads only
- `full`: runs all workloads, including heavy compiler-shaped ones

Commands:

```bash
# default acceptance path (developer-friendly)
npm run test:acceptance

# full acceptance path (includes heavy workloads)
npm run test:acceptance:full

# workload layer only (fast profile by default)
npm run test:workloads

# run only the heavy compiler workload explicitly
WORKLOAD_PROFILE=full WORKLOAD_FILTER=hih-compiler npm run test:workloads
```

Runtime controls (`scripts/test-workloads.sh`):

- `WORKLOAD_PROGRESS_INTERVAL_SEC` (default `20`) prints heartbeat lines during long compile steps
- `WORKLOAD_HEAVY_TIMEOUT_SEC` (default `600`) compile timeout budget for workloads marked with `HEAVY_WORKLOAD`
- `WORKLOAD_TIMEOUT_SEC` overrides compile timeout budget for all workloads (`0` disables timeout)
- `WORKLOAD_FILTER=<substring>` runs matching workloads only

Runtime baseline output:

- each workload prints `timing: compile=<sec> run=<sec> total=<sec>`
- the script ends with a global summary line including profile, run/skipped counts, and total seconds

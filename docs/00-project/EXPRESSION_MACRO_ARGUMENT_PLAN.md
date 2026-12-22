# Pass authored syntax to project expression macros

Status: approved plan (2026-10-29); step 1 (in-process identity macro) implemented by `haxe_ocaml-9sj5p.3`; step 2
(macro compilation context and plugin build and cache driver) implemented by `haxe_ocaml-9sj5p.4`; step 3 (reification
lowering) implemented by `haxe_ocaml-9sj5p.5`.
Owners: `haxe_ocaml-9sj5p` and `haxe_ocaml-geafz`.

## What works now (after step 1)

A project macro body runs for real in an in-process compile: hxhx compiles its class into a
project-macro plugin, caches the plugin, and loads it (step 2, `hxhx.macro.ProjectMacroPluginCache`). For example, `test/fixtures/project-macro-identity` calls
`Identity.preserve(function(label:String):String { { if (label == "ok") { return label; } ... } ... })`.
The macro receives the function as `haxe.macro.Expr`, checks its written signature, nested brace
group, both returns, and the statements after the group, and returns it unchanged. The native
program prints `ok` and an empty event line, as upstream Haxe 4.3.7 does.

The pieces, in call order:

1. `ExprMacroExpander` selects the declaration and sends one `ExprMacroDispatchRequest`
   (unchanged from the selection step below). Since step 2, `Stage3ProjectMacroPlugins` first
   records the supported declarations, provides their plugin, and then repeats the pass.
2. `InProcMacroSession.expandSelected` looks up the declaration key `<owner>.<method>`. With no
   plugin providing it the call stays `Unavailable`, is reported, and fails the compile.
3. `MacroSyntaxExport` converts each argument (`HxExpr`) to `haxe.macro.Expr`.
4. `MacroSyntaxWire` encodes the arguments. The plugin's generated adapter
   (`Array<Expr> -> Expr`, emitted by `Stage3OcamlMacroPluginEntry` for the declarations listed in
   `-D ocaml_plugin_macro_declarations`) decodes them, runs the macro, and encodes its result or
   its failure.
5. `MacroSyntaxImport` converts the returned expression back to parser syntax, which replaces the
   call before typing.

Why a payload crosses the plugin boundary instead of `Expr` values: the `hxhx` binary is compiled
by `reflaxe.ocaml`, while the plugin is compiled by hxhx's Stage3 emitter. The two backends lay out
the same Haxe enum differently in memory (Stage3 boxes every enum value and uses `HxBootArray`), so
a raw value cannot be shared. Both sides compile the one Haxe-authored codec instead; native code
only stores the closure and passes the payload through (plugin ABI version 2,
`register_macro_declaration`).

Standing boundary contract (accepted by review, 2026-10-29): raw Haxe values never cross the
plugin boundary. The native ABI surface is `string -> string` (`register_macro_declaration` stores
a callback from an encoded request payload to an encoded response payload), and native code never
reads either payload. Both runtime routes use the same `MacroSyntaxWire` payloads: the in-process
Dynlink route today, and the external macro host, which should gain a `macro.runDeclaration`
method that carries exactly the same request and response payloads. Later Context services
(`haxe_ocaml-9sj5p.6`) extend this contract with host-resolved type handles instead of serialized
`haxe.macro.Type` values (`haxe_ocaml-expdc`).

Contract details and limits:

- Positions: a node that owns a known `HxPos` gets `{file: <call file>, min: start, max: start}`.
  The end is not known, so the span is zero-width. Other nodes reuse the nearest enclosing owned
  position. An argument whose root owns no position fails explicitly. On import, positions this
  call exported restore the original `HxPos`; any other position falls back to the first
  argument's start. Exact ranges remain `haxe_ocaml-9sj5p.2`.
- Import handles every `ExprDef` constructor. It rejects, with a compile error at the call,
  shapes the parser has no faithful form for yet: `ESwitch`, `EDisplay`, `EIs`, metadata other
  than `@:privateAccess`, local functions with type parameters, literal suffixes, and
  single-quoted interpolation.
- Export rejects pattern switches, comprehensions, raw text, lowered sequences without source
  groups, and `is`. Written types are read with the shared type grammar
  (`HxTypedefParser.parseTypeHint`) and printed back in the parser's compact text form.
- Plugin declarations must be static `macro` methods whose result is `Expr` (declared or
  inferred). Each parameter is a required `Expr`, or a required `String`, `Int`, `Float`, or
  `Bool` constant: the compiler checks the call argument with upstream's rule and messages and
  sends it as `EConst`; the generated adapter passes its value (see "Constant arguments" in
  `docs/02-user-guide/HXHX_EXPRESSION_MACROS.md`).
- The external macro host has no structured dispatch method (`macro.runDeclaration`, above), so
  hxhx neither builds nor loads a plugin in that mode; a selected declaration fails the compile.
- One in-process session loads at most one plugin; a second load is rejected. Registrations must
  name `pack.Type.method`, and `haxe.macro.*` owners are reserved.
- Follow-ups: literal spelling and quote kind (`haxe_ocaml-gzufu`), reflaxe.ocaml pattern
  workarounds (`haxe_ocaml-hhihe`), toolchain-bound receipts and unique plugin library names
  (`haxe_ocaml-kokp8`), typed adapter methods instead of the OCaml adapter template
  (`haxe_ocaml-gal5o`), and the macro host's own converter (`haxe_ocaml-0ln1t`).
- No `haxe.macro.Context` API is available to plugin code yet. In the plugin compilation, a macro
  `Position` is opaque (see the define gap below); `MacroSyntaxWire` is the only code that reads
  or builds its `{file, min, max}` record.
- Since step 2 hxhx builds the plugin itself. A plain `hxhx --hxhx-stage3 -cp src -main Main`
  records the selected declarations in a first pass, reuses or builds the plugin
  (`ProjectMacroPluginCache`: cache key over the compiler executable digest and OCaml version,
  ABI versions, declarations, classpaths, defines, working directory, and the runtime and shim
  sources; a receipt that also binds every source file the plugin compilation read), loads it,
  and runs the macros in a second pass. A child hxhx compiles the plugin with
  `--hxhx-macro-classpath` for each project classpath, and `dune` builds it. Each build gets a
  fresh plugin id, so plugin libraries never share OCaml unit names (`haxe_ocaml-kokp8`). A
  missing `dune`/`ocamlopt`, or an `ocamlopt` of another OCaml version than the binary, is one
  diagnostic before any build. The cache test is `npm run test:m14:project-macro-plugin-cache`;
  the end-to-end check with a native hxhx is `npm run test:macro-runtime:project-module`.
- Step 2 limits: the external host and the compilation server do not build or load plugins
  (the server needs one external host per plugin digest, as planned); a new file that changes a
  lookup without editing any recorded file is not detected; macro calls inside macro classes are
  not run.

## Macro Context services (decided 2026-11-24, `haxe_ocaml-expdc`)

Fable decided this under the owner's delegation (option (a), recorded on `haxe_ocaml-expdc`,
`haxe_ocaml-fmiag`, and `haxe_ocaml-9sj5p`).

**Why.** Upstream's `haxe.macro.Context` sends every call to its macro interpreter (`load(...)`,
Haxe 4.3.7 `std/haxe/macro/Context.hx` line 848), which a native plugin does not have. A plugin
build that compiled upstream's `Context` also compiled `haxe.macro.Type`, whose `TLazy` payload
the Stage3 emitter cannot represent, so no project macro that used `Context` could build
(`haxe_ocaml-fmiag`).

**The plugin's `Context`.** Plugins compile hxhx's own `haxe.macro.Context`
(`packages/hxhx-core/macro_plugin_std/haxe/macro/Context.hx`). The plugin build lists that
classpath before the standard library (`ProjectMacroPluginRequest.contextClassPath`, part of the
cache key). It keeps upstream's signatures. Since PR 3 it declares `typeof` and `follow`, so every
plugin compiles `haxe.macro.Type` (see "Types in project macros (PR 3)").
- Local services: `makePosition` and `getPosInfos` build and read the `{file, min, max}` record that
  plugins use as a position. `error` stops the macro with `hxhxmacrohost.MacroContextAbort`.
- Compiler services: everything that needs the compiler's state is one request to the host.

**The callback ABI.** `HxHxMacroModuleHost` (handwritten OCaml) gains
`set_host_service : (string -> string) -> unit` and `call_host : string -> string`. The compiler
installs a service before it runs a declaration and replaces it afterwards. Native code passes
both strings through unread, as it does for argument payloads. With no service installed, the
answer is the empty string, which the plugin reports as a missing service.
- `NativeMacroModuleAbi.ABI_VERSION` 2 -> 3 and `MACRO_API_VERSION` 1 -> 2 (and the same numbers in
  `HxHxMacroModuleHost.ml`). Older plugins and receipts are rejected, and the cache key includes
  both numbers.
- The failure envelope (`MacroSyntaxWire.encodeFailure`) carries an optional position.
  `MacroDeclarationPlugin.invoke` puts the position of a `MacroContextAbort` there. The compiler
  prints the message there as upstream does: `<file>:<line>: characters <a>-<b> : <message>`,
  through `HxLineTable` (`haxe_ocaml-9sj5p.2`).

**The wire `hxhx-macro-context.v1`** (`hxhxmacrohost.MacroContextWire`; it uses the
`MacroSyntaxWire` encoders for expressions and positions):
- request: `C`, the message name, then its arguments. The names are `context.currentPos`,
  `context.defined`, `context.definedValue`, `context.parse`, `context.parseInlineString`,
  `context.defineModule`, `context.defineType`, `context.typeof`, `type.follow`, and
  `type.refGet`;
- response: `R` and the value, or `E`, a kind, a message, and an optional position. The kinds:
  - `error`: a compile error at that position; the plugin stops the macro with
    `MacroContextAbort`;
  - `unsupported`: hxhx does not provide that service yet;
  - `invalid`: a malformed request or a stale handle.
- The compiler side is a typed `MacroContextServices` record
  (`hxhx.macro.MacroContextHostServices`). The external host will carry the same payload over
  `HostToCompilerRpc` later.

**Type handles (for the step that brings `haxe.macro.Type` into plugins).** They copy upstream's
encoding (`src/macro/macroApi.ml`, lines 1181-1245):
- **Shape.** A `Type` value travels by value as its shell: the constructor, its parameters, and
  function arguments.
- **References.** Every `Ref` is a host handle. The plugin builds its `{get, toString}` closures
  so that they call the host.
- **Laziness.** The host forces lazy types before it encodes them, as upstream's `encode_type`
  does (line 1219), so a plugin never builds `TLazy`.
- **Identity.** The host interns handles per compilation.
- **Lifetime.** A handle is valid for one macro call; using a stale handle is an `invalid` error.
- **Versioning.** Any change to the shapes changes the wire version and the macro API version.
- **The codec** stays hand-written, like `MacroSyntaxWire`.

**Order of work.**
1. **PR 1, this section's first slice:** the callback, the wire, and the services above. Fixture
   `test/fixtures/project-macro-context`, checked by `npm run test:macro-runtime:project-module`
   against upstream's output, and `test/M14MacroContextWireTest.hx`.
2. **PR 2:** `defineModule` and `defineType` (see "Defined modules" below). Fixture
   `test/fixtures/project-macro-define`.
3. **PR 3:** `Type` reaches plugins; `typeof`, `follow`, and `Ref.get` over handles (see "Types in
   project macros" below). Fixture `test/fixtures/project-macro-typeof`.
4. **PR 4:** Gate 1 Lite runs the real `generateSpec`.

**Defined modules (PR 2).** `Context.defineModule(path, types, imports, usings)` and
`Context.defineType(type)` are host requests (`context.defineModule`, `context.defineType`). The
wire gains `TypeDefinition`, `TypeDefKind`, `AbstractFlag`, and `ImportExpr` codecs.
- The host builds parser declarations directly (`hxhx.macro.MacroDefinitionImport`), with no
  source text. `TDClass` becomes an `HxClassDecl`; `FFun`, `FVar`, and `FProp` become methods and
  fields; imports and usings become module directives.
- `MacroState.defineModule` queues the module. `Stage3ExprMacroPass` adds it to the request's
  modules like a module the loader found, rebuilds the index, and the request types it in the same
  compile, so code such as `new spec.TestAlpha()` finds it. `defineType` defines module
  `pack.name`, as upstream does.
- Not yet, each reported as `unsupported` or `invalid`:
  - kinds other than `TDClass`;
  - type parameters, abstract classes, and metadata with parameters;
  - types added to a module that already exists (upstream adds them);
  - a type package that differs from the module path (`invalid`).
- `moduleDependency` is ignored: a defined module has no file of its own (its file name is
  `<defined>/pack/Name.hx`).
- Records given straight to an enum constructor in macro code (`FFun(func)` with an untyped
  `{args: [], ret: null, ...}`, `TDClass({pack: [], ...})`) need declared types. Upstream binds
  their open parts when the call unifies them. hxhx's typer leaves them unknown, and the Stage3
  emitter cannot store such a record in an enum value.
- The fixture consumes the returned `new $tp()` literal as upstream's `TestMain` does: it iterates
  the literal and pushes each element into a base-typed array. hxhx's typer rejects a subclass
  element in an array literal that has an expected element type
  (`final specs:Array<SpecBase> = [new Sub()]`), which upstream accepts. That is a typer gap
  outside this PR.

**Types in project macros (PR 3).** `Context.typeof(e)`, `Context.follow(t, ?once)`, and
`Ref.get()` are host requests (`context.typeof`, `type.follow`, `type.refGet`).
- **TLazy.** The Stage3 emitter gives a function-typed enum payload an `Unrepresentable` marker
  (`Stage3OcamlEnumPlan`) instead of failing at the declaration. Building that constructor, or
  binding or testing its payload in a pattern, fails with the emitter's existing message;
  `case TLazy(_)` builds. There is no new runtime representation. So a plugin, or an emitting
  compile, that only imports `haxe.macro.Type` builds.
- **Values.** `hxhxmacrohost.MacroTypeWire` builds real `haxe.macro.Type` values in the plugin:
  the shell by value, every `Ref` a handle whose `get` asks the compiler each time, as upstream's
  refs do. The compiler (`hxhx.macro.MacroTypeServices`) never sends `TLazy`.
- **Emitter limits the plugin code works around:**
  - a closure cannot return a nullable value, so `ClassField.expr` and a monomorph's `get` are
    method values (`MacroTypeUnavailable`, `MacroTypeMonoRef`). A static method value must come
    from another class: the emitter qualifies it with its own module name;
  - a closure cannot loop over an array (`haxe_ocaml-kmm68`), so the metadata helpers are methods;
  - a return whose type is the same storage type under another unfolding of a recursive typedef
    (`ClassField` inside its own `overloads`) now needs no conversion
    (`Stage3OcamlCallableConversion`, `TyAliasEquivalence.equivalentTypes`).
- **Handles** (`MacroTypeHandles`): interned per compilation by declaration name, valid in the
  macro call that last received them. A stale or unknown handle, or a `Ref` the macro built itself
  sent back through `follow`, is `invalid`.
- **Typing.** `typeof` types the expression at the call's module and class, before the request
  types its modules (`TyperStage.typeStandaloneExpression`). The call site's locals are not in
  scope. A `TyperError` is an `error` at the expression, which the plugin throws as
  `haxe.macro.Expr.Error`: a macro may catch it, as upstream's test builder does. An uncaught one
  is reported at its position.
- **Follow** is upstream's `follow` (Haxe 4.3.7 `src/core/tFunctions.ml`, lines 493-519):
  monomorphs, typedefs, and `Null<T>`; with `once`, one typedef step.
- **Counting.** Every `unsupported` answer is counted, and the compiler prints
  `macro_context_unsupported=<n>` after `expr_macros_expanded`, so a macro that catches the failure
  does not hide it.
- **Records** carry: pack, name, module, `toString`, privacy, externs, type parameters,
  superclass, interfaces, enum constructors, structure fields, class fields, and an abstract's
  underlying type and implicit casts. Gaps:
  - metadata has names only; a type's position is its source range or the file start, and a
    variable field's position is its type's;
  - class fields list variables before methods;
  - an abstract has no operators, array access, `resolve`, or `impl`; a class has no
    constructor, `init`, overrides, `isFinal`, or `isAbstract`;
  - `ClassField.expr`, `BaseType.exclude`, and `MetaAccess.add`/`remove` fail as `unsupported`.
- **Typer gaps that change answers** (outside this PR):
  - hxhx resolves a typedef name to its body in declared types, so `typeof` of a value declared
    `Real` (`typedef Real = Float`) is `Float`, where upstream says `TType(Real)`. `follow` gives
    the same answer either way. The fixture does not print an unfollowed typedef;
  - outside module typing, hxhx's typer accepts code upstream rejects: an unknown lower-case name
    is a monomorph, a missing static field is `Dynamic`, and a call with too many arguments has an
    unknown result. Upstream raises a typing error for each.
- **Typed expressions: a placeholder body** (decided 2026-11-26, `haxe_ocaml-0r5ua`).
  `Context.typeExpr(e)` is a host request (`context.typeExpr`) that types `e` as `typeof` does.
  - The `t` and `pos` of the answer are real. Its `expr` is the placeholder
    `TIdent("<hxhx:typed-expr-body-unsupported>")` (`MacroTypeWire.TYPED_EXPR_BODY_PLACEHOLDER`),
    because hxhx does not send typed bodies yet (`haxe_ocaml-3r8a9`, which waits on decision D3).
    It is not `TConst(TNull)`, which a macro could take for a real value.
  - The compiler counts each typed answer and prints `macro_typed_expr_body_placeholder=<n>` after
    `expr_macros_expanded`, apart from `macro_context_unsupported`. A typing failure is an
    `Expr.Error`, as with `typeof`, and is not counted. Nobody calls a result parity while this
    count is not zero. The gate prints both counts.
  - `Context.getTypedExpr` and `storeTypedExpr` need typed bodies. They are `unsupported` answers,
    which are counted (`haxe_ocaml-2k0b2`).
  - `haxe.macro.TypeTools` in `packages/hxhx-core/macro_plugin_std/haxe/macro/TypeTools.hx` is a
    clean-room, reduced plugin library matching `Context.hx` and `MacroStringTools.hx`: it provides
    `toString` (a host request `type.toString` backed by `MacroTypeText`, since upstream's version
    returns null outside neko/eval or calls `Context.load` under `-D eval`), `follow`, `getClass`,
    and `getEnum`. Helpers that require `Lambda`, `Context.toComplexType`, or recursive
    `Null<ClassField>` emission (`findField`) are omitted; macros calling unimplemented `TypeTools`
    helpers fail at plugin compile time rather than falling through to the interpreter-only
    stdlib implementation.
  - Omitted parameter annotations on macro functions (such as `typeString(e)` without `:Expr`) in
    macro plugin builds are tracked separately in `haxe_ocaml-v9f07`.
  - Grouping parentheses in a type annotation disappear during typing. An optional argument in
    a written function type keeps its annotated type, so `?a : String` stays `?a : String`.
    A method or lambda parameter with the same annotation prints as `?a : Null<String>`.
    A known gap remains in `test/fixtures/project-macro-type-string/hxhx.stdout`. A typedef the
    typer has already followed prints its target (`Map<String, Int>` as `haxe.ds.Map<String, Int>`,
    `Real` as `Float`).
- An emitting compile whose macro class imports `haxe.macro.Context` (`haxe_ocaml-q3mio`,
  `test/fixtures/target_macro_body`) no longer stops on `TLazy`. It stops next on
  `haxe.macro.Context.Message.Info(msg, pos:Position)`: hxhx parses `haxe/macro/` modules with
  `macro` defined, so `Position` is the core-type abstract, which has no enum payload
  representation either.

**Known gaps in PR 1.**
- `currentPos` is the call's file and the start of its first argument, not the call's range.
- `parseInlineString` gives every node the given position, as `parse` does. Upstream places
  nodes inside the string.
- Both wait on per-node source ranges (`haxe_ocaml-9sj5p.2`).
- The file is hxhx's absolute path, not upstream's spelling (decision D4 of
  `MACRO_SOURCE_POSITIONS_PLAN.md`).

## Macros that defined modules call: plugin rounds & worker isolation (decided 2026-11-29, `haxe_ocaml-xc4n6`)

Upstream runs each macro when typing reaches its call (`type_macro`,
`src/typing/macroContext.ml` line 664). hxhx builds one native plugin for the macros a recording
pass finds, before any macro runs. A module that a macro defines (`Context.defineModule`) can call
a macro that the plugin does not provide: upstream's `UnitBuilder.generateSpec` defines spec
modules that call `unit.HelperMacros`.

Why a self-spawned worker process (A2-Union):
- Loading a second project-macro plugin into the same OCaml process collides on process-global
  runtime registration tables (`HxMethodDispatch: duplicate class method table: StringBuf`, plus
  `HxType`, `HxDynamic`, `HxDynamicMethods`, and `HxReflect`), and OCaml `Dynlink` cannot unload
  an earlier `.cmxs` artifact. Clearing the declaration map alone cannot isolate rounds.
- Instead of Dynlinking into the parent `hxhx` process, `InProcMacroSession.loadNativeModule`
  spawns a clean child worker (`Sys.programPath() --hxhx-macro-plugin-worker <artifactPath>
  <pluginId>`, implemented by `ProjectMacroPluginWorker` and `ProjectMacroPluginWorkerClient` over
  length-prefixed `HXHX_MACRO_PLUGIN_WORKER_V1` frames).
- Each worker loads exactly one plugin, serves all macro calls for that round while keeping Haxe's
  single-macro-VM static state shared across every macro in the union plugin, and bridges
  `haxe.macro.Context.*` callbacks synchronously back to the parent compiler via `HOST_REQ` /
  `HOST_RES` frames.

What hxhx does (`Stage3ProjectMacroPlugins.expand`):
- When a pass leaves calls whose declaration the active worker's plugin does not provide, hxhx
  builds or reuses one union plugin for all discovered declarations, restores request state to the
  post-recording checkpoint (`MacroState.captureRequest`/`restoreRequest` covering every
  `request_reset` field plus type handles, `ModuleLoader` missing-type attempt snapshot, and
  `Stage3BuildMacroPreparer` prepared-module snapshot), closes the previous worker process cleanly,
  spawns a fresh worker with the union plugin, and reruns the pass.
- At most three rounds (`MAX_ROUNDS = 3`). After the third, the compile fails and names the
  declarations that are still not provided.
- One plugin worker is active at a time; the native plugin ABI (`ABI_VERSION = 3`) does not change.
  Each round's declaration set has its own cache key, so a warm compile reuses every round's plugin.
- The compile prints `macro_plugin_round[<n>]=declarations=<count> plugin=<built|reused>` for
  each round (`rerun=true` from the second round on) and `macro_plugin_rounds=<n>`.

**Known difference from upstream: macros run again.** A rerun runs the earlier rounds' macros a
second time in a clean Round-2 worker. Request state and plugin static state start fresh in Round 2
(nothing from the discarded Round-1 worker leaks into Round 2), but external side effects outside
the process (such as writing a file via `sys.io.File` or printing to stdout) happen once per round.
A warm compile still reruns (both plugins are reused, but the macros run twice); `haxe_ocaml-7shav`
tracks remembering the discovered union so a warm compile needs one round.

## Approved plan (2026-10-29)

The owner approved this executor model after an independent design review (recorded on
`haxe_ocaml-9sj5p`). One native plugin per project is compiled by hxhx's own Stage3 OCaml emitter
in a macro compilation context and loaded through the existing receipt and Dynlink ABI, with one
typed adapter per macro declaration. Projects with macros require `dune` and `ocaml`; a missing
toolchain must produce one clear error. Plugins are cached by content digest. One-shot compiles
load plugins in-process; the `--wait` server uses the external macro host per plugin digest and
restarts it when the digest changes. An interpreter-based executor is deferred as post-Full1
research. Hard cuts follow the compatibility policy, and `expr_macro_unexecuted` becomes an error
after step 2.

1. Typed executor seam and in-process identity macro: `MacroSyntaxExport`/`MacroSyntaxImport`,
   `register_macro_declaration` with an ABI bump (`haxe_ocaml-9sj5p.3`, done).
2. Macro compilation context and plugin build and cache driver (`haxe_ocaml-9sj5p.4`).
3. Lower macro reification before backend emission (`haxe_ocaml-9sj5p.5`).
4. `MacroContextServices` v1 bound to the real typer; retire the synthetic `typeof`/`getType`
   in `hxhxmacrohost/api` (`haxe_ocaml-9sj5p.6`).
5. Real `--macro` init macros and compiler hooks; delete the fake
   `InProcGeneratedEntrypoints`/`EntryPointsGen` `Macro.init()` (`haxe_ocaml-9sj5p.7`).
6. Gate 1 Lite: `UnitBuilder.generateSpec` executes (`haxe_ocaml-9sj5p.8`).

### Prerequisites found by the review

- Reification: before step 3, `EmitterStage.exprToOcaml` handled `EMacroExpr` (a `macro ...`
  quote) only by rejecting lost source groups; it had no lowering, so a plugin whose macro body
  used `macro ...` could not be emitted, and the identity fixture built its result without
  reification. Step 3 lowers every quotation in the typer (`MacroReificationLowering`,
  `MacroReificationSyntax`): the quoted syntax is exported with `MacroSyntaxExport`, the same
  mapping macro arguments use, and rewritten as ordinary syntax that constructs the
  `haxe.macro.Expr` value, so no backend meets a quote. Splices `$e{}`/`$x`, `$i{}`, `$a{}`,
  `$b{}`, `$v{}` (Int, Float, Bool, String, and `Null` or arrays of those four through
  `hxhxmacrohost.MacroReificationValues`, decided by the payload's static type), spread arguments
  and literal suffixes, `o.$name`, `new $tp()`, `@:pos(p)`, `untyped`, and `macro :Type` are covered;
  `$p{}`, other expression metadata, `macro class` in a macro module, switch inside quotes, and
  `$v{}` on structures, enum values or nested arrays are explicit errors (`haxe_ocaml-9sj5p.5`
  children).
  Quoted nodes get the zero-width positions of `MacroSyntaxPositions` in the macro's file;
  `Position` is the opaque macro-context abstract in every hxhx compile, so the lowered syntax
  writes `cast({file, min, max}, haxe.macro.Expr.Position)`, the record `MacroSyntaxWire`
  reads. The native plugin marks this allocation with the runtime class `haxe.macro.Position`
  so `Type.getClass` and `Type.getClassName` work on the position. Decoding a position and
  calling `Context.makePosition` create the same kind of value. The class has no declared
  instance fields. The wire carries only the file and range, and `Context.getPosInfos`
  still returns an anonymous record. See `test/m14_macro_syntax_wire_native_test.hxml`.
  The lowered syntax names `haxe`, `Std`, and `hxhxmacrohost` through `HxRootedPath`
  (a first identifier `::haxe` that the lexer cannot produce, resolved by
  `TyperContext.resolveType` from the top-level package), so user locals, parameters, and
  fields with those names cannot capture it (`haxe_ocaml-9sj5p.5.7`).
  Tests: `npm run test:m14:macro-reification-lowering`, the JavaScript quotation runtime
  cases (upstream oracle), and `npm run test:m14:project-macro-reification`
  (`test/fixtures/project-macro-reification`: plugin built by the step-2 driver, native result
  compared with upstream).
- Macro-context defines: before step 2, `ModuleLoader.moduleDefines` and two copies in
  `ResolverStage` set `macro` and `eval` only for modules under `haxe.macro.*`, so in a plugin
  compilation the standard macro types saw the macro context while the project's own macro
  classes did not. Step 2 moved that rule into `MacroCompilationContext`
  (`packages/hxhx-core/src/MacroCompilationContext.hx`), which the resolver and the lazy loader
  share. A request can now name macro classpaths (`--hxhx-macro-classpath <dir>`); modules
  resolved through them are compiled with `macro` and `eval` added to the request defines.
  Standard-library roots keep their target branches, even when nested inside a macro classpath,
  because the plugin is still compiled to OCaml. One difference from upstream remains: the
  `ocaml` target define stays defined in macro modules, while upstream's eval macro context does
  not define the program's target. Covered by `npm run
  test:m14:macro-compilation-context`.
- Prerequisite beads checked on 2026-10-29: `o25kr` (source groups) has landed enough for the
  identity function (`ESourceGroup`/`ESourceFunction` round-trip exactly); `yhvzj` (nested
  patterns) and `05q72` (object literals) no longer block the identity macro, whose nested enum
  patterns and object literals compile and run natively; `20jan` (comprehensions) is not needed
  by the identity case; `pi2q3` concerns the macro host build and is not needed for in-process
  plugins.
- A Stage3 callback-program defect blocked the identity program itself: a selected instance call
  (`events.push(...)`) inside a function value was counted as callback arguments
  (`haxe_ocaml-fikpj`). Step 1 fixed the no-callback-parameter case; instance methods that take
  callbacks still need the full fix.

A real expression macro receives written Haxe syntax before ordinary typing.
For example, it can inspect `while (unknown) { tick(unknown); }` and replace it
with a string. The compiler must not resolve those names or execute the loop
when the macro consumes that argument.

The fixture in `test/fixtures/expression_macro_while` states this contract.
Upstream Haxe 4.3.7 accepts it and prints `syntax-ok`. Its ordinary-call control
fails with `Void should be Dynamic`. The identity-macro workload recorded in
`haxe_ocaml-9sj5p` also requires authored functions, signatures, braces, and returns.

## Current boundaries and their limits

**Macro bodies in target compiles (`haxe_ocaml-q3mio`, PR A).** Upstream Haxe 4.3.7 types a
macro function's body only in its macro context; the program sees the function without a body
(`typeloadFields.ml`, lines 1298-1345). hxhx's macro context is the project-macro plugin build.
- `MacroCompilationContext.typesMacroBodies` is true only in a compilation with a macro
  classpath, and only for a macro module. Everywhere else, `TyperStage` types a macro function
  as its bodyless target view (PR B, below). The typed function keeps the declaration as written
  (`TypedFunction.getAuthoredDeclaration`), which the declaration index and the expression macro
  pass use.
- An omitted body proves no result, and the semantic facts accept the flagged function.
  `TypedBodySource.classProjection` and `HxhxOcamlTargetFunctionAdapter.fromFunction` drop it,
  so no backend emits it.
- hxhx's own `CompilerBundledSourcesMacro.files` keeps its body for the bootstrap
  (`MacroCompilationContext.isBundledSourcesMacro`).
- Fixture `test/fixtures/target_macro_body`: an unguarded macro body with `$v{[1, 2]}` no longer
  fails the target compile on the plugin's reification support module.
- Known gap: a body that names `haxe.macro.Context` (or any other module) still brings that
  module into the target compile. The resolver's qualified-name scan
  (`HxImplicitDependencies.qualifiedTypePaths`) reads the whole source, and every resolved
  module is typed and emitted, where upstream's DCE drops unused types.
- PR B: the target view (`TyMacroTargetView`, `typeloadFields.ml` lines 1298-1336). An instance
  macro loses its first argument, `ExprOf<T>` becomes `T`, every other written or missing type
  becomes `Dynamic`, defaults are dropped, and a written `haxe.PosInfos` is an error. The index
  gives this view to a declaration when the request's `MacroCompilationContext` does not type the
  module's macro bodies; it is then `TyDeclarationInfo.getSignature()`. Call sites keep the
  written signature (`getMacroSignature()`, through `TyMacroCallSignature.written`), because a
  call passes syntax to the macro. Test: `test/M14MacroTargetSignatureTest.hx`.
- Known gap: upstream also types an uncalled macro function's body in its macro context, so a
  broken body fails the compile. hxhx accepts it, because a target compile does not type it and
  no plugin build runs for an uncalled macro (`haxe_ocaml-8gzfg`).

`Stage3Compiler` invokes `ExprMacroExpander` before shared typing. However,
expansion requires an explicit list of exact expression strings.
`renderSimpleCall` recognizes only zero arguments or one string literal.
The parser already retains the `macro` modifier in function metadata.
The expansion pass does not use that metadata to select real macro declarations.

`ExprMacroDeclarationSelector` now provides a separate query for one public static
macro declaration. It uses shared import resolution and retains original argument
nodes without typing or expanding them. Its focused test covers aliases, ordinary
calls, caller-supplied visible names, and outer-call syntax retention.
Production expansion now calls this query through `Stage3ExprMacroPass`. The pass
builds the header index and request loader, marks the resolved modules, and hands
both to `ExprMacroExpander` as an `ExprMacroSelectionContext`; modules the loader
discovers during selection are walked too, and after any rewrite the index and
loader are rebuilt once (the rebuilt loader keeps the record of missing-type hooks
already asked). Modules loaded during selection are reported to the driver so the
no-emit lane, which otherwise types only its roots plus what typing discovers, still
types their bodies. A receiver path whose last segment is not uppercase-initial
(`Main.instance.run()`) is never resolved as a type, matching the typer. Precedence per call: a registered exact-text expression (the
allowlist, including promoted no-argument plugins) keeps the exact-text route; else
a callee that selects a macro declaration is consumed before its children are
visited and sent to `MacroRuntimeSession.expandSelected` as one
`ExprMacroDispatchRequest` (selected declaration, original argument nodes, call
file); `Expanded` syntax is inserted in place. A private static macro is selectable
from its own class. Calls inside a lexical gap are not selected; the gap count is
reported. When the session answers `Unavailable`, the call is recorded
(`expr_macro_unexecuted[i]=<file>: <declaration>: <reason>`). Since step 2 that is a compile
error (`<file>: expression macro <declaration> was not executed: <reason>`), because
compiling the call as an ordinary call would give a program upstream Haxe never produces. One
scoped exception remains, hxhx's own `CompilerBundledSourcesMacro.files()` (it embeds
standard-library sources during hxhx's own build and needs `Context` and reification, steps 3
and 4); that call is still typed under the macro call-site contract (`TyMacroCallSignature`:
`Expr` positions accept any expression, a trailing `Array<Expr>` is a rest position, the result
is `Dynamic`). Before step 2, every unexecuted call continued that way, which also kept the
emitter's `isCi` intrinsic for upstream `tests/runci/Config.hx` working; `isCi` uses
reification, so Stage3 compiles of the runci sources now stop at that call until step 3. Static-extension and
value-receiver macro calls are not selected (haxe_ocaml-1tyip); modules first loaded
during body typing are not walked (haxe_ocaml-uf1hx).
Mixed imported fields and
methods produce an explicit unsupported diagnostic until shared lookup returns one
ordered member. This query does not prove execution of a project's macro body.

`MacroRuntimeSession.expandExpr` sends a string and receives expression text; it now serves only
built-in and generated exact-text entrypoints. Before step 1 the native plugin registration
stored a `unit -> string` callback that could not receive syntax arguments or return structured
syntax; plugin ABI version 2 removed it.

The [first project-module decision](PROJECT_MACRO_MODULE_PATH_DECISION.md)
proved loading, identity checks, and no-argument handlers. It is superseded by step 1.

`HxSourceMacroSyntax` maps several authored constructs to public macro syntax.
`MacroSyntaxExport` uses it for authored control syntax; `RuntimeMacroExprs.convert` in the macro
host still keeps its own copy of the remaining cases.
`RuntimeMacroExprs.convert` currently assigns the supplied position to each
converted node. `HxPos` records a start index, line, and column; it has no end
index or file identity. Several expression constructors have no position.
These facts prevent a claim of complete source-span preservation. The contracts that must hold
before this changes are drafted in [MACRO_SOURCE_POSITIONS_PLAN.md](MACRO_SOURCE_POSITIONS_PLAN.md).

## Proposed ownership

1. Resolve the called declaration before choosing macro or ordinary typing.
   Use resolved modules, imports, and the declaration's `macro` metadata.
   Identify the declaration independently of its argument text.
   Keep local shadowing and ordinary functions on the ordinary typing path.
2. Preserve arguments as authored syntax until the selected macro consumes them.
   Do not recursively expand nested calls in an outer macro's syntax arguments
   merely because the existing ordinary-call traversal visits children first.
3. Compile the project's actual macro body with the macro compilation context.
   Generate a typed Haxe adapter for its declared parameters and `Expr` result.
   Do not substitute a handwritten handler with equivalent output.
4. Keep a reusable host and separately compiled project plugins.
   Use one versioned structured request and result contract in both modes.
   Decode external data immediately into validated Haxe types.
5. Keep native code limited to loading and calling the registered callback.
   Haxe owns declaration selection, argument conversion, validation, positions,
   result conversion, and failure policy.
6. Replace the old plugin contract with an explicit ABI and receipt version change.
   Migrate its consumers together; reject old receipts and registrations.
   Retain candidate, path, digest, duplicate-registration, and isolation checks.

Strings can carry an encoded request across the existing process boundary.
They must not become source text that native adapters parse to infer intent.
The precise syntax schema remains an implementation decision. It must preserve
ordered children, written type annotations, omitted fields, and available positions.
Unknown node kinds or malformed results must fail before ordinary typing.

## Implementation order and decisive checks

First, restore traversal of current source nodes. Parentheses and source `try`
must preserve their structure, catch declarations, and positions during expansion.
A unit test can prove this with controlled no-argument handlers. That result
does not prove real macro invocation.

Next, compile the actual identity macro body through the current Haxe-authored
native route. Prove its public enum patterns and expression records before
changing the plugin ABI. Record any compiler gap at its reusable owner.

Then establish declaration selection and source-position ownership. Check an
ordinary same-named function, an imported macro, a shadowed name, and a nested
macro call retained as argument syntax. Preserve real file identity and exact
spans where the public API exposes them; do not invent end positions.

The first actual macro-body probe compiled an executable but exposed incomplete
generated behavior. Array and object pattern predicates became `false`.
The reduced ordinary pattern program is owned by `haxe_ocaml-yhvzj`.
Object literals also become placeholder values; `haxe_ocaml-05q72` owns that
allocation and typed-storage requirement. Compilation alone cannot clear either
prerequisite or prove execution of the macro body.

Only then implement structured requests, generated adapters, and result insertion.
Run the unchanged identity and loop fixtures in both native macro modes.
Build the host once and reuse it across projects. Require equivalent output and
syntax observations, plus rejection of malformed payloads and invalid receipts.

Finally, reconcile the typed-body loop fixture with that real pre-typing path.
Retain the ordinary-call rejection and the full typed-body integration command.
Run macro/plugin, source-control, bootstrap, and combined checks before closure.

## Review and claims

A local second pass must challenge staging order, declaration identity, public
syntax shape, source spans, and host reuse. The session forbids another Oracle
request. Existing Oracle advice is advisory evidence, not transport validation.

Do not increase Full1 or release readiness from upstream-only checks, a mocked
session, or the no-argument plugin pilot. Native execution and the relevant
upstream suites remain required evidence. Neither owning task closes with this plan.

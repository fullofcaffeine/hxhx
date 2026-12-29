# HXHX Expression Macros (Gate1 Bring-up)

Upstream Haxe supports **expression macros**: a call expression that appears in *normal runtime code* is executed at
compile-time (in the macro context), and the call site is replaced with the expression AST returned by the macro.

What works today, in short:

- A project macro such as `Identity.preserve(function(label:String):String { ... })` runs through the default
  native plugin or the opt-in interpreter. The macro receives the authored
  argument as `haxe.macro.Expr`, and the expression it returns replaces the call before typing.
- By default hxhx builds and caches the plugin, so a plain `hxhx --hxhx-stage3 -cp src -main Main` runs the macro.
  This needs `dune` and the matching OCaml compiler on `PATH`.
- A macro body may build its result with reification (`macro { ... }`, `$v{}`, `$i{}`, `$e{}`, `$a{}`, `$b{}`,
  `@:pos`, `macro :Type`); see "Reification in macro bodies" below for the exact scope.
- The external macro host cannot dispatch selected project declarations.
  A selected call that cannot run is a compile error at the call, as it would be wrong to compile it as an ordinary
  call (upstream Haxe would have run it).

## Interpreting project macros

To run project macros without building a native plugin, select the experimental
`interp` macro runtime. For a project with a `src/Main.hx` entry point, run

```sh
hxhx --hxhx-stage3 --hxhx-macro-runtime=interp --hxhx-no-run --hxhx-no-emit -cp src -main Main
```

`HXHX_MACRO_RUNTIME_MODE=interp` selects the same runtime. The command-line
option takes precedence. The default remains `inproc`.

Each request gets a fresh interpreter, including server requests. CLI and
enabled library initializers run in order. Later calls see added class paths
and defines. Build, generic build and expression macros share static fields
and callbacks with the initializers. Stage3 reports `macro_interp_init=loaded`,
`macro_interp_build=loaded` and `macro_interp_expr=loaded` as it loads new owners.
An unsupported body fails the compile without falling back to a native plugin.

In an interpreted method, a switch extractor such as `case normalize(_) => value`
receives the value at that point in the pattern. Cases that test the same
extractor on the same input share its result, even after a guard fails.
The next execution of the switch starts fresh.

Interpreted helpers keep their method type parameters and can call inherited
instance methods without writing `this`. The loader checks every method body,
including helpers the current call never reaches. A generic builder can use
an unannotated static `new Map()` when its lookups and writes establish the
key and value types, including a record returned by another helper.

In conditions, `null` takes the false branch. With a nullable Boolean on the
left, `null && work()` returns `false` without calling `work`, while
`null || work()` returns the result of `work`. A reached right operand keeps
its value, so both `true && null` and `false || null` return `null`.

The language call `trace("step", count)` writes the source file, line and
comma-separated values to the request's standard output. It evaluates each
argument once, in order. The output stays separate from messages returned
by `Context.getMessages()`.

`MacroStringTools.isFormatExpr` recognizes a single-quoted string literal,
even when it contains no interpolation. A double-quoted string, a string
with no quote kind, or a parenthesized or metadata-wrapped literal returns
`false`. This applies to macro quotations, `Context.parse` and
`Context.parseInlineString`. For example, `macro 'hi $x'` retains the
literal text and quote kind. In ordinary executable code, `'hi $x'`
still substitutes the value of `x`.

A trailing `...items:Expr` or `items:haxe.Rest<Expr>` receives the remaining
arguments in source order. An array literal counts as one argument.
Use `items.length` and `items[i]` to read the list. `append` and `prepend`
return new lists. Each `toArray()` call returns a fresh array containing
the same expression objects. A trailing `Array<Expr>` already receives a
mutable array and has no `toArray()` method.

Aliases of `haxe.Rest<Expr>` work the same way. In an interpreted helper
or constructor call, use `...items` to pass an array or a rest list as
separate arguments. A rest list supports both value and key-value iteration.
Converting an array with `haxe.Rest.of` exposes a read-only view. Later
writes through the original array remain visible through that view.

For a helper declared with `(?label:String = "tag", ...nums:Int)`,
Haxe 4.3.7 can skip the label in `helper(1)`. With two arguments it checks
the first against the label type. Write `helper(null, 1, 2)` to use the
default label and pass both numbers.

Map literals evaluate each key and then its value, from left to right.
Integer and string keys compare by value, object keys by identity, and enum
keys by constructor and arguments. `Context.makeExpr` can turn integer,
string and object maps into syntax when their contents can be converted.
As in Haxe 4.3.7 eval, converting an enum map throws a catchable string.

Interpreted project and library macros can read the compiler process's
environment through `Sys.getEnv` and `Sys.environment`. The first read takes
a snapshot for that request. Each map is a separate copy. If the host denies
access, the map is empty and lookups return `null`. Run trusted macros only
and keep secrets out of the compiler environment.

Macros can also inspect files with `sys.FileSystem.exists`, `isDirectory`,
`fullPath` and `readDirectory`, and read content with `sys.io.File.getContent`
and `getBytes`. Relative paths start at the request's working directory
(`--cwd`). This directory does not restrict access. The compiler process's
permissions determine which files a macro can read. File writes, renames
and deletions are unavailable. Failed reads raise a catchable string.

Each Stage3 interpreter entry has a budget of two million steps. Nested
builders share the caller's budget. Path lengths, directory entries and the
size of returned text or bytes all count toward the limit. Exceeding the
budget stops the macro even inside a `try` block.

This option controls macro execution only. A target build can still require
its own toolchain. With `interp`, each `-lib` dependency needs a scoped
`haxe_libraries/*.hxml` file because Stage3 skips external package managers.
Set `HXHX_RUN_HAXELIB_MACROS=1` to enable library initialization macros.

The older, explicit rung of this feature still exists for Gate1 bring-up:

- detect eligible call sites
- ask the macro host to expand them
- parse the returned expression snippet
- splice it into the program *before* typing/emission continues

## Why this is a separate rung

Expression macros are normally integrated deeply into the compiler:

- the typer decides which calls are “macro calls” based on `macro function` declarations and typing context
- macro execution returns an AST (`haxe.macro.Expr`), not text
- the compiler splices the returned AST and continues typing on the rewritten program

During `hxhx` Stage3/Stage4 bring-up we do not have that full integration yet. The goal here is to prove the *shape* of
the feature with a conservative and auditable mechanism, then expand coverage only when the next gate requires it.

## Current model (bring-up, not full upstream semantics)

### Compiler-side: `ExprMacroExpander`

In Stage3, every compile that is not `--hxhx-type-only` runs a pre-typing rewrite pass (the built-in date macros are
always on the exact-text list, and `HXHX_EXPR_MACROS` adds more):

- file: `packages/hxhx/src/hxhx/ExprMacroExpander.hx`
- integration point: `packages/hxhx/src/hxhx/Stage3Compiler.hx`

The expander:

- walks the bootstrap AST (`ResolvedModule` → `HxStmt` / `HxExpr`)
- identifies a conservative subset of call expressions:
  - `TypePath.meth()`
  - `TypePath.meth("literal")` (single String literal arg)
- matches those call sites against an **explicit allowlist**
- replaces the call expression node with the expression returned by the macro host

Calls that do not match the allowlist are selected by declaration: when the callee resolves to a `macro function`
through the request's header index (public, or private from its own class), the call is sent to the macro session as one
structured request (`MacroRuntimeSession.expandSelected`) carrying the selected declaration and the authored argument
syntax. An allowlisted exact call text always keeps the allowlist route, even if its callee is a macro.

The `inproc` session uses the project macro plugin that hxhx builds or reuses for the compile.
The `interp` session loads the selected declaration into the request's interpreter.
When the call cannot run, the compile fails before typing. The call is reported on stdout, and
the error names the file, the declaration, and the reason. Reasons include an unsupported declaration shape, a plugin
that cannot be built, the external-host mode (which has no structured dispatch method yet), and server requests in `inproc` mode.

```
expr_macros_unexecuted=1
expr_macro_unexecuted[0]=Main.hx: macros.Macros.items: project macro declaration `macros.Macros.items` parameter `items` is an Array<Expr> parameter; Array<Expr> is only supported as the last parameter
hxhx(stage3): Main.hx: expression macro macros.Macros.items was not executed: project macro declaration `macros.Macros.items` parameter `items` is an Array<Expr> parameter; Array<Expr> is only supported as the last parameter
```

A wrong argument for a constant parameter (next section) is a different error: the compile fails at the call even
when a plugin could run the macro, as in upstream Haxe.

One declaration is exempt for now: hxhx's own `CompilerBundledSourcesMacro.files()` (only the one in the hxhx
checkout, `packages/hxhx-core/src/CompilerBundledSourcesMacro.hx`), which embeds standard-library
sources when hxhx compiles itself and needs `haxe.macro.Context` and reification. It is still reported, and its call is
then typed by the macro call-site contract (`TyMacroCallSignature`): any expression is accepted at an `Expr` parameter,
a trailing `Array<Expr>` parameter collects the remaining arguments, and the value is `Dynamic`.

Macros declared in the standard library are not project macros, so they never fail the compile either. Target syntax
helpers such as `python.Syntax.arrayAccess(x, rest:Array<Expr>)` and `python.Syntax.tuple(...)` are called from the
standard library itself (`haxe.io.Bytes`, `python.Tuple`). Their calls are reported with the reason `standard-library
macro ... is not a project macro`, typed by the same call-site contract, and lowered by the target backend. hxhx
decides by the declaration's file: under the standard-library root (with its `_std` overlays) or in the sources
bundled into hxhx. With `HXHX_TRACE_EXPR_MACROS=1`, `expr_macro_scope_gaps=N` also counts call sites the walker could not prove names for;
nothing is selected there. It is a trace line only, because standard-library switch scopes produce gaps in every program.

Important constraints:

- A selected project `macro function` needs either the loaded plugin in `inproc` or a supported body in `interp`.
  Otherwise the compile fails at the call (except standard-library macros and the bundled-source declaration described above).
- For the exact-text allowlist route below:
  - we do **not** type-check the returned expression snippet yet; we just parse it into the bootstrap `HxExpr` subset;
  - the returned snippet must be parsable by `HxParser.parseExprText` (tiny expression grammar).

### Constant arguments

An expression parameter such as `haxe.macro.Expr` receives the syntax the caller wrote. A constant
parameter receives a value. For the scalar types `String`, `Int`, `Float` and `Bool`, hxhx follows
these Haxe 4.3.7 rules.

- A constant is a string, integer, float, `true`, or `false` literal, optionally in parentheses. A negative literal
  such as `-1` is a constant; `-(1)` is not.
- An `Int` constant can fill a `Float` parameter.
- An argument that is not a constant fails the compile with upstream's message, for example
  `haxe.macro.Expr should be String` and `... For function argument 'basePath'`. A constant of the wrong type gives
  `Int should be String`. A missing argument gives `Not enough arguments, expected pack:String`, and an extra one
  gives `Too many arguments`.
- Argument type errors identify the call file. They can still omit the exact line and character range.

For a single-quoted argument such as `'swatch=$paint'`, an expression macro with a `String` parameter
receives the literal text `swatch=$paint`. An `Expr` parameter receives a string constant marked
`SingleQuotes`. In ordinary runtime code the same expression produces `swatch=cyan` when `paint` is
`"cyan"`. The compiler uses the source file and character range to recover each literal, so a macro
that combines syntax from different files can use the same offsets in both.

The argument still travels to the plugin as an `Expr` (`EConst`). The generated adapter turns it into the value with
`hxhxmacrohost.MacroDeclarationPlugin.stringArgument` (or `intArgument`, `floatArgument`, `boolArgument`), so the
plugin wire format and ABI do not change. Fixtures: `test/fixtures/project-macro-constant-args` and
`test/fixtures/expr_macro_pass_driver/suite`.

### Project macro plugins (in-process)

In `inproc` mode, a project macro runs from a *project macro plugin*, an OCaml library that hxhx compiles from the project's macro classes
with its own Stage3 emitter. For each called macro declaration the plugin registers a generated adapter of Haxe type
`Array<haxe.macro.Expr> -> haxe.macro.Expr` that calls the real macro method.

hxhx builds, caches, and loads the plugin by itself. A plain compile is enough:

```bash
cd test/fixtures/project-macro-identity
hxhx --hxhx-stage3 -cp src -main Main
```

What happens, in order:

1. Before typing the program, hxhx selects calls such as `Identity.preserve` by declaration. An instance macro
   receives the receiver expression as its first argument. Both static and instance macros can take syntax,
   constants, optional arguments and defaults. A final `Array<Expr>` or `...args:Expr` collects remaining syntax
   arguments. The result can be inferred or declared as `Expr`, `ExprOf<T>` or a nullable form of either.
2. hxhx computes a cache key from everything it knows before building: the digest of its own executable and its OCaml
   version, the plugin ABI versions, the declarations, the classpaths, the `-D` defines, the working directory, and the
   OCaml runtime sources the plugin is built with.
3. If `<cache>/<key>/receipt.json` exists and still matches (same compiler, versions, declarations, unchanged source
   files, unchanged artifacts), hxhx loads that plugin. The compile prints `project_macro_plugin=reused`.
4. Otherwise it takes a per-key lock, starts itself as a child compiler that compiles the macro classes in a macro
   compilation context (`--hxhx-macro-classpath`, so `#if macro` and `#if eval` branches are active), runs `dune` to
   build the `.cma` and `.cmxs`, and writes a receipt that also records every source file the child read, with its
   SHA-256. The compile prints `project_macro_plugin=built` and the reason (`project_macro_plugin_reason=`).
   Editing a macro class, or anything it uses, therefore rebuilds the plugin.

The cache lives in `$XDG_CACHE_HOME/hxhx/macro-plugins`, else `~/.cache/hxhx/macro-plugins` (or
`%LOCALAPPDATA%\hxhx\macro-plugins`). Pass `--hxhx-macro-cache <dir>` to use another directory. Every build gets a
fresh plugin id (`hxhx.project-macro.<build id>`), so two plugin builds never share OCaml unit names.

#### Toolchain requirement

Projects that call expression macros need `dune` and `ocamlopt` on `PATH`, and `ocamlopt` must be the same OCaml
version that built the hxhx binary (a plugin is linked against the binary's own runtime). Without them the call cannot
run, and the compile fails with one diagnostic that says why:

```
hxhx(stage3): .../Main.hx: expression macro Identity.preserve was not executed: the project macro plugin is unavailable:
project macros need `dune` and the OCaml native compiler (`ocamlopt`) on PATH to build their native plugin;
`ocamlopt -version` failed: ...
```

A different OCaml version is rejected the same way, before anything is built.

#### Building needs the hxhx source checkout

A plugin is compiled from hxhx's own sources: the plugin entry and payload codec
(`packages/hxhx-core/src/hxhxmacrohost`), the OCaml runtime (`packages/reflaxe.ocaml/std/runtime`), and the shim
templates (`packages/hxhx-core/shims`). hxhx finds the checkout from `HXHX_REPO_ROOT`, or by walking up from its own
executable (and, for the runtime, from the working directory). A binary copied outside the checkout therefore needs
`HXHX_REPO_ROOT=<checkout>`. Making plugins independent of the checkout is tracked as `haxe_ocaml-53uzv`.

#### Interrupted and concurrent builds

One process builds a given plugin at a time; others wait on the per-plugin lock and say so
(`hxhx: waiting for another hxhx process that is building this project macro plugin`). A lock left by an interrupted
build (for example Ctrl-C) is recovered as soon as its owner process is gone, or after 30 minutes; a compile waits up to
about 32 minutes for a lock, so an owner id reused by an unrelated process cannot make it fail first. A rebuild keeps
the build the previous receipt named and removes every other build, including partial ones. A compile that already validated that
receipt can therefore still load its plugin. Each tool run of a build (the child compiler,
then `dune`) is stopped after 30 minutes; `HXHX_MACRO_PLUGIN_BUILD_TIMEOUT=<seconds>` changes the limit. The quick
toolchain checks before a build (`ocamlopt -version`, `ocamlopt -config`, `dune --version`) have their own 10-minute limit.
A stop (time limit, or Ctrl-C on the compile) reaches the tool's whole process group, so processes it started stop too.
On Windows, and on a POSIX host whose `/bin/sh` has neither `setsid` nor job control, only the tool itself is stopped.

#### Current limits

- Only one-shot in-process compiles run project macros. In the external macro host and the compilation server, a
  selected call fails the compile with that reason.
- A target method can call a macro in the same module. The plugin starts from the registered macros and
  retains their dependencies, explicitly kept or exposed members and the runtime bridges. Sharing the module
  alone does not pull the target method into the plugin. If a macro runs a helper that calls another macro,
  the plugin reports `macro-in-macro` at the nested call, using its source range when available.
- `ClassField.expr()` types a method on demand in the declaring module. A macro can inspect the
  function body and each argument's metadata through `TFunction`. A declaration without a body
  returns `null`. Variable initializers and hidden macro implementations remain unsupported.
- `Context.makeMonomorph()` creates a fresh type variable for one macro invocation. A successful
  `Context.unify` can bind it through matching type arguments or a supported abstract conversion through
  an alias. A failed match leaves the previous bindings intact. This covers explicit variables only.
- The plugin compilation keeps the `ocaml` target define in macro classes, while upstream's eval macro context does
  not define the program target.
- A new file that changes which file a lookup selects, without any edit to a file the plugin read, is not detected; edit
  or touch a macro source to force a rebuild.
- A reused plugin is not compared with the current `ocamlopt -config`: compatibility is with the hxhx binary, whose
  digest and OCaml version are in the key, and the `PATH` toolchain matters only when a plugin is built.
- A compilation-server cancellation does not stop a running plugin build; the time limit bounds it.

During the compile, for each selected call of a provided declaration:

1. `MacroSyntaxExport` converts each authored argument to `haxe.macro.Expr`. Brace groups, function signatures,
   `return`, loops, and branches keep their public form (`EBlock`, `EFunction`, `EReturn`, ...).
2. `MacroSyntaxWire` encodes the arguments, the plugin adapter runs the macro, and the result comes back encoded. The
   compiler binary and the plugin are compiled by different OCaml backends, so `Expr` values cross the boundary as this
   versioned structured payload, never as raw memory and never as source text.
3. `MacroSyntaxImport` converts the returned expression to parser syntax, which replaces the call and is then typed
   like authored code.

The importer accepts switch expressions, including lowercase enum constructors with arguments. A pattern
such as `0(1)` is invalid because a literal cannot name a constructor. A macro exception, a missing required
source position or an unsupported result fails the compile at the call.

Nodes with a source range preserve the file and both offsets, even when a macro combines syntax from
several files. Nodes that only carry a start position have a zero-width range. Nodes without their own
position can inherit the nearest enclosing position.

The working example is `test/fixtures/project-macro-identity`, checked by `npm run test:macro-runtime:project-module`.

#### Reification in macro bodies

A quotation such as `macro Sys.println($v{text})` is ordinary Haxe syntax for "build this `haxe.macro.Expr` value".
hxhx lowers every quotation while typing the macro's module into the expression that constructs the value, for every
target, so the plugin's Stage3 emitter never meets a quote. Splice payloads are typed in the macro's own scope, and
upstream Haxe 4.3.7 is the behavior reference for every form:

| Written | Lowered to |
| --- | --- |
| `macro 1 + x`, `macro { a; b; }`, `macro function(a:Int) ...`, loops, branches, `var`, `return`, `new`, literals, casts, `try`, `throw` | the public `ExprDef` tree, as `MacroSyntaxExport` maps a macro argument |
| `$e{e}`, `${e}`, bare `$e` | the `Expr` value `e` in place |
| `$i{name}` | `EConst(CIdent(name))` |
| `$a{list}` as the only call argument, array element, or block entry | the `Array<Expr>` as that list; elsewhere `EArrayDecl(list)` |
| `$b{list}` | `EBlock(list)` |
| `$v{value}` | a constant for `Int`, `Float`, `Bool` or `String`. In a macro compilation, helpers also handle arrays and nullable values of those types. Other `Null<T>` payloads go to `Context.makeExpr` once, so a nullable enum produces either `null` or the constructor and its arguments. |
| `f(...xs)`, `1i32`, `1.5f64` | `EUnop(OpSpread, ...)`, `CInt("1", "i32")`, `CFloat("1.5", "f64")` |
| `o.$name`, `new $tp(...)` | the `String` field name, the `TypePath` value |
| `@:pos(p) e` | every position inside `e` is `p` |
| `macro :Array<Int>`, `macro :X->Y`, `macro :{a:Int}` | the `ComplexType` value |

Names: the lowered expression names `haxe.macro.Expr`, `Std`, and `hxhxmacrohost` through a rooted path that no local,
parameter, or field can capture (imports and the current package do not apply to it either), so `{ var haxe = 42;
macro 1; }` returns `CInt("1", null)` as upstream does. A splice payload with one of those names (`$v{Std}`,
`$i{haxe}`) still reads your own binding. The root marker is internal syntax (`HxRootedPath`); source and macro
results cannot write it (a macro that returns `$i{"::Std"}` gets a named error). If a rooted type is not on the
classpath, the quotation is a compile error that names it, for example a macro compilation whose classpath omits the
plugin support module `hxhxmacrohost.MacroReificationValues`. Outside a macro compilation, `$v{}` on `Null<T>` or
`Array<T>` fails earlier during lowering with `Class<haxe.macro.Context> has no field makeExpr`.

Quoted nodes use their own ranges when available. A splice retains the supplied expression's position.
Use `@:pos(p)` to give quoted syntax an explicit position.

The typed `$v{}` lowering rejects non-nullable enum values, anonymous structures and arrays with
non-scalar elements.

The example is `test/fixtures/project-macro-reification`: `Macros.tally(["alpha", "beta"])` expands to a block that
prints one line per label and evaluates to the count. `npm run test:m14:macro-reification-lowering` checks the lowered
syntax, and `npm run test:m14:project-macro-reification` builds the plugin through the cache driver and compares the
natively computed expression with upstream.

### Macro-host-side: `macro.expandExpr`

Expression expansion is performed by the Stage4 macro host via a dedicated RPC method:

- file: `packages/hxhx-macro-host/src/hxhxmacrohost/Main.hx`
- RPC: `macro.expandExpr`

`macro.expandExpr` takes the call expression text (a deterministic, allowlisted string), dispatches it to a compiled-in
entrypoint, and returns the result as **Haxe expression text**.

This is intentionally *not* “arbitrary evaluation”:

- the macro host does not reflectively call unknown methods
- it only dispatches exact expression strings that were registered at build time

## Configuration

### Enable expression macro expansion

Set `HXHX_EXPR_MACROS` to a `;`- or `,`-separated list of **fully-qualified call strings**.

Example:

```bash
HXHX_EXPR_MACROS='hxhxmacros.ExprMacroShim.hello()' \
  HXHX_MACRO_HOST_EXE=/path/to/hxhx-macro-host \
  hxhx --hxhx-stage3 \
    -cp src -cp test/fixtures/hxhx-macros/src -main Main --hxhx-out out
```

Notes:

- The allowlist entries are intentionally **fully-qualified**, because the macro host entrypoint registry dispatches
  via static references like `hxhxmacros.ExprMacroShim.hello()`.
- In normal code you may still call via imports (`ExprMacroShim.hello()`); `hxhx` resolves this for allowlist matching
  during bring-up.

### Trace expansion decisions (debug)

Set `HXHX_TRACE_EXPR_MACROS=1` to print trace lines during rewriting:

- candidates encountered (in the supported shape)
- expansions performed

This is intended for bring-up diagnostics and may be noisy for large module graphs.

## Authoring an expression macro entrypoint (bring-up rule)

In this rung, the macro host expects the entrypoint to return a **String containing expression text**, not the final
runtime value.

Example: return a string-literal expression (`"HELLO"`) by including quotes in the returned text:

```haxe
class ExprMacroShim {
  public static function hello():String {
    return "\"HELLO\""; // expression snippet
  }
}
```

## Relationship to Stage4 plugin ABI

This rung is compatible with the Stage4 macro-host model:

- the compiler core remains in Haxe
- macro execution is isolated in the macro-host process
- the bridge is a small, versioned RPC protocol

Project macro plugins already transmit a structured expression form (`MacroSyntaxWire`) over plugin ABI version 2; the
external macro host cannot dispatch them yet, so hxhx does not build or load a plugin in that mode. The exact-text snippet route remains for built-in
and generated bring-up entrypoints, and its tests remain a regression guard for "expression macro splicing works
end-to-end".


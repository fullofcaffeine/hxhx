# Standalone OCaml host probes

Run from the repository root with the scoped Haxe 4.3.7 shim and the pinned
Reflaxe sources installed. The small `node test/reflaxe_host/run-probe.js`
test also runs on Node. Add `--native` to exercise its original baked sample.

## Lower an application from hxhx in memory

Run `node test/reflaxe_host/hxhx-probe.js` for just this comparison. It also
runs as part of `run-probe.js`. Stock Haxe first compiles the report fixture
with the packaged target. A separate interpreter process runs the hxhx
frontend and the standalone compiler together. Only the running frontend
receives the fixture path. Set `HAXE_INTERP` to select the raw compiler
explicitly. Otherwise the probe looks beside `HAXE_STD_PATH`, then in
`$HAXE_ROOT/versions/4.3.7` (default `~/haxe/versions/4.3.7`). When the
standard library is unset it uses the compiler's sibling `std` directory.
This keeps the package shim from consuming application arguments.

Each probe checks two report programs. For `report.Main`, the first class path
selects the application modules visible to generation and `getModule`.
The package filter excludes the standard exception wrapper. The report's
inline loop calls `StringTools.contains` to select lines. The host needs
the library method body even though it emits no `StringTools.ml`. For
`report.Full`, neither compiler receives `reflaxe.only_generate`. The host
types the target's implicit roots and the application dependency graph.
Each host runs the unfiltered case twice with default inlining. Explicit
`-dce full` removes the unused `report.Main.main`. Default `-dce std`
keeps it and the unused methods of the OCaml overrides installed by
`-lib reflaxe.ocaml`. Both modes prune unused members from the Haxe SDK.
The probes check these distinctions against the stock output, then compare
every ML file and both Dune descriptors with that output.

The probes also invoke `hxhx.Main` with `--hxhx-ocaml-backend=reflaxe`
for both cases. They use `-D ocaml_no_build` to separate generation from
the Dune build so the native compiler and generated application can each
run with an empty `PATH`. A separate interpreter invocation verifies the
diagnostic from a compiler built without `reflaxe_host`.

The full host keeps loaded library type declarations because the stock
target emits modules for them even when DCE removes every member. In the
application, a removed class remains available to type lookup as an extern
with no constructor. A static reference alone does not keep a forwarding
constructor alive.

The standalone view differs from stock 4.3.7's early `onGenerate` callback.
That callback still exposes dead classes and reports public constructors
for a private-parent subclass and an initializer-only class. The standalone
view preserves the parent's access and treats an initializer-only constructor
as private. `M14MacroGenerationTest` checks this distinction separately from
the signatures and forwarded arguments it compares with stock Haxe.

Run `node test/reflaxe_host/hxhx-native-probe.js` for the longer native test.
It compiles the hxhx frontend and the standalone OCaml target into one
executable with Haxe 4.3.7 and `dune build -j 2`. The executable reads
the report sources and standard library from disk with an empty `PATH`.
It needs no stock compiler process or captured application. This build
stays separate from `run-probe.js` because it can take several minutes.

Both probes run the report with stock Haxe first. The report reads an
anonymous record, boxes its amount and stores the value in a `StringMap`.
A missing key triggers a typed catch. An interface call reaches an override
that calls its parent, then a closure subtracts the captured fallback.
The resulting offset feeds an array calculation and an exhaustive enum
switch. The report prints `total=17` and `empty` on separate lines.
The full program also trims a string, round-trips it through `Bytes` and
an `IntMap`, catches a subclass of `haxe.Exception` and wraps its message
in `haxe.ValueException`. The final line is `data`.

Both builds must produce identical ML and Dune files and print the expected
lines from native executables with an empty PATH. Source ranges and derived
IDs in JSON reports can differ. The fixture reads an initialized field inside
the constructor and includes a class with only an implicit initializer.
The inherited constructor initializes a negative field before forwarding
its argument to `super`. The probe checks the argument's identity, live monomorph binding
and verifies that forced references expire when their request ends.

The frontend expands optional calls before DCE, so a copied method body can
keep a private helper alive. A method used as a value still needs its own
declaration. `M14MacroGenerationTest` checks both cases, fresh local IDs,
recursive calls and the explicit `-D no-inline` opt-out. The host keeps calls
it cannot safely expand, including generic methods and helpers with nested
functions. The reports do not exercise general file I/O or Int64 arithmetic.

The CLI effects test also checks two cases where the stock inline
optimization differs from the requested behavior. Stock 4.3.7 can reread a
reassigned receiver, so the reference binds the method before the callback.
The standalone call must return the original worker's ID. Both hosts print
`null` for a skipped string. The test checks the standalone output directly
for `HxString.hx_null_string` because stock can emit a generic null temporary.

The same CLI run compares nullable enum switches, overlapping pairs and
guarded integer captures with stock eval. One guard changes the first
element of an array. The next case must read the original element, and
the caller must still see the mutation. The output `read,guard=1/7`
records one subject evaluation, one guard evaluation and both values.

The component probe compiles `HxSourceOffsetCursor` and `HxSourceRange`
from the parser sources with default DCE. A multibyte comment precedes the
first token. The application prints its Unicode range and the final offset,
then reports the cursor's diagnostic for a rewind. Both compilers must
produce identical ML and Dune files and match the interpreter's output.

`TokenProbe` also runs in the regular suite. It iterates over the result
of a conditional block containing either an empty array or a real `HxToken`.
Both branches execute. The nonempty one reports the token's source position.

`LexerProbe` calls `HxLexer.next()` through the end of input. Both Dune
executables run with an empty PATH and must print the same nine token
positions and values as Haxe 4.3.7. The probe compares the file inventory,
Dune files and ML bytes. It reports differences in four modules separately.
Stock optimizes branches in `HxIntegerLiteral`, inlines more helpers in
`HxLexer`, unrolls a short loop in `HxStringEscape` and records its module
fields under a different class name in `HxTypeRegistry`. Any other byte
difference fails the probe.

Run `node test/reflaxe_host/hxhx-probe.js --parser` separately to compare
the full `ParserStage.parse` path. It reads a method declaration and counts
its arguments and statements. The stock build includes the typer and macro
reification and takes several minutes. This diagnostic tries standalone
generation first and fails on any compiler error, file difference or runtime
mismatch. The full graph now types `TyFunctionParameter.copy` in `TyType.new`
and the guarded comprehension in `TypedGuardedPatternPlan`.

### Remaining standalone typing failures

Save each example separately as `Main.hx` and compare `haxe -main Main --interp`
with the standalone frontend using `--hxhx-ocaml-backend=reflaxe`.

The parser and typer probes stop in `TyperIndex.hx` at the loop over
`moduleIdentities`. One branch calls `StringMap.get` and the other returns
`[]`. A method returning a nullable array also reproduces the error
`value loop requires a resolved iterator protocol`. Stock Haxe prints `7`.
Writing the type of `values` as `Array<Int>` lets the standalone typer proceed.

```haxe
class Main {
  static function read():Null<Array<Int>> return [7];
  static function main() {
    final values = true ? read() : [];
    for (value in values) Sys.println(value);
  }
}
```

Compiling `hxhx.Main` stops at the call to `bindProject` in
`HxhxMacroInterpRuntime.hx`. A function-backed abstract with an implicit
conversion from a callback suffices to reproduce it. Stock Haxe accepts
the program below. The standalone typer reports `No compatible method
signature for collect` unless the lambda parameter has a written type
such as `(seed:Int) -> [3]`.

```haxe
abstract Batch(Int->Array<Int>) from Int->Array<Int> {}
class Main {
  static function collect(batch:Batch):Void {}
  static function main() collect(seed -> [3]);
}
```

### Backend dependencies

The isolated frontend and bridge must compile without the Stage3 emitter
or `reflaxe.ocaml.target`. The shared standalone compiler still uses that
package for literals, construction and publication. The probe compares its
imports against the stock build. Removing those dependencies and switching
the default native hxhx backend are separate steps.

## Lower a typed program over stdio

The WireHost probe separates the stock frontend from the native OCaml target.
It builds the target once, with no application source or captured fixture on
its classpath. Use a fresh directory named `compiler` because Dune derives
the executable name from the output directory.

```sh
node test/reflaxe_host/wire-matrix.js --build .tmp/compiler
exe=.tmp/compiler/_build/default/compiler.exe
REFLAXE_WIRE_COMPILER="$exe" node test/reflaxe_host/run-probe.js --native
node test/reflaxe_host/wire-matrix.js --native-compiler "$exe" --smoke
node test/reflaxe_host/wire-matrix.js --native-compiler "$exe"
```

Use the workspace heavy-job scheduler for these commands on shared machines.
Append a value ID such as `enum_args` to the last command for a single row.
The smoke test sends an unknown type and checks a separate program with
inheritance, a typedef, a binary resource and escaped text.

To lower another program, supply the destination and ordinary Haxe inputs.
The runner supplies the target paths and emit-only flags.

```sh
node test/reflaxe_host/wire-matrix.js --native-compiler "$exe" --emit .tmp/app -cp test/reflaxe_host/fixture -main sample.Main
```

For each row the runner starts two independent stock Haxe compilations.
The first uses the packaged macro target. In the second, `wire.Capture`
retains Haxe's generation view and answers the standalone executable's
queries. It never installs the OCaml target in the macro VM. Only the
executable has an empty PATH. The runner compares the sets and bytes of all
ML and Dune files, then builds the native output and checks its full stdout
against a separate interpreter run. Each row is removed even on failure.

One process pair owns one trusted local request. The versioned handshake
precedes a frame of class paths, defines, resources, declaration types and
the optional main expression handle. The peer serves typed queries until
the completion frame. Handles expire with the process. The
`reflaxe_wire_host` build selects additional declaration and variable fields
in the existing decoders. The constructor slot is shared by all hosts and
plugins. Rebuild plugins alongside their host when this format changes.
Unsupported operations or shapes fail the request. This is an internal
diagnostic tool and assumes trusted inputs and output paths.

## Read the timings

All measurements are wall-clock milliseconds summed over sequential rows.
The stock framework prints `evalMs` around its target driver. `nativeMs`
starts after the initial program frame and includes preparation, capture
ordering, lowering, all subsequent compiler queries and publication.
`ipcMs` is the portion spent in synchronous sends and receives, including
the stock peer's work. It is already included in `nativeMs`. Subtracting it
still leaves the cost of encoding queries and decoding replies.

`evalPipelineMs` and `nativePipelineMs` cover the corresponding whole
invocations, including process startup and stock frontend work.
`buildMs` measures Dune building the emitted applications. The one-time
compiler build, interpreter, byte comparisons and application runs are
outside both lowering measurements.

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
Dune files and ML bytes. It reports differences in three modules separately.
Stock optimizes branches in `HxIntegerLiteral`, inlines more helpers in
`HxLexer` and unrolls a short loop in `HxStringEscape`. The other 78 ML files,
including `HxTypeRegistry`, must match byte for byte.

Run `node test/reflaxe_host/hxhx-probe.js --parser` separately to compare
the full `ParserStage.parse` path. It reads a method declaration and counts
its arguments and statements. The stock build includes the typer and macro
reification and takes several minutes. This diagnostic tries standalone
generation first and fails on any compiler error, file difference or runtime
mismatch. The full graph now types `TyFunctionParameter.copy` in `TyType.new`
and the guarded comprehension in `TypedGuardedPatternPlan`.

### Standalone compiler progress

Slice 10 clears the loop in `TyperIndex` and the call to `bindProject` in
`HxhxMacroInterpRuntime`. Haxe 4.3.7 reports `Null<Array<T>>` for a choice
between a nullable array and `[]` in either order on eval, C++, HashLink and
OCaml. A plain array keeps `Array<T>`. The loop variable has type `T` in both
cases. A nullable result can still be null at runtime.

An implicit function conversion on an abstract can supply the parameter types
of a lambda. The conversion must still accept the complete function. The two
original examples now run as standalone Dune executables with an empty `PATH`.
The loop prints `7`, the empty collector prints nothing and a collector that
invokes the callback prints `3`, all matching stock eval.

#### Slice 11 reproductions

Stock eval and standalone executables with an empty `PATH` agree on all three
examples. Run `node test/reflaxe_host/hxhx-probe.js --module-values` to check
them together, including a macro type error. It also checks that
`Type.allEnums` returns only nullary constructors and that an enum value
keeps its name in the array and after indexing. Save each example in a
separate temporary directory, splitting the files at the filename comments.
Set `CASE` to that directory and `REFLAXE_SRC` to the pinned framework's
`src` directory. Use the raw SDK compiler for the host so the package shim
leaves the application's class paths alone.

```sh
nice -n 5 haxe -cp "$CASE" -main Main --interp
HXHX_FORBID_STAGE0=1 nice -n 5 "$HAXE_STD_PATH/../haxe" \
  -cp "$REFLAXE_SRC" -D reflaxe=4.0.0-beta -D hxhx_stage0_no_stage3 \
  -D hxhx_stage0_no_internal_tools -D hxhx_stage0_no_external_macro_host \
  packages/hxhx/reflaxe-host.hxml --run hxhx.Main --hxhx-ocaml-backend=reflaxe \
  -cp "$CASE" -main Main --ocaml-output "$CASE/app" -D ocaml_no_build
(cd "$CASE/app" && nice -n 5 dune build -j 2 ./app.exe && PATH='' ./_build/default/app.exe)
```

**ParserProbe** now resolves `HxForBinding.fromNames(expression.getTexts())`
in `TypedControlLowering.hx:1096`. The function belongs to
`HxForBinding_Fields_`, while the constructor belongs to the enum.
This example prints `Slot(7)`.

```haxe
// HxForBinding.hx
enum HxForBinding { Slot(n:Int); }
function create():HxForBinding return Slot(7);

// Main.hx
class Main {
  static function take(x:HxForBinding) Sys.println(x);
  static function main() take(HxForBinding.create());
}
```

**TyperProbe** parses a class with one method and calls
`TyperStage.typeResolvedModule` with a single-module index. The guard at
`TyStructuralConstraint.hx:499:3` now sees a `Bool`. This example prints `2`
with the private class present.

```haxe
// Rules.hx
function ok(n:Int):Bool return n > 0;
private class Local {}

// Main.hx
class Main {
  static function main() {
    switch 2 {
      case n if (Rules.ok(n)): Sys.println(n);
      case _:
    }
  }
}
```

**hxhx.Main** gets past `CompilerBundledSourcesMacro.hx:12:47`.
Printing `CompilerBundledSourcesMacro.files().length` with
`-cp packages/hxhx-core/src` reports 23 files under both compilers.
For the smaller example, add `-cp "$CASE/packages/hxhx-core/src"` before
`-main Main` in both commands. Only the macro interpreter sees the guarded
import. The expanded call prints `3`.

```haxe
// packages/hxhx-core/src/CompilerBundledSourcesMacro.hx
#if macro
import haxe.macro.Expr;
#end
class CompilerBundledSourcesMacro {
  public static macro function files():Expr {
    final items = new Array<Expr>();
    function add():Void { items.push(macro 3); }
    add();
    return items[0];
  }
}

// Main.hx
class Main {
  static function main() Sys.println(CompilerBundledSourcesMacro.files());
}
```

#### Slice 12 reproduction

Save this example as `Main.hx` and run the commands above. Stock eval and
the standalone executable with an empty `PATH` both print `[2,3]`.
Node prints `[ 2, 3 ]` for the array in both JavaScript builds. The stock
JS comparison uses `js.Browser.console.log` in place of `Sys.println`.
Printing `Std.string(key)` also gives `[2,3]` on Node.

```haxe
class Main {
  static function main() {
    final xs = [1,2];
    final key = xs.filter(n -> n > 0).map(n -> n + 1);
    Sys.println(key);
  }
}
```

The typer checks the receiver, including the parameter of `filter`, before
it selects `map`. Rebuilding the generic signature used to visit that
parameter again after the second `n`. The typer now reuses the selected
instance signature. Both passes see `xs`, `n`, `n`, then `key`.
This also covers the chain in `TyMethodGenericBinding.collect`.

Copy `test/fixtures/chained_callback_replay/Main.hx` into a fresh `$CASE`
directory to test longer chains, block callbacks, captures and a generic
method with a two-argument callback. The two
chains inside one callback need distinct source ranges so the OCaml
compiler can distinguish repeated calls to the same method.
`nice -n 5 haxe test/m14_typed_body_boundary_integration_test.hxml` checks the local
order and ranges, then runs generated JavaScript under Node. Stock eval,
Node and the standalone executable agree on all six lines.

`node test/reflaxe_host/hxhx-probe.js` also checks the line numbers that
Haxe supplies to an exception constructor inside a method call. The first
constructor is on line 5. The second starts on line 7, one line below its
wrapper. The probe uses `-D absolute-path` so stock Haxe and the standalone
host print the same file name, then checks both messages and the chained
callback result against the executable with an empty `PATH`.

#### Slice 13 reproductions

The three small programs below print `7`, `2` and `2` on Haxe 4.3.7 eval,
JavaScript under Node and standalone OCaml with an empty `PATH`. Save each
as `Main.hx` in its own directory and use the commands from Slice 11.
Run `nice -n 5 node test/reflaxe_host/hxhx-probe.js --records` for a combined
test that also reads nested fields and executes both branches.

**ParserProbe** expands an inline call. In
`TyAliasExpansion.hx:84`, `StringMap.set` receives a record literal for
`AliasExpansionArgument`. The destination has three `final` fields.
The inline helper now uses the same field access check as the call.
It can read the original record without copying it.

```haxe
class Main {
  static extern inline function read(row:{final size:Int;}):Int return row.size;
  static function main() Sys.println(read({size: 7}));
}
```

The fresh literal matters. Stock 4.3.7 rejects a stored `{var size:Int;}`
or a wider mutable record with `Cannot unify final and non-final fields`.
Standalone also accepts these stored records for read-only parameters.
Both reject passing a record with a `final` field to a writable parameter.

**TyperProbe** builds `operands` in `TyperStage.selectIndexedUpdate`.
One switch branch sets `right` to null. The other fields keep their types,
so `finalSources` remains an array of expressions. Here `row.x` stays
`Int` and `xs` has type `Array<Int>`.

```haxe
class Main {
  static function count(xs:Array<Int>) Sys.println(xs.length);
  static function main() {
    final row = true ? {x: 1, y: null} : {x: 2, y: 3};
    final xs = [row.x, 4];
    count(xs);
  }
}
```

Stock `$type` reports `Null<Int>` for `y` here and `Int` with the branches
reversed. Either order can produce null at runtime. Standalone keeps
`Null<Int>` in both orders. The field is still required.

**hxhx.Main** builds an `Expr` with the position from
`host.adapter.currentPos()` in `HxhxMacroInterpRunner`. The target loader
now parses the SDK's `haxe.macro.Expr` without adding `macro` or `eval`.
This selects the `Position` record. The macro interpreter loads the same
module with macro defines and sees the opaque abstract.

```haxe
import haxe.macro.Expr;
typedef Point = {file:String, min:Int, max:Int};
class Main {
  static function point():Point return {file: "a", min: 2, max: 3};
  static function main() {
    final e:Expr = {expr: EConst(CInt("7")), pos: point()};
    Sys.println(e.pos.min);
  }
}
```

#### Slice 14 reproductions

**ParserProbe** now reaches generation. In
`hxhx/macro/MacroGenerationPatterns.hx:203`, `constructors` reports
`macro context: unsupported: invalid constructor observation`. It expects
each read after a constructor test to select a payload slot of that same
constructor. The diagnostic does not name the source switch. The host stops
before publishing OCaml files, so there is no ML comparison or native stdout.

**TyperProbe** reaches `TyperStage.hx:3280:4` in `resolveIndexedAccess`.
The loop `for (candidate in candidates)` reports
`value loop requires a resolved iterator protocol`. The conditional on
line 3251 selects a filtered array of declarations or `[binding.declaration]`.
The declaration field is nullable. This smaller program prints `7` on
stock eval and produces the same iterator diagnostic in standalone.

```haxe
class Entry {
  public final size:Int;
  public function new(n:Int) size = n;
}
class Main {
  static function visit(entries:Array<Entry>, one:Null<Entry>) {
    final selected = one == null ? entries.filter(e -> e.size > 0) : [one];
    for (entry in selected) Sys.println(entry.size);
  }
  static function main() visit([new Entry(7)], null);
}
```

**hxhx.Main** reaches `hxhxmacrointerp/MacroTypedExprInterp.hx:330:13`.
The call `MacroInterpAccess.charCode(text, run(i, env))` reports
`Enum<hxhxmacrointerp.MacroInterpAccess> has no field charCode`.
`MacroInterpAccess.hx` declares the enum on line 10 and the module
function on line 139. Both the typer and driver stop before emission.

To rerun the large probes, use `nice -n 5 node test/reflaxe_host/hxhx-probe.js --parser`
for the parser. For the typer, save the following as `$CASE/TyperProbe.hx`.
Stock eval prints `value=Int`.

```haxe
class TyperProbe {
  static function main():Void {
    final source = "class Step { static function next(n:Int):Int { final value = n + 1; return value; } }";
    final module = new ResolvedModule("Step", "Step.hx", ParserStage.parse(source, "Step.hx"));
    final typed = TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
    final method = typed.getTypedClasses()[0].getFunctions()[0];
    final local = method.getEnvironment().getLocals()[0];
    Sys.println(local.getName() + "=" + local.getType().getDisplay());
  }
}
```

In the Slice 11 standalone command, replace `-cp "$CASE" -main Main` with the
corresponding application arguments. Use a fresh output directory for each run.

| Probe | Application arguments |
| --- | --- |
| Typer | `-cp packages/hxhx-core/src -cp "$CASE" -main TyperProbe` |
| Driver | `-cp packages/hxhx/src -cp packages/hxhx-core/src -cp packages/reflaxe.ocaml/src -main hxhx.Main` |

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

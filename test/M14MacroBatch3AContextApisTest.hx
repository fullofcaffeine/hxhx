import haxe.io.Path;
import haxe.macro.Expr;
import haxe.macro.Type;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroTypeWire;
import sys.FileSystem;
import sys.io.File;

/**
	Focused Gate 1 Lite Batch 3A regression suite covering all four deliverables:
	1. `Context.withImports` (`context.pushImports` / `context.popImports`): single import,
	   alias (`as` and `in`), wildcard (`.*`), `using`, nested `withImports` inheritance and pop,
	   exception restoration, `getLocalImports` reflection, and stack-underflow error handling.
	2. Real `Context.typeExpr` across all key `FieldAccess` and `@:forward` abstract shapes:
	   - Class instance data field (`FInstance`) and method value (`FClosure({c, params}, cf)`)
		 versus method call (`FInstance(c, params, cf)`).
	   - Core `String` instance field (`"foo".length` -> `FInstance`) and method value
		 (`"foo".charAt` -> `FClosure`) versus method call (`"foo".charAt(0)` -> `FInstance`).
	   - Anonymous struct / typedef-to-anon data field (`FAnon`) and method value
		 (`FClosure(null, cf)`) versus method call (`FAnon(cf)`).
	   - Static fields/methods (`FStatic`) and enum constructors (`FEnum`).
	   - `@:forward` abstract over a typedef to an anonymous struct: receiver unwraps via
		 `TCast(inner, null)` whose type preserves `TType(ForwardRecord, [])` without following
		 the typedef away.
	   - Compound expressions (`TBlock`, `TVar`/`TLocal` shared `TVar.id`, `TFunction`, `TIf`,
		 `TSwitch`, `TTry`/`TThrow`, `TWhile`, `TFor`, `TReturn`, `TNew`, `TArray`, `TArrayDecl`,
		 `TObjectDecl`, `TTypeExpr`).
	3. `TypedExprTools.toString` (`pretty = false` and `pretty = true`), `Context.getTypedExpr`,
	   `Context.storeTypedExpr` (bare `EConst` for `TConst` valid in `switch` cases, and full
	   `TFunction` surviving across methods), and `Context.storeExpr` executed in a child `--interp`
	   run against `packages/hxhx-core/macro_plugin_std`.
	4. Native OCaml Stage3 `HxMap.ml` tagged runtime predicates (`is_string_map`, `is_int_map`,
	   `is_object_map`) + `Stage3OcamlMapCalls` `ObjectKeys` (`[{x: 1} => 2]`) + native
	   `MacroContextMakeExpr` Map conversion (`IntMap`, `StringMap`, `ObjectMap`, empty maps, and
	   deterministic key sorting).
**/
class M14MacroBatch3AContextApisTest {
	static function main():Void {
		final root = Path.normalize(".tmp/m14_macro_batch3a_" + Std.string(Date.now().getTime()));
		deleteTree(root);
		FileSystem.createDirectory(root);
		var failure:Null<String> = null;
		try {
			verifyWithImports(root);
			verifyTypeExprFieldAccessAndForwarding(root);
			verifyTypedExprToolsAndStoreExpr(root);
			verifyNativeOcamlHxMapAndMakeExpr(root);
			MacroState.reset();
		} catch (error:String) {
			failure = error;
		} catch (error:haxe.Exception) {
			failure = error.message;
		}
		deleteTree(root);
		if (failure != null)
			throw failure;
		Sys.println("M14_MACRO_BATCH3A_CONTEXT_APIS:PASS");
	}

	/**
		Verify `context.pushImports` / `context.popImports` (`Context.withImports`) on a real
		multi-module `TyperContext`: single import, `as`/`in` alias, `.*` wildcard, `using`,
		nested inheritance, exception restoration, `getLocalImports`, and underflow rejection.
	**/
	static function verifyWithImports(root:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "with_imports", "src"]);
		ensureDirectory(Path.join([srcDir, "dep"]));
		File.saveContent(Path.join([srcDir, "dep", "TextUtil.hx"]), [
			"package dep;",
			"class TextUtil {",
			"\tpublic static function label():String return \"ok\";",
			"\tpublic static function wrap(value:String):String return \"[\" + value + \"]\";",
			"}"
		].join("\n"));
		File.saveContent(Path.join([srcDir, "dep", "TagUtil.hx"]), [
			"package dep;",
			"class TagUtil {",
			"\tpublic static function code():Int return 7;",
			"}"
		].join("\n"));
		final mainFile = Path.join([srcDir, "Main.hx"]);
		File.saveContent(mainFile, "class Main {\n\tstatic function main():Void {}\n}\n");

		final typer = M14MacroContextTypeTest.typerAt(mainFile);
		final services = MacroContextHostServices.forCall(mainFile, null, typer);
		final call = (request:String) -> MacroContextHostServices.handle(services, request);
		final wire = new MacroTypeWire(call);

		function withImports<T>(imports:Array<String>, usings:Array<String>, body:() -> T):T {
			MacroContextWire.readUnit(call(MacroContextWire.requestPushImports(imports, usings)));
			try {
				final result = body();
				MacroContextWire.readUnit(call(MacroContextWire.requestPopImports()));
				return result;
			} catch (error:haxe.Exception) {
				MacroContextWire.readUnit(call(MacroContextWire.requestPopImports()));
				throw error;
			} catch (error:String) {
				MacroContextWire.readUnit(call(MacroContextWire.requestPopImports()));
				throw error;
			}
		}

		function localImportNames():Array<String> {
			final items = MacroContextWire.readImportExprs(call(MacroContextWire.requestGetLocalImports()));
			return [
				for (item in items) {
					final path = [for (part in item.path) part.name].join(".");
					switch item.mode {
						case INormal:
							path;
						case IAsName(alias):
							path + " as " + alias;
						case IAll:
							path + ".*";
					}
				}
			];
		}

		function expectTypeError(expr:Expr, label:String):Void {
			final threw = try {
				wire.typeof(expr);
				false;
			} catch (_:haxe.macro.Expr.Error) {
				true;
			};
			require(threw, label + ": expected typing error");
		}

		// Baseline: dep.* is not imported in Main.hx.
		expectTypeError(macro TextUtil.label, "baseline TextUtil");
		expectTypeError(macro TagUtil.code, "baseline TagUtil");

		// 1. Single class import.
		final singleType = withImports(["dep.TextUtil"], [], () -> {
			require(localImportNames().indexOf("dep.TextUtil") >= 0, "getLocalImports should include dep.TextUtil");
			return wire.toString(wire.typeof(macro TextUtil.label()));
		});
		require(singleType == "String", "single import TextUtil.label(): " + singleType);
		expectTypeError(macro TextUtil.label, "after single import pop");

		// 2. Alias imports (`as` and `in`).
		withImports(["dep.TextUtil as TU", "dep.TagUtil.code in readCode"], [], () -> {
			final names = localImportNames();
			require(names.indexOf("dep.TextUtil as TU") >= 0, "alias as import missing: " + names.join(", "));
			require(names.indexOf("dep.TagUtil.code as readCode") >= 0, "alias in import missing: " + names.join(", "));
			require(wire.toString(wire.typeof(macro TU.label())) == "String", "alias TU.label()");
			require(wire.toString(wire.typeof(macro readCode())) == "Int", "alias readCode()");
			return 0;
		});
		expectTypeError(macro TU.label, "after alias pop");

		// 3. Wildcard import (`.*`).
		withImports(["dep.TextUtil.*"], [], () -> {
			require(localImportNames().indexOf("dep.TextUtil.*") >= 0, "wildcard import missing");
			require(wire.toString(wire.typeof(macro label())) == "String", "wildcard label()");
			return 0;
		});
		require(wire.toString(wire.typeof(macro label())) != "String", "label() must not resolve after wildcard pop");

		// 4. Static extension (`using`).
		withImports([], ["dep.TextUtil"], () -> {
			require(wire.toString(wire.typeof(macro "hi".wrap())) == "String", "using dep.TextUtil");
			return 0;
		});

		// 5. Nested `withImports` inherits outer imports/usings and pops one layer at a time.
		withImports(["dep.TextUtil"], [], () -> {
			require(wire.toString(wire.typeof(macro TextUtil.label())) == "String", "outer TextUtil");
			expectTypeError(macro TagUtil.code, "outer does not see TagUtil yet");
			withImports(["dep.TagUtil"], ["dep.TextUtil"], () -> {
				require(wire.toString(wire.typeof(macro TextUtil.label())) == "String", "inner inherits TextUtil");
				require(wire.toString(wire.typeof(macro TagUtil.code())) == "Int", "inner sees TagUtil");
				require(wire.toString(wire.typeof(macro "ok".wrap())) == "String", "inner sees using TextUtil");
				return 0;
			});
			require(wire.toString(wire.typeof(macro TextUtil.label())) == "String", "outer still sees TextUtil after inner pop");
			expectTypeError(macro TagUtil.code, "outer no longer sees TagUtil after inner pop");
			return 0;
		});
		expectTypeError(macro TextUtil.label, "after outer pop");

		// 6. Exception restoration: throwing inside body must still pop the import scope.
		final caught = try {
			withImports(["dep.TextUtil"], [], () -> {
				require(wire.toString(wire.typeof(macro TextUtil.label())) == "String", "before throw");
				throw "boom_inside_with_imports";
				return 0;
			});
			"";
		} catch (error:String) {
			error;
		};
		require(caught == "boom_inside_with_imports", "withImports must propagate thrown exception: " + caught);
		expectTypeError(macro TextUtil.label, "after thrown withImports");

		// 7. Underflow `popImports` returns a clean wire error.
		final underflow = try {
			MacroContextWire.readUnit(call(MacroContextWire.requestPopImports()));
			"";
		} catch (error:String) {
			error;
		};
		require(underflow.indexOf("context.popImports") >= 0, "popImports underflow should fail cleanly: " + underflow);

		// 8. Malformed import/using directives are rejected as invalid without mutating scope.
		for (badImport in ["", ".*", "a..b", "dep.TextUtil as a.b"]) {
			final err = try {
				MacroContextWire.readUnit(call(MacroContextWire.requestPushImports([badImport], [])));
				"";
			} catch (error:String) {
				error;
			};
			require(err.indexOf("Context.withImports") >= 0, "malformed import `" + badImport + "` must fail cleanly: " + err);
		}
		for (badUsing in ["", "a b", "a..b"]) {
			final err = try {
				MacroContextWire.readUnit(call(MacroContextWire.requestPushImports([], [badUsing])));
				"";
			} catch (error:String) {
				error;
			};
			require(err.indexOf("Context.withImports") >= 0, "malformed using `" + badUsing + "` must fail cleanly: " + err);
		}
		expectTypeError(macro TextUtil.label, "malformed pushes must not leak scope");
		require(MacroState.getContextUnsupported() == 0, "withImports must not count unsupported responses");
	}

	/**
		Verify real `Context.typeExpr` AST export and decoding across `FInstance`, `FClosure`
		(class & anonymous/typedef), `FAnon`, `FStatic`, `FEnum`, `@:forward` abstract preserving
		`TType(...)`, and rich compound expression trees.
	**/
	static function verifyTypeExprFieldAccessAndForwarding(root:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "type_expr", "src"]);
		ensureDirectory(srcDir);
		final mainFile = Path.join([srcDir, "Main.hx"]);
		File.saveContent(mainFile, [
			"class PairBox<A, B> {",
			"\tpublic static var tag:String = \"pair\";",
			"\tpublic static function makeTag():Int return 1;",
			"\tpublic var count:Int;",
			"\tpublic function new(count:Int) this.count = count;",
			"\tpublic function mapKey(a:A):B return cast a;",
			"}",
			"typedef AnonCallable = {",
			"\tvar count:Int;",
			"\tfunction run(x:Int):String;",
			"}",
			"typedef ForwardRecord = {",
			"\tvar label:String;",
			"}",
			"@:forward",
			"abstract ForwardBox(ForwardRecord) {",
			"\tpublic inline function new(v:ForwardRecord) this = v;",
			"}",
			"typedef MultiRecord = {",
			"\tvar keep:String;",
			"\tvar hidden:Int;",
			"\tvar shared:String;",
			"\tvar ownProp:String;",
			"}",
			"@:forward(keep, shared, ownProp)",
			"abstract SelectiveBox(MultiRecord) {",
			"\tpublic static var shared:Int = 99;",
			"\tpublic static function helper():String return \"abs\";",
			"\tpublic var ownProp(get, never):Int;",
			"\tinline function get_ownProp():Int return 1;",
			"\tpublic inline function new(v:MultiRecord) this = v;",
			"}",
			"@:forward(keep)",
			"@:forward(hidden)",
			"abstract UnionForwardBox(MultiRecord) {",
			"\tpublic inline function new(v:MultiRecord) this = v;",
			"}",
			"@:forward",
			"@:forward(keep)",
			"abstract AllPlusSelectiveBox(MultiRecord) {",
			"\tpublic inline function new(v:MultiRecord) this = v;",
			"}",
			"enum Mode {",
			"\tFast;",
			"\tSlow(ms:Int);",
			"}",
			"class Main {",
			"\tpublic static var box:PairBox<String, Int> = new PairBox(1);",
			"\tpublic static var anon:AnonCallable = null;",
			"\tpublic static var fwd:ForwardBox = new ForwardBox({label: \"hi\"});",
			"\tpublic static var sel:SelectiveBox = new SelectiveBox({keep: \"k\", hidden: 4, shared: \"s\", ownProp: \"p\"});",
			"\tpublic static var unionFwd:UnionForwardBox = new UnionForwardBox({keep: \"k\", hidden: 4, shared: \"s\", ownProp: \"p\"});",
			"\tpublic static var allFwd:AllPlusSelectiveBox = new AllPlusSelectiveBox({keep: \"k\", hidden: 4, shared: \"s\", ownProp: \"p\"});",
			"\tpublic static var mode:Mode = Mode.Fast;",
			"\tstatic function withLocal(param:Int):Void {",
			"\t\tvar localVal = param + 1;",
			"\t\tfunction heading(...words) { final title = (words[1] : String); return title; }",
			"\t}",
			"\tstatic function main():Void {}",
			"}"
		].join("\n"));

		final typer = M14MacroContextTypeTest.typerAt(mainFile);
		final services = MacroContextHostServices.forCall(mainFile, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));
		final placeholdersBefore = MacroState.getTypedExprBodyPlaceholders();

		// 1. Class instance field -> FInstance(PairBox, [String, Int], count).
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.box.count).expr {
			case TField(_, FInstance(c, params, cf)):
				require(c.get().name == "PairBox", "FInstance class name: " + c.get().name);
				require(params.length == 2
					&& wire.toString(params[0]) == "String"
					&& wire.toString(params[1]) == "Int", "FInstance params");
				require(cf.get().name == "count", "FInstance field name: " + cf.get().name);
			case other:
				throw "Main.box.count expected FInstance, got " + other;
		}

		// 2. Class instance method value -> FClosure({c: PairBox, params: [String, Int]}, mapKey).
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.box.mapKey).expr {
			case TField(_, FClosure(c, cf)):
				require(c != null && c.c.get().name == "PairBox", "FClosure class owner");
				require(c.params.length == 2
					&& wire.toString(c.params[0]) == "String"
					&& wire.toString(c.params[1]) == "Int", "FClosure params");
				require(cf.get().name == "mapKey", "FClosure method name: " + cf.get().name);
			case other:
				throw "Main.box.mapKey expected FClosure, got " + other;
		}

		// 3. Class instance method call -> TCall(TField(..., FInstance(PairBox, ...)), args).
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.box.mapKey("k")).expr {
			case TCall({expr: TField(_, FInstance(c, params, cf))}, [{expr: TConst(TString("k"))}]):
				require(c.get().name == "PairBox" && params.length == 2 && cf.get().name == "mapKey", "method call FInstance");
			case other:
				throw "Main.box.mapKey(\"k\") expected TCall(FInstance), got " + other;
		}

		// 4. Core String instance field vs method value vs method call.
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro "foo".length).expr {
			case TField(_, FInstance(c, params, cf)):
				require(c.get().name == "String" && params.length == 0 && cf.get().name == "length", "String.length FInstance");
			case other:
				throw "\"foo\".length expected FInstance(String, length), got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro "foo".charAt).expr {
			case TField(_, FClosure(c, cf)):
				require(c != null && c.c.get().name == "String" && c.params.length == 0 && cf.get().name == "charAt", "String.charAt FClosure");
			case other:
				throw "\"foo\".charAt expected FClosure(String, charAt), got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro "foo".charAt(0)).expr {
			case TCall({expr: TField(_, FInstance(c, params, cf))}, [{expr: TConst(TInt(0))}]):
				require(c.get().name == "String" && params.length == 0 && cf.get().name == "charAt", "String.charAt(0) FInstance");
			case other:
				throw "\"foo\".charAt(0) expected TCall(FInstance(String, charAt)), got " + other;
		}

		// 5. Anonymous / typedef-to-anon field vs method value vs method call.
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.anon.count).expr {
			case TField(_, FAnon(cf)):
				require(cf.get().name == "count", "anon count FAnon");
			case other:
				throw "Main.anon.count expected FAnon, got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.anon.run).expr {
			case TField(_, FClosure(c, cf)):
				require(c == null && cf.get().name == "run", "anon method read expected FClosure(null, run)");
			case other:
				throw "Main.anon.run expected FClosure(null, run), got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.anon.run(3)).expr {
			case TCall({expr: TField(_, FAnon(cf))}, [{expr: TConst(TInt(3))}]):
				require(cf.get().name == "run", "anon method call expected FAnon(run)");
			case other:
				throw "Main.anon.run(3) expected TCall(FAnon(run)), got " + other;
		}

		// 6. Static field/method (`FStatic`) and enum constructor (`FEnum`).
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro PairBox.tag).expr {
			case TField(_, FStatic(c, cf)):
				require(c.get().name == "PairBox" && cf.get().name == "tag", "PairBox.tag FStatic");
			case other:
				throw "PairBox.tag expected FStatic, got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro PairBox.makeTag).expr {
			case TField(_, FStatic(c, cf)):
				require(c.get().name == "PairBox" && cf.get().name == "makeTag", "PairBox.makeTag FStatic");
			case other:
				throw "PairBox.makeTag expected FStatic, got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Mode.Fast).expr {
			case TField(_, FEnum(e, ef)):
				require(e.get().name == "Mode" && ef.name == "Fast", "Mode.Fast FEnum");
			case other:
				throw "Mode.Fast expected FEnum, got " + other;
		}
		// Parameterized enum constructor call and value read (`Mode.Slow(10)` & `Mode.Slow`).
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Mode.Slow(10)).expr {
			case TCall({expr: TField({expr: TTypeExpr(TEnumDecl(recvEnum))}, FEnum(e, ef))}, [{expr: TConst(TInt(10))}]):
				require(recvEnum.get().name == "Mode" && e.get().name == "Mode" && ef.name == "Slow", "Mode.Slow(10) FEnum");
			case other:
				throw "Mode.Slow(10) expected TCall(TField(TTypeExpr(TEnumDecl), FEnum(Mode, Slow)), [10]), got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Mode.Slow).expr {
			case TField(_, FEnum(e, ef)):
				require(e.get().name == "Mode" && ef.name == "Slow", "Mode.Slow FEnum");
			case other:
				throw "Mode.Slow expected FEnum, got " + other;
		}
		// Abstract static field and static method (`FStatic` must carry a valid `class` record with `KAbstractImpl`).
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro SelectiveBox.shared).expr {
			case TField(_, FStatic(c, cf)):
				final implClass = c.get();
				require(implClass.name == "SelectiveBox_Impl_"
					&& cf.get().name == "shared", "SelectiveBox.shared FStatic: " + implClass.name);
				switch implClass.kind {
					case KAbstractImpl(absRef):
						require(absRef.get().name == "SelectiveBox", "KAbstractImpl owner");
					case otherKind:
						throw "SelectiveBox.shared expected KAbstractImpl, got " + otherKind;
				}
			case other:
				throw "SelectiveBox.shared expected FStatic, got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro SelectiveBox.helper()).expr {
			case TCall({expr: TField(_, FStatic(c, cf))}, []):
				final implClass = c.get();
				require(implClass.name == "SelectiveBox_Impl_"
					&& cf.get().name == "helper", "SelectiveBox.helper() FStatic: " + implClass.name);
				switch implClass.kind {
					case KAbstractImpl(absRef):
						require(absRef.get().name == "SelectiveBox", "KAbstractImpl helper owner");
					case otherKind:
						throw "SelectiveBox.helper() expected KAbstractImpl, got " + otherKind;
				}
			case other:
				throw "SelectiveBox.helper() expected TCall(FStatic), got " + other;
		}

		// 7. `@:forward` abstract over typedef: receiver unwraps with `TCast(inner, null)` keeping `TType(ForwardRecord, [])`.
		final fwdRead = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.fwd.label);
		require(wire.toString(fwdRead.t) == "String", "Main.fwd.label type must be String, got " + wire.toString(fwdRead.t));
		switch fwdRead.expr {
			case TField(castRecv, FAnon(cf)):
				require(cf.get().name == "label", "forwarded field must be FAnon(label)");
				switch castRecv.t {
					case TType(tdRef, []):
						require(tdRef.get().name == "ForwardRecord", "cast receiver must preserve TType(ForwardRecord, [])");
					case otherType:
						throw "expected cast receiver type TType(ForwardRecord, []), got " + otherType;
				}
				switch castRecv.expr {
					case TCast(inner, null):
						switch inner.t {
							case TAbstract(abRef, []):
								require(abRef.get().name == "ForwardBox", "inner receiver must remain ForwardBox");
							case otherInner:
								throw "expected inner receiver TAbstract(ForwardBox), got " + otherInner;
						}
					case otherRecv:
						throw "expected TCast(inner, null) receiver for @:forward abstract, got " + otherRecv;
				}
			case other:
				throw "Main.fwd.label expected TField(TCast, FAnon), got " + other;
		}

		// 7b. Selective `@:forward(f1, f2)`, static non-shadowing, property shadowing, and multi-entry union.
		final selKeep = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.sel.keep);
		require(wire.toString(selKeep.t) == "String", "Main.sel.keep type: " + wire.toString(selKeep.t));
		switch selKeep.expr {
			case TField({expr: TCast(_, null), t: TType(tdRef, [])}, FAnon(cf)):
				require(tdRef.get().name == "MultiRecord" && cf.get().name == "keep", "SelectiveBox.keep forward");
			case other:
				throw "Main.sel.keep expected forwarded TField(TCast, FAnon), got " + other;
		}
		final selHidden = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.sel.hidden);
		switch selHidden.expr {
			case TField({expr: TCast(_, null)}, _):
				throw "Main.sel.hidden must NOT be forwarded by @:forward(keep, shared, ownProp)";
			case _:
		}
		// Static field `SelectiveBox.shared:Int` must NOT shadow underlying instance field `shared:String`.
		final selShared = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.sel.shared);
		require(wire.toString(selShared.t) == "String", "Main.sel.shared must read underlying String, got " + wire.toString(selShared.t));
		switch selShared.expr {
			case TField({expr: TCast(_, null), t: TType(tdRef, [])}, FAnon(cf)):
				require(tdRef.get().name == "MultiRecord" && cf.get().name == "shared", "SelectiveBox.shared forward");
			case other:
				throw "Main.sel.shared expected forwarded TField(TCast, FAnon), got " + other;
		}
		// Own instance property `SelectiveBox.ownProp:Int` MUST shadow underlying `ownProp:String`.
		final selOwnProp = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.sel.ownProp);
		require(wire.toString(selOwnProp.t) == "Int", "Main.sel.ownProp must read abstract property Int, got " + wire.toString(selOwnProp.t));
		switch selOwnProp.expr {
			case TField({expr: TCast(_, null)}, _):
				throw "Main.sel.ownProp must NOT unwrap through @:forward when abstract declares own property";
			case _:
		}
		// Multiple `@:forward(keep) @:forward(hidden)` unions both fields; `@:forward @:forward(keep)` forwards all.
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.unionFwd.keep).expr {
			case TField({expr: TCast(_, null), t: TType(tdRef, [])}, FAnon(cf)):
				require(tdRef.get().name == "MultiRecord" && cf.get().name == "keep", "UnionForwardBox.keep");
			case other:
				throw "Main.unionFwd.keep expected forward, got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.unionFwd.hidden).expr {
			case TField({expr: TCast(_, null), t: TType(tdRef, [])}, FAnon(cf)):
				require(tdRef.get().name == "MultiRecord" && cf.get().name == "hidden", "UnionForwardBox.hidden");
			case other:
				throw "Main.unionFwd.hidden expected forward, got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro Main.allFwd.hidden).expr {
			case TField({expr: TCast(_, null), t: TType(tdRef, [])}, FAnon(cf)):
				require(tdRef.get().name == "MultiRecord" && cf.get().name == "hidden", "AllPlusSelectiveBox.hidden");
			case other:
				throw "Main.allFwd.hidden expected forward, got " + other;
		}

		// 8. Compound expressions: shared TVar.id across TVar + TLocal, TFunction, TTry/TThrow, TFor, TIf, TWhile, TSwitch.
		final blockTyped = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro {
			var acc = 0;
			for (i in 0...3) {
				if (i == 1)
					continue;
				acc += i;
			}
			acc;
		});
		switch blockTyped.expr {
			case TBlock(stmts):
				require(stmts.length == 3, "expected 3 statements in block, got " + stmts.length);
				var declId = -1;
				switch stmts[0].expr {
					case TVar(v, {expr: TConst(TInt(0))}):
						declId = v.id;
						require(v.name == "acc" && declId > 0, "TVar acc");
					case other:
						throw "expected TVar acc, got " + other;
				}
				switch stmts[2].expr {
					case TLocal(v):
						require(v.id == declId && v.name == "acc", "TLocal must share TVar.id (" + v.id + " vs " + declId + ")");
					case other:
						throw "expected TLocal acc, got " + other;
				}
			case other:
				throw "expected TBlock, got " + other;
		}

		final fnTyped = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro function(x:Int):Int {
			try {
				if (x < 0)
					throw "neg";
				return x + 1;
			} catch (err:String) {
				return 0;
			}
		});
		switch fnTyped.expr {
			case TFunction(fu):
				require(fu.args.length == 1 && fu.args[0].v.name == "x", "TFunction arg x");
				require(wire.toString(fu.t) == "Int", "TFunction return type Int");
			case other:
				throw "expected TFunction, got " + other;
		}

		final switchTyped = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro switch (1) {
			case 1: "one";
			default: "other";
		});
		switch switchTyped.expr {
			case TSwitch({expr: TParenthesis({expr: TConst(TInt(1))})}, cases, edef):
				require(cases.length == 1 && edef != null, "TSwitch cases/default");
			case other:
				throw "expected TSwitch, got " + other;
		}

		// 9. Ordinary non-block function bodies must NOT be wrapped in an extra `TReturn(...)`,
		//    while arrow lambdas DO wrap expression bodies in `TReturn(...)`.
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro function(x:Int):Int if (x > 0)
			return 1
		else
			return 2).expr {
			case TFunction(fu):
				switch fu.expr.expr {
					case TIf(_, {expr: TReturn({expr: TConst(TInt(1))})}, {expr: TReturn({expr: TConst(TInt(2))})}):
					case other:
						throw "non-block if-function body must stay TIf (not TReturn(TIf)), got " + other;
				}
			case other:
				throw "expected TFunction for if-function, got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro function(x:Int):Int try
			return x
		catch (e:String)
			return 0).expr {
			case TFunction(fu):
				switch fu.expr.expr {
					case TTry({expr: TReturn(_)}, [{expr: {expr: TReturn(_)}}]):
					case other:
						throw "non-block try-function body must stay TTry (not TReturn(TTry)), got " + other;
				}
			case other:
				throw "expected TFunction for try-function, got " + other;
		}
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro(x:Int) -> x + 1).expr {
			case TFunction(fu):
				switch fu.expr.expr {
					case TReturn({expr: TBinop(OpAdd, _, _)}) | TMeta({name: ":implicitReturn"}, {expr: TReturn({expr: TBinop(OpAdd, _, _)})}):
					case other:
						throw "arrow lambda expression body should have a single return (never double-wrapped), got " + other;
				}
			case other:
				throw "expected TFunction for arrow lambda, got " + other;
		}

		// 10. Optional parameter without default value must emit `TConst(TNull)` so optionality survives.
		switch hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro function(?x:Int):Int return x == null ? 0 : x).expr {
			case TFunction(fu):
				require(fu.args.length == 1 && fu.args[0].value != null, "optional param without default must carry TConst(TNull)");
				switch fu.args[0].value.expr {
					case TConst(TNull):
					case other:
						throw "optional param default expected TConst(TNull), got " + other;
				}
			case other:
				throw "expected TFunction for optional param, got " + other;
		}

		// 11. Nested array comprehensions must allocate distinct accumulator TVar names and IDs.
		final compTyped = hxhxmacrohost.MacroTypedExprWire.typeExpr(wire, macro [for (i in 0...2) [for (j in 0...2) i + j]]);
		final compVars = new Array<{id:Int, name:String}>();
		function collectCompVars(te:TypedExpr):Void {
			switch te.expr {
				case TVar(v, eo):
					if (StringTools.startsWith(v.name, "__hxhx_comp_"))
						compVars.push({id: v.id, name: v.name});
					if (eo != null)
						collectCompVars(eo);
				case TBlock(el):
					for (item in el)
						collectCompVars(item);
				case TFor(_, e1, e2):
					collectCompVars(e1);
					collectCompVars(e2);
				case TCall(e1, el):
					collectCompVars(e1);
					for (item in el)
						collectCompVars(item);
				case TIf(e1, e2, e3):
					collectCompVars(e1);
					collectCompVars(e2);
					if (e3 != null)
						collectCompVars(e3);
				case _:
			}
		}
		collectCompVars(compTyped);
		require(compVars.length == 2, "expected 2 nested comprehension accumulator TVars, got " + compVars.length);
		require(compVars[0].name != compVars[1].name && compVars[0].id != compVars[1].id,
			"nested comprehensions must have distinct accumulator TVars: " + Std.string(compVars));

		// 12. Context.typeExpr inside a call-site prefix scope sees method params and prefix locals,
		//     and repeated typeExpr + typeof queries reuse cachedCallSiteScope without corruption.
		final mainClassDecl = HxModuleDecl.getMainClass(ParserStage.parse(File.getContent(mainFile), mainFile).getDecl());
		final withLocalDecl = HxClassDecl.getFunctions(mainClassDecl)[0];
		final callSiteScope = new TyMacroCallSiteScope(Method(withLocalDecl, mainClassDecl, true), [BlockStatements(HxFunctionDecl.getBody(withLocalDecl))]);
		final scopedTyper:hxhx.macro.MacroCallTyper = {
			context: typer.context,
			loader: typer.loader,
			callSite: callSiteScope
		};
		final scopedServices = MacroContextHostServices.forCall(mainFile, null, scopedTyper);
		final scopedWire = new MacroTypeWire(request -> MacroContextHostServices.handle(scopedServices, request));
		final firstScoped = hxhxmacrohost.MacroTypedExprWire.typeExpr(scopedWire, macro localVal + param);
		switch firstScoped.expr {
			case TBinop(OpAdd, {expr: TLocal(lv)}, {expr: TLocal(pv)}):
				require(lv.name == "localVal" && pv.name == "param", "scoped typeExpr local names: " + lv.name + ", " + pv.name);
				require(scopedWire.toString(firstScoped.t) == "Int", "scoped typeExpr result type: " + scopedWire.toString(firstScoped.t));
			case other:
				throw "scoped typeExpr expected TBinop(OpAdd, TLocal, TLocal), got " + other;
		}
		final secondScoped = hxhxmacrohost.MacroTypedExprWire.typeExpr(scopedWire, macro localVal * 2);
		require(scopedWire.toString(secondScoped.t) == "Int", "second scoped typeExpr result type: " + scopedWire.toString(secondScoped.t));
		require(scopedWire.toString(scopedWire.typeof(macro localVal)) == "Int", "follow-up typeof after typeExpr");
		final heading = scopedWire.toString(scopedWire.typeof(macro heading));
		require(heading == "(words : haxe.Rest<String>) -> String", "inferred rest parameter in macro scope: " + heading);
		require(scopedWire.toString(scopedWire.typeof(macro heading("left", "east"))) == "String", "rest call result");
		final mismatch = try {
			scopedWire.typeof(macro heading("left", 2));
			null;
		} catch (error:haxe.macro.Expr.Error) {
			error.message;
		}
		require(mismatch != null && mismatch.indexOf("Int should be String") >= 0, "rest argument diagnostic: " + mismatch);

		require(MacroState.getTypedExprBodyPlaceholders() - placeholdersBefore == 0, "real typeExpr must not increment placeholder counter");
		require(MacroState.getContextUnsupported() == 0, "real typeExpr must not count unsupported responses");
	}

	/**
		Exercise `TypedExprTools.toString`, `MacroTypedExprToExpr.toExpr`, `storeTypedExpr`, and
		`Context.storeExpr` patterns (`Issue7359` switch constant + `Issue3914` stored function
		reused across methods) using real `macro_plugin_std` modules, and prove the emitted syntax
		compiles and executes cleanly under Haxe!
	**/
	static function verifyTypedExprToolsAndStoreExpr(root:String):Void {
		final dir = Path.join([root, "typed_expr_roundtrip"]);
		ensureDirectory(Path.join([dir, "overlay", "haxe", "macro"]));
		// Minimal Context overlay for --interp that wires toComplexType directly so
		// `MacroTypedExprToExpr` runs unmocked against real `TypedExpr` values.
		File.saveContent(Path.join([dir, "overlay", "haxe", "macro", "Context.hx"]), [
			"package haxe.macro;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Type;",
			"import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWirePosition;",
			"import hxhxmacrohost.MacroTypedExprToExpr;",
			"class Context {",
			"\t@:allow(haxe.macro.TypeTools)",
			"\tstatic final types = new SimpleTypes();",
			"\tpublic static function makePosition(inf:{min:Int, max:Int, file:String}):Position {",
			"\t\tfinal facts:MacroSyntaxWirePosition = {file: inf.file, min: inf.min, max: inf.max};",
			"\t\treturn cast facts;",
			"\t}",
			"\tpublic static function getPosInfos(p:Position):{min:Int, max:Int, file:String} {",
			"\t\tfinal facts:MacroSyntaxWirePosition = cast p;",
			"\t\treturn {min: facts.min, max: facts.max, file: facts.file};",
			"\t}",
			"\tpublic static function currentPos():Position return makePosition({min: 0, max: 0, file: \"rt.hx\"});",
			"\tpublic static function error(msg:String, pos:Position, ?depth:Int = 0):Dynamic throw msg;",
			"\tpublic static function follow(t:Type, ?once:Bool):Type return t;",
			"\tpublic static function followWithAbstracts(t:Type, ?once:Bool = false):Type return t;",
			"\tpublic static function resolveType(t:ComplexType, p:Position):Type throw \"unused\";",
			"\tpublic static function unify(t1:Type, t2:Type):Bool return false;",
			"\tpublic static function getTypedExpr(t:TypedExpr):Expr return MacroTypedExprToExpr.toExpr(t, type -> toComplexType(type));",
			"\tpublic static function storeTypedExpr(t:TypedExpr):Expr return MacroTypedExprToExpr.storeTypedExpr(t, type -> toComplexType(type));",
			"\tpublic static function storeExpr(e:Expr):Expr return storeTypedExpr(typeExpr(e));",
			"\tpublic static function typeExpr(e:Expr):TypedExpr {",
			"\t\treturn switch e.expr {",
			"\t\t\tcase EConst(CString(s, _)): {expr: TConst(TString(s)), pos: e.pos, t: TDynamic(null)};",
			"\t\t\tcase _: {expr: TConst(TNull), pos: e.pos, t: TDynamic(null)};",
			"\t\t};",
			"\t}",
			"\tpublic static function toComplexType(t:Null<Type>):Null<ComplexType> {",
			"\t\tif (t == null) return null;",
			"\t\treturn switch t {",
			"\t\t\tcase TAbstract(a, []): TPath({pack: a.get().pack, name: a.get().name, params: []});",
			"\t\t\tcase TInst(c, []): TPath({pack: c.get().pack, name: c.get().name, params: []});",
			"\t\t\tcase _: null;",
			"\t\t};",
			"\t}",
			"}",
			"private class SimpleTypes {",
			"\tpublic function new() {}",
			"\tpublic function toString(t:Type):String return \"\";",
			"}"
		].join("\n"));

		final generatedPath = Path.join([dir, "GeneratedTarget.hx"]);
		File.saveContent(Path.join([dir, "EmitProbe.hx"]), [
			"import haxe.macro.Context;",
			"import haxe.macro.Expr;",
			"import haxe.macro.Printer;",
			"import haxe.macro.Type;",
			"import haxe.macro.TypedExprTools;",
			"import sys.io.File;",
			"class EmitProbe {",
			"\tstatic var storedFnExpr:Null<Expr> = null;",
			"\tstatic var storedConstExpr:Null<Expr> = null;",
			"\tstatic function main():Void {",
			"\t\tfinal pos = Context.currentPos();",
			"\t\tfinal tInt = absType(\"Int\");",
			"\t\tfinal tStr = clsType(\"String\");",
			"\t\tfinal tBool = absType(\"Bool\");",
			"\t\tfinal xVar:TVar = {id: 1, name: \"x\", t: tInt, capture: false, extra: null, meta: null, isStatic: false};",
			"\t\tfinal sumVar:TVar = {id: 2, name: \"sum\", t: tInt, capture: false, extra: null, meta: null, isStatic: false};",
			"\t\tfinal errVar:TVar = {id: 3, name: \"err\", t: tStr, capture: false, extra: null, meta: null, isStatic: false};",
			"\t\tfinal constTe:TypedExpr = {expr: TConst(TInt(42)), pos: pos, t: tInt};",
			"\t\tfinal fnTe:TypedExpr = {",
			"\t\t\texpr: TFunction({",
			"\t\t\t\targs: [{v: xVar, value: null}],",
			"\t\t\t\tt: tInt,",
			"\t\t\t\texpr: {",
			"\t\t\t\t\texpr: TBlock([",
			"\t\t\t\t\t\t{expr: TVar(sumVar, {expr: TBinop(OpAdd, {expr: TLocal(xVar), pos: pos, t: tInt}, {expr: TConst(TInt(10)), pos: pos, t: tInt}), pos: pos, t: tInt}), pos: pos, t: absType(\"Void\")},",
			"\t\t\t\t\t\t{expr: TTry({expr: TBlock([",
			"\t\t\t\t\t\t\t{expr: TIf({expr: TBinop(OpLt, {expr: TLocal(xVar), pos: pos, t: tInt}, {expr: TConst(TInt(0)), pos: pos, t: tInt}), pos: pos, t: tBool}, {expr: TThrow({expr: TConst(TString(\"neg\")), pos: pos, t: tStr}), pos: pos, t: tInt}, null), pos: pos, t: absType(\"Void\")},",
			"\t\t\t\t\t\t\t{expr: TReturn({expr: TLocal(sumVar), pos: pos, t: tInt}), pos: pos, t: tInt}",
			"\t\t\t\t\t\t]), pos: pos, t: tInt}, [{v: errVar, expr: {expr: TReturn({expr: TConst(TInt(-1)), pos: pos, t: tInt}), pos: pos, t: tInt}}]), pos: pos, t: tInt}",
			"\t\t\t\t\t]),",
			"\t\t\t\t\tpos: pos,",
			"\t\t\t\t\tt: tInt",
			"\t\t\t\t}",
			"\t\t\t}),",
			"\t\t\tpos: pos,",
			"\t\t\tt: TFun([{name: \"x\", opt: false, t: tInt}], tInt)",
			"\t\t};",
			"\t\t// Check both TypedExprTools.toString modes.",
			"\t\tfinal astStr = TypedExprTools.toString(fnTe, false);",
			"\t\tfinal prettyStr = TypedExprTools.toString(fnTe, true);",
			"\t\tif (astStr.indexOf(\"[Function:\") < 0 || astStr.indexOf(\"[Try:\") < 0) throw \"ast toString: \" + astStr;",
			"\t\tif (prettyStr.indexOf(\"var sum = x + 10\") < 0 || prettyStr.indexOf(\"catch (err\") < 0) throw \"pretty toString: \" + prettyStr;",
			"\t\t// Store across method boundary (Issue3914 + Issue7359).",
			"\t\tstoredConstExpr = Context.storeTypedExpr(constTe);",
			"\t\tstoredFnExpr = Context.storeTypedExpr(fnTe);",
			"\t\tswitch storedConstExpr.expr { case EConst(CInt(\"42\", null)): case other: throw \"expected bare CInt(42), got \" + other; }",
			"\t\tfinal storedViaStoreExpr = Context.storeExpr({expr: EConst(CString(\"tag\", DoubleQuotes)), pos: pos});",
			"\t\tswitch storedViaStoreExpr.expr { case EConst(CString(\"tag\", DoubleQuotes)): case other: throw \"storeExpr: \" + other; }",
			"\t\tfinal nullGetErr = try { Context.getTypedExpr(null); \"\"; } catch (err:String) err;",
			"\t\tif (nullGetErr.indexOf(\"null TypedExpr\") < 0) throw \"getTypedExpr(null) must throw\";",
			"\t\tfinal nullStoreErr = try { Context.storeTypedExpr(null); \"\"; } catch (err:String) err;",
			"\t\tif (nullStoreErr.indexOf(\"null TypedExpr\") < 0) throw \"storeTypedExpr(null) must throw\";",
			"\t\t// Check operator precedence parenthesization in BOTH TypedExprTools.toString(true) and MacroTypedExprToExpr.toExpr.",
			"\t\tfinal castField:TypedExpr = {",
			"\t\t\texpr: TField({expr: TCast({expr: TIdent(\"obj\"), pos: pos, t: TDynamic(null)}, null), pos: pos, t: TDynamic(null)}, FDynamic(\"label\")),",
			"\t\t\tpos: pos,",
			"\t\t\tt: tStr",
			"\t\t};",
			"\t\tfinal printer = new Printer();",
			"\t\tfinal castPrinted = printer.printExpr(Context.getTypedExpr(castField));",
			"\t\tif (castPrinted != \"(cast obj).label\") throw \"cast receiver parens: \" + castPrinted;",
			"\t\tif (TypedExprTools.toString(castField, true) != \"(cast obj).label\") throw \"pretty cast parens: \" + TypedExprTools.toString(castField, true);",
			"\t\tfinal intField:TypedExpr = {expr: TField({expr: TConst(TInt(1)), pos: pos, t: tInt}, FDynamic(\"toString\")), pos: pos, t: tStr};",
			"\t\tif (printer.printExpr(Context.getTypedExpr(intField)) != \"(1).toString\") throw \"int receiver parens: \" + printer.printExpr(Context.getTypedExpr(intField));",
			"\t\tif (TypedExprTools.toString(intField, true) != \"(1).toString\") throw \"pretty int receiver parens: \" + TypedExprTools.toString(intField, true);",
			"\t\tfinal addMul:TypedExpr = {expr: TBinop(OpMult, {expr: TBinop(OpAdd, {expr: TConst(TInt(1)), pos: pos, t: tInt}, {expr: TConst(TInt(2)), pos: pos, t: tInt}), pos: pos, t: tInt}, {expr: TConst(TInt(3)), pos: pos, t: tInt}), pos: pos, t: tInt};",
			"\t\tif (printer.printExpr(Context.getTypedExpr(addMul)) != \"(1 + 2) * 3\") throw \"binop parens: \" + printer.printExpr(Context.getTypedExpr(addMul));",
			"\t\tif (TypedExprTools.toString(addMul, true) != \"(1 + 2) * 3\") throw \"pretty binop parens: \" + TypedExprTools.toString(addMul, true);",
			"\t\tfinal subAssoc:TypedExpr = {expr: TBinop(OpSub, {expr: TConst(TInt(1)), pos: pos, t: tInt}, {expr: TBinop(OpSub, {expr: TConst(TInt(2)), pos: pos, t: tInt}, {expr: TConst(TInt(3)), pos: pos, t: tInt}), pos: pos, t: tInt}), pos: pos, t: tInt};",
			"\t\tif (printer.printExpr(Context.getTypedExpr(subAssoc)) != \"1 - (2 - 3)\") throw \"sub assoc parens: \" + printer.printExpr(Context.getTypedExpr(subAssoc));",
			"\t\tif (TypedExprTools.toString(subAssoc, true) != \"1 - (2 - 3)\") throw \"pretty sub assoc parens: \" + TypedExprTools.toString(subAssoc, true);",
			"\t\tfinal negNeg:TypedExpr = {expr: TUnop(OpNeg, false, {expr: TConst(TInt(-1)), pos: pos, t: tInt}), pos: pos, t: tInt};",
			"\t\tif (printer.printExpr(Context.getTypedExpr(negNeg)) != \"-(-1)\") throw \"neg-neg parens: \" + printer.printExpr(Context.getTypedExpr(negNeg));",
			"\t\tif (TypedExprTools.toString(negNeg, true) != \"-(-1)\") throw \"pretty neg-neg parens: \" + TypedExprTools.toString(negNeg, true);",
			"\t\t// Non-block if-function and optional-param function round-trip through storeTypedExpr.",
			"\t\tfinal optVar:TVar = {id: 4, name: \"opt\", t: tInt, capture: false, extra: null, meta: null, isStatic: false};",
			"\t\tfinal optFnTe:TypedExpr = {",
			"\t\t\texpr: TFunction({",
			"\t\t\t\targs: [{v: optVar, value: {expr: TConst(TNull), pos: pos, t: tInt}}],",
			"\t\t\t\tt: tInt,",
			"\t\t\t\texpr: {expr: TIf({expr: TBinop(OpEq, {expr: TLocal(optVar), pos: pos, t: tInt}, {expr: TConst(TNull), pos: pos, t: tInt}), pos: pos, t: tBool}, {expr: TReturn({expr: TConst(TInt(9)), pos: pos, t: tInt}), pos: pos, t: tInt}, {expr: TReturn({expr: TLocal(optVar), pos: pos, t: tInt}), pos: pos, t: tInt}), pos: pos, t: tInt}",
			"\t\t\t}),",
			"\t\t\tpos: pos,",
			"\t\t\tt: TFun([{name: \"opt\", opt: true, t: tInt}], tInt)",
			"\t\t};",
			"\t\tfinal optFnExpr = Context.storeTypedExpr(optFnTe);",
			"\t\temitTarget(optFnExpr);",
			"\t}",
			"\tstatic function emitTarget(optFnExpr:Expr):Void {",
			"\t\tfinal printer = new Printer();",
			"\t\tfinal constCode = printer.printExpr(storedConstExpr);",
			"\t\tfinal fnCode = printer.printExpr(storedFnExpr);",
			"\t\tfinal optFnCode = printer.printExpr(optFnExpr);",
			"\t\tfinal src = [",
			"\t\t\t\"class GeneratedTarget {\",",
			"\t\t\t\"\tstatic function main():Void {\",",
			"\t\t\t\"\t\tfinal matched = switch (42) { case \" + constCode + \": \\\"hit\\\"; default: \\\"miss\\\"; };\",",
			"\t\t\t\"\t\tfinal fn = \" + fnCode + \";\",",
			"\t\t\t\"\t\tfinal optFn = \" + optFnCode + \";\",",
			"\t\t\t\"\t\tSys.println(matched + \\\":\\\" + fn(5) + \\\":\\\" + fn(-3) + \\\":\\\" + optFn() + \\\":\\\" + optFn(4));\",",
			"\t\t\t\"\t}\",",
			"\t\t\t\"}\"",
			"\t\t].join(\"\\n\");",
			"\t\tFile.saveContent(" + haxe.Json.stringify(generatedPath) + ", src);",
			"\t}",
			"\tstatic function fakeMeta():MetaAccess return {get: () -> [], extract: _ -> [], add: (_, _, _) -> {}, remove: _ -> {}, has: _ -> false};",
			"\tstatic function absType(name:String):Type {",
			"\t\tfinal abs:AbstractType = {pack: [], name: name, module: \"StdTypes\", pos: Context.currentPos(), isPrivate: false, isExtern: false, params: [], meta: fakeMeta(), doc: null, exclude: () -> {}, type: TDynamic(null), impl: null, binops: [], unops: [], from: [], to: [], array: [], resolve: null, resolveWrite: null};",
			"\t\treturn TAbstract({get: () -> abs, toString: () -> name}, []);",
			"\t}",
			"\tstatic function clsType(name:String):Type {",
			"\t\tfinal cls:ClassType = {pack: [], name: name, module: name, pos: Context.currentPos(), isPrivate: false, isExtern: false, params: [], meta: fakeMeta(), doc: null, exclude: () -> {}, kind: KNormal, isInterface: false, isFinal: false, isAbstract: false, superClass: null, interfaces: [], fields: {get: () -> [], toString: () -> \"[]\"}, statics: {get: () -> [], toString: () -> \"[]\"}, constructor: null, init: null, overrides: []};",
			"\t\treturn TInst({get: () -> cls, toString: () -> name}, []);",
			"\t}",
			"}"
		].join("\n"));

		final haxeBin = resolveHaxeBin();
		final emitRes = ObservedProcess.run(haxeBin, [
			"-cp",
			"packages/hxhx-core/src",
			"-cp",
			"packages/hxhx-core/macro_plugin_std",
			"-cp",
			Path.join([dir, "overlay"]),
			"-cp",
			dir,
			"-main",
			"EmitProbe",
			"--interp"
		], 30);
		require(emitRes.succeeded(), "EmitProbe failed: " + emitRes.status() + "\n" + emitRes.stdout + emitRes.stderr);

		// Compile and execute the generated Haxe program (switch case constant + stored functions!).
		final execRes = ObservedProcess.run(haxeBin, ["-cp", dir, "-main", "GeneratedTarget", "--interp"], 30);
		require(execRes.succeeded() && StringTools.trim(execRes.stdout) == "hit:15:-1:9:4",
			"GeneratedTarget execution failed: "
			+ execRes.status()
			+ " stdout="
			+ execRes.stdout
			+ " stderr="
			+ execRes.stderr);
	}

	/**
		Compile and run a real Stage3 native OCaml program exercising:
		- Tagged `HxMap.ml` runtime predicates (`is_string_map`, `is_int_map`, `is_object_map`)
		  and dynamic entry readers (`keys_*_dyn`, `get_*_dyn`).
		- `Stage3OcamlMapCalls` `ObjectKeys` map literals (`[{x: 1} => 2]`).
		- `hxhxmacrohost.MacroContextMakeExpr` under `#if ocaml` for `IntMap`, `StringMap`,
		  `ObjectMap`, deterministic sorting, empty maps, and non-map rejection!
	**/
	static function verifyNativeOcamlHxMapAndMakeExpr(root:String):Void {
		final srcDir = Path.join([root, "native_map", "src"]);
		ensureDirectory(srcDir);
		final mainFile = Path.join([srcDir, "Main.hx"]);
		final source = [
			"import haxe.ds.IntMap;",
			"import haxe.ds.ObjectMap;",
			"import haxe.ds.StringMap;",
			"@:native(\"HxMap\")",
			"extern class NativeHxMapProbe {",
			"\tstatic function is_string_map(v:Dynamic):Bool;",
			"\tstatic function is_int_map(v:Dynamic):Bool;",
			"\tstatic function is_object_map(v:Dynamic):Bool;",
			"\tstatic function keys_string_dyn(v:Dynamic):Array<String>;",
			"\tstatic function get_string_dyn(v:Dynamic, key:String):Dynamic;",
			"\tstatic function keys_int_dyn(v:Dynamic):Array<Int>;",
			"\tstatic function get_int_dyn(v:Dynamic, key:Int):Dynamic;",
			"\tstatic function keys_object_dyn(v:Dynamic):Array<Dynamic>;",
			"\tstatic function get_object_dyn(v:Dynamic, key:Dynamic):Dynamic;",
			"}",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal im:Map<Int, Int> = [2 => 20, 1 => 10];",
			"\t\tfinal sm:Map<String, Int> = [\"b\" => 2, \"a\" => 1];",
			"\t\tfinal om:Map<{x:Int}, Int> = [{x: 1} => 2];",
			"\t\tfinal emptyS = new StringMap<Int>();",
			"\t\tfinal emptyI = new IntMap<Int>();",
			"\t\tfinal emptyO = new ObjectMap<{x:Int}, Int>();",
			"\t\tfinal arr = [1, 2];",
			"\t\tfinal anon = {x: 1};",
			"\t\tSys.println(\"im:\" + NativeHxMapProbe.is_int_map(im) + \",\" + NativeHxMapProbe.is_string_map(im) + \",\" + NativeHxMapProbe.is_object_map(im));",
			"\t\tSys.println(\"sm:\" + NativeHxMapProbe.is_string_map(sm) + \",\" + NativeHxMapProbe.is_int_map(sm) + \",\" + NativeHxMapProbe.is_object_map(sm));",
			"\t\tSys.println(\"om:\" + NativeHxMapProbe.is_object_map(om) + \",\" + NativeHxMapProbe.is_string_map(om) + \",\" + NativeHxMapProbe.is_int_map(om));",
			"\t\tSys.println(\"empty:\" + NativeHxMapProbe.is_string_map(emptyS) + \",\" + NativeHxMapProbe.is_int_map(emptyI) + \",\" + NativeHxMapProbe.is_object_map(emptyO));",
			"\t\tSys.println(\"non:\" + NativeHxMapProbe.is_string_map(arr) + \",\" + NativeHxMapProbe.is_int_map(anon) + \",\" + NativeHxMapProbe.is_object_map(null) + \",\" + NativeHxMapProbe.is_string_map(\"str\") + \",\" + NativeHxMapProbe.is_int_map(42));",
			"\t\tfinal skeys = NativeHxMapProbe.keys_string_dyn(sm);",
			"\t\tskeys.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));",
			"\t\tfinal svals = [for (k in skeys) k + \"=>\" + Std.string(NativeHxMapProbe.get_string_dyn(sm, k))];",
			"\t\tSys.println(\"svals:\" + svals.join(\",\"));",
			"\t\tfinal ikeys = NativeHxMapProbe.keys_int_dyn(im);",
			"\t\tikeys.sort((a, b) -> a - b);",
			"\t\tfinal ivals = [for (k in ikeys) k + \"=>\" + Std.string(NativeHxMapProbe.get_int_dyn(im, k))];",
			"\t\tSys.println(\"ivals:\" + ivals.join(\",\"));",
			"\t\tfinal okeys = NativeHxMapProbe.keys_object_dyn(om);",
			"\t\tSys.println(\"olen:\" + okeys.length + \",oval:\" + Std.string(NativeHxMapProbe.get_object_dyn(om, okeys[0])));",
			"\t}",
			"}"
		].join("\n");
		File.saveContent(mainFile, source);
		final outDir = Path.join([root, "native_map", "out"]);
		final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: mainFile, root: srcDir});
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram(program, false), outDir);
		final expected = [
			"im:true,false,false",
			"sm:true,false,false",
			"om:true,false,false",
			"empty:true,true,true",
			"non:false,false,false,false,false",
			"svals:a=>1,b=>2",
			"ivals:1=>10,2=>20",
			"olen:1,oval:2",
			""
		].join("\n");
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: expected});
	}

	static function resolveHaxeBin():String {
		final env = Sys.getEnv("HAXE_BIN");
		if (env != null && StringTools.trim(env).length > 0)
			return StringTools.trim(env);
		if (FileSystem.exists("node_modules/.bin/haxe"))
			return "node_modules/.bin/haxe";
		return "haxe";
	}

	static function ensureDirectory(path:String):Void {
		if (FileSystem.exists(path))
			return;
		final parent = Path.directory(path);
		if (parent != "" && parent != path && !FileSystem.exists(parent))
			ensureDirectory(parent);
		FileSystem.createDirectory(path);
	}

	static function deleteTree(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (!FileSystem.isDirectory(path)) {
			FileSystem.deleteFile(path);
			return;
		}
		for (entry in FileSystem.readDirectory(path))
			deleteTree(Path.join([path, entry]));
		FileSystem.deleteDirectory(path);
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}

import haxe.macro.Expr;
import haxe.macro.Type;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroTypeWire;
import sys.io.File;

/**
	Both halves of `Context.typeof`, `Context.follow`, and `Ref.get` (Context PR 3), in the interpreter.

	The compiler side (`MacroContextHostServices`, `MacroTypeServices`) types expressions at
	`test/fixtures/project-macro-typeof/src/Main.hx` with a real index and loader. The plugin side
	(`hxhxmacrohost.MacroTypeWire`) decodes the answers into `haxe.macro.Type` values whose refs call
	back into the compiler. `isFloat` and `show` repeat the fixture's `TypeProbe`, and every line
	must equal the output haxe 4.3.7 printed for the fixture (`expected.stdout`).

	It also checks the handle rules: a handle from an earlier macro call is stale (`invalid`), a ref
	the macro built itself cannot be sent back, and a type the typer rejects is a catchable
	`haxe.macro.Expr.Error`.
**/
class M14MacroContextTypeTest {
	static inline final FIXTURE = "test/fixtures/project-macro-typeof";

	static function main():Void {
		final file = sys.FileSystem.absolutePath(FIXTURE + "/src/Main.hx");
		final typer = typerAt(file);
		// One services value per macro call: `forCall` starts the call.
		final services = MacroContextHostServices.forCall(file, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));
		checkVoidAnnotations(wire);

		final lines = [
			"isFloat 1.5 " + isFloat(wire, macro 1.5),
			"isFloat 1 " + isFloat(wire, macro 1),
			"isFloat text " + isFloat(wire, macro "x"),
			"isFloat typedef " + isFloat(wire, macro Main.ratio),
			"isFloat null float " + isFloat(wire, macro Main.maybeRatio),
			"isFloat call " + isFloat(wire, macro Main.half()),
			"isFloat sqrt " + isFloat(wire, macro Math.sqrt(2)),
			"isFloat unknown " + isFloat(wire, macro missingName),
			describe(wire, macro "text"),
			describe(wire, macro 1.5),
			describe(wire, macro Main.count),
			describe(wire, macro Main.color),
			describe(wire, macro Main.point),
			describe(wire, macro Main.anything),
			describe(wire, macro Main.names),
			describe(wire, macro Main.scale)
		];
		final expected = File.getContent(FIXTURE + "/expected.stdout").split("\n");
		for (index in 0...lines.length)
			require(lines[index] == expected[index],
				"line "
				+ (index + 1)
				+ " differs from haxe 4.3.7:\n  hxhx:     "
				+ lines[index]
				+ "\n  upstream: "
				+ expected[index]);

		// Class fields come through their own ref (`ClassType.fields`), as upstream's do.
		switch wire.typeof(macro Main.names) {
			case TInst(c, _):
				final constructor = c.get().constructor;
				require(constructor != null && constructor.get().name == "new" && constructor.get().type.match(TFun([], _)),
					"Array constructor missing from the class record");
				final fields = c.get().fields.get();
				final names = [for (field in fields) field.name];
				require(names.indexOf("length") >= 0 && names.indexOf("push") >= 0, "Array member fields: " + names.join(","));
				for (field in fields)
					if (field.name == "push")
						require(field.kind.match(FMethod(_)) && field.type.match(TFun(_, _)), "Array.push must be a method");
			case _:
				throw "Main.names must be a class instance";
		}

		// A typing failure is `haxe.macro.Expr.Error` at the expression, which a macro may catch.
		final failure = try {
			wire.typeof(macro MissingType.value);
			null;
		} catch (error:haxe.macro.Expr.Error) {
			error;
		}
		require(failure != null
			&& failure.message == "Type not found : MissingType", "typeof of a missing type must throw haxe.macro.Expr.Error");

		// A ref from an earlier macro call is stale; the same type given to this call is not.
		final early = wire.typeof(macro Main.color);
		final later = MacroContextHostServices.forCall(file, null, typer);
		final laterWire = new MacroTypeWire(request -> MacroContextHostServices.handle(later, request));
		switch early {
			case TEnum(ref, _):
				final stale = thrown(() -> ref.get());
				require(StringTools.startsWith(stale, "macro context: invalid: type handle ") && stale.indexOf("is stale") > 0,
					"a stale handle must be invalid: " + stale);
			case _:
				throw "Main.color must be an enum";
		}
		switch laterWire.typeof(macro Main.color) {
			case TEnum(ref, _):
				require(ref.get().names.join(",") == "Red,Green", "a handle given to this call must work");
			case _:
				throw "Main.color must be an enum";
		}

		// A ref the macro built itself has no compiler handle.
		final own:Ref<ClassType> = {get: () -> throw "unused", toString: () -> "Own"};
		require(thrown(() -> laterWire.follow(TInst(own, []),
			false)) == "macro context: invalid: this Ref was not given by the compiler, so it cannot be sent back",
			"a macro-built ref must be rejected");

		// Every unsupported answer is counted; this test asks for none.
		checkToComplexType(laterWire);
		checkPrivateToComplexType();
		checkExtendedAnonymous();
		require(MacroState.getContextUnsupported() == 0, "no Context answer here is unsupported");
		Sys.println("M14_MACRO_CONTEXT_TYPE:PASS");
	}

	/** `Context.toComplexType` / `TypeTools.toComplexType` (`type.toComplexType` host request). */
	static function checkToComplexType(wire:MacroTypeWire):Void {
		final printer = new haxe.macro.Printer();
		function printed(expr:Expr):Null<String> {
			final ct = wire.toComplexType(wire.typeof(expr));
			return ct == null ? null : printer.printComplexType(ct);
		}
		require(wire.toComplexType(null) == null, "toComplexType(null) must be null");
		require(printed(macro "text") == "String", "toComplexType(String): " + printed(macro "text"));
		require(printed(macro 1.5) == "StdTypes.Float", "toComplexType(Float): " + printed(macro 1.5));
		require(printed(macro 1) == "StdTypes.Int", "toComplexType(Int): " + printed(macro 1));
		require(printed(macro Main.count) == "StdTypes.Null<StdTypes.Int>", "toComplexType(Null<Int>): " + printed(macro Main.count));
		require(printed(macro Main.maybeRatio) == "StdTypes.Null<StdTypes.Float>", "toComplexType(Null<Float>): " + printed(macro Main.maybeRatio));
		require(printed(macro Main.names) == "Array<String>", "toComplexType(Array<String>): " + printed(macro Main.names));
		require(printed(macro Main.anything) == "Dynamic", "toComplexType(Dynamic): " + printed(macro Main.anything));
		require(printed(macro Main.color) == "Main.Color", "toComplexType(enum): " + printed(macro Main.color));
		require(printed(macro Main.point) == "{ public var y(default, default) : StdTypes.Int; public var x(default, default) : StdTypes.Int; }",
			"toComplexType(anon): " + printed(macro Main.point));
		require(printed(macro Main.scale) == "(value:StdTypes.Float, ?times:StdTypes.Null<StdTypes.Int>) -> StdTypes.Float",
			"toComplexType(fn): " + printed(macro Main.scale));
		// Unbound monomorph (`null`, `[]`) converts to null, matching upstream Haxe 4.3.7.
		require(printed(macro null) == null, "toComplexType(null literal mono) must be null");
		require(printed(macro []) == null, "toComplexType(empty array mono) must be null");

		// Round-trip `toComplexType` outputs back through `MacroSyntaxImport` and `MacroTypeSyntaxImport`
		// (e.g. `Issue6063`: `{final s:String;}` produces `AFinal` + `FProp("default", "never", ...)`).
		final roundTrips:Array<{label:String, expr:Expr, expectedTypeString:Null<String>}> = [
			{
				label: "final structure field",
				expr: macro(null : {final s:String;}),
				expectedTypeString: null
			},
			{
				label: "optional final structure field",
				expr: macro(null : {@:optional final k:Int;}),
				expectedTypeString: null
			},
			{
				label: "read-only property structure field",
				expr: macro(null : {var x(default, null):Int;}),
				expectedTypeString: null
			},
			{
				label: "optional named function type",
				expr: macro(null : (?a:String) -> Void),
				expectedTypeString: "(?a : String) -> Void"
			}
		];
		for (item in roundTrips) {
			final ct = wire.toComplexType(wire.typeof(item.expr));
			require(ct != null, item.label + ": toComplexType returned null");
			final importedSyntax = MacroTypeSyntaxImport.complexType(ct, entry -> "@" + entry.name, item.label);
			require(importedSyntax != null, item.label + ": MacroTypeSyntaxImport failed");
			final pos:Position = {file: "Main.hx", min: 0, max: 0};
			final checkExpr:Expr = {expr: ECheckType({expr: EConst(CIdent("null")), pos: pos}, ct), pos: pos};
			final typed = wire.typeof(checkExpr);
			if (item.expectedTypeString != null) {
				final got = wire.toString(typed);
				require(got == item.expectedTypeString, item.label + ": expected " + item.expectedTypeString + ", got " + got);
			}
		}
	}

	/**
		Private types omit package and module qualifiers in `toComplexType`
		(`TPath({pack: [], name: shortName, sub: null, params: ...})`), matching live upstream
		Haxe 4.3.7 `to_complex_type`. Public sub-types keep `pack`, module `name`, and `sub`.
	**/
	static function checkPrivateToComplexType():Void {
		final source = [
			"package p;",
			"private class PrivClass {}",
			"private class PrivGeneric<T> {}",
			"private enum PrivEnum { A; B(x:Int); }",
			"private abstract PrivAbs<T>(T) { public inline function new(v:T) this = v; }",
			"private typedef PrivAlias<T> = Array<T>;",
			"class PubSub {}",
			"class Mod {",
			"\tstatic final privClass:PrivClass = null;",
			"\tstatic final privGeneric:PrivGeneric<Int> = null;",
			"\tstatic final privEnum:PrivEnum = A;",
			"\tstatic final privAbs:PrivAbs<String> = new PrivAbs(\"ok\");",
			"\tstatic final pubSub:PubSub = null;",
			"\tstatic final modSelf:Mod = null;",
			"}"
		].join("\n");
		final file = "p/Mod.hx";
		final parsed = ParserStage.parse(source, file);
		final resolved = new ResolvedModule("p.Mod", file, parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final std = sys.FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([std], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);
		final declaration = parsed.getDecl();
		final directives = HxModuleDecl.getDirectives(declaration);
		final resolvedDirectives = TyperStage.resolveModuleDirectives(directives, "p", "Mod", index, loader);
		final typer:hxhx.macro.MacroCallTyper = {
			context: new TyperContext(index, file, "p.Mod", "p", directives, "Mod", loader, resolvedDirectives),
			loader: loader
		};
		final services = MacroContextHostServices.forCall(file, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));
		final printer = new haxe.macro.Printer();

		function checkPath(label:String, expr:Expr, expectedPack:String, expectedName:String, expectedSub:Null<String>, expectedParams:Int,
				expectedPrinted:String):Void {
			final ct = wire.toComplexType(wire.typeof(expr));
			require(ct != null, label + ": toComplexType returned null");
			switch ct {
				case TPath(tp):
					require(tp.pack.join(".") == expectedPack, label + ": pack=" + tp.pack.join(".") + " expected=" + expectedPack);
					require(tp.name == expectedName, label + ": name=" + tp.name + " expected=" + expectedName);
					require(tp.sub == expectedSub, label + ": sub=" + tp.sub + " expected=" + expectedSub);
					require((tp.params == null ? 0 : tp.params.length) == expectedParams,
						label
						+ ": params="
						+ (tp.params == null ? 0 : tp.params.length)
						+ " expected="
						+ expectedParams);
				case other:
					throw label + ": expected TPath, got " + other;
			}
			final actualPrinted = printer.printComplexType(ct);
			require(actualPrinted == expectedPrinted, label + ": printed=" + actualPrinted + " expected=" + expectedPrinted);
		}

		// Verified against live upstream Haxe 4.3.7.
		checkPath("private class", macro Mod.privClass, "", "PrivClass", null, 0, "PrivClass");
		checkPath("private generic class", macro Mod.privGeneric, "", "PrivGeneric", null, 1, "PrivGeneric<StdTypes.Int>");
		checkPath("private enum", macro Mod.privEnum, "", "PrivEnum", null, 0, "PrivEnum");
		checkPath("private abstract", macro Mod.privAbs, "", "PrivAbs", null, 1, "PrivAbs<String>");
		checkPath("public sub-type", macro Mod.pubSub, "p", "Mod", "PubSub", 0, "p.Mod.PubSub");
		checkPath("module main class", macro Mod.modSelf, "p", "Mod", null, 0, "p.Mod");

		// Private typedef alias path (`MacroTypeComplexType` alias branch, verified against live Haxe 4.3.7).
		final privAliasDecl = typer.context.resolveTypeDeclaration("PrivAlias");
		require(privAliasDecl != null, "PrivAlias declaration must exist in TyperIndex");
		final privAliasDef = new TyAliasDefinition(privAliasDecl);
		privAliasDef.bind(TyType.typeParameter(privAliasDef.getParameterIds()[0]));
		TyAliasDefinition.seal([privAliasDef]);
		final privAliasCt = hxhx.macro.MacroTypeComplexType.build(TyType.aliasApplication(privAliasDef, [TyType.fromHintText("Int")]), index, file);
		require(privAliasCt != null, "private typedef alias must convert to ComplexType");
		switch privAliasCt {
			case TPath(tp):
				require(tp.pack.length == 0 && tp.name == "PrivAlias" && tp.sub == null && tp.params.length == 1,
					"private typedef alias TPath: " + Std.string(tp));
			case other:
				throw "private typedef alias expected TPath, got " + other;
		}
		require(printer.printComplexType(privAliasCt) == "PrivAlias<StdTypes.Int>", "private typedef alias printed: " + printer.printComplexType(privAliasCt));
	}

	/** Structural extensions and intersections report `AnonStatus.AExtend` bases in order, matching Haxe 4.3.7. */
	static function checkExtendedAnonymous():Void {
		final dir = sys.FileSystem.absolutePath(".tmp/macro_context_type_aextend");
		sys.FileSystem.createDirectory(dir);
		final file = dir + "/Sample.hx";
		File.saveContent(file,
			"private typedef Left = {alpha:Int};\nprivate typedef Right = {beta:Int};\nprivate typedef One = {> Left,};\nprivate typedef Both = {> Left, > Right,};\nprivate typedef EmptyAndLeft = {} & Left;\nprivate typedef LeftAndRight = Left & Right;\nprivate typedef WithExtra = {> Left, extra:String};\nclass Sample { static function main():Void {} }\n");
		final source = File.getContent(file);
		final parsed = ParserStage.parse(source, file);
		final resolved = new ResolvedModule("Sample", file, parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final std = sys.FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([dir, std], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);
		final declaration = parsed.getDecl();
		final directives = HxModuleDecl.getDirectives(declaration);
		final resolvedDirectives = TyperStage.resolveModuleDirectives(directives, "", "Sample", index, loader);
		final typer:hxhx.macro.MacroCallTyper = {
			context: new TyperContext(index, file, "Sample", "", directives, "Sample", loader, resolvedDirectives),
			loader: loader
		};
		final services = MacroContextHostServices.forCall(file, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));

		function statusOf(expr:Expr):{status:String, fields:String} {
			return switch wire.follow(wire.typeof(expr), false) {
				case TAnonymous(ref):
					final anon = ref.get();
					final names = [for (field in anon.fields) field.name];
					names.sort((x, y) -> x < y ? -1 : x > y ? 1 : 0);
					final label = switch anon.status {
						case AClosed: "AClosed";
						case AOpened: "AOpened";
						case AConst: "AConst";
						case AExtend(tl):
							"AExtend[" + [
								for (entry in tl.get())
									switch entry {
										case TType(dt, params):
											"TType(" + dt.get().name + "," + params.length + ")";
										case TAnonymous(_):
											"TAnonymous";
										case other:
											Std.string(other);
									}
							].join(",") + "]";
						case other:
							Std.string(other);
					};
					{status: label, fields: names.join(",")};
				case other:
					throw "expected TAnonymous, got " + show(other);
			};
		}

		final cases = [
			{
				label: "plain",
				expr: macro(null : Left),
				status: "AClosed",
				fields: "alpha"
			},
			{
				label: "single extension",
				expr: macro(null : One),
				status: "AExtend[TType(Left,0)]",
				fields: "alpha"
			},
			{
				label: "multiple extensions",
				expr: macro(null : Both),
				status: "AExtend[TType(Left,0),TType(Right,0)]",
				fields: "alpha,beta"
			},
			{
				label: "empty intersection",
				expr: macro(null : EmptyAndLeft),
				status: "AExtend[TAnonymous,TType(Left,0)]",
				fields: "alpha"
			},
			{
				label: "named intersection",
				expr: macro(null : LeftAndRight),
				status: "AExtend[TType(Left,0),TType(Right,0)]",
				fields: "alpha,beta"
			},
			{
				label: "extension with field",
				expr: macro(null : WithExtra),
				status: "AExtend[TType(Left,0)]",
				fields: "alpha,extra"
			}
		];
		for (item in cases) {
			final got = statusOf(item.expr);
			require(got.status == item.status && got.fields == item.fields,
				item.label
				+ ": expected "
				+ item.status
				+ " fields="
				+ item.fields
				+ ", got "
				+ got.status
				+ " fields="
				+ got.fields);
		}
	}

	/** The typer of the fixture's `Main` class, as the expression macro pass builds it for a call. */
	public static function typerAt(file:String):hxhx.macro.MacroCallTyper {
		final source = File.getContent(file);
		final parsed = ParserStage.parse(source, file);
		final resolved = new ResolvedModule("Main", file, parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		// The pinned standard library, found as the other std-reading tests find it. Core Tests has
		// no `vendor/haxe`, and `HAXE_STD_PATH` may be a list, so neither is used as is.
		final std = sys.FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([haxe.io.Path.directory(file), std], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);
		final declaration = parsed.getDecl();
		final directives = HxModuleDecl.getDirectives(declaration);
		final resolvedDirectives = TyperStage.resolveModuleDirectives(directives, "", "Main", index, loader);
		return {context: new TyperContext(index, file, "Main", "", directives, "Main", loader, resolvedDirectives), loader: loader};
	}

	/** A macro can compare a no-result call with (null : Void) without treating Void as a value. */
	static function checkVoidAnnotations(wire:MacroTypeWire):Void {
		for (expression in [macro(null : Void), macro(Main.main() : Void)])
			require(wire.toString(wire.typeof(expression)) == "Void", "expected the annotated expression to have type Void");
		for (example in [
			{expression: macro(1 : Void), target: "Void"},
			{expression: macro(Main.main() : Dynamic), target: "Dynamic"}
		]) {
			final message = try {
				wire.typeof(example.expression);
				null;
			} catch (error:haxe.macro.Expr.Error) {
				error.message;
			}
			require(message != null && StringTools.endsWith(message, example.target), "expected rejection of annotation to "
				+ example.target
				+ ": "
				+ message);
		}
	}

	/** The fixture's `isFloat`: upstream's test builder shape. */
	static function isFloat(wire:MacroTypeWire, e:Expr):Bool {
		try
			return switch (wire.follow(wire.typeof(e), false)) {
				case TAbstract(tr, _):
					tr.get().name == "Float";
				case _:
					false;
			} catch (e:Dynamic) {
			return false;
		}
	}

	static function describe(wire:MacroTypeWire, e:Expr):String {
		final t = wire.typeof(e);
		return show(t) + " => " + show(wire.follow(t, false)) + " | once " + show(wire.follow(t, true));
	}

	static function show(t:Type):String {
		return switch t {
			case TInst(c, params):
				final value = c.get();
				"TInst "
				+ c.toString()
				+ " name="
				+ value.name
				+ " module="
				+ value.module
				+ " pack="
				+ value.pack.join(".")
				+ " params="
				+ list(params);
			case TAbstract(a, params):
				final value = a.get();
				"TAbstract "
				+ a.toString()
				+ " name="
				+ value.name
				+ " module="
				+ value.module
				+ " params="
				+ list(params);
			case TEnum(en, params):
				final value = en.get();
				"TEnum "
				+ en.toString()
				+ " module="
				+ value.module
				+ " names="
				+ value.names.join(",")
				+ " params="
				+ list(params);
			case TType(td, params):
				final value = td.get();
				"TType " + td.toString() + " module=" + value.module + " params=" + list(params);
			case TFun(args, ret):
				"TFun(" + [for (arg in args) arg.name + (arg.opt ? "?" : "") + ":" + show(arg.t)].join(", ") + ") -> " + show(ret);
			case TAnonymous(a):
				final names = [for (field in a.get().fields) field.name];
				names.sort((x, y) -> x < y ? -1 : x > y ? 1 : 0);
				"TAnonymous " + names.join(",");
			case TDynamic(_):
				"TDynamic";
			case TMono(_):
				"TMono";
			case TLazy(_):
				"TLazy";
		}
	}

	static function list(params:Array<Type>):String
		return "[" + [for (param in params) show(param)].join("; ") + "]";

	static function thrown(run:() -> Dynamic):String {
		try {
			run();
		} catch (error:String) {
			return error;
		}
		return "";
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}

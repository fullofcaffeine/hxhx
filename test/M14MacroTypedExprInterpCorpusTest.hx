import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpLoader;
import hxhxmacrointerp.MacroInterpSession;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroInterpTypeCodec;
import hxhxmacrointerp.MacroInterpExprCodec;
import M14MacroTypedExprInterpCorpusModel as Model;
import M14MacroTypedExprInterpCorpusMacros as Macros;
#if !macro
import M14MacroTypedExprInterpSessionFixture as Fixture;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.limited;
import M14MacroTypedExprInterpBridgeTest.rejects;
#end

/** Both targets run the native code beside a new session built from the
	compiler's declarations. Only executable input crosses the process boundary. */
#if !macro
@:build(M14MacroTypedExprInterpCorpusMacros.apply())
#end
class M14MacroTypedExprInterpCorpusTest {
	static inline final model = "M14MacroTypedExprInterpCorpusModel";
	static inline final macros = "M14MacroTypedExprInterpCorpusMacros";

	public static function checkModel(session:MacroInterpSession) {
		function compare(method:String, expected:String) {
			final result = session.runInitMacro(model, method, []);
			if (!result.equals(VString(expected)))
				throw method + " expected " + expected + " got " + result;
		}
		M14MacroTypedExprInterpApisTest.checkLibrary(session);
		compare("variadic", Model.variadic());
		compare("language", Model.language());
		compare("classChecks", Model.classChecks());
		compare("failedConversion", "Class cast error");
		compare("hierarchy", Model.hierarchy());
		compare("kinds", Model.kinds());
		compare("reflection", Model.reflection());
		compare("typeOf", Model.typeOf());
		compare("numbers", Model.numbers());
		compare("strings", Model.strings());
		compare("collections", Model.collections());
		compare("printer", Model.printer());
		compare("startup", Model.startup());
	}

	#if macro
	/** Exercise both real compiler callbacks, before and after target inlining.
		The JS build also replays eval's executable records in Node at runtime. */
	public static function observeCompiler() {
		var observed = false;
		function include(t:BaseType)
			return t.module == model;
		function verify(session:MacroInterpSession) {
			checkModel(session);
			if (!session.runInitMacro(model, "initialized", []).equals(VInt(Model.initialized())))
				throw "class initializer";
		}
		haxe.macro.Context.onAfterTyping(batch -> {
			final session = new MacroInterpSession(MacroInterpLoader.fromModules(batch, include));
			if (session.program.find(model) != null) {
				verify(session);
				observed = true;
			}
		});
		haxe.macro.Context.onGenerate(types -> {
			if (!observed)
				throw "missing after-typing declarations";
			verify(new MacroInterpSession(new MacroInterpLoader(types, include)));
		});
	}
	#else
	public static function run() {
		final types = Fixture.corpus();
		final loader = new MacroInterpLoader(types, t -> t.module == model || t.module == macros);
		final string = encodeType(Fixture.stringType());
		final host = new MacroInterpMemoryHost({
			localModule: "CorpusInput",
			types: ["String" => string],
			resolveType: (v, p) -> {
				check(new hxhxmacrointerp.MacroInterpExprReader().complexType(v).match(TPath({name: "String"}))
					&& p.min == 3
					&& p.max == 8,
					"resolveType inputs");
				return string;
			}
		});
		final session = new MacroInterpSession(loader, {makeHost: () -> host});
		check(session.program.find("String") == null, "filter excluded std class");
		checkModel(session);
		final expected = Macros.expectedEval();
		final actualEval = session.runInitMacro(model, "evalCases", []);
		check(actualEval.equals(VString(expected)), 'eval expected $expected got $actualEval');
		check(session.runInitMacro(model, "missingParameter", []).match(VNull), "short enum payload");
		check(hxhxmacrointerp.MacroInterpTypes.compatible(enumInstance("CorpusToken", "Empty", 0, []), VClass("EnumValue")), "enum value predicate");
		check(!hxhxmacrointerp.MacroInterpTypes.compatible(VEnumType("CorpusToken"), VClass("EnumValue")), "enum declaration predicate");
		session.runInitMacro(macros, "configure", [VClass("haxe.macro.Compiler")]);
		check(host.metadata.length == 1 && host.metadata[0].meta == "@:keep" && !host.metadata[0].recursive, "global metadata");
		final built = session.runBuildMacro(macros, "build", [], VNull);
		final actual = switch built[0].kind {
			case FFun({expr: {expr: EReturn({expr: EConst(CString(s, _))})}}): s;
			default: throw "Expected generated method";
		}
		check(actual == summary() && actual == CorpusGenerated.summary, "native and interpreted builds");
		final mod = host.definedModules[0];
		check(mod.modulePath == "CorpusGenerated"
			&& mod.imports[0].path[0].name == "StringTools"
			&& mod.usings[0].name == "StringTools"
			&& (switch mod.types[0].fields[0].kind {
				case FVar(_, {expr: EConst(CString(s, _))}): s == actual;
				default: false;
			}), "module definition");
		check(host.dependencies[0].modulePath == "CorpusInput"
			&& host.dependencies[0].externFile == "test/M14MacroTypedExprInterpCorpusModel.hx",
			"dependency");
		final native = Macros.generate(a + 1);
		final expanded = session.runExprMacro(macros, "expand", [encodeExpr(macro a + 1)]);
		check((switch expanded.expr {
			case EConst(CString(s, _)): s == native;
			default: false;
		}), "native expression macro");
		check(session.runInitMacro(model, "referenceOnly", [VClass("CorpusForeign")]).match(VString("TFunction")), "unused extern reference");
		rejects(() -> session.runInitMacro("CorpusForeign", "missing", []));
		final excluded = ["CorpusRoot", "CorpusBase", "CorpusNamed", "CorpusEntry"];
		final filtered = new MacroInterpSession(new MacroInterpLoader(types, t -> t.module == model && !excluded.contains(t.name)));
		final base = filtered.program.find("CorpusBase");
		final root = filtered.program.find("CorpusRoot");
		check(base != null
			&& root != null
			&& base.base == root
			&& filtered.program.find("CorpusRow").base == base, "registered parent chain");
		check(filtered.runInitMacro(model, "hierarchy", []).equals(VString("true,true,true,true")), "filtered hierarchy and inherited interface");
		check(Model.emptyFields()
			&& filtered.runInitMacro(model, "emptyFields", []).match(VBool(true)), "empty fields through excluded ancestors");
		check(base.bind(VNull, "label").match(VNative(_, _))
			&& base.bind(VNull, "id") == null, "only excluded methods have missing bodies");
		check(!root.statics.exists("marker"), "filtered static initializer did not run");
		rejects(() -> base.names(false));
		rejects(() -> filtered.program.find("CorpusRow").names(false));
		try {
			filtered.runInitMacro(model, "language", []);
			throw "filtered parent constructor ran";
		} catch (e:hxhxmacrointerp.MacroInterpUnsupportedError) {
			check(e.message == "Cannot construct CorpusBase", e.message);
		}
		final small = [arrayValue([VInt(2), VInt(3)])];
		final large = [arrayValue([for (i in 0...100) VInt(i)])];
		final bounded = new MacroInterpSession(loader, {maxSteps: 100});
		check(bounded.runInitMacro(model, "callbacks", small).equals(VInt(Model.callbacks([2, 3]))), "budget permits short fold");
		limited(() -> bounded.runInitMacro(model, "callbacks", large));
		limited(() -> new MacroInterpSession(loader, {maxCallDepth: 2}).runInitMacro(model, "callbacks", small));
		bounded.reset();
		check(bounded.runInitMacro(model, "callbacks", small).match(VInt(3)), "reset after exhaustion");
		trace("M14 compiled macro corpus passed " + actual);
	}
	#end
}

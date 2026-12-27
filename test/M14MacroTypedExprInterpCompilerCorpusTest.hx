import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypedExprCodec;
import hxhxmacrointerp.MacroInterpTypeCodec;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroInterpSession;
import hxhxmacrointerp.MacroInterpLoader;
import M14MacroTypedExprInterpCompilerModel as Model;
#if macro
import haxe.macro.Context;
#else
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
#end

@:access(M14MacroTypedExprInterpObjectsTest)
class M14MacroTypedExprInterpCompilerCorpusTest {
	static inline final owner = "M14MacroTypedExprInterpCompilerModel";
	static inline final row = "M14MacroTypedExprInterpCompilerRow";

	/** Compare with native macro eval on the original compiler declarations.
		The Node runner receives those expectations along with the executable trees. */
	static macro function oracle():Expr {
		final key = "m14_compiler_oracle";
		final replay = Context.definedValue(key);
		if (replay != null)
			return macro $v{haxe.crypto.Base64.decode(replay).toString().split("\x00")};
		final expected = [
			Model.generate([Context.getType(row)], haxe.macro.TypeTools),
			Model.dates(),
			Model.words(),
			Model.xml(),
			Model.binary(),
			Model.ordering(),
			Model.failures(),
			Model.wordUpdates(),
			Model.boundaries()
		];
		M14MacroTypedExprInterpLiveCompiler.portable = expected[0];
		final data = haxe.crypto.Base64.encode(haxe.io.Bytes.ofString(expected.join("\x00")));
		return macro {M14MacroTypedExprInterpSessionFixture.portableSource.set($v{key}, $v{data}); $v{expected};};
	}

	#if !macro
	public static function run() {
		M14MacroTypedExprInterpCompilerContracts.run();
		final expected = oracle();
		final types = M14MacroTypedExprInterpSessionFixture.compiler();
		final target = types.filter(t -> switch t {
			case TInst(c, _): c.get().name == row;
			default: false;
		})[0];
		final host = new MacroInterpMemoryHost({
			configuration: {
				version: 4307,
				args: ["-main", row],
				debug: false,
				verbose: false,
				foptimize: true,
				platform: Eval,
				stdPath: ["std"],
				mainClass: {name: row, pack: []},
				packageRules: ["js" => Forbidden]
			},
			localType: encodeType(target),
			localImports: [],
			typedToExpr: t -> {
				final e = decodeTypedExpr(t);
				switch e.expr {
					case TConst(TInt(i)): encodeExpr({expr: EConst(CInt(Std.string(i))), pos: e.pos});
					default: throw "expected typed integer";
				}
			},
			typeExpr: e -> switch decodeExpr(e).expr {
				case EConst(CInt(i, _)): encodeTypedExpr(Tree.num(Std.parseInt(i)));
				default: throw "expected integer syntax";
			},
			typeToString: t -> switch hxhxmacrointerp.MacroInterpTypeReader.decodeType(t) {
				case TInst(c, _): c.get().name;
				default: throw "class required";
			}
		});
		final session = new MacroInterpSession(new MacroInterpLoader(types, t -> t.module == owner || t.module == row), {makeHost: () -> host});
		check(session.runInitMacro(row, "expanded", []).match(VString("run:2026-12-27:4294967299:42"))
			&& session.runInitMacro(row, "adjust", [VInt(1)]).equals(VInt(row.length + 1)),
			"executed live expression and injected method");
		session.runInitMacro(owner, "init", [VClass("haxe.macro.Compiler"), VClass("haxe.macro.TypeTools")]);
		session.runAfterInitMacros();
		check(host.defined("m14_generator")
			&& host.reuseCalls.length == 1
			&& host.allowedPackages[0] == "m14standalone"
			&& host.nullSafetyRules.length == 1,
			"init directives");
		final fields = session.runBuildMacro(owner, "build", [], VNull);
		check(fields.length == 2 && fields[1].name == "adjust", "standalone build");
		final input = encodeExpr(macro 42);
		host.withCallArguments([input], () -> {
			final e = session.runExprMacro(owner, "expand", [input, VClass("haxe.macro.Context")]);
			check(e.expr.match(EBinop(OpAdd, {expr: EConst(CString("run:2026-12-27:4294967299:", _))}, _)), "expression macro");
			return VNull;
		});
		check(host.getCallArguments() == null && host.getMessages().length == 0 && host.getLocalImports().length == 0, "scoped context");
		switch target {
			case TInst(c, _):
				session.runAfterTyping([encodeModuleType(TClassDecl(c))]);
			default:
				throw "missing compiler row";
		}
		session.runGenerate([encodeType(target)]);
		session.runAfterGenerate();
		for (i => method in [
			"result",
			"dates",
			"words",
			"xml",
			"binary",
			"ordering",
			"failures",
			"wordUpdates",
			"boundaries"
		]) {
			final actual = try session.runInitMacro(owner, method, []) catch (e:haxe.Exception) throw method + " " + e.message;
			check(actual.equals(VString(expected[i])), method + " expected " + expected[i] + " got " + actual);
		}
		trace("M14 standalone compiler matched native Haxe " + haxe.crypto.Sha256.encode(expected[0]));
	}
	#end
}

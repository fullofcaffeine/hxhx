
#if m14_native_macros
/** Run the same declarations through the compiler's real macro entrypoints.
	After-init runs before build here, so the expression observes tick six. */
@:build(M14MacroTypedExprInterpSessionMacros.build())
class M14MacroTypedExprInterpSessionTest {
	public var seed:String;

	static function main() {
		final result = M14MacroTypedExprInterpSessionMacros.expand(42);
		if (result != 60 || added() != 7)
			throw "compiler macro lifecycle";
		if (M14MacroTypedExprInterpSessionMacros.wrappers() != "wrapped/override")
			throw "native exception subclass dispatch";
		trace("M14 compiler macro lifecycle passed");
	}
}
#else
import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroInterpControl;
import hxhxmacrointerp.MacroInterpMacroError;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpTypeCodec;
import hxhxmacrointerp.MacroInterpSession;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.limited;

/** Run the same compiler-authored classes, including the closures and quotes,
	in both standalone VMs. No result is precomputed by the fixture macro. */
class M14MacroTypedExprInterpSessionTest {
	static inline final owner = "M14MacroTypedExprInterpSessionMacros";
	static final pos = {file: "Job.hx", min: 1, max: 8};

	static function local(name:String):MacroInterpValue
		return VRef({get: () -> objectValue(["name" => VString(name)]), toString: () -> name});

	static function fields(name:String)
		return [encodeField({name: name, kind: FVar(null), pos: pos})];

	static function log(host:MacroInterpMemoryHost)
		return [for (d in host.diagnostics) d.message].join(",");

	static function callbackLimits() {
		for (phase in 0...5) {
			final h = new MacroInterpMemoryHost();
			function register() {
				switch phase {
					case 0:
						h.onAfterInitMacros(() -> {});
					case 1:
						h.onAfterTyping(_ -> {});
					case 2 | 3:
						h.onGenerate(_ -> {}, phase == 2);
					default:
						h.onAfterGenerate(() -> {});
				}
			}
			for (_ in 0...4096)
				register();
			limited(register);
		}
		final host = new MacroInterpMemoryHost();
		var count = 0;
		host.onAfterTyping(_ -> count++);
		host.onAfterTyping(_ -> count++);
		for (_ in 0...2048)
			host.fireAfterTyping([]);
		limited(() -> host.fireAfterTyping([]));
		check(count == 4096, "typing budget spans batches");
	}

	public static function run() {
		final types = M14MacroTypedExprInterpSessionFixture.types();
		final loader = new hxhxmacrointerp.MacroInterpLoader(types);
		final outer = local("Outer");
		function host()
			return new MacroInterpMemoryHost({pos: pos, localClass: outer, buildFields: fields("old")});
		final session = new MacroInterpSession(loader, {makeHost: host});
		function memory():MacroInterpMemoryHost
			return Std.downcast(session.host, MacroInterpMemoryHost);
		function restored() {
			final h = session.host;
			check(h.getLocalClass().match(VRef(_))
				&& h.getBuildFields().length == 1
				&& decodeField(h.getBuildFields()[0]).name == "old", "outer fields");
			switch h.getLocalClass() {
				case VRef(r):
					check(r.toString() == "Outer", "outer class");
				default:
					throw "missing outer class";
			}
		}
		final first = memory();
		session.runInitMacro(owner, "init", [VString("src")]);
		check(log(first) == "src/x123/1", "init, map literals, sort and path");
		check(session.runInitMacro(owner, "exceptions", []).match(VString("boom/custom/40/positioned")), "typed catches and inheritance");
		check(session.runInitMacro(owner, "wrappers", []).match(VString("wrapped/override")), "exception subclass dispatch");
		final seed = fields("seed");
		final built = session.runBuildMacro(owner, "build", seed, local("Job"));
		check(built.length == 2
			&& seed.length == 1
			&& built[0].name == "seed"
			&& built[1].name == "added"
			&& built[1].kind.match(FFun({expr: {expr: EReturn({expr: EConst(CInt("7", _))})}})),
			"reified build method");
		check(first.definedTypes.length == 1
			&& first.definedTypes[0].td.name == "GeneratedBySession"
			&& first.definedTypes[0].td.fields[0].name == "label",
			"defineType");
		restored();
		try {
			session.runBuildMacro(owner, "failBuild", seed, local("Failure"));
			throw "missing build exception";
		} catch (signal:MacroInterpControl) {
			check(signal.kind.match(ThrowSignal(VString("Failure/seed"))), "build exception payload");
		}
		restored();
		final arg:Expr = {expr: EConst(CInt("42")), pos: pos};
		final expanded = session.runExprMacro(owner, "expand", [encodeExpr(arg)]);
		check(expanded.expr.match(EBlock([{expr: EConst(CInt("42", _))}, {expr: EConst(CInt("30", _))}])), "expression splice and static count");
		session.runAfterInitMacros();
		final refs = [
			for (t in types.slice(0, 2))
				switch t {
					case TInst(c, _):
						c;
					default:
						throw "expected a class";
				}
		];
		final modules = [for (ref in refs) encodeModuleType(TClassDecl(ref))];
		session.runAfterTyping(modules);
		session.runAfterTyping(modules.slice(1));
		final inputs = [for (ref in refs) encodeType(TInst(ref, []))];
		session.runGenerate(inputs);
		check(modules.length == 2 && inputs.length == 2, "typing and generation isolation");
		session.runAfterGenerate();
		final expected = "src/x123/1,Job.seed/2,initA/4,nested/5,initB/6,typeB2/7,typeA2/8,typeB1/9,typeA1/10,persistent2/11,ordinary2/12,after/13";
		check(log(first) == expected, "session events " + log(first));
		final fresh = new MacroInterpSession(loader, {makeHost: host});
		fresh.runInitMacro(owner, "init", [VString("fresh")]);
		check(log(Std.downcast(fresh.host, MacroInterpMemoryHost)) == "fresh/x123/1", "independent session");
		fresh.runAfterInitMacros();
		fresh.runBuildMacro(owner, "build", seed, local("Job"));
		final nativeOrder = fresh.runExprMacro(owner, "expand", [encodeExpr(arg)]);
		check(nativeOrder.expr.match(EBlock([_, {expr: EConst(CInt("60", _))}])), "compiler phase order");
		for (fatal in [false, true]) {
			session.reset();
			final h = memory();
			check(h != first && h.definedTypes.length == 0 && log(h) == "", "fresh host");
			session.runInitMacro(owner, "init", [VString("new")]);
			try {
				if (fatal)
					session.runInitMacro(owner, "abort", [VBool(true)]);
				else
					session.runBuildMacro(owner, "abortBuild", seed, local("Broken"));
				throw "caught diagnostic";
			} catch (error:MacroInterpMacroError) {
				check(error.fatal == fatal && error.message == "stop", "diagnostic severity");
			}
			restored();
			session.runGenerate([]);
			session.runAfterGenerate();
			final events = fatal ? "new/x123/1,stop" : "new/x123/1,stop,persistent0/2,ordinary0/3";
			check(log(h) == events, "diagnostic generation order " + log(h));
		}
		check(log(first) == expected, "new requests cannot mutate old diagnostics");
		session.reset();
		session.runInitMacro(owner, "init", [VString("discard")]);
		session.reset();
		session.runAfterInitMacros();
		session.runAfterTyping([]);
		session.runGenerate([]);
		session.runAfterGenerate();
		check(log(memory()) == "", "pending callbacks do not cross a reset");
		limited(() -> new MacroInterpSession(loader, {maxSteps: 10}).runInitMacro(owner, "init", [VString("budget")]));
		limited(() -> new MacroInterpSession(loader, {maxCallDepth: 4}).runInitMacro(owner, "recurse", []));
		callbackLimits();
		trace("M14 multi-class macro session passed " + expected);
	}
}
#end

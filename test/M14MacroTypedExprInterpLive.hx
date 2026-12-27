import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.ComplexTypeTools;
import haxe.macro.Type;

/** Eval exposes Context while Compiler's static API is macro-only. Inject
	the compiler class as a value so the real typed call crosses the bridge. */
class M14MacroTypedExprInterpLive {
	#if (macro || eval)
	static var initialized = false;
	static var sawTyping = false;
	static var sawGeneration = false;

	static function __init__() {
		final initial = false;
		initialized = initial;
	}

	public static function init(compiler:{function define(name:String, ?value:String):Void;}):Void {
		compiler.define("m14_bridge_live", "present");
		Context.onAfterInitMacros(() -> {
			initialized = true;
		});
		Context.onAfterTyping(batch -> {
			if (batch.length > 0)
				sawTyping = true;
		});
		Context.onGenerate(types -> {
			sawGeneration = types.length > 0;
		});
		Context.onAfterGenerate(() -> {
			if (!initialized || !sawTyping || !sawGeneration)
				throw "Missing live compiler event";
		});
	}

	public static function expand(tools:{
		function toString(t:Type):String;
		function map(t:Type, f:Type->Type):Type;
		function applyTypeParameters(t:Type, params:Array<TypeParameter>, types:Array<Type>):Type;
	}, complex:{function toType(t:ComplexType):Type;}):Expr {
		switch Context.getType("M14MacroTypedExprInterpLiveFields") {
			case TInst(r, _):
				final field = r.get().statics.get()[0];
				final lazy = field.type;
				switch lazy {
					case TLazy(_):
					default: throw "Expected an unforced compiler field";
				}
				final body = field.expr();
				final stored = Context.storeTypedExpr(body);
				body.t = lazy;
				final again = Context.storeTypedExpr(body);
				final followed = Context.follow(lazy);
				if (Context.toComplexType(lazy) == null
					|| tools.toString(lazy) != tools.toString(followed)
					|| !Context.unify(lazy, Context.typeof(stored))
					|| !Context.unify(followed, Context.typeof(again)))
					throw "Lazy method type lost";
				final box = Context.follow(r.get().fields.get()[0].type);
				final applied = tools.applyTypeParameters(box, r.get().params, [Context.getType("Int")]);
				final expected = Context.typeof(macro {x: [1], label: "ok"});
				if (!Context.unify(expected, Context.follow(applied))
					|| Context.toComplexType(applied) == null
					|| tools.toString(applied) != tools.toString(expected))
					throw "Anonymous substitution expected " + tools.toString(expected) + " got " + tools.toString(applied);
			default:
				throw "Missing live field";
		}
		switch Context.getType("M14MacroTypedExprInterpLive") {
			case TInst(r, _):
				Context.onAfterTyping(_ -> {
					final init = r.get().init;
					if (init == null || Context.storeTypedExpr(init) == null)
						throw "Missing live class initializer";
				});
			default:
				throw "Missing live class";
		}
		final anon = Context.typeof(macro {x: [1]});
		final mapped = tools.map(anon, t -> t);
		if (tools.toString(mapped) != "{ x : Array<Int> }"
			|| Context.toComplexType(mapped) == null
			|| !Context.unify(Context.follow(mapped), anon))
			throw "Anonymous field type lost";
		final changed = tools.map(mapped, _ -> Context.getType("String"));
		if (tools.toString(changed) != "{ x : String }" || Context.unify(changed, anon))
			throw "Anonymous field substitution lost";
		final pos = Context.currentPos();
		final expr = Context.parse("{ var left = 20; left + 22; }", pos);
		final typed = Context.typeExpr(expr);
		final t = Context.typeof(expr);
		final stringName = switch Context.getType("String") {
			case TInst(r, _): r.get().name;
			default: "missing";
		}
		final missing = try {
			Context.getType("M14AbsentBridgeType");
			false;
		} catch (e:String)
			true;
		final noModule = try {
			Context.getModule("M14AbsentBridgeModule");
			false;
		} catch (e:haxe.macro.Error)
			true;
		final stored = Context.storeTypedExpr(typed);
		final mono = Context.makeMonomorph();
		if (!Context.unify(mono, t))
			throw "Unbound type";
		final name = tools.toString(Context.follow(mono));
		final other = ComplexTypeTools.toString(Context.toComplexType(typed.t));
		final ok = Context.unify(t, complex.toType(Context.toComplexType(t)))
			&& Context.unify(t, Context.typeof(stored))
			&& Context.defined("m14_bridge_live")
			&& missing
			&& noModule;
		final text = stringName + "/" + name + "/" + other + "/" + Context.getDefines().get("m14_bridge_live") + "/" + ok;
		return macro $v{text} + "/" + $stored;
	}
	#end
}

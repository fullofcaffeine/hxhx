import haxe.io.Path;
import haxe.macro.Context;
import haxe.macro.Expr;

/** Authored once for the compiler and the VM. On the eval test target expose
	the macro methods as ordinary functions so ClassField.expr() retains their bodies. */
#if (eval && !macro && !m14_native_macros)
@:build(M14MacroTypedExprInterpSessionFixture.expose())
#end
class M14MacroTypedExprInterpSessionMacros {
	// Only macro execution and the eval fixture have a compiler Context.
	// The generated JS application uses the expansion and build results.
	#if (macro || eval)
	public static function init(prefix:String) {
		final m = ["a" => 1, "b" => 2];
		final im = [1 => "x"];
		final a = [m["b"], m["a"], 3];
		a.sort((x, y) -> x - y);
		final dir = Path.join([prefix, "tmp/../" + im[1]]);
		SessionCounter.log(dir + a.join(""));
		Context.onAfterInitMacros(() -> {
			SessionCounter.log("initA");
			Context.onAfterInitMacros(() -> SessionCounter.log("nested"));
		});
		Context.onAfterInitMacros(() -> SessionCounter.log("initB"));
		Context.onAfterTyping(modules -> SessionCounter.log("typeA" + modules.length));
		Context.onAfterTyping(modules -> {
			SessionCounter.log("typeB" + modules.length);
			modules.pop();
		});
		Context.onGenerate(types -> SessionCounter.log("ordinary" + types.length), false);
		Context.onGenerate(types -> {
			SessionCounter.log("persistent" + types.length);
			types.pop();
		});
		Context.onAfterGenerate(() -> SessionCounter.log("after"));
	}
	#end

	public static macro function build():Array<Field> {
		final fields = Context.getBuildFields();
		final name = Context.getLocalClass().get().name;
		SessionCounter.log(name + "." + fields[0].name);
		final extra = macro class Extra {
			public static function added():Int
				return 7;
		};
		fields.push(extra.fields[0]);
		Context.defineType(macro class GeneratedBySession {
			public var label:String;
		});
		return fields;
	}

	public static macro function expand(input:Expr):Expr {
		final n = new SessionLeaf(SessionCounter.next()).read();
		return macro {$e{input}; $v{n};};
	}

	#if (macro || eval)
	public static function exceptions():String {
		var result = "";
		try
			throw "boom"
		catch (e:haxe.Exception) {
			result += e.message;
			if (e.previous != null || e.details().indexOf("Exception: boom") != 0)
				throw "bad wrapper";
		}
		final original = new SessionCustomErr("custom");
		try {
			try
				throw original
			catch (other:String)
				return "wrong"
			catch (e:SessionCustomErr) {
				if (e != original)
					return "replaced";
				throw e;
			}
		} catch (e:haxe.Exception) {
			if (e != original)
				return "reboxed";
			result += "/" + e.toString();
		}
		final leaf = new SessionLeaf(4);
		try
			throw leaf
		catch (base:SessionBase)
			result += "/" + base.read();
		try
			throw leaf
		catch (e:Dynamic) {
			if (e != leaf)
				return "lost identity";
		}
		try
			throw new haxe.macro.Error("positioned", Context.currentPos())
		catch (_:haxe.ValueException)
			return "boxed macro error"
		catch (e:haxe.macro.Error)
			result += "/" + e.message;
		return result;
	}
	#end

	public static function wrappers():String {
		final direct = try throw(new haxe.Exception("m", null, "nat")) catch (e:haxe.Exception) e.message;
		final marked = try throw(@:fresh new haxe.Exception("marked", null, "payload")) catch (e:haxe.Exception) e.message;
		final stored = new SessionNativeErr();
		final identity = try throw stored catch (e:haxe.Exception) e == stored;
		if (direct != "m" || marked != "marked" || !identity)
			return "lost explicit exception";
		final custom = new SessionCustomErr("inner");
		try
			throw custom
		catch (_:haxe.ValueException)
			return "boxed exception"
		catch (_:SessionCustomErr) {}
		try
			throw new haxe.ValueException(custom)
		catch (_:SessionCustomErr)
			return "unwrapped exception"
		catch (e:haxe.ValueException) {
			if (e.value != custom)
				return "changed payload";
		}
		final wrapped = new SessionStringWrapper("wrapped");
		try
			throw wrapped
		catch (e:haxe.ValueException) {
			if (e != wrapped)
				return "lost wrapper";
		}
		final text = try throw wrapped catch (s:String) s;
		final root = new SessionDisplayErr("root");
		final chain = new SessionMessageErr("outer", root);
		if (root.details().indexOf("Exception: display") != 0
			|| chain.details().indexOf("Exception: root") != 0
			|| chain.details().indexOf("Next Exception: override") < 0)
			return "wrong details";
		return text + "/" + chain.toString();
	}

	#if (macro || eval)
	public static function failBuild():Array<Field> {
		throw Context.getLocalClass().get().name + "/" + Context.getBuildFields()[0].name;
	}

	public static function abortBuild():Array<Field> {
		abort(false);
		return null;
	}

	public static function abort(fatal:Bool) {
		try {
			try {
				if (fatal)
					Context.fatalError("stop", Context.currentPos());
				else
					Context.error("stop", Context.currentPos());
			} catch (e:haxe.Exception) {
				SessionCounter.log("caught");
			}
		} catch (e:Dynamic) {
			SessionCounter.log("resumed");
		}
	}

	public static function recurse():Int
		return recurse();
	#end
}

#if (macro || eval)
class SessionCounter {
	static var count = seed();

	static function seed()
		return 0;

	public static function next()
		return ++count;

	public static function log(label:String)
		Context.info(label + "/" + next(), Context.currentPos());
}
#end

class SessionBase {
	final number:Int;

	public function new(n:Int)
		number = n;

	public function read():Int
		return number;
}

class SessionLeaf extends SessionBase {
	public function new(n:Int)
		super(n);

	override public function read()
		return super.read() * 10;
}

class SessionCustomErr extends haxe.Exception {
	public function new(message:String)
		super(message);
}

class SessionNativeErr extends haxe.Exception {
	public function new()
		super("stored", null, "payload");
}

class SessionStringWrapper extends haxe.ValueException {
	public function new(text:String)
		super(text);
}

class SessionDisplayErr extends haxe.Exception {
	public function new(text:String)
		super(text);

	override public function toString()
		return "display";
}

class SessionMessageErr extends haxe.Exception {
	public function new(text:String, previous:haxe.Exception)
		super(text, previous);

	override function get_message()
		return "override";
}

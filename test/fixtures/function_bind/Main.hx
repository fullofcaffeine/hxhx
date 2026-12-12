/**
	Comprehensive `f.bind(...)` runtime fixture covering direct static/instance methods, explicit
	instance receivers (including optional parameters), unannotated forward-declared instance
	methods (`utest/Async.hx:78` shape), non-trailing optionals, placeholders, chained/nested/sibling
	binds, loop capture, local named functions, function literals, generic/inherited methods,
	reassigned function-typed variables/fields, and user-defined `.bind(...)` methods.
**/
class Counter {
	public var base:Int;

	public function new(base:Int)
		this.base = base;

	public function add(a:Int, b:Int):Int
		return base + a + b;

	public function label(text:String, ?suffix:String):String
		return suffix == null ? text + ":" + base : text + suffix + ":" + base;
}

class AsyncBranch {
	public var log:Array<String>;

	public function new()
		this.log = [];

	public function branch(pos:haxe.PosInfos):Void {
		thenRun(checkBranches.bind(pos));
		thenRun(this.checkBranches.bind(pos));
	}

	function thenRun(cb:() -> Void):Void
		cb();

	// Intentionally declared after `branch` with no `:Void` return annotation (utest/Async.hx:78).
	function checkBranches(pos:haxe.PosInfos) {
		log.push(pos == null ? "null" : pos.methodName);
	}
}

class FnFieldHolder {
	public var op:(Int, Int) -> Int;

	public function new(op:(Int, Int) -> Int)
		this.op = op;
}

class Box<T> {
	public var value:T;

	public function new(value:T)
		this.value = value;

	public function format(prefix:String, suffix:String):String
		return prefix + Std.string(value) + suffix;

	public function pair(other:T):Array<T>
		return [value, other];
}

class BaseUnannotated {
	public var log:Array<String>;

	public function new()
		this.log = [];

	// Intentionally unannotated return type to verify inherited instance method refinement.
	function record(tag:String) {
		log.push(tag);
	}
}

class SubUnannotated extends BaseUnannotated {
	public function new()
		super();

	public function run():Void {
		final cb = record.bind("inh");
		cb();
	}
}

class UserBinder {
	public function new() {}

	// User-defined `bind` method on an ordinary class must NOT be confused with `Function.bind`.
	public function bind(a:Int, b:Int, c:Int):Int
		return a + b + c;
}

class Main {
	static var evaluations = 0;
	static var orderLog:Array<String> = [];

	static function add(a:Int, b:Int):Int
		return a + b;

	static function add3(a:Int, b:Int, c:Int):Int
		return a + b + c;

	static function apply(f:Int->Int, x:Int):Int
		return f(x);

	static function label(text:String, ?suffix:String):String
		return suffix == null ? text : text + suffix;

	static function optMid(a:Int, ?b:String, c:Int):String
		return a + ":" + (b == null ? "none" : b) + ":" + c;

	static function call(f:() -> Int):Int
		return f();

	static function next():Int
		return ++evaluations;

	static function makeReceiver():Counter {
		orderLog.push("recv");
		return new Counter(100);
	}

	static function makeArg():Int {
		orderLog.push("arg");
		return 7;
	}

	static function main() {
		final plus1 = add.bind(1);
		final secondFixed = add.bind(_, 2);
		var counter = new Counter(10);
		final method = counter.add.bind(5);
		final optMethod = counter.label.bind("a");
		final optMethodOpen = counter.label.bind("a", _);
		counter.base = 20;
		// Reassigning the variable after bind must not redirect the already-captured receiver.
		final savedCounter = counter;
		counter = new Counter(999);
		final once = add.bind(next());
		Sys.println(plus1(2) + " " + secondFixed(3) + " " + method(1) + " " + call(add.bind(4, 5)));
		Sys.println(once(1) + " " + once(1) + " " + evaluations + " " + label.bind("a")());
		Sys.println(optMethod() + " " + optMethodOpen("!") + " " + optMethodOpen() + " " + savedCounter.base + " " + counter.base);

		// Explicit receiver must evaluate once at bind time, before bound arguments.
		final ordered = makeReceiver().add.bind(makeArg());
		Sys.println(orderLog.join(",") + ":" + ordered(2) + ":" + ordered(3));

		// Unannotated forward-declared instance method (`utest/Async.hx:78` shape).
		final asyncBranch = new AsyncBranch();
		final pos:haxe.PosInfos = {
			fileName: "Main.hx",
			lineNumber: 1,
			className: "Main",
			methodName: "branchCall"
		};
		asyncBranch.branch(pos);
		Sys.println(asyncBranch.log.join(","));

		// Non-trailing optional parameters.
		final mid1 = optMid.bind(1);
		final mid2 = optMid.bind(1, _);
		final mid3 = optMid.bind(1, _, 3);
		Sys.println(mid1(3) + " " + mid2("hi", 3) + " " + mid2(3) + " " + mid3("ok") + " " + mid3());

		// Chained, nested, sibling, local named function, and function literal binds.
		final chained = add3.bind(1).bind(2);
		final nested = apply.bind(add.bind(1));
		final sib1 = add.bind(10);
		final sib2 = add.bind(20);
		function localSub(a:Int, b:Int):Int
			return a - b;
		final boundLocal = localSub.bind(10);
		final boundLiteral = ((a:Int, b:Int) -> a * b).bind(3);
		Sys.println(chained(3) + " " + nested(4) + " " + (sib1(1) + sib2(2)) + " " + boundLocal(3) + " " + boundLiteral(4));

		// Loop capture: each iteration binds its own value of `i`.
		final cbs = new Array<Int->Int>();
		for (i in 0...3)
			cbs.push(add.bind(i));
		Sys.println([for (cb in cbs) cb(10)].join(","));

		// Function-typed field and variable must capture the callee at bind time (`ValueCallee`).
		final holder = new FnFieldHolder((a:Int, b:Int) -> a + b);
		final boundField = holder.op.bind(2);
		holder.op = (a:Int, b:Int) -> a * b;
		var fnVar:(Int, Int) -> Int = add;
		final boundVar = fnVar.bind(2);
		fnVar = (a:Int, b:Int) -> a * b;
		Sys.println(boundField(5) + " " + holder.op(2, 5) + " " + boundVar(5) + " " + fnVar(2, 5));

		// Generic class instance method, inherited unannotated instance method, ValueCallee
		// non-trailing optional, and user-defined `.bind(...)` method.
		final box = new Box<String>("hi");
		final fmt = box.format.bind("[");
		final paired = box.pair.bind("!");
		final subUnannotated = new SubUnannotated();
		subUnannotated.run();
		final optFn:(Int, ?String, Int) -> String = optMid;
		final vMid = optFn.bind(1);
		final userBinder = new UserBinder();
		Sys.println(fmt("]") + " " + paired().join("") + " " + subUnannotated.log.join(",") + " " + vMid(3) + " " + userBinder.bind(1, 2, 3));
	}
}

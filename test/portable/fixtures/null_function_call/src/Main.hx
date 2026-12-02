class Holder {
	public var cb:Int->Int;

	public function new() {}
}

class Main {
	static var staticCb:Void->Int;

	static dynamic function dynHook(x:Int):Int {
		return x + 1;
	}

	static function callNullable(fn:Null<Int->Int>, x:Int):Int {
		return fn(x);
	}

	static function callTyped(fn:Int->Int, x:Int):Int {
		return fn(x);
	}

	static function catchDyn(run:Void->Void):Bool {
		try {
			run();
			return false;
		} catch (_:Dynamic) {
			return true;
		}
	}

	static function catchExn(run:Void->Void):Bool {
		try {
			run();
			return false;
		} catch (_:haxe.Exception) {
			return true;
		}
	}

	static function main() {
		final nullFn:Null<Int->Int> = null;
		final typedNull:Int->Int = null;
		final holder = new Holder();

		Sys.println("nullable_dyn=" + catchDyn(() -> callNullable(nullFn, 1)));
		Sys.println("nullable_exn=" + catchExn(() -> callNullable(nullFn, 1)));
		Sys.println("typed_dyn=" + catchDyn(() -> callTyped(typedNull, 2)));
		Sys.println("typed_exn=" + catchExn(() -> callTyped(typedNull, 2)));
		Sys.println("direct_typed=" + catchDyn(() -> typedNull(3)));
		Sys.println("inst_field=" + catchDyn(() -> holder.cb(5)));
		Sys.println("static_field=" + catchDyn(() -> staticCb()));
		final dynBefore = dynHook(3);
		dynHook = null;
		Sys.println("static_dyn=" + dynBefore + ":" + catchDyn(() -> dynHook(3)));

		var effects = 0;
		final caughtOrder = catchDyn(() -> typedNull(++effects));
		Sys.println("order=" + caughtOrder + ":" + effects);

		// Non-null closures, zero-arg functions, and recursive local functions must still work.
		final add:Int->Int = x -> x + 10;
		staticCb = () -> 7;
		holder.cb = x -> x * 2;
		function fact(n:Int):Int {
			return n <= 1 ? 1 : n * fact(n - 1);
		}
		final factRef:Int->Int = fact;
		Sys.println("ok=" + callNullable(add, 5) + ":" + callTyped(add, 6) + ":" + holder.cb(4) + ":" + staticCb() + ":" + factRef(5));
	}
}

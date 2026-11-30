typedef IntTransform = Int->Int;
typedef MaybeTransform = Null<Int->Int>;

class Main {
	static function optReturn(?f:Int->Int):Int->Int {
		return f;
	}

	static function optFallback(?f:Int->Int):Int->Int {
		return f != null ? f : (x:Int) -> x * 10;
	}

	static function wrapNullable(f:Int->Int):MaybeTransform {
		return f;
	}

	static function unwrapDynamic(d:Dynamic):IntTransform {
		return d;
	}

	static function main() {
		final inc:Int->Int = (x:Int) -> x + 1;

		// Optional argument -> non-null return
		final rOpt = optReturn(inc);
		Sys.println("opt=" + rOpt(1));

		// Optional argument with null check + branch join (Null<Int->Int> vs Int->Int)
		Sys.println("fallback_present=" + optFallback(inc)(5));
		Sys.println("fallback_omitted=" + optFallback()(5));

		// Function -> Null<Function> -> Function
		final maybe:MaybeTransform = wrapNullable(inc);
		final back:Int->Int = maybe;
		Sys.println("nullable_roundtrip=" + back(10));

		// Function -> Dynamic -> Function and Dynamic -> Null<Function>
		final d:Dynamic = inc;
		final fromDyn:Int->Int = d;
		final fromDynNull:MaybeTransform = d;
		final fromDynNullUnboxed:Int->Int = fromDynNull;
		Sys.println("dyn=" + fromDyn(2) + "," + fromDynNullUnboxed(3) + "," + unwrapDynamic(d)(4));

		// Null<Function> null through Dynamic stays null
		final dNull:Dynamic = (null : MaybeTransform);
		final maybeNull:MaybeTransform = dNull;
		Sys.println("dyn_null=" + (maybeNull == null));

		// Array<Dynamic> holding functions
		final items:Array<Dynamic> = [inc, (x:Int) -> x * 2];
		final f0:Int->Int = items[0];
		final f1:Int->Int = items[1];
		Sys.println("array_dyn=" + f0(1) + "," + f1(4));

		// Explicit casts
		final cNullable:MaybeTransform = cast inc;
		final cFn:Int->Int = cast cNullable;
		final cFromDyn:Int->Int = cast d;
		Sys.println("casts=" + cFn(7) + "," + cFromDyn(8));
	}
}

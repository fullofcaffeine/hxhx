typedef IntTransform = Int->Int;
typedef MaybeTransform = Null<Int->Int>;

class FunctionHolder<T> {
	public var value:T;

	public function new(value:T) {
		this.value = value;
	}
}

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

	static function unwrapNullable(f:MaybeTransform):Int->Int {
		return f;
	}

	static function unwrapDynamic(d:Dynamic):IntTransform {
		return d;
	}

	static function returnAsDynamic(f:Int->Int):Dynamic {
		return f;
	}

	static function returnAsAny(f:Int->Int):Any {
		return f;
	}

	static function pickDynamic(cond:Bool, f:Int->Int, fallback:Dynamic):Dynamic {
		return cond ? f : fallback;
	}

	static function pickAny(cond:Bool, f:Int->Int, fallback:Any):Any {
		return cond ? f : fallback;
	}

	static function firstDyn(items:Array<Dynamic>):Dynamic {
		return items[0];
	}

	static function same<T>(x:T):T {
		final copy = x;
		return copy;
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

		// Returning a FunctionValue directly from :Dynamic and :Any functions
		final retDyn:Dynamic = returnAsDynamic(inc);
		final retDynFn:Int->Int = retDyn;
		final retAny:Any = returnAsAny(inc);
		final retAnyFn:Int->Int = retAny;
		Sys.println("return_dyn_any=" + retDynFn(20) + "," + retAnyFn(30));

		// Ternary branch join (FunctionValue vs DynamicObj) assigned to Dynamic and returned from :Dynamic/:Any
		final dynFallback:Dynamic = (x:Int) -> x * 3;
		var flag = true;
		final ternaryTrue:Dynamic = flag ? inc : dynFallback;
		flag = false;
		final ternaryFalse:Dynamic = flag ? inc : dynFallback;
		final tf0:Int->Int = ternaryTrue;
		final tf1:Int->Int = ternaryFalse;
		final pickDyn0:Int->Int = pickDynamic(true, inc, dynFallback);
		final pickDyn1:Int->Int = pickDynamic(false, inc, dynFallback);
		final pickAny0:Int->Int = pickAny(true, inc, dynFallback);
		final pickAny1:Int->Int = pickAny(false, inc, dynFallback);
		Sys.println("ternary_dyn=" + tf0(6) + "," + tf1(6) + "," + pickDyn0(6) + "," + pickDyn1(6) + "," + pickAny0(6) + "," + pickAny1(6));

		// (cast inc : Any) moved back to Int->Int and invoked
		final castAny:Any = (cast inc : Any);
		final fromCastAny:Int->Int = castAny;
		final directCastAny:Int->Int = cast(cast inc : Any);
		Sys.println("cast_any=" + fromCastAny(9) + "," + directCastAny(12));

		// Non-literal Null<Function> entering Dynamic, Any, and Array<Dynamic> without double-boxing
		final maybeDirect:MaybeTransform = inc;
		final dFromMaybe:Dynamic = maybeDirect;
		final aFromMaybe:Any = maybeDirect;
		final fromMaybeDyn:Int->Int = dFromMaybe;
		final fromMaybeAny:MaybeTransform = aFromMaybe;
		final arrFromMaybe:Array<Dynamic> = [maybeDirect];
		final arrMaybeBack:MaybeTransform = firstDyn(arrFromMaybe);
		final arrFnBack:Int->Int = firstDyn(arrFromMaybe);
		Sys.println("maybe_no_double_box=" + fromMaybeDyn(15) + "," + fromMaybeAny(16) + "," + arrMaybeBack(17) + "," + arrFnBack(18));

		// Calling generic/nullable function results directly without OCaml 5 Warning 20
		final sameRes = same(maybe)(10);
		final unboxRes = unwrapNullable(maybe)(10);
		final maybeHolder = new FunctionHolder<MaybeTransform>(maybe);
		final fnHolder = new FunctionHolder<Int->Int>(inc);
		Sys.println("generic_calls=" + sameRes + "," + unboxRes + "," + maybeHolder.value(10) + "," + fnHolder.value(10));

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

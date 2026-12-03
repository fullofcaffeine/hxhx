package probe;

/**
	Exercises Haxe 4.3.7's open return monomorph on unannotated local functions whose returns
	are all `Dynamic` (as in `haxe.Template.parseExpr`).

	Unifying `Dynamic` with a function's open return monomorph leaves it open (`()->?`) instead
	of binding it to `Dynamic`, while a concrete peer return or a later concrete destination
	binds it normally.
**/
class Closures {
	static function takeDynFn(f:Void->Dynamic):Dynamic {
		return f();
	}

	static function takeIntFn(f:Void->Int):Int {
		return f();
	}

	public static function wrapTryDynamic(e:Void->Dynamic) {
		return function() {
			try {
				return e();
			} catch (exc:Dynamic) {
				throw "err:" + Std.string(exc);
			}
		};
	}

	public static function wrapArrowDynamic(e:Void->Dynamic) {
		return () -> e();
	}

	public static function passToDynFn(e:Void->Dynamic) {
		var f = function() {
			return e();
		};
		takeDynFn(f);
		return f;
	}

	public static function passToIntFn(e:Void->Dynamic) {
		var f = function() {
			return e();
		};
		takeIntFn(f);
		return f;
	}

	public static function callUnconstrained(e:Void->Dynamic) {
		var f = () -> e();
		var value = f();
		return f;
	}

	public static function callConstrained(e:Void->Dynamic) {
		var f = () -> e();
		var value:Int = f();
		return f;
	}

	public static function mixedDynamicAndString(flag:Bool, d:Dynamic) {
		return function() {
			if (flag)
				return d;
			return "ok";
		};
	}

	public static function writtenDynamic(d:Dynamic) {
		var f:Void->Dynamic = function() {
			return d;
		};
		return f;
	}

	public static function writtenString(d:Dynamic) {
		var f:Void->String = function() {
			return d;
		};
		return f;
	}

	public static function passAcrossMethod(e:Void->Dynamic):Dynamic {
		return takeDynFn(wrapTryDynamic(e));
	}

	// Mixing `Dynamic` with an unannotated parameter return must keep the parameter unified
	// with the closure's return type (`(x:?)->?`), not allocate a disconnected `OpenFunctionResult`.
	public static function mixedDynamicAndOmitted(flag:Bool, d:Dynamic):Int {
		var f = function(x) {
			if (flag)
				return d;
			return x;
		};
		var g:Int->Int = f;
		return g(5);
	}

	public static function main():Void {
		final num:Void->Dynamic = () -> 7;
		final str:Void->Dynamic = () -> "hi";
		Sys.println(Std.string(passAcrossMethod(num)));
		Sys.println(Std.string(wrapArrowDynamic(str)()));
		Sys.println(Std.string(passToDynFn(num)()));
		Sys.println(Std.string(passToIntFn(num)()));
		Sys.println(Std.string(callUnconstrained(str)()));
		Sys.println(Std.string(callConstrained(num)()));
		Sys.println(mixedDynamicAndString(false, "x")());
		Sys.println(Std.string(writtenDynamic(9)()));
		Sys.println(writtenString("s")());
		Sys.println(Std.string(mixedDynamicAndOmitted(false, 99)));
	}
}

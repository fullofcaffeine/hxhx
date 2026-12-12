import pkg.Consts;

/**
	Expression-position read of `public static inline var COERCED_FLOAT:Float = 1` stays unaffected
	by Seam 5 (`TyFieldConstant.project()` returns `null` for non-enum-abstract fields).
**/
class CoercedFloatExpr {
	static function main():Void {
		final exprFloat:Float = Consts.COERCED_FLOAT;
		Sys.println(exprFloat == 1.0);
	}
}

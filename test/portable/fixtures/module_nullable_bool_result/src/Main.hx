class Main {
	static function fmt(label:String, value:Null<Bool>):String {
		return label
			+ ":str="
			+ Std.string(value)
			+ ",t="
			+ (value == true)
			+ ",f="
			+ (value == false)
			+ ",n="
			+ (value == null)
			+ ",nn="
			+ (value != null);
	}

	static function main():Void {
		Sys.println(fmt("classify_null", Checks.classify(null, 3)));
		Sys.println(fmt("classify_empty", Checks.classify([], 3)));
		Sys.println(fmt("classify_hit", Checks.classify([1, 3, 5], 3)));
		Sys.println(fmt("classify_miss", Checks.classify([1, 2, 5], 3)));

		Sys.println(fmt("thresh_null", Checks.checkThreshold(null, 2)));
		Sys.println(fmt("thresh_false", Checks.checkThreshold([1], 2)));
		Sys.println(fmt("thresh_true", Checks.checkThreshold([1, 2], 2)));

		Sys.println(fmt("tailTrue_0", Checks.tailTrue(0)));
		Sys.println(fmt("tailTrue_neg", Checks.tailTrue(-1)));
		Sys.println(fmt("tailTrue_pos", Checks.tailTrue(1)));

		Sys.println(fmt("tailNull_pos", Checks.tailNull(1)));
		Sys.println(fmt("tailNull_neg", Checks.tailNull(-1)));
		Sys.println(fmt("tailNull_0", Checks.tailNull(0)));

		Sys.println(fmt("rec_null", Checks.recursiveCheck(null, 0)));
		Sys.println(fmt("rec_hit", Checks.recursiveCheck([10, 42, 99], 0)));
		Sys.println(fmt("rec_miss", Checks.recursiveCheck([10, 20], 0)));

		Sys.println(fmt("cond_0", Checks.conditionalBranch(0)));
		Sys.println(fmt("cond_pos", Checks.conditionalBranch(5)));
		Sys.println(fmt("cond_neg", Checks.conditionalBranch(-5)));

		Sys.println(fmt("straight_f", Checks.straightFalse()));
		Sys.println(fmt("straight_t", Checks.straightTrue()));
		Sys.println(fmt("straight_n", Checks.straightNull()));
		Sys.println(fmt("straight_expr_f", Checks.straightExpr([])));
		Sys.println(fmt("straight_expr_t", Checks.straightExpr([1])));
		Sys.println(fmt("ternary_0", Checks.ternaryNullBool(0)));
		Sys.println(fmt("ternary_pos", Checks.ternaryNullBool(3)));
		Sys.println(fmt("ternary_neg", Checks.ternaryNullBool(-3)));

		Sys.println(fmt("priv_0", Checks.viaPrivate(0)));
		Sys.println(fmt("priv_pos", Checks.viaPrivate(2)));
		Sys.println(fmt("priv_neg", Checks.viaPrivate(-2)));

		Sys.println("direct:null=" + (Checks.classify(null, 3) == null) + ",miss_f=" + (Checks.classify([1, 2], 3) == false) + ",hit_t="
			+ (Checks.classify([1, 3], 3) == true) + ",tailTrue_nn=" + (Checks.tailTrue(1) != null));
	}
}

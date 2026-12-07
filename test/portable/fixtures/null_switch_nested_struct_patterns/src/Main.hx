enum MyBinop {
	OpArrow;
	OpIn;
	OpAdd;
}

typedef MyExpr = {
	var expr:MyExprDef;
	var tag:Int;
}

enum MyExprDef {
	EIdent(name:String);
	EBinop(op:MyBinop, left:MyExpr, right:MyExpr);
	EConstInt(value:Int);
}

typedef MyExprDefAlias = MyExprDef;
typedef MaybeExprDef = Null<MyExprDef>;

class Main {
	static function mk(def:MyExprDef, tag:Int = 0):MyExpr {
		return {expr: def, tag: tag};
	}

	static function describeNullable(e:Null<MyExpr>):String {
		final shape:Null<MyExprDef> = e == null ? null : e.expr;
		return switch shape {
			case null:
				"null";
			case EBinop(OpArrow, key, value):
				"arrow:" + describeNullable(key) + "->" + describeNullable(value);
			case EIdent(name):
				"id:" + name;
			case EConstInt(v):
				"int:" + v;
			case _:
				"other";
		};
	}

	static function describeNullableAlias(shape:Null<MyExprDefAlias>):String {
		return switch shape {
			case EBinop(OpAdd, a, b):
				"add:" + a.tag + "+" + b.tag;
			case EIdent(s):
				"alias:" + s;
			case _:
				"alias_other";
		};
	}

	static function describeNestedStruct(def:MyExprDef):String {
		return switch def {
			case EBinop(OpArrow, key, {expr: EBinop(OpIn, value, iterable)}):
				"kv:"
				+ describeNullable(key)
				+ ":"
				+ describeNullable(value)
				+ ":"
				+ describeNullable(iterable);
			case EBinop(OpArrow, {expr: EIdent(k), tag: t}, {expr: EConstInt(n)}):
				"pair:" + k + "@" + t + "=" + n;
			case EBinop(OpIn, {expr: EIdent(name)}, iterable):
				"in:" + name + ":" + describeNullable(iterable);
			case _:
				"fallback";
		};
	}

	static function describeCombined(e:Null<MyExpr>):String {
		final shape:Null<MyExprDef> = e == null ? null : e.expr;
		return switch shape {
			case null:
				"comb:null";
			case EBinop(OpArrow, {expr: EIdent(k)}, {expr: EBinop(OpIn, {expr: EIdent(v)}, iterable)}):
				"comb:"
				+ k
				+ "=>"
				+ v
				+ " in "
				+ describeNullable(iterable);
			case _:
				"comb:other";
		};
	}

	static function describeInferredNullAndTypedef(e:Null<MyExpr>, td:MaybeExprDef):String {
		// Unannotated ternary produces `TMono(Null<MyExprDef>)`; `td` uses `typedef MaybeExprDef = Null<MyExprDef>`.
		final shape = e == null ? null : e.expr;
		final a = switch shape {
			case EBinop(OpArrow, key, {expr: EBinop(OpIn, value, iterable)}):
				"inferred_kv:"
				+ describeNullable(key)
				+ ":"
				+ describeNullable(value)
				+ ":"
				+ describeNullable(iterable);
			case EIdent(s):
				"inferred_id:" + s;
			case _:
				"inferred_other";
		};
		final b = switch td {
			case EBinop(OpArrow, k, v):
				"td_arrow:" + k.tag + "->" + v.tag;
			case _:
				"td_other";
		};
		return a + "|" + b;
	}

	static function main() {
		final k = mk(EIdent("k"), 1);
		final v = mk(EIdent("v"), 2);
		final xs = mk(EIdent("xs"), 3);
		final kv = mk(EBinop(OpArrow, k, mk(EBinop(OpIn, v, xs), 4)), 5);
		final pair = mk(EBinop(OpArrow, k, mk(EConstInt(9), 6)), 7);
		final simpleIn = mk(EBinop(OpIn, v, xs), 8);
		final add = mk(EBinop(OpAdd, k, v), 9);

		Sys.println("n1=" + describeNullable(null));
		Sys.println("n2=" + describeNullable(k));
		Sys.println("n3=" + describeNullable(pair));
		Sys.println("n4=" + describeNullable(add));
		Sys.println("a1=" + describeNullableAlias(null));
		Sys.println("a2=" + describeNullableAlias(add.expr));
		Sys.println("a3=" + describeNullableAlias(k.expr));
		Sys.println("s1=" + describeNestedStruct(kv.expr));
		Sys.println("s2=" + describeNestedStruct(pair.expr));
		Sys.println("s3=" + describeNestedStruct(simpleIn.expr));
		Sys.println("s4=" + describeNestedStruct(add.expr));
		Sys.println("c1=" + describeCombined(null));
		Sys.println("c2=" + describeCombined(kv));
		Sys.println("c3=" + describeCombined(pair));
		Sys.println("i1=" + describeInferredNullAndTypedef(null, null));
		Sys.println("i2=" + describeInferredNullAndTypedef(kv, kv.expr));
		Sys.println("i3=" + describeInferredNullAndTypedef(k, pair.expr));
	}
}

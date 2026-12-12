import pkg.Consts;
import pkg.Consts.FieldAllowBox;
import pkg.Consts.IMPORTED_ONE;
import pkg.Consts.IMPORTED_ALIAS as ALIASED_CONST;
import pkg.Consts.PkgAllowCaller;
import pkg.Consts.SecretBox;
import pkg.Consts.SubConsts;
import pkg.Consts.WildConsts.*;
import utest.TestData.AccessoryName;

typedef StrAlias = String;

enum Color {
	Red;
	Rgb(r:Int);
}

enum abstract Mode(String) from String to String {
	var A = "a";
	var B = "b";
}

class Main {
	public static inline var LOCAL_PUB = "lpub";
	private static inline var LOCAL_PRIV = "lpriv";
	public static inline final FINAL_PUB = "fpub";
	private static inline final FINAL_PRIV = "fpriv";
	static var mutLower = "a";

	static function classifyName(name:StrAlias):String {
		return switch (name) {
			case AccessoryName.SETUP_NAME: "setup";
			case utest.TestData.AccessoryName.TEARDOWN_NAME: "teardown";
			case AccessoryName.setupName: "setupLower";
			case LOCAL_PUB: "localPub";
			case LOCAL_PRIV: "localPriv";
			case FINAL_PUB: "finalPub";
			case FINAL_PRIV: "finalPriv";
			case IMPORTED_ONE: "imp1";
			case ALIASED_CONST: "impAlias";
			case WILD_A: "wildA";
			case WILD_B: "wildB";
			case Consts.ALIAS_STR: "aliasStr";
			case _: "other:" + name;
		};
	}

	static function classifyInt(n:Int):String {
		return switch (n) {
			case Consts.FORTY_TWO: "42";
			case Consts.NEG_SEVEN: "-7";
			case Consts.FOLDED_INT: "31";
			case _: "other:" + n;
		};
	}

	static function classifyFloat(f:Float):String {
		return switch (f) {
			case Consts.HALF: "1.5";
			case Consts.NEG_FLOAT: "-2.5";
			case Consts.FORTY_TWO: "int42";
			case Consts.COERCED_FLOAT: "float1";
			case _: "other";
		};
	}

	static function classifyBool(b:Bool):String {
		return switch (b) {
			case Consts.YES: "T";
			case Consts.NO: "F";
			case _: "?";
		};
	}

	static function classifyNullable(s:Null<String>):String {
		return switch (s) {
			case Consts.NULL_STR: "nullMatch";
			case AccessoryName.SETUP_NAME: "setupMatch";
			case _: "other";
		};
	}

	static function classifyNullableInt(n:Null<Int>):String {
		return switch (n) {
			case Consts.NULL_ANY: "nullInt";
			case Consts.FORTY_TWO: "int42";
			case _: "other";
		};
	}

	static function classifyAllowed(s:String):String {
		return switch (s) {
			case SecretBox.TOKEN: "allowClass";
			case FieldAllowBox.FIELD_TOKEN: "allowField";
			case _: "deny";
		};
	}

	static function classifyComplex(tag:String, n:Int, flag:Bool):String {
		final orResult = switch (tag) {
			case AccessoryName.SETUP_NAME | AccessoryName.TEARDOWN_NAME: "lifecycle";
			case _: "plain";
		};
		final guardResult = switch (tag) {
			case AccessoryName.SETUP_NAME if (flag): "guardedSetup";
			case AccessoryName.SETUP_NAME: "plainSetup";
			case _: "other";
		};
		final objResult = switch ({
			tag:tag, n:n
		}) {
			case {tag: AccessoryName.SETUP_NAME, n: Consts.ALIAS_INT}: "objHit";
			case _: "objMiss";
		};
		final arrResult = switch ([tag, "tail"]) {
			case [AccessoryName.SETUP_NAME, x]: "arr:" + x;
			case _: "arrMiss";
		};
		final capResult = switch (tag) {
			case matched = AccessoryName.SETUP_NAME: "cap:" + matched;
			case _: "capMiss";
		};
		final dyn:Dynamic = tag;
		final dynResult = switch (dyn) {
			case AccessoryName.SETUP_NAME: "dynHit";
			case _: "dynMiss";
		};
		return [orResult, guardResult, objResult, arrResult, capResult, dynResult].join("|");
	}

	static function classifyCapture(s:String):String {
		final a = switch (s) {
			case mutLower: "capMut:" + mutLower;
		};
		final b = switch (s) {
			case captured: "cap:" + captured;
		};
		return a + "|" + b;
	}

	static function classifyEnum(c:Color):String {
		return switch (c) {
			case Red: "red";
			case Rgb(r): "rgb:" + r;
		};
	}

	static function classifyMode(m:Mode):Int {
		// Statement-position switch on `enum abstract Mode(String) from String` without `case _:`:
		// proves `TySwitchTyping.check` maps `Consts.MODE_A` / `Consts.MODE_B` through `constantMember`.
		var out = 0;
		switch (m) {
			case Consts.MODE_A:
				out = 1;
			case Consts.MODE_B:
				out = 2;
		}
		return out;
	}

	static function main():Void {
		final names = [
			"setup",
			"teardown",
			"setupLower",
			"lpub",
			"lpriv",
			"fpub",
			"fpriv",
			"imp1",
			"impAlias",
			"wa",
			"wb",
			"baseStr",
			"z"
		];
		Sys.println([for (n in names) classifyName(n)].join(","));
		Sys.println([classifyInt(42), classifyInt(-7), classifyInt(31), classifyInt(0)].join(","));
		Sys.println([
			classifyFloat(1.5),
			classifyFloat(-2.5),
			classifyFloat(42.0),
			classifyFloat(1.0),
			classifyFloat(9.0)
		].join(","));
		Sys.println([classifyBool(true), classifyBool(false)].join(","));
		Sys.println([classifyNullable(null), classifyNullable("setup"), classifyNullable("x")].join(","));
		Sys.println(classifyComplex("setup", 42, true));
		Sys.println(classifyComplex("setup", 42, false));
		Sys.println(classifyCapture("other"));
		Sys.println(classifyEnum(Red) + "," + classifyEnum(Rgb(5)) + "," + classifyMode(A) + "," + classifyMode(B));
		// Expression-position reads of class `static inline` constants remain ordinary field reads.
		final exprFloat:Float = Consts.HALF;
		final foldedFloat:Float = Consts.FOLDED_FLOAT;
		Sys.println((exprFloat == 1.5) + "," + (foldedFloat == 1.5));
		// Subclass private access, `@:allow` (class, field, package), and untyped `null` constant.
		Sys.println([
			SubConsts.classify("bpub"),
			SubConsts.classify("bpriv"),
			classifyAllowed("allowClass"),
			classifyAllowed("allowField"),
			PkgAllowCaller.classify("allowPkg"),
			classifyNullableInt(null),
			classifyNullableInt(42)
		].join(","));
	}
}

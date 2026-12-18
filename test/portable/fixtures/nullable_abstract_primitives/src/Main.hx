abstract AInt(Null<Int>) from Null<Int> to Null<Int> {}
abstract AIntOnlyFrom(Null<Int>) from Null<Int> {}
abstract AIntNested(AInt) from AInt to AInt {}
abstract AFloat(Null<Float>) from Null<Float> to Null<Float> {}
abstract ABool(Null<Bool>) from Null<Bool> to Null<Bool> {}
abstract ABoolOnlyFrom(Null<Bool>) from Null<Bool> {}

abstract CustomNullInt(Null<Int>) {
	inline function new(v:Null<Int>)
		this = v;

	@:from public static inline function fromInt(v:Int):CustomNullInt
		return new CustomNullInt(v + 100);

	@:from public static inline function fromNullInt(v:Null<Int>):CustomNullInt
		return new CustomNullInt(v);

	@:to public inline function toNullInt():Null<Int>
		return this;
}

abstract CustomNullBool(Null<Bool>) {
	function new(v:Null<Bool>)
		this = v;

	@:from public static function fromBool(v:Bool):CustomNullBool
		return new CustomNullBool(!v);

	@:from public static function fromNullBool(v:Null<Bool>):CustomNullBool
		return new CustomNullBool(v);

	@:to public function toNullBool():Null<Bool>
		return this;
}

class Holder {
	public var ai:AInt;
	public var af:AFloat;
	public var ab:ABool;

	public function new(ai:AInt, af:AFloat, ab:ABool) {
		this.ai = ai;
		this.af = af;
		this.ab = ab;
	}
}

class Main {
	static function fmtInt(v:AInt):String
		return Std.string(v) + "|" + (v == null) + "|" + (v != null) + "|" + (v == 0) + "|" + (v == 11);

	static function fmtFloat(v:AFloat):String
		return Std.string(v) + "|" + (v == null) + "|" + (v != null) + "|" + (v == 0.0) + "|" + (v == 3.0);

	static function fmtBool(v:ABool):String
		return Std.string(v) + "|" + (v == null) + "|" + (v != null) + "|" + (v == true) + "|" + (v == false);

	static function retInt(kind:Int):AInt
		return switch (kind) {
			case 0: 11;
			case 1: 0;
			default: null;
		};

	static function retFloat(kind:Int):AFloat
		return switch (kind) {
			case 0: 1.5;
			case 1: 0.0;
			case 2: 3;
			default: null;
		};

	static function retBool(kind:Int):ABool
		return switch (kind) {
			case 0: true;
			case 1: false;
			default: null;
		};

	static function dynInt(v:AInt):String {
		final d:Dynamic = v;
		final back:AInt = d;
		return Std.string(d) + "/" + Std.string(back) + "/" + (d == null) + "/" + (back == null) + "/" + (back == 0);
	}

	static function dynFloat(v:AFloat):String {
		final d:Dynamic = v;
		final back:AFloat = d;
		return Std.string(d) + "/" + Std.string(back) + "/" + (d == null) + "/" + (back == null) + "/" + (back == 0.0);
	}

	static function dynBool(v:ABool):String {
		final d:Dynamic = v;
		final back:ABool = d;
		return Std.string(d) + "/" + Std.string(back) + "/" + Std.isOfType(d, Bool) + "/" + (d == null) + "/" + (d == true) + "/" + (d == false) + "/"
			+ (back == null) + "/" + (back == false);
	}

	static function join(tag:String, parts:Array<String>):Void
		Sys.println(tag + "=" + parts.join(";"));

	static function main() {
		// 1. AInt: literals, Int, Null<Int>, reassign, call, return, Dynamic
		final iVal:Int = 5, iZero:Int = 0;
		final niVal:Null<Int> = 7, niZero:Null<Int> = 0, niNull:Null<Int> = null;
		var aiLit:AInt = 11, aiZero:AInt = 0, aiNull:AInt = null;
		final aiFromInt:AInt = iVal, aiFromZero:AInt = iZero;
		final aiFromNi:AInt = niVal, aiFromNiZero:AInt = niZero, aiFromNiNull:AInt = niNull;
		final aiOnly:AIntOnlyFrom = 11, aiOnlyZero:AIntOnlyFrom = 0, aiOnlyNull:AIntOnlyFrom = null;
		final aiNested:AIntNested = aiLit, aiCast:AInt = (11 : AInt);

		join("aint_init", [fmtInt(aiLit), fmtInt(aiZero), fmtInt(aiNull)]);
		join("aint_vars", [
			fmtInt(aiFromInt),
			fmtInt(aiFromZero),
			fmtInt(aiFromNi),
			fmtInt(aiFromNiZero),
			fmtInt(aiFromNiNull)
		]);
		Sys.println("aint_only=" + [
			Std.string(aiOnly),
			Std.string(aiOnlyZero),
			Std.string(aiOnlyNull),
			Std.string(aiNested),
			Std.string(aiCast)
		].join(","));
		aiNull = 0;
		aiZero = null;
		aiLit = 11;
		join("aint_assign", [fmtInt(aiLit), fmtInt(aiZero), fmtInt(aiNull)]);
		join("aint_call", [fmtInt(11), fmtInt(0), fmtInt(null)]);
		join("aint_ret", [fmtInt(retInt(0)), fmtInt(retInt(1)), fmtInt(retInt(2))]);
		join("aint_dyn", [dynInt(11), dynInt(0), dynInt(null)]);

		// 2. AFloat: float literals, Int promotion, Float, Null<Float>, reassign, call, return, Dynamic
		final fVal:Float = 2.5, fInt:Int = 4;
		final nfVal:Null<Float> = 4.5, nfZero:Null<Float> = 0.0, nfNull:Null<Float> = null;
		var afLit:AFloat = 1.5, afZero:AFloat = 0.0, afNull:AFloat = null;
		final afIntLit:AFloat = 3, afIntZero:AFloat = 0;
		final afFromInt:AFloat = fInt, afFromFloat:AFloat = fVal;
		final afFromNf:AFloat = nfVal, afFromNfZero:AFloat = nfZero, afFromNfNull:AFloat = nfNull;

		join("afloat_init", [
			fmtFloat(afLit),
			fmtFloat(afZero),
			fmtFloat(afNull),
			fmtFloat(afIntLit),
			fmtFloat(afIntZero)
		]);
		join("afloat_vars", [
			fmtFloat(afFromInt),
			fmtFloat(afFromFloat),
			fmtFloat(afFromNf),
			fmtFloat(afFromNfZero),
			fmtFloat(afFromNfNull)
		]);
		afNull = 3;
		afLit = 0.0;
		afZero = null;
		join("afloat_assign", [fmtFloat(afLit), fmtFloat(afZero), fmtFloat(afNull)]);
		join("afloat_call", [fmtFloat(1.5), fmtFloat(0.0), fmtFloat(3), fmtFloat(null)]);
		join("afloat_ret", [
			fmtFloat(retFloat(0)),
			fmtFloat(retFloat(1)),
			fmtFloat(retFloat(2)),
			fmtFloat(retFloat(3))
		]);
		join("afloat_dyn", [dynFloat(1.5), dynFloat(0.0), dynFloat(3), dynFloat(null)]);

		// 3. ABool: true/false/null, Bool, Null<Bool>, reassign, call, return, Dynamic
		final bt:Bool = true, bf:Bool = false;
		final nbt:Null<Bool> = true, nbf:Null<Bool> = false, nbn:Null<Bool> = null;
		var abTrue:ABool = true, abFalse:ABool = false, abNull:ABool = null;
		final abFromBt:ABool = bt, abFromBf:ABool = bf;
		final abFromNbt:ABool = nbt, abFromNbf:ABool = nbf, abFromNbn:ABool = nbn;
		final abOnlyFalse:ABoolOnlyFrom = false, abOnlyTrue:ABoolOnlyFrom = true, abOnlyNull:ABoolOnlyFrom = null;

		join("abool_init", [fmtBool(abTrue), fmtBool(abFalse), fmtBool(abNull)]);
		join("abool_vars", [
			fmtBool(abFromBt),
			fmtBool(abFromBf),
			fmtBool(abFromNbt),
			fmtBool(abFromNbf),
			fmtBool(abFromNbn)
		]);
		Sys.println("abool_only=" + [Std.string(abOnlyFalse), Std.string(abOnlyTrue), Std.string(abOnlyNull)].join(","));
		abNull = false;
		abFalse = null;
		abTrue = false;
		join("abool_assign", [fmtBool(abTrue), fmtBool(abFalse), fmtBool(abNull)]);
		join("abool_call", [fmtBool(true), fmtBool(false), fmtBool(null)]);
		join("abool_ret", [fmtBool(retBool(0)), fmtBool(retBool(1)), fmtBool(retBool(2))]);
		join("abool_dyn", [dynBool(true), dynBool(false), dynBool(null)]);

		// 4. Fields, arrays (literals + push + readback), and ternary joins
		final holder = new Holder(0, 3, false);
		join("holder", [fmtInt(holder.ai), fmtFloat(holder.af), fmtBool(holder.ab)]);
		holder.ai = 11;
		holder.af = 0.0;
		holder.ab = true;
		join("holder2", [fmtInt(holder.ai), fmtFloat(holder.af), fmtBool(holder.ab)]);

		final arrI:Array<AInt> = [11, 0, null];
		final arrF:Array<AFloat> = [1.5, 0.0, 3, null];
		final arrB:Array<ABool> = [true, false, null];
		arrI.push(0);
		arrF.push(3);
		arrB.push(false);
		Sys.println("arrays=" + [Std.string(arrI), Std.string(arrF), Std.string(arrB)].join("|"));
		Sys.println("arrays_get="
			+ [fmtInt(arrI[0]), fmtInt(arrI[1]), fmtInt(arrI[2]), fmtInt(arrI[3])].join(";") + "|" +
				[fmtFloat(arrF[0]), fmtFloat(arrF[2]), fmtFloat(arrF[3]), fmtFloat(arrF[4])].join(";") + "|" +
				[fmtBool(arrB[0]), fmtBool(arrB[1]), fmtBool(arrB[2]), fmtBool(arrB[3])].join(";"));

		final flagT = true, flagF = false;
		final tInt:AInt = flagT ? 0 : null, tIntN:AInt = flagF ? 11 : null;
		final tFloat:AFloat = flagT ? 3 : null, tFloatN:AFloat = flagF ? 1.5 : null;
		final tBool:ABool = flagT ? false : null, tBoolN:ABool = flagF ? true : null;
		Sys.println("ternary="
			+ [fmtInt(tInt), fmtInt(tIntN)].join(";") + "|" + [fmtFloat(tFloat), fmtFloat(tFloatN)].join(";") + "|" +
				[fmtBool(tBool), fmtBool(tBoolN)].join(";"));

		// 5. Direct Null<Int|Float|Bool> sanity (no double boxing)
		final dni:Null<Int> = 11, dni0:Null<Int> = 0, dnin:Null<Int> = null;
		final dnf:Null<Float> = 0.0, dnfi:Null<Float> = 3, dnfn:Null<Float> = null;
		final dnbt:Null<Bool> = true, dnbf:Null<Bool> = false, dnbn:Null<Bool> = null;
		Sys.println("direct_null="
			+ [Std.string(dni), Std.string(dni0), Std.string(dnin), Std.string(dni0 == null)].join(",") + "|" +
				[Std.string(dnf), Std.string(dnfi), Std.string(dnfn), Std.string(dnf == null)].join(",") + "|" +
				[Std.string(dnbt), Std.string(dnbf), Std.string(dnbn), Std.string(dnbf == null)].join(","));

		// 6. @:from / @:to abstracts over Null<Int> and Null<Bool>
		final ciLit:CustomNullInt = 11, ciNi:CustomNullInt = niVal, ciNull:CustomNullInt = null;
		final ciBack:Null<Int> = ciLit, ciNullBack:Null<Int> = ciNull;
		final cbFalse:CustomNullBool = false, cbNbf:CustomNullBool = nbf, cbNull:CustomNullBool = null;
		final cbBack:Null<Bool> = cbFalse, cbNullBack:Null<Bool> = cbNull;
		Sys.println("custom_from_to=" + [
			Std.string(ciBack),
			Std.string((ciNi : Null<Int>)),
			Std.string(ciNullBack),
			Std.string(ciNullBack == null)
		].join(",") + "|" + [
			Std.string(cbBack),
			Std.string((cbNbf : Null<Bool>)),
			Std.string(cbNullBack),
			Std.string(cbNullBack == null)
			].join(","));
	}
}

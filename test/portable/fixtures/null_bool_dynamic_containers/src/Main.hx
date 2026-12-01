typedef MaybeBool = Null<Bool>;

/**
	Verifies `Null<Bool>` values crossing `coerceToObjCarrier` into `Array<Dynamic>`,
	`HxAnon` structures, and `Reflect.setField`, plus typed `Null<Bool>` reads and
	mutations on the same anonymous objects (haxe_ocaml-9cqxj.4).
**/
class Main {
	static function mkNullBool(v:Bool):Null<Bool>
		return v;

	static function mkNull():Null<Bool>
		return null;

	static function main() {
		final nbTrue:Null<Bool> = mkNullBool(true);
		final nbFalse:Null<Bool> = mkNullBool(false);
		final nbNull:Null<Bool> = mkNull();

		final a:Array<Dynamic> = [];
		a.push(nbTrue);
		a.push(nbFalse);
		a.push(nbNull);
		Sys.println("arr_push=" + Std.string(a[0]) + "," + Std.isOfType(a[0], Bool) + "," + Std.isOfType(a[0], Int) + "," + Std.string(a[1]) + ","
			+ Std.isOfType(a[1], Bool) + "," + Std.isOfType(a[1], Int) + "," + Std.string(a[2]));

		a[0] = nbFalse;
		a[1] = nbTrue;
		Sys.println("arr_set=" + Std.string(a[0]) + "," + Std.isOfType(a[0], Bool) + "," + Std.string(a[1]) + "," + Std.isOfType(a[1], Bool));

		final lit:Array<Dynamic> = [nbTrue, nbFalse, nbNull];
		Sys.println("arr_lit=" + Std.string(lit[0]) + "," + Std.isOfType(lit[0], Bool) + "," + Std.isOfType(lit[0], Int) + "," + Std.string(lit[1]) + ","
			+ Std.isOfType(lit[1], Bool) + "," + Std.string(lit[2]));

		final untypedObj = {v: nbTrue, f: nbFalse, n: nbNull};
		final d:Dynamic = untypedObj;
		Sys.println("anon_dyn=" + Std.string(d.v) + "," + Std.isOfType(d.v, Bool) + "," + Std.isOfType(d.v, Int) + "," + Std.string(d.f) + ","
			+ Std.isOfType(d.f, Bool) + "," + Std.isOfType(d.f, Int) + "," + Std.string(d.n) + "," + Std.isOfType(d.n, Bool));

		final r1:Null<Bool> = untypedObj.v;
		final r2:Null<Bool> = untypedObj.f;
		final r3:Null<Bool> = untypedObj.n;
		Sys.println("anon_typed=" + (r1 == nbTrue) + "," + (r1 == true) + "," + (r2 == nbFalse) + "," + (r2 == false) + "," + (r3 == null) + ","
			+ (untypedObj.v == nbTrue) + "," + (untypedObj.f == nbFalse));

		final assigned:Null<Bool> = (untypedObj.v = nbFalse);
		final readBack:Null<Bool> = untypedObj.v;
		Sys.println("anon_mut=" + Std.string(d.v) + "," + Std.isOfType(d.v, Bool) + "," + Std.isOfType(d.v, Int) + "," + (assigned == nbFalse) + ","
			+ (readBack == nbFalse) + "," + (readBack == false));

		final r:Dynamic = {};
		Reflect.setField(r, "t", nbTrue);
		Reflect.setField(r, "f", nbFalse);
		Reflect.setField(r, "n", nbNull);
		Sys.println("reflect=" + Std.string(Reflect.field(r, "t")) + "," + Std.isOfType(Reflect.field(r, "t"), Bool) + ","
			+ Std.isOfType(Reflect.field(r, "t"), Int) + "," + Std.string(Reflect.field(r, "f")) + "," + Std.isOfType(Reflect.field(r, "f"), Bool) + ","
			+ Std.string(Reflect.field(r, "n")));

		final m:MaybeBool = mkNullBool(true);
		final mo = {v: m};
		final md:Dynamic = mo;
		Sys.println("typedef_anon=" + Std.string(md.v) + "," + Std.isOfType(md.v, Bool) + "," + Std.isOfType(md.v, Int) + "," + (mo.v == m) + ","
			+ (mo.v == true));

		// Unary logical negation on Null<Bool> locals and anonymous-object fields (such as `!fn.args[1].opt`).
		final args:Array<{opt:Null<Bool>}> = [{opt: nbTrue}, {opt: nbFalse}, {opt: nbNull}];
		Sys.println("anon_not="
			+ (!nbTrue)
			+ ","
			+ (!nbFalse)
			+ ","
			+ (!nbNull)
			+ ","
			+ (!args[0].opt)
			+ ","
			+ (!args[1].opt)
			+ ","
			+ (!args[2].opt));
	}
}

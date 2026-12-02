/**
	Exercise guarded `PObject` patterns and general `PExtractor` patterns against
	upstream Haxe 4.3.7, native Stage3 OCaml, and JS-native output.
**/
typedef MetadataEntry = {
	name:String
}

typedef Expr = {
	expr:ExprDef
}

enum ExprDef {
	ECast(e:Expr, t:Null<String>);
	EReturn(?e:Expr);
	EMeta(s:MetadataEntry, e:Expr);
	EOther;
}

typedef Ref<T> = {
	function get():T;
}

typedef Meta = {
	function has(n:String):Bool;
}

typedef DefType = {
	name:String,
	target:MacroType
}

typedef AbstractType = {
	pack:Array<String>,
	name:String,
	meta:Meta,
	target:MacroType
}

enum ClassKind {
	KExpr(label:String);
	KNormal;
}

typedef ClassInfo = {
	kind:ClassKind
}

enum MacroType {
	TMono(t:Ref<Null<MacroType>>);
	TAbstract(t:Ref<AbstractType>, params:Array<MacroType>);
	TType(t:Ref<DefType>, params:Array<MacroType>);
	TInst(t:Ref<ClassInfo>, params:Array<MacroType>);
	TFun(args:Array<Int>, ret:MacroType);
	TOther;
}

enum Choice {
	Some(v:String);
	None;
}

enum PairEnum {
	A(x:Int);
	B(x:Int, y:Int);
}

class Main {
	/**
		Effects are cleared in place rather than reassigned: native Stage3 still
		drops static-variable writes (haxe_ocaml-nq65n).
	**/
	static final log:Array<String> = [];

	static function mkMeta(tags:Array<String>):Meta {
		return {has: (n:String) -> tags.indexOf(n) >= 0};
	}

	static function mkAbsRef(label:String, pack:Array<String>, name:String, tags:Array<String>, target:MacroType):Ref<AbstractType> {
		final obj:AbstractType = {
			pack: pack,
			name: name,
			meta: mkMeta(tags),
			target: target
		};
		return {
			get: () -> {
				log.push("get:" + label);
				return obj;
			}
		};
	}

	/** Exact `haxe.macro.Printer.printExpr` shape: guarded enum switch with nested `PObject`. */
	static function printExpr(e:Expr):String {
		return switch (e.expr) {
			case ECast(e1, cto) if (cto != null): "cast_t:" + cto;
			case ECast(e1, _): "cast:" + printExpr(e1);
			case EMeta({name: ":implicitReturn"}, {expr: EReturn(e1)}): "implicit:" + (e1 == null ? "void" : printExpr(e1));
			case EMeta(meta, e1): "meta:" + meta.name + ":" + printExpr(e1);
			case EReturn(e1): "ret";
			case EOther: "other";
		};
	}

	/** Exact `unit.HelperMacros.isNullable` shape: extractors, `PObject` inside extractor, and guarded extractor. */
	static function isNullable(t:MacroType):Bool {
		return switch (t) {
			case TMono(null): false;
			case TMono(t): t.get() == null ? false : isNullable(t.get());
			case TAbstract(_.get() => {pack: [], name: "Null"}, _): true;
			case TType(_.get() => td, tl): isNullable(td.target);
			case TFun(_): false;
			case TAbstract(_.get() => a, _) if (a.meta.has(":coreType")): !a.meta.has(":notNull");
			case TAbstract(_.get() => a, tl): !a.meta.has(":notNull") && isNullable(a.target);
			case _: true;
		};
	}

	/** Exact `haxe.macro.TypeTools` shape: enum constructor nested inside `PObject` inside `PExtractor`. */
	static function instExprLabel(t:MacroType):String {
		return switch (t) {
			case TInst(_.get() => {kind: KExpr(label)}, _): "expr:" + label;
			case TInst(_, _): "inst";
			case _: "other";
		};
	}

	static function f(x:Int):Int {
		log.push("f(" + x + ")");
		return x + 1;
	}

	static function g(x:Int):Int {
		log.push("g(" + x + ")");
		return x + 10;
	}

	static function pick(x:Int):Choice {
		log.push("pick(" + x + ")");
		return x > 0 ? Some("v:" + x) : None;
	}

	static function pickAlt(x:Int):Choice {
		log.push("pickAlt(" + x + ")");
		return Some("alt:" + x);
	}

	static function check(label:String, result:Bool):Bool {
		log.push("guard:" + label);
		return result;
	}

	static function show(label:String, value:String):Void {
		Sys.println(label + "=" + value + "|log=" + log.join(","));
		while (log.length > 0)
			log.pop();
	}

	static function main():Void {
		// 1. Printer.printExpr guarded switch with nested PObject
		Sys.println(printExpr({expr: ECast({expr: EOther}, "Int")}));
		Sys.println(printExpr({expr: ECast({expr: EOther}, null)}));
		Sys.println(printExpr({expr: EMeta({name: ":implicitReturn"}, {expr: EReturn({expr: EOther})})}));
		Sys.println(printExpr({expr: EMeta({name: ":implicitReturn"}, {expr: EReturn(null)})}));
		Sys.println(printExpr({expr: EMeta({name: ":implicitReturn"}, {expr: EOther})}));
		Sys.println(printExpr({expr: EMeta({name: ":other"}, {expr: EReturn({expr: EOther})})}));

		// 2. HelperMacros.isNullable: verify both return value and single `_.get()` call count
		show("mono-null", Std.string(isNullable(TMono(null))));
		show("null-abs", Std.string(isNullable(TAbstract(mkAbsRef("Null", [], "Null", [], TOther), []))));
		show("core-notnull", Std.string(isNullable(TAbstract(mkAbsRef("Int", [], "Int", [":coreType", ":notNull"], TOther), []))));
		show("core-nullable", Std.string(isNullable(TAbstract(mkAbsRef("Dyn", [], "Dyn", [":coreType"], TOther), []))));
		show("user-abs-nullable", Std.string(isNullable(TAbstract(mkAbsRef("MyA", ["p"], "MyA", [], TOther), []))));
		show("user-abs-notnull", Std.string(isNullable(TAbstract(mkAbsRef("MyB", ["p"], "MyB", [":notNull"], TOther), []))));
		show("user-abs-fun", Std.string(isNullable(TAbstract(mkAbsRef("MyC", ["p"], "MyC", [], TFun([], TOther)), []))));
		final tdRef:Ref<DefType> = {
			get: () -> {
				log.push("get:TD");
				return {name: "TD", target: TFun([], TOther)};
			}
		};
		show("type-alias", Std.string(isNullable(TType(tdRef, []))));
		show("fun", Std.string(isNullable(TFun([], TOther))));
		show("other", Std.string(isNullable(TOther)));

		// 3. TypeTools: enum constructor inside PObject inside PExtractor
		final kExprRef:Ref<ClassInfo> = {get: () -> {kind: KExpr("hello")}};
		final kNormRef:Ref<ClassInfo> = {get: () -> {kind: KNormal}};
		show("inst-expr", instExprLabel(TInst(kExprRef, [])));
		show("inst-norm", instExprLabel(TInst(kNormRef, [])));

		// 4. Shared extractor evaluation across guard fallthrough, intervening extractor, and literal
		show("shared-guard", switch (5) {
			case f(_) => 1: "one";
			case f(_) => 6 if (check("g1", false)): "six";
			case f(_) => x: "got:" + x;
		});
		show("shared-sep-ext", switch (5) {
			case f(_) => 1: "f1";
			case g(_) => 99: "g99";
			case f(_) => x: "fx:" + x;
		});
		show("shared-sep-lit", switch (5) {
			case f(_) => 1: "f1";
			case 5 if (check("lit5", false)): "lit5";
			case f(_) => x: "fx:" + x;
		});
		show("short-circuit", switch (0) {
			case f(_) => 1: "f1";
			case g(_) => 2: "g2";
			case _: "other";
		});

		// 5. Nested extractors, multi-`_`, and outer PCapture
		show("nested-ext", switch (3) {
			case f(_) => g(_) => x if (x > 100): "big";
			case f(_) => g(_) => x: "nested:" + x;
		});
		show("multi-underscore", switch (4) {
			case(_ + _) => 8: "eight";
			case _: "no";
		});
		show("outer-capture", switch (5) {
			case orig = (f(_) => ext) if (orig == 5 && ext == 6): orig + ":" + ext;
			case _: "no";
		});

		// 6. POr containing extractors (with and without bindings)
		show("or-plain", switch (2) {
			case(f(_) => 99) | (g(_) => 12): "or-hit";
			case _: "no";
		});
		show("or-bind-first", switch (2) {
			case(f(_) => x) | (g(_) => x): "or-bind:" + x;
		});
		show("or-bind-second", switch (-3) {
			case(pick(_) => Some(s)) | (pickAlt(_) => Some(s)): "or-some:" + s;
			case _: "none";
		});

		// 7. PObject alphabetical field order with extractors, and mixed PObject + PExtractor
		show("obj-field-order", switch ({
			b:1, a:2
		}) {
			case {b: f(_) => 99, a: g(_) => 12}: "matched";
			case _: "no";
		});
		show("obj-mixed-ext", switch ({
			name:"b", n:2
		}) {
			case {name: "a"}: "is-a";
			case(_.n + 1) => 3: "ext-3";
			case {name: n}: "obj:" + n;
		});

		// 8. Block extractor capturing outer local
		var offset = 100;
		show("block-ext", switch (5) {
			case({
				var t = _ + offset;
				log.push("blk:" + t);
				t;
			}) => 105: "blk-hit";
			case _: "blk-miss";
		});

		// 9. Statement switch with extractors + break/continue in loop
		var total = 0;
		for (i in 0...5) {
			switch (i) {
				case f(_) => 2:
					continue;
				case f(_) => 4:
					break;
				case f(_) => v:
					total += v;
			}
		}
		show("stmt-loop", Std.string(total));

		// 10. Exhaustive value switch with irrefutable extractor (no wildcard arm)
		show("exhaustive-ext", switch (A(9)) {
			case A(f(_) => v): "A:" + v;
			case B(x, y): "B:" + x + ":" + y;
		});
	}
}

import haxe.macro.Expr;

/** Observe the original quoted syntax through real public enum constructors and payloads. */
class QuotationCases {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function isInt(value:Expr, expected:String):Bool
		return switch value.expr {
			case EConst(CInt(text, _)): text == expected;
			case _: false;
		};

	/** A quotation in a static initializer is lowered like one in a function body. */
	static final initialized = macro 1 + 2;

	public static function run():Void {
		switch initialized.expr {
			case EBinop(OpAdd, left, right):
				require(isInt(left, "1") && isInt(right, "2"), "static initializer operands");
			case _:
				throw "static initializer quotation";
		}
		final string = macro "bar";
		switch string.expr {
			case EConst(CString("bar", _)):
			case _:
				throw "string quotation";
		}
		final field = macro null.foo;
		switch field.expr {
			case EField({expr: EConst(CIdent("null"))}, "foo", _):
			case _:
				throw "field quotation";
		}
		final binary = macro 1
		in 0;
		switch binary.expr {
			case EBinop(OpIn, left, right):
				require(isInt(left, "1") && isInt(right, "0"), "in operands");
			case _:
				throw "in quotation";
		}
		final name = "selected";
		final splice = macro deq(0, $i{name}(0));
		switch splice.expr {
			case ECall({expr: EConst(CIdent("deq"))}, [left, {expr: ECall({expr: EConst(CIdent("selected"))}, [right])}]):
				require(isInt(left, "0") && isInt(right, "0"), "splice arguments");
			case _:
				throw "identifier splice";
		}
		final absent = macro if (1) 2;
		switch absent.expr {
			case EIf(condition, yes, no):
				require(isInt(condition, "1") && isInt(yes, "2") && no == null, "missing else");
			case _:
				throw "if quotation";
		}
		final present = macro if (1) 2 else 3;
		switch present.expr {
			case EIf(condition, yes, no):
				require(isInt(condition, "1") && isInt(yes, "2") && no != null && isInt(no, "3"), "present else");
			case _:
				throw "if else quotation";
		}
		final type = macro :X->Y;
		switch type {
			case TFunction([TPath({name: "X"})], TPath({name: "Y"})):
			case _:
				throw "function type quotation";
		}
		final constructed = TOptional(TNamed("a", macro :Int));
		switch constructed {
			case TOptional(TNamed("a", TPath({name: "Int"}))):
			case _:
				throw "nested enum construction";
		}
		// `$v{}` needs the macro context upstream (`Context.makeExpr`); the native
		// project-macro-reification fixture covers it.
		splices();
		positions();
		forms();
		classQuotations();
		QuotationShadowCases.run();
	}

	/** Expression, block, array, field, and type-path splices. */
	static function splices():Void {
		final one = macro 1;
		final items = [macro 2, macro 3];
		final field = "size";
		final path:TypePath = {pack: ["p"], name: "T", params: []};
		switch (macro $one + $e{one}).expr {
			case EBinop(OpAdd, left, right):
				require(isInt(left, "1") && isInt(right, "1"), "expression splice operands");
			case _:
				throw "expression splice";
		}
		switch (macro $b{items}).expr {
			case EBlock([a, b]):
				require(isInt(a, "2") && isInt(b, "3"), "block splice entries");
			case _:
				throw "block splice";
		}
		switch (macro f($a{items})).expr {
			case ECall(_, [a, b]):
				require(isInt(a, "2") && isInt(b, "3"), "sole argument splice");
			case _:
				throw "argument splice";
		}
		switch (macro f(0, $a{items})).expr {
			case ECall(_, [zero, {expr: EArrayDecl([a, b])}]):
				require(isInt(zero, "0") && isInt(a, "2") && isInt(b, "3"), "mixed argument splice");
			case _:
				throw "mixed argument splice";
		}
		switch (macro [$a{items}]).expr {
			case EArrayDecl([a, b]):
				require(isInt(a, "2") && isInt(b, "3"), "array literal splice");
			case _:
				throw "array literal splice";
		}
		switch (macro {$a{items};}).expr {
			case EBlock([a, b]):
				require(isInt(a, "2") && isInt(b, "3"), "block entry splice");
			case _:
				throw "block entry splice";
		}
		switch (macro box.$field).expr {
			case EField({expr: EConst(CIdent("box"))}, "size", _):
			case _:
				throw "field splice";
		}
		switch (macro new $path(1)).expr {
			case ENew({pack: ["p"], name: "T"}, [a]):
				require(isInt(a, "1"), "constructor splice argument");
			case _:
				throw "type path splice";
		}
		switch (macro new $path<Int>(1)).expr {
			case ENew({pack: ["p"], name: "T", params: [TPType(TPath({name: "Int"}))]}, [a]):
				require(isInt(a, "1"), "constructor splice type argument");
			case _:
				throw "type path splice with type argument";
		}
		final parts = ["pack", "Mod", "member"];
		switch (macro $p{parts}).expr {
			case EField({expr: EField({expr: EConst(CIdent("pack"))}, "Mod", _)}, "member", _):
			case _:
				throw "path splice chain";
		}
		switch (macro $p{["solo"]}(1)).expr {
			case ECall({expr: EConst(CIdent("solo"))}, [arg]):
				require(isInt(arg, "1"), "single path splice call argument");
			case _:
				throw "single path splice call";
		}
	}

	/** Every node carries a position in this file; `@:pos(p)` replaces the positions it covers. */
	static function positions():Void {
		final quoted = macro 1 + 2;
		final at:{file:String, min:Int, max:Int} = cast quoted.pos;
		require(StringTools.endsWith(at.file, "QuotationCases.hx") && at.min >= 0 && at.max >= at.min, "quote position");
		final elsewhere:Position = cast {file: "elsewhere.hx", min: 5, max: 9};
		final moved = macro @:pos(elsewhere) f(1);
		final movedAt:{file:String, min:Int, max:Int} = cast moved.pos;
		require(movedAt.file == "elsewhere.hx" && movedAt.min == 5 && movedAt.max == 9, "replaced position");
		switch moved.expr {
			case ECall(callee, [argument]):
				final calleeAt:{file:String, min:Int, max:Int} = cast callee.pos;
				final argumentAt:{file:String, min:Int, max:Int} = cast argument.pos;
				require(calleeAt.file == "elsewhere.hx" && argumentAt.file == "elsewhere.hx", "replaced inner positions");
			case _:
				throw "positioned call";
		}
	}

	/** Blocks, declarations, loops, functions, literals, and wrappers keep their public form. */
	static function forms():Void {
		switch (macro {var x = 1; x + 1;}).expr {
			case EBlock([
				{expr: EVars([{name: "x", expr: {expr: EConst(CInt("1", _))}}])},
				{expr: EBinop(OpAdd, _, _)}
			]):
			case _:
				throw "block form";
		}
		switch (macro function(a:Int, ?b:String):Int return a).expr {
			case EFunction(FAnonymous,
				{args: [{name: "a", type: TPath({name: "Int"})}, {name: "b", opt: true}], ret: TPath({name: "Int"}), expr: {expr: EReturn(_)}}):
			case _:
				throw "function form";
		}
		switch (macro while (true)
			step()).expr {
			case EWhile({expr: EConst(CIdent("true"))}, {expr: ECall(_, [])}, true):
			case _:
				throw "while form";
		}
		switch (macro for (i in 0...3) i).expr {
			case EFor({expr: EBinop(OpIn, {expr: EConst(CIdent("i"))}, {expr: EBinop(OpInterval, _, _)})}, {expr: EConst(CIdent("i"))}):
			case _:
				throw "for form";
		}
		switch (macro try risky() catch (e:String) 0).expr {
			case ETry({expr: ECall(_, [])}, [{name: "e", type: TPath({name: "String"})}]):
			case _:
				throw "try form";
		}
		switch (macro throw "x").expr {
			case EThrow({expr: EConst(CString("x", _))}):
			case _:
				throw "throw form";
		}
		switch (macro {a: 1}).expr {
			case EObjectDecl([{field: "a", expr: {expr: EConst(CInt("1", _))}}]):
			case _:
				throw "object form";
		}
		switch (macro c ? 1 : 2).expr {
			case ETernary({expr: EConst(CIdent("c"))}, _, _):
			case _:
				throw "ternary form";
		}
		switch (macro untyped x).expr {
			case EUntyped({expr: EConst(CIdent("x"))}):
			case _:
				throw "untyped form";
		}
		switch (macro(x : Int)).expr {
			case EParenthesis({expr: ECheckType(_, TPath({name: "Int"}))}):
			case _:
				throw "check type form";
		}
		switch (macro a[0]).expr {
			case EArray({expr: EConst(CIdent("a"))}, {expr: EConst(CInt("0", _))}):
			case _:
				throw "array access form";
		}
		switch (macro a += 1).expr {
			case EBinop(OpAssignOp(OpAdd), _, _):
			case _:
				throw "compound assignment form";
		}
		switch (macro - x).expr {
			case EUnop(OpNeg, false, {expr: EConst(CIdent("x"))}):
			case _:
				throw "unary form";
		}
		switch (macro new p.Foo<Int>(1)).expr {
			case ENew({pack: ["p"], name: "Foo", params: [TPType(TPath({name: "Int"}))]}, [_]):
			case _:
				throw "constructor form";
		}
		switch (macro :{a:Int, ?b:String}) {
			case TAnonymous([
				{name: "a", kind: FVar(TPath({name: "Int"}), null)},
				{name: "b", meta: [{name: ":optional"}]}
			]):
			case _:
				throw "anonymous type form";
		}
		switch (macro [for (x in xs) if (x > 0) x * 2]).expr {
			case EArrayDecl([
				{
					expr: EFor({expr: EBinop(OpIn, {expr: EConst(CIdent("x"))}, {expr: EConst(CIdent("xs"))})},
						{expr: EIf({expr: EBinop(OpGt, _, _)}, {expr: EBinop(OpMult, _, _)}, null)})
				}
			]):
			case _:
				throw "guarded comprehension form";
		}
		switch (macro [while (c) next()]).expr {
			case EArrayDecl([
				{expr: EWhile({expr: EConst(CIdent("c"))}, {expr: ECall({expr: EConst(CIdent("next"))}, [])}, true)}
			]):
			case _:
				throw "while comprehension form";
		}
		switch (macro switch (x) {
				case _.length => 0: 1;
				default: 2;
			}).expr {
			case ESwitch({expr: EParenthesis({expr: EConst(CIdent("x"))})}, [
				{
					values: [
						{
							expr: EBinop(OpArrow, {expr: EField({expr: EConst(CIdent("_"))}, "length", _)}, {expr: EConst(CInt("0", _))})
						}
					],
					guard: null,
					expr: {expr: EBlock([{expr: EConst(CInt("1", _))}])}
				}
			], {expr: EBlock([{expr: EConst(CInt("2", _))}])}):
			case _:
				throw "switch extractor form";
			}
		final fnExpr = macro helper;
		switch (macro switch (x) {
				case $e{fnExpr}(_) => 0: 1;
				case $fnExpr(_) => 2: 3;
			}).expr {
			case ESwitch(_, [
				{
					values: [
						{
							expr: EBinop(OpArrow, {expr: ECall({expr: EConst(CIdent("helper"))}, [{expr: EConst(CIdent("_"))}])}, {expr: EConst(CInt("0", _))})
						}
					]
				},
				{
					values: [
						{
							expr: EBinop(OpArrow, {expr: ECall({expr: EConst(CIdent("helper"))}, [{expr: EConst(CIdent("_"))}])}, {expr: EConst(CInt("2", _))})
						}
					]
				}
			], null):
			case _:
				throw "switch extractor splice form";
			}
	}

	/** `macro class` and `macro interface` produce real `TypeDefinition` values with fields, access, heritage, and splices. */
	static function classQuotations():Void {
		final td:TypeDefinition = macro class Generated<@:tag T:String = Int> extends pack.Base<Int> implements I1 implements pack.I2 {
			public static var count:Int = 1;

			final tag:String;
			private var secret:Bool = false;

			public var prop(get, never):Int = 7;

			@:keep public override inline function compute<U>(a:Int, ?b:String = "ok"):Int
				return a;

			function empty() {}

			function declOnly():Void;
		};
		require(td.name == "Generated", "class quote name");
		require(td.pack.length == 0, "class quote pack");
		require(td.isExtern == false, "class quote isExtern");
		require(td.params != null && td.params.length == 1 && td.params[0].name == "T", "class quote type param name");
		require(td.params[0].meta != null && td.params[0].meta.length == 1 && td.params[0].meta[0].name == ":tag", "class quote type param meta");
		switch td.params[0].defaultType {
			case TPath({name: "Int"}):
			case _:
				throw "class quote type param defaultType";
		}
		switch td.kind {
			case TDClass(superClass, interfaces, isInterface, isFinal, isAbstract):
				require(superClass != null && superClass.pack.length == 1 && superClass.pack[0] == "pack" && superClass.name == "Base",
					"class quote superclass");
				require(interfaces != null && interfaces.length == 2 && interfaces[0].name == "I1" && interfaces[1].name == "I2", "class quote interfaces");
				require(!isInterface && !isFinal && !isAbstract, "class quote TDClass flags");
			case _:
				throw "class quote kind";
		}
		require(td.fields.length == 7, "class quote field count");
		// 0: public static var count:Int = 1;
		final f0 = td.fields[0];
		require(f0.name == "count" && f0.access != null && f0.access.length == 2 && f0.access[0] == APublic && f0.access[1] == AStatic,
			"class quote f0 access");
		switch f0.kind {
			case FVar(TPath({name: "Int"}), init):
				require(init != null && isInt(init, "1"), "class quote f0 init");
			case _:
				throw "class quote f0 kind";
		}
		// 1: final tag:String; (must not invent APrivate)
		final f1 = td.fields[1];
		require(f1.name == "tag" && f1.access != null && f1.access.length == 1 && f1.access[0] == AFinal, "class quote f1 access");
		switch f1.kind {
			case FVar(TPath({name: "String"}), null):
			case _:
				throw "class quote f1 kind";
		}
		// 2: private var secret:Bool = false;
		final f2 = td.fields[2];
		require(f2.name == "secret" && f2.access != null && f2.access.length == 1 && f2.access[0] == APrivate, "class quote f2 access");
		// 3: public var prop(get, never):Int = 7;
		final f3 = td.fields[3];
		require(f3.name == "prop" && f3.access != null && f3.access.length == 1 && f3.access[0] == APublic, "class quote f3 access");
		switch f3.kind {
			case FProp("get", "never", TPath({name: "Int"}), init):
				require(init != null && isInt(init, "7"), "class quote f3 init");
			case _:
				throw "class quote f3 kind";
		}
		// 4: @:keep public override inline function compute<U>(a:Int, ?b:String = "ok"):Int return a;
		final f4 = td.fields[4];
		require(f4.name == "compute", "class quote f4 name");
		require(f4.meta != null && f4.meta.length == 1 && f4.meta[0].name == ":keep", "class quote f4 meta");
		require(f4.access != null && f4.access.length == 3 && f4.access[0] == APublic && f4.access[1] == AOverride && f4.access[2] == AInline,
			"class quote f4 access");
		switch f4.kind {
			case FFun(fn):
				require(fn.args.length == 2 && fn.args[0].name == "a" && !fn.args[0].opt && fn.args[1].name == "b" && fn.args[1].opt, "class quote f4 args");
				require(fn.params != null && fn.params.length == 1 && fn.params[0].name == "U", "class quote f4 params");
				switch fn.expr.expr {
					case EReturn({expr: EConst(CIdent("a"))}):
					case _:
						throw "class quote f4 unbraced body";
				}
			case _:
				throw "class quote f4 kind";
		}
		// 5: function empty() {}
		final f5 = td.fields[5];
		require(f5.name == "empty" && (f5.access == null || f5.access.length == 0), "class quote f5 access");
		switch f5.kind {
			case FFun({expr: {expr: EBlock([])}}):
			case _:
				throw "class quote f5 empty block body";
		}
		// 6: function declOnly():Void;
		final f6 = td.fields[6];
		require(f6.name == "declOnly" && (f6.access == null || f6.access.length == 0), "class quote f6 access");
		switch f6.kind {
			case FFun({expr: null, ret: TPath({name: "Void"})}):
			case _:
				throw "class quote f6 bodyless method";
		}

		// Anonymous class and interface heritage.
		final anon:TypeDefinition = macro class {
			var plain:Int;
		};
		require(anon.name == "" && anon.fields.length == 1 && anon.fields[0].name == "plain", "anonymous class quote");
		require(anon.fields[0].access == null || anon.fields[0].access.length == 0, "anonymous class quote omitted visibility");

		final iface:TypeDefinition = macro interface Proto
		extends BaseI
		extends ExtraI
		{
			function ping():Void;
		};
		require(iface.name == "Proto" && iface.fields.length == 1, "interface quote");
		switch iface.kind {
			case TDClass(superClass, interfaces, true, false, false):
				require(superClass != null && superClass.name == "BaseI", "interface quote first extends");
				require(interfaces != null && interfaces.length == 1 && interfaces[0].name == "ExtraI", "interface quote extra extends");
			case _:
				throw "interface quote kind";
		}

		// Splices in class name, heritage, field names, types, and bodies.
		final clsName = "DynClass";
		final superPath:TypePath = {pack: ["p"], name: "Super", params: []};
		final ifacePath:TypePath = {pack: [], name: "Marker", params: []};
		final varName = "slot";
		final fnName = "computeSlot";
		final varType = macro :Int;
		final retType = macro :String;
		final initExpr = macro 9;
		final bodyExprs = [macro return "done"];
		final spliced:TypeDefinition = macro class $clsName extends $superPath implements $ifacePath {
			public var $varName:$varType = $initExpr;

			static function $fnName(v : $varType):$retType {
				$b{bodyExprs};
			}
		};
		require(spliced.name == "DynClass" && spliced.fields.length == 2, "spliced class quote");
		switch spliced.kind {
			case TDClass({pack: ["p"], name: "Super"}, [{name: "Marker"}], false, false, false):
			case _:
				throw "spliced class heritage";
		}
		require(spliced.fields[0].name == "slot" && spliced.fields[1].name == "computeSlot", "spliced class field names");
		switch spliced.fields[0].kind {
			case FVar(TPath({name: "Int"}), init):
				require(init != null && isInt(init, "9"), "spliced field init");
			case _:
				throw "spliced field kind";
		}

		// Parameterized type-path splices in heritage & field types, empty `default:` switch arm,
		// brace-terminated unbraced method, and non-slice-relative nested ComplexType positions.
		final genericSuper:TypePath = {
			pack: ["p"],
			name: "Box",
			params: [],
			sub: "Inner"
		};
		final genericIface:TypePath = {pack: [], name: "Tag", params: []};
		final advanced:TypeDefinition = macro class Advanced extends $genericSuper<Int> implements $genericIface<String> {
			public var slot:$genericSuper<String>;

			function checkDefault(x:Int) {
				switch (x) {
					case 1:
						2;
					default:
				}
			}

			function blockRet()
				return {
					var local:{value:Int} = null;
					(local : {value:Int});
				}

			var tail:Int = 4;
		};
		switch advanced.kind {
			case TDClass({
				pack: ["p"],
				name: "Box",
				sub: "Inner",
				params: [TPType(TPath({name: "Int"}))]
			},
				[{pack: [], name: "Tag", params: [TPType(TPath({name: "String"}))]}], false, false, false):
			case _:
				throw "parameterized type-path splice heritage";
		}
		switch advanced.fields[0].kind {
			case FVar(TPath({
				pack: ["p"],
				name: "Box",
				sub: "Inner",
				params: [TPType(TPath({name: "String"}))]
			}), null):
			case _:
				throw "parameterized type-path splice field type";
		}
		switch advanced.fields[1].kind {
			case FFun({expr: {expr: EBlock([{expr: ESwitch(_, [_], edef)}])}}):
				require(edef == null || edef.expr == null, "empty default switch arm in macro class");
			case _:
				throw "empty default switch arm kind";
		}
		final advancedAt:{file:String, min:Int, max:Int} = cast advanced.pos;
		switch advanced.fields[2].kind {
			case FFun({
				expr: {
					expr: EReturn({
						expr: EBlock([
							{expr: EVars([{type: TAnonymous([localField])}])},
							{expr: EParenthesis({expr: ECheckType(_, TAnonymous([checkField]))})}
						])
					})
				}
			}):
				final localFieldAt:{file:String, min:Int, max:Int} = cast localField.pos;
				final checkFieldAt:{file:String, min:Int, max:Int} = cast checkField.pos;
				require(localFieldAt.file == advancedAt.file && localFieldAt.min >= advancedAt.min,
					"local TAnonymous field position must not be slice-relative");
				require(checkFieldAt.file == advancedAt.file && checkFieldAt.min >= advancedAt.min,
					"checkType TAnonymous field position must not be slice-relative");
			case _:
				throw "brace-terminated unbraced method with nested anonymous types";
		}
		require(advanced.fields.length == 4 && advanced.fields[3].name == "tail", "field following brace-terminated unbraced method");
	}
}

/**
	Quotations whose surrounding scope declares the names `haxe`, `Std`, and `hxhxmacrohost`.

	Upstream builds the quoted tree inside the compiler, so a user local, parameter, or field with
	one of those names never changes what `macro ...` produces. The authored splice payloads still
	read the user's own bindings.
**/
class QuotationShadowCases {
	static var haxe = 7;
	static var Std = 8;
	static var hxhxmacrohost = 9;

	static function check(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function intText(value:Expr):String
		return switch value.expr {
			case EConst(CInt(text, _)): text;
			case _: "";
		};

	public static function run():Void {
		check(intText(fields()) == "1", "field shadow");
		check(intText(local()) == "1", "local haxe shadow");
		check(intText(parameters(1, 2, 3)) == "2", "parameter shadow");
		switch rootLocals().expr {
			case ECall({expr: EConst(CIdent("f"))}, [{expr: EConst(CIdent("haxe"))}, value, {pos: at}]):
				final facts:{file:String, min:Int, max:Int} = cast at;
				check(intText(value) == "3" && facts.file.length > 0, "shadowed root splice");
			case _:
				throw "shadowed root splice";
		}
		ordinary();
	}

	/** Ordinary code that declares a root name keeps reading its own binding. */
	static function ordinary():Void {
		final haxe = {ds: {Expr: 3}};
		final hxhxmacrohost = {MacroReificationValues: 4};
		check(haxe.ds.Expr + hxhxmacrohost.MacroReificationValues == 7, "ordinary locals named like roots");
	}

	static function fields():Expr {
		check(haxe + Std + hxhxmacrohost == 24, "shadowing fields");
		return macro 1;
	}

	static function local():Expr {
		var haxe = 42;
		check(haxe == 42, "shadowing local");
		return macro 1;
	}

	static function parameters(Std:Int, hxhxmacrohost:Int, haxe:Int):Expr {
		check(Std + hxhxmacrohost + haxe == 6, "shadowing parameters");
		return macro 2;
	}

	/** A payload named like a root still means the user's binding. */
	static function rootLocals():Expr {
		final haxe = "haxe";
		final Std = macro 3;
		final hxhxmacrohost = macro 4;
		return macro f($i{haxe}, $Std, $hxhxmacrohost);
	}
}

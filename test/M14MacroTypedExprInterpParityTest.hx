import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpOps.equal;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue;
import hxhxmacrointerp.MacroTypedExprInterp;
import hxhxmacrointerp.MacroInterpEnv;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpMemoryHost;
import hxhxmacrointerp.MacroInterpTypedExprCodec;
import hxhxmacrointerp.MacroInterpTypeCodec.tag;
import M14MacroTypedExprInterpObjectsTest as Tree;
import M14MacroTypedExprInterpBridgeTest.check;
import M14MacroTypedExprInterpBridgeTest.rejects;

/** Runtime checks use the same typed calls and catch filters on eval and Node.
	Expected values come from independent Haxe 4.3.7 eval probes. */
@:access(M14MacroTypedExprInterpObjectsTest)
@:access(M14MacroTypedExprInterpBridgeTest)
class M14MacroTypedExprInterpParityTest {
	static function caught(vm:MacroTypedExprInterp, env:MacroInterpEnv, call:TypedExpr, expected:MacroInterpValue, label:String) {
		final filter = switch expected {
			case VString(_): TInst(Tree.cls("String"), []);
			default: switch M14MacroTypedExprInterpBridgeTest.constructor(haxe.io.Error.OutsideBounds, []).expr {
					case TField(_, FEnum(owner, _)): TEnum(owner, []);
					default: throw "expected enum filter";
				}
		}
		final handler = {v: Tree.variable(99, filter), expr: Tree.local(99)};
		final guarded = Tree.node(TTry(Tree.block([call, Tree.str("no throw")]), [handler]));
		final actual = vm.eval(guarded, env);
		check(hxhxmacrointerp.MacroInterpOps.equal(actual, expected), label + " caught " + actual);
	}

	static function errors() {
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		function regex(pattern:String)
			return Tree.node(TNew(Tree.cls("EReg"), [], [Tree.str(pattern), Tree.str("")]));
		final r = Tree.local(1);
		env.bind(1, vm.eval(regex("(a)(b)?")));
		for (name in ["matched", "matchedLeft", "matchedRight", "matchedPos"])
			caught(vm, env, Tree.method(r, name, name == "matched" ? [Tree.num(0)] : []), VString("Invalid regex operation because no match was made"), name);
		vm.eval(Tree.method(r, "match", [Tree.str("a")]), env);
		for (i in [-1, 3])
			caught(vm, env, Tree.method(r, "matched", [Tree.num(i)]), VString("Invalid group"), "group " + i);
		check(vm.eval(Tree.method(r, "matched", [Tree.num(2)]), env).match(VNull), "optional capture");
		vm.eval(Tree.method(r, "match", [Tree.str("!")]), env);
		caught(vm, env, Tree.method(r, "matched", [Tree.num(0)]), VString("Invalid regex operation because no match was made"), "failed match");
		for (pattern in ["(", "[", "*", "[]", "[^]", "[[:alpha:]", "\\Q(\\E("])
			caught(vm, env, regex(pattern), VString("Invalid regular expression"), "malformed pattern");
		for (sample in [
			{pattern: "[](]", yes: "]", no: "a"},
			{pattern: "[^](]", yes: "a", no: "("},
			{pattern: "[[:alpha:](]+", yes: "Ab", no: "1"},
			{pattern: "^[[:alpha:]][[:digit:]][[:xdigit:]]$", yes: "G3f", no: "G3z"},
			{pattern: "[[:digit:](]+", yes: "3", no: "a"},
			{pattern: "^[[:space:]][[:punct:]][[:word:]]$", yes: "\t!_", no: "a!_"},
			{pattern: "\\Qa(b\\E", yes: "a(b", no: "ab"},
			{pattern: "\\Q[.($*\\E", yes: "[.($*", no: "ab"}
		]) {
			final re = regex(sample.pattern);
			for (input in [sample.yes, sample.no])
				check(vm.eval(Tree.method(re, "match", [Tree.str(input)])).equals(VBool(input == sample.yes)), "regex delimiters " + sample.pattern);
			check(vm.eval(Tree.builtin("Std", "string", [re])).equals(VString("~/" + sample.pattern + "/")), "regex source " + sample.pattern);
		}
		final flags = Tree.node(TNew(Tree.cls("EReg"), [], [Tree.str("a/b"), Tree.str("gi")]));
		check(vm.eval(Tree.builtin("Std", "string", [flags])).match(VString("~/a/b/gi")), "regex options");
		caught(vm, env, Tree.node(TNew(Tree.cls("EReg"), [], [Tree.str("x"), Tree.str("z")])), VString("Unsupported regexp option 'z'"), "bad regex flag");
		final escape = Tree.builtin("EReg", "escape", [Tree.str("a+b./-[]^|{}()$\\?*")]);
		check(vm.eval(escape).match(VString("a\\+b\\./-\\[\\]\\^|{}()\\$\\\\\\?\\*")), "eval escape set");
		for (pattern in ["^\\w+$", "^(a|ab)+c$"]) {
			final input = pattern == "^\\w+$" ? "é" : "ababc";
			final result = vm.eval(Tree.method(regex(pattern), "match", [Tree.str(input)]));
			check(result.equals(VBool(new EReg(pattern, "").match(input))), "host regex and backtracking " + pattern);
		}
	}

	static function bytes() {
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		final b = Tree.local(1);
		function hex(s:String)
			return Tree.builtin("haxe.io.Bytes", "ofHex", [Tree.str(s)]);
		env.bind(1, vm.eval(hex("610062")));
		function method(name:String, args:Array<Int>)
			return Tree.method(b, name, args.map(Tree.num));
		// Eval also accepts surrogate and out-of-range encodings. The portable
		// whole-buffer contract requires Unicode scalar values on both hosts.
		for (s in [
			"ff",
			"80",
			"c080",
			"c1bf",
			"c2",
			"c27f",
			"e08080",
			"e18020",
			"e280",
			"eda080",
			"edbfbf",
			"f0808080",
			"f09080",
			"f1908020",
			"f4908080",
			"f5808080",
			"61ff62"
		]) {
			final input = hex(s);
			for (call in [Tree.method(input, "toString", []), Tree.builtin("Std", "string", [input])])
				caught(vm, env, call, VString("Invalid string"), "invalid UTF-8 " + s);
			check(vm.eval(Tree.method(input, "getString", [Tree.num(0), Tree.num(s.length >> 1)])).match(VString(_)), "lenient slice " + s);
		}
		check(vm.eval(Tree.method(hex("61ff0062"), "getString", [Tree.num(0), Tree.num(4)])).match(VString("a\ufffd\x00b")),
			"lenient slice replacement and embedded zero");
		final valid = hex("007fc280dfbfe0a080ed9fbfee8080efbfbff0908080f48fbfbf");
		for (call in [Tree.method(valid, "toString", []), Tree.builtin("Std", "string", [valid])])
			check(vm.eval(call).match(VString("\x00\x7f\u0080\u07ff\u0800\ud7ff\ue000\uffff\u{10000}\u{10ffff}")), "valid UTF-8 boundaries");
		caught(vm, env, hex("a"), VString("Not a hex string (odd number of digits)"), "odd hex");
		caught(vm, env, hex("xyz"), VString("Not a hex string (odd number of digits)"), "invalid hex");
		check(vm.eval(Tree.method(hex("zz"), "toHex", [])).match(VString("33")), "eval even-length non-hex pair");
		final bounds = tag(haxe.io.Error.OutsideBounds, []);
		for (i in [-1, 5]) {
			check(vm.eval(method("get", [i]), env).match(VNull), "out of range read");
			check(vm.eval(method("set", [i, 1]), env).match(VNull), "out of range write");
			for (name in ["sub", "getString"]) {
				caught(vm, env, method(name, [i, 1]), bounds, name);
				caught(vm, env, method(name, [0, -1]), bounds, name + " negative length");
			}
			for (a in [[i, 0], [0, i]])
				caught(vm, env, Tree.method(b, "blit", [Tree.num(a[0]), b, Tree.num(a[1]), Tree.num(1)]), bounds, "blit");
		}
		for (call in [method("toString", []), method("getString", [0, 3])]) {
			check(vm.eval(call, env).match(VString("a\x00b")), "embedded zero");
			check(vm.eval(Tree.get(call, "length"), env).match(VInt(3)), "zero does not end text");
		}
		env.bind(2, vm.eval(hex("ffc3a900f09f9a80ff")));
		check(vm.eval(Tree.method(Tree.local(2), "getString", [Tree.num(1), Tree.num(7)]), env).match(VString("é\x00🚀")), "UTF-8 byte slice");
		for (call in [method("getInt32", [0]), method("setInt32", [0, 1]), method("fill", [2, 2, 1])])
			caught(vm, env, call, bounds, "byte range");
		final data = Tree.local(3);
		env.bind(3, vm.eval(Tree.builtin("haxe.io.Bytes", "alloc", [Tree.num(6)])));
		vm.eval(Tree.method(data, "fill", [Tree.num(0), Tree.num(6), Tree.num(0xaa)]), env);
		vm.eval(Tree.method(data, "setInt32", [Tree.num(1), Tree.num(0x81020304)]), env);
		check(vm.eval(Tree.method(data, "toHex", []), env).match(VString("aa04030281aa")), "little endian bytes");
		check(vm.eval(Tree.method(data, "getInt32", [Tree.num(1)]), env).match(VInt(-2130574588)), "signed read");
		final s = "é🚀";
		check(vm.eval(Tree.builtin("haxe.crypto.Sha256", "encode", [Tree.str(s)])).equals(VString(haxe.crypto.Sha256.make(haxe.io.Bytes.ofString(s)).toHex())),
			"portable UTF-8 digest");
	}

	static function json() {
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		function parse(s:String)
			return Tree.builtin("haxe.Json", "parse", [Tree.str(s)]);
		caught(vm, env, parse("0e5"), VString("Invalid number at position 0: 0e"), "zero exponent");
		check(vm.eval(parse("0.1e2")).match(VFloat(10)), "nonzero mantissa");
		check(vm.eval(parse('"\\ud800\\u0041"')).match(VString("�")), "consumed invalid surrogate pair");
		final sub = OpSub;
		env.bind(1, tag(sub, []));
		env.bind(2, objectValue([
			"k" => tag(sub, []),
			"fn" => VNative("ignored", (_, _) -> VNull),
			"method" => VBuiltin("ignored", _ -> VNull)
		]));
		function stringify(x:TypedExpr)
			return vm.eval(Tree.builtin("haxe.Json", "stringify", [x]), env);
		check(stringify(Tree.local(1)).equals(VString(Std.string(sub.getIndex()))), "enum index");
		check(stringify(Tree.local(2)).equals(VString('{"k":' + sub.getIndex() + '}')), "omit callable members");
		check(stringify(Tree.node(TObjectDecl([{name: "f", expr: Tree.fn([], Tree.num(2))}]))).match(VString("{}")), "omit closure");
		final fn = Tree.fn([], Tree.num(1));
		check(stringify(fn).match(VString('"<fun>"')), "top-level function");
		check(stringify(Tree.node(TArrayDecl([fn, Tree.get(Tree.local(2), "fn")]))).match(VString('["<fun>","<fun>"]')), "callable array elements");
	}

	/** Only the outer literal kind matters. Neither the spelling nor a
		wrapper around a single-quoted string makes another format string. */
	static function formatPredicate() {
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		final pos:Position = {file: "Postcard.hx", min: 23, max: 41};
		function predicate(args:Array<TypedExpr>)
			return vm.eval(Tree.builtin("haxe.macro.MacroStringTools", "isFormatExpr", args), env);
		var id = 0;
		function sample(def:ExprDef, expected:Bool) {
			final value = encodeExpr({expr: def, pos: pos});
			final before = Std.string(value);
			env.bind(++id, value);
			check(predicate([Tree.local(id)]).equals(VBool(expected)), "format predicate " + def);
			check(Std.string(value) == before, "format query changed syntax");
		}
		for (s in ["", "lake", "$shore"]) {
			sample(EConst(CString(s, SingleQuotes)), true);
			sample(EConst(CString(s, DoubleQuotes)), false);
			sample(EConst(CString(s)), false);
		}
		for (c in [CInt("8"), CFloat("0.25"), CIdent("shell"), CRegexp("x", "")])
			sample(EConst(c), false);
		final inner:Expr = {expr: EConst(CString("bay", SingleQuotes)), pos: pos};
		sample(EParenthesis(inner), false);
		sample(EMeta({name: ":mark", params: [], pos: pos}, inner), false);
		sample(ECall(inner, []), false);
		rejects(() -> predicate([]));
		rejects(() -> predicate([Tree.local(1), Tree.local(2)]));
		rejects(() -> predicate([Tree.str("lake")]));
		rejects(() -> predicate([Tree.node(TConst(TNull))]));
		rejects(() -> predicate([Tree.node(TObjectDecl([]))]));
		final wrongKind = tag(SingleQuotes, []);
		final malformed = tag(EConst(CString("x")), [tag(CString("x"), [VString("x"), VString("SingleQuotes")])]);
		env.bind(++id, objectValue(["expr" => malformed, "pos" => encodePosition(pos)]));
		rejects(() -> predicate([Tree.local(id)]));
		env.bind(++id, objectValue(["expr" => wrongKind, "pos" => encodePosition(pos)]));
		rejects(() -> predicate([Tree.local(id)]));
	}

	/** Method and index access must enforce receiver identity even when
		handed a typed tree that source-level checks would normally reject. */
	static function restAccess() {
		final env = new MacroInterpEnv();
		final vm = new MacroTypedExprInterp();
		final items = [VInt(3), VInt(7)];
		env.bind(1, restValue(items));
		env.bind(2, arrayValue(items.copy()));
		final rest = Tree.local(1);
		final index = Tree.node(TArray(rest, Tree.num(0)));
		rejects(() -> vm.eval(Tree.method(Tree.local(2), "toArray", []), env));
		rejects(() -> vm.eval(Tree.method(rest, "push", [Tree.num(8)]), env));
		rejects(() -> vm.eval(Tree.method(rest, "toArray", [Tree.num(8)]), env));
		rejects(() -> vm.eval(Tree.method(rest, "append", []), env));
		rejects(() -> vm.eval(Tree.method(rest, "prepend", [Tree.num(1), Tree.num(2)]), env));
		rejects(() -> vm.eval(Tree.node(TBinop(OpAssign, index, Tree.num(10))), env));
		rejects(() -> vm.eval(Tree.node(TBinop(OpAssign, Tree.get(rest, "length"), Tree.num(0))), env));
		check(vm.eval(index, env).match(VInt(3)) && items.length == 2, "rest write escaped");
		check(vm.eval(Tree.method(Tree.method(rest, "iterator", []), "next", []), env).match(VInt(3)), "rest iterator");
		// Some compiler targets inline the entire operation. Exercise the
		// static calls directly too, including the receiver at argument zero.
		function impl(name:String, args:Array<TypedExpr>)
			return Tree.builtin("haxe._Rest.Rest_Impl_", name, args);
		check(vm.eval(impl("of", [Tree.local(2)]), env).match(VRest([VInt(3), VInt(7)], _)), "rest conversion");
		check(vm.eval(impl("get_length", [rest]), env).match(VInt(2)), "rest length");
		check(vm.eval(impl("get", [rest, Tree.num(1)]), env).match(VInt(7)), "rest index");
		check(vm.eval(impl("toString", [rest]), env).match(VString("[3,7]")), "rest text");
		final extended = impl("prepend", [impl("append", [rest, Tree.num(9)]), Tree.num(1)]);
		check(vm.eval(impl("toArray", [extended]), env).match(VArray([VInt(1), VInt(3), VInt(7), VInt(9)], _)), "rest operations");
		check(vm.eval(Tree.method(impl("iterator", [rest]), "next", []), env).match(VInt(3)), "static iterator");
		final pair = Tree.method(impl("keyValueIterator", [rest]), "next", []);
		check(vm.eval(Tree.get(pair, "key"), env).match(VInt(0)) && vm.eval(Tree.get(pair, "value"), env).match(VInt(3)), "static pair");
		rejects(() -> vm.eval(impl("toArray", [Tree.local(2)]), env));
		var cycle:Type = null;
		cycle = TLazy(() -> cycle);
		rejects(() -> hxhxmacrointerp.MacroInterpTypes.isRest(cycle));
		final child = objectValue(["color" => VString("ochre")]);
		final saved = hxhxmacrointerp.MacroInterpSnapshot.snapshotValue(restValue([child, child]));
		switch saved {
			case VRest([left, right], _):
				check(equal(left, right) && !equal(left, child), "rest snapshot lost sharing or leaked a mutable element");
			default:
				throw "lost rest snapshot";
		}
		env.bind(3, restValue([for (i in 0...80) VInt(i)]));
		final bounded = new MacroTypedExprInterp(null, 30);
		M14MacroTypedExprInterpBridgeTest.limited(() -> bounded.eval(Tree.method(Tree.local(3), "toArray", []), env));
		function spread(operand:TypedExpr)
			return Tree.call(Tree.fn([], Tree.num(1)), [Tree.node(TUnop(OpSpread, false, operand))]);
		rejects(() -> vm.eval(spread(Tree.num(1)), env));
		M14MacroTypedExprInterpBridgeTest.limited(() -> new MacroTypedExprInterp(null, 30).eval(spread(Tree.local(3)), env));
	}

	static function syntax() {
		final env = new MacroInterpEnv();
		final parsed = [];
		final vm = new MacroTypedExprInterp(null, 10000, 32, new MacroInterpMemoryHost({
			parser: (source, p) -> {
				parsed.push('$source@${p.min}-${p.max}');
				return encodeExpr({expr: EConst(CIdent("parsed")), pos: p});
			}
		}));
		check(new MacroTypedExprInterp().eval(Tree.builtin("haxe.macro.ComplexTypeTools", "toType", [Tree.node(TConst(TNull))])).match(VNull),
			"null complex type");
		final intrinsic = Tree.node(TIdent("$__mk_pos__"));
		check(vm.eval(Tree.call(intrinsic, [Tree.str("fmt"), Tree.num(12), Tree.num(90)])).match(VPosition({file: "fmt", min: 12, max: 90})),
			"opaque position");
		rejects(() -> vm.eval(Tree.call(intrinsic, [Tree.str("fmt"), Tree.str("12"), Tree.num(90)])));
		final p = VPosition({file: "fmt", min: 12, max: 90});
		env.bind(1, p);
		function format(s:String)
			return decodeExpr(vm.eval(Tree.builtin("haxe.macro.MacroStringTools", "formatString", [Tree.str(s), Tree.local(1)]), env));
		check(format("${~/\"/.match(x)}").expr.match(EBinop(OpAdd, _, {expr: EConst(CIdent("parsed"))})), "quote inside regex");
		check(parsed.pop() == '~/"/.match(x)@15-28', "regex parse span");
		for (source in ["x", "x+1"]) {
			final e = format("a$$b${" + source + "}");
			final end = 19 + source.length;
			check(parsed.pop() == '$source@19-$end'
				&& e.pos.max == end
				&& e.expr.match(EBinop(OpAdd, _, {pos: {min: 19}})), "escaped dollar parse span");
		}
		final escaped = format("$$$$$$${x}!");
		check(escaped.pos.max == 22
			&& escaped.expr.match(EBinop(OpAdd, {pos: {max: 22}}, {pos: {max: 21}})), "outer span includes both operands");
		final result = format("it's $x");
		switch result.expr {
			case EBinop(OpAdd, left, right):
				check(result.pos.min == 14 && result.pos.max == 21 && left.pos.min == 14 && left.pos.max == 19 && right.pos.min == 20 && right.pos.max == 21,
					"apostrophe spans");
			default:
				throw "expected interpolation";
		}
		var id = 1;
		function splice(v:MacroInterpValue) {
			env.bind(++id, v);
			return decodeExpr(vm.eval(Tree.builtin("haxe.macro.Context", "makeExpr", [Tree.local(id), Tree.local(1)]), env));
		}
		for (sample in [
			{value: Math.NaN, name: "NaN"},
			{value: Math.POSITIVE_INFINITY, name: "POSITIVE_INFINITY"},
			{value: Math.NEGATIVE_INFINITY, name: "NEGATIVE_INFINITY"}
		])
			switch splice(VFloat(sample.value)).expr {
				case EField({expr: EField({expr: EConst(CIdent("std")), pos: root}, "Math", Normal), pos: owner}, field, Normal):
					check(field == sample.name && root.min == 12 && owner.max == 90, "non-finite splice " + sample.name);
				default:
					throw "expected qualified Math field";
			}
		final plus = tag(OpAdd, []);
		final path = splice(plus);
		check(path.expr.match(EField({expr: EField(_, "Binop", Normal)}, "OpAdd", Normal)) && path.pos.min == 12 && path.pos.max == 90,
			"qualified fields and position");
		check(haxe.macro.ExprTools.toString(splice(plus)) == "haxe.macro.Expr.Binop.OpAdd", "enum path");
		check(haxe.macro.ExprTools.toString(splice(tag(OpAssignOp(OpAdd), [plus]))) == "haxe.macro.Expr.Binop.OpAssignOp(haxe.macro.Expr.Binop.OpAdd)",
			"enum payload");
		final constructed = vm.eval(M14MacroTypedExprInterpBridgeTest.constructor(CIdent("x"), [Tree.str("x")]));
		check(haxe.macro.ExprTools.toString(splice(constructed)) == 'haxe.macro.Expr.Constant.CIdent("x")', "declaring module for typed enum");
		check(haxe.macro.ExprTools.toString(splice(stringMapValue(["one" => VInt(1)]))) == '["one" => 1]', "string map");
		check(haxe.macro.ExprTools.toString(splice(intMapValue(hxhxmacrointerp.MacroInterpIntMap.ofIntMap([2 => VString("x")])))) == '[2 => "x"]', "int map");
		for (key in ["a-b", "if", "3", "ok", "super", "as", "macro", "untyped", "cast", "Int"])
			switch splice(objectValue([key => VInt(1)])).expr {
				case EObjectDecl([f]):
					check(f.field == key
						&& f.quotes == (["ok", "super", "as", "Int"].contains(key) ? Unquoted : Quoted), "object key " + key);
				default:
					throw "object splice";
			}
		rejects(() -> decodePosition(objectValue(["min" => VInt(1), "max" => VInt(2), "file" => VBool(false)])));
	}

	static function inlined() {
		final vm = new MacroTypedExprInterp();
		final bytes = Tree.node(TNew(Tree.cls("haxe.io.Bytes"), [], [Tree.node(TNew(Tree.cls("js.lib.ArrayBuffer"), [], [Tree.num(3)]))]));
		check(vm.eval(Tree.get(bytes, "length")).match(VInt(3)), "inlined allocation");
		final c = Tree.cls("EReg");
		final r = Tree.node(TNew(c, [], [Tree.str("a"), Tree.str("g")]));
		final pattern = Tree.node(TField(r, FInstance(c, [], Tree.ref(Tree.field("r")))));
		final replace = Tree.node(TField(Tree.str("aba"), FAnon(Tree.ref(Tree.field("replace")))));
		check(vm.eval(Tree.call(replace, [pattern, Tree.str("x")])).match(VString("xbx")), "inlined replace");
		final storage = Tree.node(TField(bytes, FInstance(Tree.cls("haxe.io.Bytes"), [], Tree.ref(Tree.field("b")))));
		final cell = Tree.node(TArray(storage, Tree.num(5)));
		vm.eval(Tree.node(TBinop(OpAssign, cell, Tree.num(1))));
		check(vm.eval(cell).match(VNull), "inlined bounds");
	}

	/** Eval tests only the left operand. A reached right operand can still be null. */
	static function nullableConditions() {
		final vm = new MacroTypedExprInterp();
		final env = new MacroInterpEnv();
		final absent = Tree.node(TConst(TNull));
		final yes = Tree.node(TConst(TBool(true)));
		final no = Tree.node(TConst(TBool(false)));
		final visits = Tree.local(1);
		env.bind(1, VInt(0));
		function effect(value:TypedExpr)
			return Tree.block([Tree.node(TUnop(OpIncrement, false, visits)), value]);
		function expect(expr:TypedExpr, value:MacroInterpValue, count:Int) {
			check(vm.eval(expr, env).equals(value), "nullable result " + value);
			check(vm.eval(visits, env).equals(VInt(count)), "nullable evaluation count " + count);
		}
		expect(Tree.node(TBinop(OpBoolAnd, effect(absent), effect(yes))), VBool(false), 1);
		expect(Tree.node(TBinop(OpBoolOr, absent, effect(yes))), VBool(true), 2);
		expect(Tree.node(TBinop(OpBoolAnd, yes, effect(absent))), VNull, 3);
		expect(Tree.node(TBinop(OpBoolOr, no, effect(absent))), VNull, 4);
		expect(Tree.node(TBinop(OpBoolOr, absent, effect(absent))), VNull, 5);
		expect(Tree.node(TBinop(OpBoolOr, yes, effect(absent))), VBool(true), 5);
		expect(Tree.node(TUnop(OpNot, false, absent)), VBool(true), 5);
		expect(Tree.node(TIf(absent, effect(yes), no)), VBool(false), 5);
		expect(Tree.node(TIf(absent, effect(yes), null)), VNull, 5);
		expect(Tree.node(TWhile(absent, Tree.node(TThrow(yes)), true)), VNull, 5);
		rejects(() -> vm.eval(Tree.node(TBinop(OpBoolOr, no, Tree.num(3)))));
		rejects(() -> vm.eval(Tree.node(TIf(Tree.num(1), yes, no))));
		rejects(() -> hxhxmacrointerp.MacroInterpOps.boolean(VNull));
	}

	public static function run() {
		nullableConditions();
		errors();
		bytes();
		json();
		formatPredicate();
		restAccess();
		syntax();
		inlined();
		M14MacroTypedExprInterpPrinterTest.run();
		trace("M14 quote, printer and stdlib regressions passed");
	}
}

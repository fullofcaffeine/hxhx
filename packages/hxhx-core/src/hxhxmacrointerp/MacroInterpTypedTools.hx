package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type.TypedExprDef;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;
import hxhxmacrointerp.MacroInterpSnapshot.snapshotValue;

function fields(v:Value):StringMap<Value> {
	return switch v {
		case VObject(m, _): m;
		default: throw new Unsupported("Expected typed record");
	}
}

function member(v:Value, key:String):Value
	return fields(v).get(key) ?? throw new Unsupported("Missing typed member " + key);

function items(v:Value):Array<Value> {
	return switch v {
		case VArray(a, _): a;
		default: throw new Unsupported("Expected typed array");
	}
}

/** Check the record and linked constructor before interpreting its payload.
	Do not dereference declarations while walking an expression. */
function definition(e:Value):{name:String, args:Array<Value>} {
	MacroInterpTypeCodec.requireType(member(e, "t"));
	MacroInterpExprCodec.unpackPosition(member(e, "pos"));
	return switch member(e, "expr") {
		case VEnum("haxe.macro.TypedExprDef", name, index, args, _)
			if (name != null
				&& Type.getEnumConstructs(TypedExprDef)[index] == name
				&& args != null
				&& args.length <= 3
				&& !args.contains(null)):
			{name: name, args: args};
		default: throw new Unsupported("Invalid typed expression definition");
	}
}

/** Only immediate expression slots are visited. A function's default values
	and variable metadata are declarations, not additional callback inputs.
	Mapping isolates both the input and values returned from captured state. */
function invoke(vm:VM, name:String, args:Array<Value>):Value {
	if (name == "toString")
		return switch args {
			case [e] | [e, VNull] | [e, VBool(false)]: VString(new MacroInterpTypedPrinter(vm, false).print(e));
			case [e, VBool(true)]: VString(new MacroInterpTypedPrinter(vm, true).print(e));
			default: throw new Unsupported("Invalid TypedExprTools.toString arguments");
		}
	if ((name != "iter" && name != "map") || args.length != 2)
		throw new Unsupported('Unsupported TypedExprTools.$name call');
	final fn = args[1];
	MacroInterpMacroApi.requireCallback(fn);
	final map = name == "map";
	final root = map ? snapshotValue(args[0], vm) : args[0];
	final d = definition(root);
	function child(v:Value):Value {
		vm.spend(1);
		definition(v);
		final result = vm.call(fn, [v]);
		if (!map)
			return v;
		definition(result);
		return result;
	}
	function slot(a:Array<Value>, i:Int) {
		final result = child(a[i]);
		if (map)
			a[i] = result;
	}
	function list(v:Value) {
		final a = items(v);
		for (i in 0...a.length)
			slot(a, i);
	}
	function body(entry:Value) {
		final result = child(member(entry, "expr"));
		if (map)
			fields(entry).set("expr", result);
	}
	final a = d.args;
	switch [d.name, a] {
		case ["TConst" | "TLocal" | "TTypeExpr" | "TIdent", [_]] | ["TBreak" | "TContinue", []]:
		case ["TArray", [_, _]]:
			slot(a, 0);
			slot(a, 1);
		case ["TBinop" | "TFor", [_, _, _]]:
			slot(a, 1);
			slot(a, 2);
		case ["TField" | "TCast", [_, _]] | ["TEnumParameter", [_, _, _]] | ["TParenthesis" | "TThrow" | "TEnumIndex", [_]]:
			slot(a, 0);
		case ["TObjectDecl", [fs]]:
			for (f in items(fs))
				body(f);
		case ["TArrayDecl" | "TBlock", [xs]]:
			list(xs);
		case ["TCall", [_, xs]]:
			slot(a, 0);
			list(xs);
		case ["TNew", [_, _, xs]]:
			list(xs);
		case ["TUnop", [_, _, _]]:
			slot(a, 2);
		case ["TFunction", [f]]:
			body(f);
		case ["TVar", [_, init]]:
			if (!init.match(VNull))
				slot(a, 1);
		case ["TIf", [_, _, other]]:
			slot(a, 0);
			slot(a, 1);
			if (!other.match(VNull))
				slot(a, 2);
		case ["TWhile", [_, _, _]]:
			slot(a, 0);
			slot(a, 1);
		case ["TSwitch", [_, cases, other]]:
			slot(a, 0);
			for (c in items(cases)) {
				list(member(c, "values"));
				body(c);
			}
			if (!other.match(VNull))
				slot(a, 2);
		case ["TTry", [_, catches]]:
			slot(a, 0);
			for (c in items(catches))
				body(c);
		case ["TReturn", [v]]:
			if (!v.match(VNull))
				slot(a, 0);
		case ["TMeta", [_, _]]:
			slot(a, 1);
		default:
			throw new Unsupported("Malformed " + d.name);
	}
	return map ? snapshotValue(root, vm) : VNull;
}

package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.macro.Expr;
import haxe.macro.ExprTools;
import hxhxmacrointerp.MacroInterpExprCodec;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Compiler capabilities are resolved at call time against the invoking VM.
	PositionTools and ExprTools are pure and work without a compilation host. */
function invoke(vm:VM, owner:String, name:String, args:Array<Value>):Value {
	if (owner == "haxe.macro.ExprTools")
		return expression(vm, name, args);
	if (owner == "haxe.macro.TypeTools")
		return MacroInterpTypeApi.invoke(vm, name, args, true);
	if (owner == "haxe.macro.PositionTools")
		return switch [name, args] {
			case ["make", [v]]: make(v);
			case ["getInfos", [v]]: infos(v);
			default: throw new Unsupported('Unsupported PositionTools.$name call');
		}
	final host = vm.host ?? throw new Unsupported('$owner.$name requires a macro host');
	if (owner == "haxe.macro.Compiler") {
		switch [name, args] {
			case ["define", [VString(flag)] | [VString(flag), VNull]]:
				host.define(flag);
			case ["define", [VString(flag), VString(value)]]:
				host.define(flag, value);
			case ["addGlobalMetadata", a] if (a.length >= 2 && a.length <= 5):
				host.addGlobalMetadata(text(a[0]), text(a[1]), flag(a[2], true), flag(a[3], true), flag(a[4], false));
			default:
				throw new Unsupported('Unsupported Compiler.$name call');
		}
		return VNull;
	}
	return switch [name, args] {
		case ["defined", [VString(key)]]: VBool(host.defined(key));
		case ["definedValue", [VString(key)]]: nullable(host.definedValue(key));
		case ["getDefines" | "definedValues", []]:
			final map = new StringMap<Value>();
			for (key => value in host.getDefines()) {
				vm.spend(1);
				map.set(key, VString(value));
			}
			VStringMap(map);
		case ["currentPos", []]: packPosition(host.currentPos());
		case ["getPosInfos", [v]]: infos(v);
		case ["makePosition", [v]]: make(v);
		case [
			"warning" | "info" | "error" | "fatalError",
			[VString(msg), v] | [VString(msg), v, VNull | VInt(0)]
		]:
			final p = unpackPosition(v);
			switch name {
				case "warning": host.warning(msg, p);
				case "info": host.info(msg, p);
				case "error" | "fatalError":
					final fatal = name == "fatalError";
					if (fatal)
						host.fatalError(msg, p);
					else
						host.error(msg, p);
					throw new MacroInterpMacroError(msg, p, fatal);
			}
			VNull;
		case ["getLocalModule", []]: VString(host.getLocalModule());
		case ["getLocalMethod", []]: nullable(host.getLocalMethod());
		case ["getBuildFields", []]:
			final fields = host.getBuildFields();
			if (fields == null)
				return VNull;
			vm.spend(fields.length);
			VArray(fields);
		case ["parse", [VString(source), pos]]:
			vm.spend(source.length);
			// A parser failure is a macro value. Reporting a diagnostic elsewhere
			// must never let an interpreted catch resume execution.
			final value = try host.parse(source, unpackPosition(pos)) catch (error:MacroInterpMacroError) {
				if (error.fatal)
					throw error;
				throw MacroInterpControl.ThrowSignal(VMacroError(error));
			}
			new MacroInterpExprReader(vm).expr(value);
			value;
		case ["onGenerate", [fn] | [fn, _]]:
			callback(fn);
			host.onGenerate(types -> vm.callback(fn, [VArray(types)]), flag(args[1], true));
			VNull;
		case ["onAfterGenerate", [fn]]:
			callback(fn);
			host.onAfterGenerate(() -> vm.callback(fn, []));
			VNull;
		default: MacroInterpTypeApi.invoke(vm, name, args, false);
	}
}

private function infos(value:Value):Value {
	final p = unpackPosition(value);
	return VObject(["file" => VString(p.file), "min" => VInt(p.min), "max" => VInt(p.max)]);
}

private function make(value:Value):Value {
	return switch value {
		case VObject(r) if (r.exists("file") && r.exists("min") && r.exists("max")):
			VPosition(text(r.get("file")), integer(r.get("min")), integer(r.get("max")));
		default: throw new Unsupported("Expected {file:String, min:Int, max:Int}");
	}
}

private function text(value:Value):String {
	return switch value {
		case VString(s): s;
		default: throw new Unsupported("Expected String");
	}
}

private function nullable(s:Null<String>):Value
	return s == null ? VNull : VString(s);

private function flag(value:Null<Value>, fallback:Bool):Bool
	return value == null || value == VNull ? fallback : boolean(value);

private function callback(fn:Value):Void {
	if (!fn.match(VClosure(_, _, _) | VBoundMethod(_, _, _) | VNative(_, _) | VBuiltin(_, _)))
		throw new Unsupported("Expected a macro callback");
}

/** Let the linked syntax library choose direct children and their order.
	The reference table preserves interpreted identity, including mutations made
	by iter and child objects returned by map. Nested calls share both VM limits. */
private function expression(vm:VM, name:String, args:Array<Value>):Value {
	if (name == "toString" && args.length == 1)
		return VString(ExprTools.toString(new MacroInterpExprReader(vm).expr(args[0])));
	if ((name != "map" && name != "iter") || args.length != 2)
		throw new Unsupported('Unsupported ExprTools.$name call');
	final fn = args[1];
	callback(fn);
	final sources = new ObjectMap<Expr, Value>();
	final reader = new MacroInterpExprReader(vm, sources);
	final root = reader.expr(args[0]);
	function visit(child:Expr):Value {
		vm.spend(1);
		return vm.call(fn, [sources.get(child) ?? throw new Unsupported("Missing syntax child")]);
	}
	if (name == "iter") {
		ExprTools.iter(root, child -> {
			if (child != null && child.expr != null)
				visit(child);
		});
		return VNull;
	}
	// Some targets pass an absent function body to the mapper. Neither that
	// nor the empty default marker represents a child expression to visit.
	final mapped = ExprTools.map(root, child -> child == null || child.expr == null ? child : reader.expr(visit(child)));
	return new MacroInterpExprWriter(sources).expr(mapped);
}

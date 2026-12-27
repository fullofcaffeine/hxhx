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
	if (owner == "haxe.macro.TypedExprTools")
		return MacroInterpTypedTools.invoke(vm, name, args);
	if (owner == "haxe.macro.MacroStringTools")
		return MacroInterpMacroStrings.invoke(vm, name, args);
	if (owner == "haxe.macro.ComplexTypeTools")
		return switch [name, args] {
			case ["toString", [ct]]: VString(haxe.macro.ComplexTypeTools.toString(new MacroInterpExprReader(vm).complexType(ct)));
			case ["toType", [VNull]]: VNull;
			case ["toType", [ct]]:
				final host = vm.host ?? throw new Unsupported("ComplexTypeTools.toType requires a macro host");
				MacroInterpTypeApi.invoke(vm, "resolveType", [ct, packPosition(host.currentPos())], false);
			default: throw new Unsupported('Unsupported ComplexTypeTools.$name call');
		}
	if (owner == "haxe.macro.ExprTools")
		return expression(vm, name, args);
	if (owner == "haxe.macro.TypeTools")
		return MacroInterpTypeApi.invoke(vm, name, args, true);
	if (owner == "haxe.macro.PositionTools")
		return switch [name, args] {
			case ["make", [v]]: makePosition(v);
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
		case ["typeExpr", [expr]]:
			new MacroInterpExprReader(vm).expr(expr);
			final typed = try host.typeExpr(expr) catch (error:MacroInterpMacroError) {
				if (error.fatal)
					throw error;
				throw MacroInterpControl.ThrowSignal(VMacroError(error));
			}
			MacroInterpTypedTools.definition(typed);
			typed;
		case ["makeExpr", [value, pos]]: encodeExpr(makeExpr(vm, value, decodePosition(pos), 0));
		case ["currentPos", []]: packPosition(host.currentPos());
		case ["getPosInfos", [v]]: infos(v);
		case ["makePosition", [v]]: makePosition(v);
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
					// Hosts may report externally without retaining diagnostics.
					if (fatal) {
						vm.reportedFatalError = true;
						host.fatalError(msg, p);
					} else {
						vm.reportedError = true;
						host.error(msg, p);
					}
					throw new MacroInterpMacroError(msg, p, fatal);
			}
			VNull;
		case ["registerModuleDependency", [VString(path), VString(file)]]:
			host.registerModuleDependency(path, file);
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
		case ["onAfterInitMacros", [fn]]:
			requireCallback(fn);
			host.onAfterInitMacros(() -> vm.callback(fn, []));
			VNull;
		case ["onAfterTyping", [fn]]:
			requireCallback(fn);
			host.onAfterTyping(modules -> vm.callback(fn, [VArray(modules)]));
			VNull;
		case ["onGenerate", [fn] | [fn, _]]:
			requireCallback(fn);
			host.onGenerate(types -> vm.callback(fn, [VArray(types)]), flag(args[1], true));
			VNull;
		case ["onAfterGenerate", [fn]]:
			requireCallback(fn);
			host.onAfterGenerate(() -> vm.callback(fn, []));
			VNull;
		default: MacroInterpTypeApi.invoke(vm, name, args, false);
	}
}

private function infos(value:Value):Value {
	final p = unpackPosition(value);
	return VObject(["file" => VString(p.file), "min" => VInt(p.min), "max" => VInt(p.max)]);
}

function makePosition(value:Value):Value {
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

function requireCallback(fn:Value):Void {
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
	requireCallback(fn);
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

/** Host-provided syntax values have runtime enum names without the
	declaring module. Interpreted constructors supply their module directly. */
function syntaxEnumPath(name:String):String {
	if (!StringTools.startsWith(name, "haxe.macro."))
		return name;
	final short = name.substr("haxe.macro.".length);
	return switch short {
		case "StringLiteralKind" | "Constant" | "Binop" | "Unop" | "ExprDef" | "EFieldKind" | "QuoteStatus" | "FunctionKind" | "DisplayKind" | "ComplexType" |
			"TypeParam" | "Access" | "FieldType" | "TypeDefKind" | "ImportMode": "haxe.macro.Expr."
			+ short;
		case "ModuleType" | "FieldAccess" | "TConstant" | "TypedExprDef" | "AnonStatus" | "ClassKind" | "FieldKind" | "MethodKind" | "VarAccess":
			"haxe.macro.Type." + short;
		default: name;
	}
}

/** Reuse the lexer vocabulary. Two contextual names are legal object
	keys and the parser subset omits several declaration keywords. */
private final reserved = [
	for (tag in Type.getEnumConstructs(HxKeyword))
		if (tag != "KAs" && tag != "KSuper") tag.substr(1).toLowerCase() => true
];

private function quotes(name:String):QuoteStatus {
	if (!~/^[a-zA-Z_][a-zA-Z_0-9]*$/.match(name) || reserved.exists(name))
		return Quoted;
	return switch name {
		case "abstract" | "dynamic" | "enum" | "extends" | "extern" | "implements" | "interface" | "macro" | "operator" | "overload" | "override" | "typedef": Quoted;
		default: Unquoted;
	}
}

/** The typer lowers a value splice to Context.makeExpr. Keep the splice
	position on every nested literal, even when an array contains objects. */
private function makeExpr(vm:VM, value:Value, pos:Position, depth:Int):Expr {
	vm.spend(1);
	if (depth > 80)
		throw new Unsupported("Cyclic or deeply nested value splice");
	function child(v:Value)
		return makeExpr(vm, v, pos, depth + 1);
	function entry(k:Value, v:Value):Expr
		return {expr: EBinop(OpArrow, child(k), child(v)), pos: pos};
	function qualified(parts:Array<String>):Expr {
		vm.spend(parts.length);
		var path:Expr = {expr: EConst(CIdent(parts[0])), pos: pos};
		for (i in 1...parts.length)
			path = {expr: EField(path, parts[i], Normal), pos: pos};
		return path;
	}
	final def:ExprDef = switch value {
		case VNull | VBool(_): EConst(CIdent(render(value)));
		case VInt(i): EConst(CInt(Std.string(i)));
		case VString(s): EConst(CString(s, DoubleQuotes));
		case VFloat(f) if (Math.isFinite(f)):
			final n = MacroInterpFloat.decimal(f, vm);
			EConst(CFloat(n.indexOf(".") < 0 && n.indexOf("e") < 0 ? n + "." : n));
		case VFloat(f):
			final field = Math.isNaN(f) ? "NaN" : f < 0 ? "NEGATIVE_INFINITY" : "POSITIVE_INFINITY";
			qualified(["std", "Math", field]).expr;
		case VArray(items): EArrayDecl(items.map(child));
		case VStringMap(map): EArrayDecl([for (k => v in map) entry(VString(k), v)]);
		case VIntMap(map): EArrayDecl([for (k => v in map) entry(VInt(k), v)]);
		case VEnum(owner, ctor, _, args):
			final parts = vm.program.enumPath(owner).split(".");
			parts.push(ctor);
			final path = qualified(parts);
			args.length == 0 ? path.expr : ECall(path, args.map(child));
		case VObject(fields):
			final names = [for (name in fields.keys()) name];
			names.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
			EObjectDecl([
				for (key in names)
					{field: key, quotes: quotes(key), expr: child(fields.get(key))}
			]);
		default: throw new Unsupported("Unsupported value splice " + value.getName());
	}
	return {expr: def, pos: pos};
}

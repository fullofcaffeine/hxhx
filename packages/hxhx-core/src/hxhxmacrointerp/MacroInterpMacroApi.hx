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
				new MacroInterpExprReader(vm).complexType(ct);
				MacroInterpTypeCodec.requireType(queryValue(() -> host.complexTypeToType(ct)));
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
	if (owner == "Sys")
		return switch [name, args] {
			case ["getEnv", [VString(key)]]: nullable(host.getEnv(key));
			case ["environment", []]:
				final result = new StringMap<Value>();
				for (key => value in host.environment()) {
					vm.spend(1);
					result.set(key, VString(value));
				}
				VStringMap(result);
			default: throw new Unsupported('Unsupported environment query $name');
		}
	if (owner == "haxe.macro.Compiler") {
		switch [name, args] {
			case ["allowPackage", [VString(path)]]:
				host.allowPackage(path);
			case ["getConfiguration", []]:
				return queryValue(() -> host.getConfiguration(vm));
			case ["nullSafety", a] if (a.length >= 1 && a.length <= 3):
				final mode:haxe.macro.Compiler.NullSafetyMode = switch optionalText(a[1]) {
					case null | "Loose": Loose;
					case "Off": Off;
					case "Strict": Strict;
					case "StrictThreaded": StrictThreaded;
					default: throw new Unsupported("Invalid null safety mode");
				}
				host.nullSafety(text(a[0]), mode, flag(a[2], true));
			case ["define", [VString(flag)] | [VString(flag), VNull | VString(_)]]:
				queryVoid(() -> host.define(flag, optionalText(args[1])));
			case ["keep", a] if (a.length <= 3):
				host.keep(optionalText(a[0]), strings(vm, a[1]), flag(a[2], true));
			case ["exclude", [VString(pack)] | [VString(pack), _]]:
				host.exclude(pack, flag(args[1], true));
			case ["include", a] if (a.length >= 1 && a.length <= 5):
				host.include(text(a[0]), flag(a[1], true), strings(vm, a[2]), strings(vm, a[3]), flag(a[4], false));
			case ["addMetadata", a] if (a.length >= 2 && a.length <= 4):
				final path = text(a[1]);
				final field = optionalText(a[2]);
				validateTarget(vm, path, true);
				if (field != null)
					validateTarget(vm, field, false);
				host.addMetadata(text(a[0]), path, field, flag(a[3], false));
			case ["addClassPath", [VString(path)]]:
				host.addClassPath(path);
			case ["getOutput", []]:
				return VString(host.getOutput());
			case ["setOutput", [VString(file)]]:
				host.setOutput(file);
			case ["addGlobalMetadata", a] if (a.length >= 2 && a.length <= 5):
				host.addGlobalMetadata(text(a[0]), text(a[1]), flag(a[2], true), flag(a[3], true), flag(a[4], false));
			default:
				throw new Unsupported('Unsupported Compiler.$name call');
		}
		return VNull;
	}
	return switch [name, args] {
		case ["getCallArguments", []]:
			queryValue(() -> {
				final values = host.getCallArguments(vm);
				if (values == null)
					return VNull;
				final reader = new MacroInterpExprReader(vm);
				for (v in values)
					reader.expr(v);
				return VArray(values);
			});
		case ["getMessages", []]:
			queryValue(() -> VArray(host.getMessages(vm)));
		case ["filterMessages", [fn]]:
			requireCallback(fn);
			host.filterMessages(m -> boolean(vm.callback(fn, [m])), vm);
			VNull;
		case ["withImports", [paths = VArray(_), usings = VArray(_), fn]]:
			requireCallback(fn);
			final imports = strings(vm, paths);
			final usingPaths = strings(vm, usings);
			for (path in imports.concat(usingPaths))
				vm.spend(path.length);
			queryValue(() -> host.withImports(imports, usingPaths, () -> vm.callback(fn, [])));
		case ["getTypedExpr", [expr]]:
			final reader = new MacroInterpExprReader(vm);
			final typed = switch expr {
				case VObject(m): m.get("expr") != null && m.get("expr").match(VEnum("haxe.macro.TypedExprDef", _, _, _));
				default: false;
			};
			if (typed) {
				MacroInterpTypedTools.definition(expr);
				final result = queryValue(() -> host.typedToExpr(expr));
				reader.expr(result);
				return result;
			}
			try
				reader.expr(expr)
			catch (_:Unsupported)
				throw MacroInterpControl.ThrowSignal(VString("Invalid stored expression"));
			final result = queryValue(() -> host.getTypedExpr(expr, vm));
			MacroInterpTypedTools.definition(result);
			result;
		case ["registerModuleReuseCall", [VString(path), VString(call)]]:
			host.registerModuleReuseCall(path, call);
			VNull;
		case ["defined", [VString(key)]]: queryValue(() -> VBool(host.defined(key)));
		case ["definedValue", [VString(key)]]: queryValue(() -> nullable(host.definedValue(key)));
		case ["getDefines" | "definedValues", []]:
			queryValue(() -> {
				final map = new StringMap<Value>();
				for (key => value in host.getDefines()) {
					vm.spend(1);
					map.set(key, VString(value ?? "1"));
				}
				return VStringMap(map);
			});
		case ["typeExpr" | "storeExpr" | "storeTypedExpr", [expr]]:
			final reader = new MacroInterpExprReader(vm);
			if (name == "storeTypedExpr")
				MacroInterpTypedTools.definition(expr);
			else
				reader.expr(expr);
			final result = queryValue(() -> switch name {
				case "storeTypedExpr": host.storeTypedExpr(expr, vm);
				case "storeExpr": host.storeExpr(expr);
				default: host.typeExpr(expr);
			});
			if (name == "typeExpr")
				MacroInterpTypedTools.definition(result);
			else
				reader.expr(result);
			result;
		case ["makeMonomorph", []]:
			final mono = MacroInterpTypeCodec.requireType(host.makeMonomorph());
			if (!mono.match(VEnum(_, "TMono", _, _)))
				throw new Unsupported("Expected a monomorph");
			mono;
		case ["signature", [value]]: VString(MacroInterpSignature.signature(vm, value));
		case ["getClassPath", []]:
			final paths = host.getClassPath();
			vm.spend(paths.length);
			VArray(paths.map(s -> VString(s)));
		case ["resolvePath", [VString(file)]]: queryValue(() -> VString(host.resolvePath(file)));
		case ["addResource", [VString(key), VBytes(bytes)]]:
			vm.spend(bytes.length);
			queryVoid(() -> host.addResource(key, bytes));
			VNull;
		case ["getResources", []]:
			final result = new StringMap<Value>();
			for (key => bytes in host.getResources(vm)) {
				result.set(key, VBytes(bytes));
			}
			VStringMap(result);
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
					if (fatal)
						vm.reportedFatalError = true;
					else
						vm.reportedError = true;
					throw new MacroInterpControl(Diagnostic(new MacroInterpMacroError(msg, p, fatal)));
			}
			VNull;
		case ["registerModuleDependency", [VString(path), VString(file)]]:
			host.registerModuleDependency(path, file);
			VNull;
		case ["getLocalModule", []]: queryValue(() -> VString(host.getLocalModule()));
		case ["getLocalMethod", []]: queryValue(() -> nullable(host.getLocalMethod()));
		case ["getBuildFields", []]:
			queryValue(() -> {
				final fields = host.getBuildFields();
				if (fields == null)
					return VNull;
				vm.spend(fields.length);
				return VArray(fields);
			});
		case ["parse" | "parseInlineString", [VString(source), pos]]:
			vm.spend(source.length);
			final p = unpackPosition(pos);
			final value = queryValue(() -> name == "parse" ? host.parse(source, p) : host.parseInlineString(source, p));
			new MacroInterpExprReader(vm).expr(value);
			value;
		case ["onTypeNotFound", [fn]]:
			requireCallback(fn);
			host.onTypeNotFound(name -> vm.callback(fn, [VString(name)]));
			VNull;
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

/** Only recoverable query failures are visible to a macro catch. */
private function queryValue(run:() -> Value):Value {
	try
		return run()
	catch (error:MacroInterpMacroError) {
		if (error.fatal)
			throw error;
		throw MacroInterpControl.ThrowSignal(VMacroError(error));
	}
}

private function queryVoid(run:() -> Void):Void {
	queryValue(() -> {
		run();
		return VNull;
	});
}

/** Eval's end anchor accepts one final line feed. Check the suffix
	explicitly because the JS anchor only matches the end of the string. */
private function validateTarget(vm:VM, name:String, path:Bool) {
	final prefix = path ? ~/^[a-zA-Z_][a-zA-Z0-9_.]*/ : ~/^[a-zA-Z_][a-zA-Z0-9_]*/;
	vm.spend(name.length);
	if (prefix.match(name)) {
		final suffix = prefix.matchedRight();
		if (suffix == "" || suffix == "\n")
			return;
	}
	throw MacroInterpControl.ThrowSignal(VString("Invalid " + name));
}

private function optionalText(value:Null<Value>):Null<String>
	return value == null || value == VNull ? null : text(value);

private function strings(vm:VM, value:Null<Value>):Null<Array<String>> {
	if (value == null || value == VNull)
		return null;
	return switch value {
		case VArray(a):
			vm.spend(a.length);
			[for (item in a) text(item)];
		default: throw new Unsupported("Expected compiler string array");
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
	final ok = switch (fn.getName()) {
		case "VClosure" | "VBoundMethod" | "VNative" | "VBuiltin": true;
		default: false;
	};
	if (!ok)
		throw new Unsupported("Expected a macro callback");
}

/** Let the linked syntax library choose direct children and their order.
	The reference table preserves interpreted identity, including mutations made
	by iter and child objects returned by map. Nested calls share both VM limits. */
private function expression(vm:VM, name:String, args:Array<Value>):Value {
	if (name == "getValue" && args.length == 1)
		return MacroInterpConstants.evaluate(vm, new MacroInterpExprReader(vm).expr(args[0]));
	if ((name == "opt" || name == "opt2") && args.length == 2) {
		requireCallback(args[1]);
		if (args[0] == VNull)
			return VNull;
		new MacroInterpExprReader(vm).expr(args[0]);
		final result = vm.call(args[1], [args[0]]);
		if (name == "opt2")
			return VNull;
		if (result != VNull)
			new MacroInterpExprReader(vm).expr(result);
		return result;
	}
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
		case "Message": "haxe.macro.Context.Message";
		case "PackageRule": "haxe.macro.Compiler.PackageRule";
		case "CapturePolicy" | "VarScope" | "VarScopingFlags": "haxe.macro.PlatformConfig." + short;
		case "ModuleType" | "FieldAccess" | "TConstant" | "TypedExprDef" | "AnonStatus" | "ClassKind" | "FieldKind" | "MethodKind" | "VarAccess":
			"haxe.macro.Type." + short;
		default: name;
	}
}

/** Reuse the lexer vocabulary. Two contextual names are legal object
	keys and the parser subset omits several declaration keywords. */
private function isReservedKeyword(name:String):Bool {
	for (tag in Type.getEnumConstructs(HxKeyword))
		if (tag != "KAs" && tag != "KSuper" && tag.substr(1).toLowerCase() == name)
			return true;
	return false;
}

private function quotes(name:String):QuoteStatus {
	if (!~/^[a-zA-Z_][a-zA-Z_0-9]*$/.match(name) || isReservedKeyword(name))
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
		case VArray(items) | VRest(items): EArrayDecl([for (item in items) child(item)]);
		case VStringMap(map): EArrayDecl([
				for (k in MacroInterpSerializer.stringKeys(vm, map))
					entry(VString(k), map.get(k))
			]);
		case VIntMap(map): EArrayDecl([for (k in MacroInterpSerializer.integerKeys(vm, map)) entry(VInt(k), map.get(k))]);
		case VKeyMap(map) if (map.kind == ObjectKeys):
			EArrayDecl([for (pair in map.entries) entry(pair.key, pair.value)]);
		case VKeyMap(_):
			// Stock eval rejects enum maps with a catchable string.
			throw MacroInterpControl.ThrowSignal(VString("Cannot convert " + render(value, vm) + " to expr"));
		case VEnum(owner, ctor, _, args):
			final parts = vm.program.enumPath(owner).split(".");
			parts.push(ctor);
			final path = qualified(parts);
			args.length == 0 ? path.expr : ECall(path, [for (arg in args) child(arg)]);
		case VObject(fields):
			final names = MacroInterpSerializer.fieldNames(vm, fields);
			EObjectDecl([
				for (key in names)
					{field: key, quotes: quotes(key), expr: child(fields.get(key))}
			]);
		default: throw new Unsupported("Unsupported value splice " + value.getName());
	}
	return {expr: def, pos: pos};
}

package hxhxmacrointerp;

import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpAccess;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpExprCodec.unpackPosition;
import hxhxmacrointerp.MacroInterpOps.boolean;
import hxhxmacrointerp.MacroInterpTypeCodec.requireType;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** The host owns type resolution, including substitution in applied aliases. */
function invoke(vm:VM, name:String, args:Array<Value>, tools:Bool):Value {
	if (tools)
		switch args {
			case [t, fn] if (name == "iter" || name == "map"):
				return MacroInterpTypeTraversal.visit(vm, t, fn, name == "map");
			case [t, VArray(params, _), VArray(types, _)] if (name == "applyTypeParameters"):
				return MacroInterpTypeTraversal.apply(vm, t, params, types);
			case [VNull] if (name == "getClass" || name == "getEnum"):
				return VNull;
			case [cls, VString(key)] | [cls, VString(key), _] if (name == "findField"):
				return findField(vm, cls, key, flag(args[2]));
			case _
				if (name == "getClass" || name == "getEnum" || name == "follow" || name == "followWithAbstracts" || name == "unify"
					|| name == "toComplexType" || name == "toString"):
			default:
				throw new Unsupported('Unsupported TypeTools.$name call');
		}
	final host = vm.host ?? throw new Unsupported('$name requires a macro host');
	final reader = new MacroInterpExprReader(vm);
	try {
		return switch args {
			case [t] if (tools && (name == "getClass" || name == "getEnum")):
				requireType(t);
				final followed:Value = requireType(host.follow(t, false));
				switch followed {
					case VEnum(_, kind, _, [ref, _], _) if (kind == (name == "getClass" ? "TInst" : "TEnum")):
						dereference(vm, ref);
					default: throw ThrowSignal(VString(name == "getClass" ? "Class instance expected" : "Enum instance expected"));
				}
			case [VString(path)] if (name == "getType"): requireType(host.getType(path));
			case [VString(path)] if (name == "getModule"):
				final ts = host.getModule(path);
				vm.spend(ts.length);
				for (t in ts)
					requireType(t);
				arrayValue(ts);
			case [ct, pos] if (name == "resolveType"):
				reader.complexType(ct);
				final position:MacroInterpPosInfos = unpackPosition(pos);
				requireType(host.resolveType(ct, position));
			case [e] if (name == "typeof"):
				reader.expr(e);
				requireType(host.typeof(e));
			case [t] | [t, _] if (name == "follow" || name == "followWithAbstracts"):
				final once = flag(args[1]);
				requireType(t);
				requireType(name == "follow" ? host.follow(t, once) : host.followWithAbstracts(t, once));
			case [a, b] if (name == "unify"):
				requireType(a);
				requireType(b);
				VBool(host.unify(a, b));
			case [t] if (name == "toComplexType"):
				requireType(t);
				final ct = host.toComplexType(t);
				if (!ct.match(VNull))
					reader.complexType(ct);
				ct;
			case [t] if (name == "toString" && tools):
				requireType(t);
				VString(host.typeToString(t));
			case [] if (name == "getLocalClass"):
				final ref = host.getLocalClass();
				if (!ref.match(VNull | VRef(_)))
					throw new Unsupported("Invalid local class reference");
				ref;
			case [] if (name == "getLocalType" || name == "getExpectedType"):
				final t = name == "getLocalType" ? host.getLocalType() : host.getExpectedType();
				t.match(VNull) ? VNull : requireType(t);
			case [] if (name == "getLocalImports"):
				final imports = host.getLocalImports();
				vm.spend(imports.length);
				for (i in imports)
					reader.importExpr(i);
				arrayValue(imports);
			case [] if (name == "getLocalVars"):
				final vars = host.getLocalVars();
				for (v in vars) {
					vm.spend(1);
					requireType(v);
				}
				stringMapValue(vars);
			case [td] | [td, VNull | VString(_)] if (name == "defineType"):
				final dependency = switch (args[1] ?? VNull) {
					case VString(s): s;
					default: null;
				}
				reader.typeDefinition(td);
				host.defineType(td, dependency);
				VNull;
			case [VString(path), VArray(ts, _)] | [VString(path), VArray(ts, _), _] | [VString(path), VArray(ts, _), _, _] if (name == "defineModule"):
				final imports = array(args[2]);
				final usings = array(args[3]);
				vm.spend(ts.length);
				for (t in ts)
					reader.typeDefinition(t);
				if (imports != null)
					for (i in imports) {
						vm.spend(1);
						reader.importExpr(i);
					}
				if (usings != null)
					for (u in usings) {
						vm.spend(1);
						reader.typePath(u);
					}
				host.defineModule(path, ts, imports, usings);
				VNull;
			default: throw new Unsupported('Unsupported macro type call $name');
		}
	} catch (e:MacroInterpMacroError) {
		if (e.fatal)
			throw e;
		throw ThrowSignal(VMacroError(e));
	}
}

private function flag(v:Null<Value>):Bool
	return v != null && !v.match(VNull) && boolean(v);

private function array(v:Null<Value>):Null<Array<Value>> {
	if (v == null || v.match(VNull))
		return null;
	return switch v {
		case VArray(items, _): items;
		default: throw new Unsupported("Expected declaration array");
	}
}

private function dereference(vm:VM, ref:Value):Value {
	if (!ref.match(VRef(_)))
		throw new Unsupported("Expected type reference");
	final get:Value = read(vm, Field(ref, "get"));
	return vm.call(get, []);
}

/** Search the nearest declaration first. Count each edge and field even for
	a malformed cyclic superclass chain, without recursing on the host stack. */
private function findField(vm:VM, cls:Value, name:String, isStatic:Bool):Value {
	var current = cls;
	while (!current.match(VNull)) {
		vm.spend(1);
		final ref:Value = read(vm, Field(current, isStatic ? "statics" : "fields"));
		final list:Value = dereference(vm, ref);
		switch list {
			case VArray(fields, _):
				for (f in fields) {
					vm.spend(1);
					final fieldName:Value = read(vm, Field(f, "name"));
					if (MacroInterpOps.equal(fieldName, VString(name)))
						return f;
				}
			default:
				throw new Unsupported("Expected class fields");
		}
		final parent:Value = read(vm, Field(current, "superClass"));
		if (parent.match(VNull))
			return VNull;
		final next:Value = read(vm, Field(parent, "t"));
		current = dereference(vm, next);
	}
	return VNull;
}

/** Mutate the host's metadata, but never share entry or parameter objects
	with the caller. The syntax codecs copy in both directions. */
function metadata(vm:VM, access:haxe.macro.Type.MetaAccess, name:String, args:Array<Value>):Value {
	function entries(items:haxe.macro.Expr.Metadata):Value {
		vm.spend(items.length);
		final writer = new MacroInterpExprWriter();
		return arrayValue([for (item in items) writer.metadataEntry(item)]);
	}
	vm.spend(1);
	return switch args {
		case [] if (name == "get"): entries(access.get());
		case [VString(key), VArray(params, _), pos] if (name == "add"):
			vm.spend(params.length);
			final reader = new MacroInterpExprReader(vm);
			final expressions = [for (p in params) reader.expr(p)];
			access.add(key, expressions, MacroInterpExprCodec.decodePosition(pos));
			VNull;
		case [VString(key)] if (name == "has"): VBool(access.has(key));
		case [VString(key)] if (name == "extract"): entries(access.extract(key));
		case [VString(key)] if (name == "remove"):
			access.remove(key);
			VNull;
		default: throw new Unsupported('Unsupported MetaAccess.$name call');
	}
}

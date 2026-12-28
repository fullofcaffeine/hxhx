package hxhxmacrointerp;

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
		switch [name, args] {
			case ["iter" | "map", [t, fn]]:
				return MacroInterpTypeTraversal.visit(vm, t, fn, name == "map");
			case ["applyTypeParameters", [t, VArray(params), VArray(types)]]:
				return MacroInterpTypeTraversal.apply(vm, t, params, types);
			case ["getClass" | "getEnum", [VNull]]:
				return VNull;
			case ["findField", [cls, VString(key)] | [cls, VString(key), _]]:
				return findField(vm, cls, key, flag(args[2]));
			case [
				"getClass" | "getEnum" | "follow" | "followWithAbstracts" | "unify" | "toComplexType" | "toString",
				_
			]:
			default:
				throw new Unsupported('Unsupported TypeTools.$name call');
		}
	final host = vm.host ?? throw new Unsupported('$name requires a macro host');
	final reader = new MacroInterpExprReader(vm);
	try {
		return switch [name, args] {
			case ["getClass" | "getEnum", [t]] if (tools):
				final followed = requireType(host.follow(requireType(t), false));
				switch [name, followed] {
					case ["getClass", VEnum(_, "TInst", _, [ref, _])] | ["getEnum", VEnum(_, "TEnum", _, [ref, _])]:
						dereference(vm, ref);
					default: throw ThrowSignal(VString(name == "getClass" ? "Class instance expected" : "Enum instance expected"));
				}
			case ["getType", [VString(path)]]: requireType(host.getType(path));
			case ["getModule", [VString(path)]]:
				final ts = host.getModule(path);
				vm.spend(ts.length);
				for (t in ts)
					requireType(t);
				VArray(ts);
			case ["resolveType", [ct, pos]]:
				reader.complexType(ct);
				requireType(host.resolveType(ct, unpackPosition(pos)));
			case ["typeof", [e]]:
				reader.expr(e);
				requireType(host.typeof(e));
			case ["follow" | "followWithAbstracts", [t] | [t, _]]:
				final once = flag(args[1]);
				requireType(name == "follow" ? host.follow(requireType(t), once) : host.followWithAbstracts(requireType(t), once));
			case ["unify", [a, b]]: VBool(host.unify(requireType(a), requireType(b)));
			case ["toComplexType", [t]]:
				final ct = host.toComplexType(requireType(t));
				if (ct != VNull)
					reader.complexType(ct);
				ct;
			case ["toString", [t]] if (tools): VString(host.typeToString(requireType(t)));
			case ["getLocalClass", []]:
				final ref = host.getLocalClass();
				if (!ref.match(VNull | VRef(_)))
					throw new Unsupported("Invalid local class reference");
				ref;
			case ["getLocalType" | "getExpectedType", []]:
				final t = name == "getLocalType" ? host.getLocalType() : host.getExpectedType();
				t == VNull ? VNull : requireType(t);
			case ["getLocalImports", []]:
				final imports = host.getLocalImports();
				vm.spend(imports.length);
				for (i in imports)
					reader.importExpr(i);
				VArray(imports);
			case ["getLocalVars", []]:
				final vars = host.getLocalVars();
				for (v in vars) {
					vm.spend(1);
					requireType(v);
				}
				VStringMap(vars);
			case ["defineType", [td] | [td, VNull | VString(_)]]:
				final dependency = switch (args[1] ?? VNull) {
					case VString(s): s;
					default: null;
				}
				reader.typeDefinition(td);
				host.defineType(td, dependency);
				VNull;
			case [
				"defineModule",
				[VString(path), VArray(ts)] | [VString(path), VArray(ts), _] | [VString(path), VArray(ts), _, _]
			]:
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
	return v != null && v != VNull && boolean(v);

private function array(v:Null<Value>):Null<Array<Value>> {
	if (v == null || v == VNull)
		return null;
	return switch v {
		case VArray(items): items;
		default: throw new Unsupported("Expected declaration array");
	}
}

private function dereference(vm:VM, ref:Value):Value {
	if (!ref.match(VRef(_)))
		throw new Unsupported("Expected type reference");
	return vm.call(read(vm, Field(ref, "get")), []);
}

/** Search the nearest declaration first. Count each edge and field even for
	a malformed cyclic superclass chain, without recursing on the host stack. */
private function findField(vm:VM, cls:Value, name:String, isStatic:Bool):Value {
	var current = cls;
	while (current != VNull) {
		vm.spend(1);
		final list = dereference(vm, read(vm, Field(current, isStatic ? "statics" : "fields")));
		switch list {
			case VArray(fields):
				for (f in fields) {
					vm.spend(1);
					if (MacroInterpOps.equal(read(vm, Field(f, "name")), VString(name)))
						return f;
				}
			default:
				throw new Unsupported("Expected class fields");
		}
		final parent = read(vm, Field(current, "superClass"));
		current = parent == VNull ? VNull : dereference(vm, read(vm, Field(parent, "t")));
	}
	return VNull;
}

/** Mutate the host's metadata, but never share entry or parameter objects
	with the caller. The syntax codecs copy in both directions. */
function metadata(vm:VM, access:haxe.macro.Type.MetaAccess, name:String, args:Array<Value>):Value {
	function entries(items:haxe.macro.Expr.Metadata):Value {
		vm.spend(items.length);
		final writer = new MacroInterpExprWriter();
		return VArray([for (item in items) writer.metadataEntry(item)]);
	}
	vm.spend(1);
	return switch [name, args] {
		case ["get", []]: entries(access.get());
		case ["add", [VString(key), VArray(params), pos]]:
			vm.spend(params.length);
			final reader = new MacroInterpExprReader(vm);
			final expressions = [for (p in params) reader.expr(p)];
			access.add(key, expressions, MacroInterpExprCodec.decodePosition(pos));
			VNull;
		case ["has", [VString(key)]]: VBool(access.has(key));
		case ["extract", [VString(key)]]: entries(access.extract(key));
		case ["remove", [VString(key)]]:
			access.remove(key);
			VNull;
		default: throw new Unsupported('Unsupported MetaAccess.$name call');
	}
}

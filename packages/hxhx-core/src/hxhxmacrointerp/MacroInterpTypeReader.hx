package hxhxmacrointerp;

import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpCompilerRef.CompilerIdentity;
import hxhxmacrointerp.MacroInterpTypedTools;
import hxhxmacrointerp.MacroInterpOps.boolean;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Decode structural parts afresh while verifying the kind of each opaque
	declaration. Reject a fabricated handle before entering the compiler. */
function decodeType(value:Value, depth:Int = 0):Type {
	if (depth > 80)
		throw new Unsupported("Cyclic or deeply nested macro type");
	function child(v:Value):Type
		return decodeType(v, depth + 1);
	MacroInterpTypeCodec.requireType(value);
	return switch value {
		case VEnum(_, "TFun", _, [VArray(args, _), result], _):
			TFun([
				for (a in args)
					{name: text(member(a, "name")), opt: boolean(member(a, "opt")), t: child(member(a, "t"))}
			], child(result));
		case VEnum(_, "TDynamic", _, [inner], _): TDynamic(inner.match(VNull) ? null : child(inner));
		case VEnum(_, "TLazy", _, [VBuiltin("TLazy" | "isolated-lazy:TLazy", force)], _):
			// A forced type is ordinary data. Only the compiler can supply
			// an unforced lazy handle to its native decoder.
			child(force([]));
		case VEnum(_, name, _, [ref, VArray(params, _)], _):
			final ts = [for (p in params) child(p)];
			switch [name, MacroInterpCompilerRef.resolve(ref)] {
				case ["TInst", ClassRef(c)]: TInst(c, ts);
				case ["TEnum", EnumRef(e)]: TEnum(e, ts);
				case ["TType", AliasRef(d)]: TType(d, ts);
				case ["TAbstract", AbstractRef(a)]: TAbstract(a, ts);
				default: throw new Unsupported("Mismatched type declaration");
			}
		case VEnum(_, name, _, [ref = VRef(projected)], _):
			switch [name, MacroInterpCompilerRef.resolve(ref)] {
				case ["TAnonymous", AnonRef(r)]: TAnonymous(r);
				case ["TAnonymous", MappedAnonRef(r)]:
					final mapped = items(member(projected.get(), "fields"));
					mappedAnonymous(r, [for (field in mapped) child(member(field, "type"))]);
				case ["TMono", MonoRef(r)]: TMono(r);
				default: throw new Unsupported("Mismatched type handle");
			}
		default: throw new Unsupported("Malformed compiler type");
	}
}

/** Standalone hosts receive fresh fields with the original metadata.
	Live references are mapped by the compiler and retain their own identity. */
private function mappedAnonymous(r:Ref<AnonType>, types:Array<Type>):Type {
	final original = r.get();
	if (types.length != original.fields.length)
		throw new Unsupported("Anonymous field count changed");
	final data:AnonType = {
		status: original.status,
		fields: [
			for (i => field in original.fields)
				{
					name: field.name,
					type: types[i],
					isPublic: field.isPublic,
					isExtern: field.isExtern,
					isFinal: field.isFinal,
					isAbstract: field.isAbstract,
					params: field.params.copy(),
					meta: field.meta,
					kind: field.kind,
					expr: field.expr,
					pos: field.pos,
					doc: field.doc,
					overloads: field.overloads
				}
		]
	};
	return TAnonymous({get: () -> data, toString: () -> r.toString()});
}

function text(v:Value):String
	return switch v {
		case VString(s): s;
		default: throw new Unsupported("Expected compiler name");
	}

function classRef(v:Value):Ref<ClassType>
	return switch MacroInterpCompilerRef.resolve(v) {
		case ClassRef(r): r;
		default: throw new Unsupported("Expected class handle");
	}

function fieldRef(v:Value):Ref<ClassField>
	return switch MacroInterpCompilerRef.resolve(v) {
		case FieldRef(r): r;
		default: throw new Unsupported("Expected field handle");
	}

function enumRef(v:Value):Ref<EnumType>
	return switch MacroInterpCompilerRef.resolve(v) {
		case EnumRef(r): r;
		default: throw new Unsupported("Expected enum handle");
	}

function decodeModule(v:Value):ModuleType
	return switch v {
		case VEnum("haxe.macro.ModuleType", name, i, [ref], _) if (Type.getEnumConstructs(ModuleType)[i] == name):
			switch [name, MacroInterpCompilerRef.resolve(ref)] {
				case ["TClassDecl", ClassRef(c)]: TClassDecl(c);
				case ["TEnumDecl", EnumRef(e)]: TEnumDecl(e);
				case ["TTypeDecl", AliasRef(d)]: TTypeDecl(d);
				case ["TAbstract", AbstractRef(a)]: TAbstract(a);
				default: throw new Unsupported("Mismatched module declaration");
			}
		default: throw new Unsupported("Invalid module declaration");
	}

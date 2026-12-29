package hxhx.macro;

import haxe.macro.Expr;
import haxe.macro.Type;
import hxhx.macro.MacroTypeServices.MacroConstructorScope;
import hxhxmacrohost.MacroTypeWire;
import hxhxmacrointerp.MacroInterpUnsupportedError;

/** The compiler represents a runtime abstract value by a synthetic handle.
	Haxe macros see a private typedef of its statics, including when it occurs
	inside Class<T>. Keep these refs in the issuing interpreter frame only. */
class HxhxMacroInterpTypeViews {
	final wire:MacroTypeWire;
	final aliases = new haxe.ds.ObjectMap<Ref<DefType>, Ref<AnonType>>();
	final statics = new haxe.ds.ObjectMap<Ref<AnonType>, Ref<AbstractType>>();

	public function new(wire:MacroTypeWire)
		this.wire = wire;

	/** Resolve only constructors which the speculative typer left open.
		A class imported later by a generated module is not in the caller's scope. */
	public function checkConstructor(e:Expr, scope:MacroConstructorScope):Void {
		switch e.expr {
			case EUntyped(_):
				return;
			case ENew(path, _):
				final module = path.pack.concat([path.name]).join(".");
				final name = path.sub == null || path.sub == path.name ? module : module + "." + path.sub;
				var parameter = false;
				for (p in scope.parameters)
					if (p.getName() == name)
						parameter = true;
				if (!parameter && scope.context.resolveTypeDeclaration(name) == null)
					throw new haxe.macro.Expr.Error("Type not found : " + name, e.pos);
				// Delegate nested type syntax to the same scoped resolver as Context.resolveType.
				if (path.params != null)
					for (arg in path.params)
						switch arg {
							case TPType(t): wire.resolveType(t, e.pos);
							case TPExpr(_):
						}
			default:
		}
		haxe.macro.ExprTools.iter(e, child -> checkConstructor(child, scope));
	}

	static function staticsRecord(owner:Ref<AbstractType>):AnonType {
		final fields:Array<ClassField> = [];
		return {fields: fields, status: AAbstractStatics(owner)};
	}

	static function aliasRecord(label:String, owner:Ref<AbstractType>, anon:Ref<AnonType>, meta:MetaAccess):DefType {
		final pack:Array<String> = [];
		final params:Array<TypeParameter> = [];
		final doc:Null<String> = null;
		final declaration = owner.get();
		return {
			name: label,
			pack: pack,
			module: declaration.module,
			pos: declaration.pos,
			doc: doc,
			meta: meta,
			params: params,
			isPrivate: true,
			isExtern: false,
			exclude: () -> throw new MacroInterpUnsupportedError("Cannot exclude abstract statics"),
			type: TAnonymous(anon)
		};
	}

	/** Register an ordinary typedef handle with a frame-local definition. The
		wire can carry a typedef reference but has no abstract-statics record.
		Reusing its handle table preserves nested type arguments through follow,
		stringification and unification without inventing a new protocol tag. */
	public function abstractValue(type:TyType):Int {
		final instance = type.getTypeArguments()[0];
		if (!instance.isPrimitive())
			throw new MacroTypeUnsupported("Unsupported abstract statics " + type.getDisplay());
		final owner = switch wire.getType(instance.getDisplay()) {
			case TAbstract(r, []): r;
			default: throw new MacroTypeUnsupported("Expected a core abstract");
		}
		final handle = MacroTypeHandles.issue("abstract-value:" + type.getSemanticKey(), AbstractValue(type));
		final definitions = @:privateAccess wire.defRefs;
		if (definitions.refForHandle(handle) != null)
			return handle;
		final label = type.getDisplay();
		final anon:Ref<AnonType> = {get: () -> staticsRecord(owner), toString: () -> "<anonymous>"};
		final meta = @:privateAccess wire.localMetaAccess();
		// Give the record a distinct token with the same semantic identity.
		// Otherwise an anonymous ref is serialized inline as an empty structure.
		final anonHandle = MacroTypeHandles.issue(null, AbstractStatics(TyType.abstractMeta(instance)));
		final canonicalAnon = @:privateAccess wire.anonRefs.remember(anon, anonHandle);
		final ref:Ref<DefType> = {
			toString: () -> label,
			get: () -> aliasRecord(label, owner, canonicalAnon, meta)
		};
		final canonicalRef = definitions.remember(ref, handle);
		aliases.set(canonicalRef, canonicalAnon);
		statics.set(canonicalAnon, owner);
		return handle;
	}

	/** A direct alias costs one step. A full follow can also reach the alias
		through a bound monomorph, a nullable wrapper, or another typedef. */
	public function follow(t:Type, once:Bool, abstracts:Bool):Type {
		final direct = staticsOf(t);
		if (direct != null)
			return direct;
		final result = abstracts ? wire.followWithAbstracts(t, once) : wire.follow(t, once);
		return once ? result : staticsOf(result) ?? result;
	}

	function staticsOf(t:Type):Null<Type> {
		switch t {
			case TType(ref, []):
				final anon = aliases.get(ref);
				if (anon != null)
					return TAnonymous(anon);
			case TAnonymous(ref) if (statics.exists(ref)):
				return t;
			default:
		}
		return null;
	}

	public function text(t:Type):String {
		switch t {
			case TAnonymous(ref):
				final owner = statics.get(ref);
				if (owner != null)
					return "{ AbstractStatics " + owner.toString() + " }";
			default:
		}
		return wire.toString(t);
	}
}

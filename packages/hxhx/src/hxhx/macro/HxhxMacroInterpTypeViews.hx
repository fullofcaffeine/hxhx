package hxhx.macro;

import haxe.macro.Expr;
import haxe.macro.Type;
import hxhxmacrohost.MacroTypeMetaAccess;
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
	public function checkConstructor(e:Expr, context:TyperContext):Void {
		switch e.expr {
			case ENew(path, _):
				final name = path.pack.concat([path.name]).join(".") + (path.sub == null ? "" : "." + path.sub);
				if (context.resolveTypeDeclaration(name) == null)
					throw new haxe.macro.Expr.Error("Type not found : " + name, e.pos);
			default:
		}
		haxe.macro.ExprTools.iter(e, child -> checkConstructor(child, context));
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
		final anon:Ref<AnonType> = {get: () -> {fields: [], status: AAbstractStatics(owner)}, toString: () -> "<anonymous>"};
		final state = new MacroTypeMetaAccess(null, -1, []);
		final meta:MetaAccess = {
			get: state.get,
			extract: state.extract,
			has: state.has,
			add: state.add,
			remove: state.remove
		};
		final ref:Ref<DefType> = {
			toString: () -> label,
			get: () -> {
				name: label,
				pack: [],
				module: owner.get().module,
				pos: owner.get().pos,
				doc: null,
				meta: meta,
				params: [],
				isPrivate: true,
				isExtern: false,
				exclude: () -> throw new MacroInterpUnsupportedError("Cannot exclude abstract statics"),
				type: TAnonymous(anon)
			}
		};
		aliases.set(ref, anon);
		statics.set(anon, owner);
		definitions.remember(ref, handle);
		return handle;
	}

	/** Following is shallow. Only a direct statics alias exposes its body.
		All other types go through the compiler's normal follow operation. */
	public function follow(t:Type, once:Bool, abstracts:Bool):Type {
		return switch t {
			case TType(ref, []) if (aliases.exists(ref)): TAnonymous(aliases.get(ref));
			case TAnonymous(ref) if (statics.exists(ref)): t;
			default: abstracts ? wire.followWithAbstracts(t, once) : wire.follow(t, once);
		}
	}

	public function text(t:Type):String {
		return switch t {
			case TAnonymous(ref) if (statics.exists(ref)): "{ AbstractStatics " + statics.get(ref).toString() + " }";
			default: wire.toString(t);
		}
	}
}

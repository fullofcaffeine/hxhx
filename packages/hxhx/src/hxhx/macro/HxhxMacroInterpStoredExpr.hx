package hxhx.macro;

import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypedExprTools;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroTypeWire;
import hxhxmacrohost.MacroTypeRefHandles;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;

/** Keep the compiler's semantic types behind stored syntax handles. A wire
	ref from the saving call would be stale in the next macro. Reuse the
	type codecs to issue fresh refs without retyping the original syntax
	under a different local scope. */
@:access(hxhxmacrohost.MacroTypeWire)
class HxhxMacroInterpStoredExpr {
	final declarations = new Map<Int, MacroTypeEntry>();
	final original:TypedExpr;
	final origin:MacroTypeWire;
	final types:Array<Type> = [];
	final semanticTypes:Array<TyType> = [];

	public function new(expr:TypedExpr, wire:MacroTypeWire, owner:MacroTypeServices) {
		original = expr;
		origin = wire;
		project(wire, t -> {
			if (!types.contains(t)) {
				final writer = MacroContextWire.response();
				wire.type(writer, t);
				final reader = MacroContextWire.value(writer.toString());
				final semantic = @:privateAccess owner.importType(reader);
				reader.finish();
				types.push(t);
				semanticTypes.push(semantic);
			}
			return t;
		});
	}

	public function read(wire:MacroTypeWire, owner:MacroTypeServices):TypedExpr {
		if (origin == wire)
			return original;
		final rebound = [
			for (semantic in semanticTypes) {
				final response = @:privateAccess owner.respond(semantic);
				final reader = MacroContextWire.value(response);
				final t = wire.readType(reader);
				reader.finish();
				t;
			}
		];
		return project(wire, t -> rebound[types.indexOf(t)]);
	}

	/** Bare declarations, unlike expression types, can name implementation
		classes or unapplied abstracts. Save the exact compiler entry while it
		is valid and decode a new handle with the destination wire. */
	function project(wire:MacroTypeWire, convert:Type->Type):TypedExpr {
		final issued = new Map<Int, Int>();
		function declaration<T>(r:Ref<T>, source:MacroTypeRefHandles<T>, decode:MacroSyntaxWireReader->Ref<T>):Ref<T> {
			final id = source.handleOf(r);
			if (origin == wire) {
				declarations.set(id, MacroTypeHandles.get(id));
				return r;
			}
			if (!issued.exists(id))
				issued.set(id, MacroTypeHandles.issue(null, declarations.get(id)));
			final writer = MacroContextWire.response();
			writer.int(issued.get(id));
			writer.string(r.toString());
			final reader = MacroContextWire.value(writer.toString());
			final result = decode(reader);
			reader.finish();
			return result;
		}
		function cls(r:Ref<ClassType>):Ref<ClassType>
			return declaration(r, origin.classRefs, wire.classRef);
		function enumeration(r:Ref<EnumType>):Ref<EnumType>
			return declaration(r, origin.enumRefs, wire.enumRef);
		function module(m:ModuleType):ModuleType
			return switch m {
				case TClassDecl(c): TClassDecl(cls(c));
				case TEnumDecl(e): TEnumDecl(enumeration(e));
				case TTypeDecl(d): TTypeDecl(declaration(d, origin.defRefs, wire.defRef));
				case TAbstract(a): TAbstract(declaration(a, origin.abstractRefs, wire.abstractRef));
			}
		function parameters(params:Array<TypeParameter>):Array<TypeParameter>
			return [
				for (p in params)
					{name: p.name, t: convert(p.t), defaultType: p.defaultType == null ? null : convert(p.defaultType)}
			];
		function constructor(f:EnumField):EnumField
			return {
				name: f.name,
				type: convert(f.type),
				params: parameters(f.params),
				index: f.index,
				pos: f.pos,
				meta: f.meta,
				doc: f.doc
			};

		function field(ref:Ref<ClassField>, ?owner:Ref<ClassType>, statics:Bool = false):Ref<ClassField> {
			final f = ref.get();
			// Method bodies and overload lists have their own delayed handles.
			// Read them from the current declaration only if the macro asks.
			function current():ClassField {
				var c = owner?.get();
				while (c != null) {
					for (candidate in (statics ? c.statics : c.fields).get())
						if (candidate.name == f.name)
							return candidate;
					c = c.superClass?.t.get();
				}
				// Structural fields have no delayed compiler body.
				return f;
			}
			final copy:ClassField = {
				name: f.name,
				type: convert(f.type),
				params: parameters(f.params),
				kind: f.kind,
				pos: f.pos,
				doc: f.doc,
				meta: f.meta,
				isPublic: f.isPublic,
				isFinal: f.isFinal,
				isExtern: f.isExtern,
				isAbstract: f.isAbstract,
				expr: () -> current().expr(),
				overloads: {
					get: () -> current().overloads.get(),
					toString: f.overloads.toString
				}
			};
			return {get: () -> copy, toString: ref.toString};
		}
		function access(fa:FieldAccess):FieldAccess
			return switch fa {
				case FInstance(c, params, f):
					final owner = cls(c);
					FInstance(owner, [for (p in params) convert(p)], field(f, owner));
				case FStatic(c, f):
					final owner = cls(c);
					FStatic(owner, field(f, owner, true));
				case FAnon(f): FAnon(field(f));
				case FClosure(c, f):
					final owner = c == null ? null : {c: cls(c.c), params: [for (p in c.params) convert(p)]};
					FClosure(owner, field(f, owner?.c));
				case FEnum(e, f): FEnum(enumeration(e), constructor(f));
				case FDynamic(_): fa;
			}

		final locals = new Map<Int, TVar>();
		var visit:TypedExpr->TypedExpr = null;
		function variable(v:TVar):TVar {
			if (!locals.exists(v.id)) {
				final extra:Null<{params:Array<TypeParameter>, expr:Null<TypedExpr>}> = v.extra == null ? null : {
					params: parameters(v.extra.params),
					expr: null
				};
				locals.set(v.id, {
					id: v.id,
					name: v.name,
					t: convert(v.t),
					capture: v.capture,
					extra: extra,
					meta: v.meta,
					isStatic: v.isStatic
				});
				if (extra != null && v.extra.expr != null)
					extra.expr = visit(v.extra.expr);
			}
			return locals.get(v.id);
		}
		// mapWithType leaves declaration refs, default expressions and even
		// the contents of TParenthesis untouched in Haxe 4.3.7.
		visit = e -> {
			final def:TypedExprDef = switch e.expr {
				case TParenthesis(child): TParenthesis(visit(child));
				case TNew(c, params, args): TNew(cls(c), [for (p in params) convert(p)], [for (arg in args) visit(arg)]);
				case TTypeExpr(m): TTypeExpr(module(m));
				case TCast(child, m): TCast(visit(child), m == null ? null : module(m));
				case TField(child, fa): TField(visit(child), access(fa));
				case TEnumParameter(child, ef, i): TEnumParameter(visit(child), constructor(ef), i);
				case TFunction(fn):
					TFunction({
						args: [
							for (a in fn.args)
								{v: variable(a.v), value: a.value == null ? null : visit(a.value)}
						],
						t: convert(fn.t),
						expr: visit(fn.expr)
					});
				default: return TypedExprTools.mapWithType(e, visit, convert, variable);
			};
			return {expr: def, pos: e.pos, t: convert(e.t)};
		};
		return visit(original);
	}
}

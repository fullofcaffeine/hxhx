package haxe.macro;

import haxe.macro.Type;

/**
	hxhx's `haxe.macro.TypeTools` for project-macro plugins (`haxe_ocaml-0r5ua`, `haxe_ocaml-vg9v1`).

	Why
	- Upstream's `TypeTools` depends on `Context.load(...)` for `toString`, `unify`, and
	  `applyTypeParameters` (`std/haxe/macro/TypeTools.hx`), which only exists in the macro
	  interpreter, and pulls in `Lambda` helpers that are outside the native plugin surface.
	- Putting this reduced, repo-authored class in `packages/hxhx-core/macro_plugin_std` ahead of
	  the standard library matches `Context.hx` and `MacroStringTools.hx`: every method declared
	  here compiles natively and matches upstream Haxe 4.3.7 behavior, while any macro calling an
	  unimplemented `TypeTools` helper fails at plugin compile time instead of falling through to
	  the interpreter-only stdlib implementation or returning `null`.

	What
	- `toString(t)`: asks the compiler host (`type.toString` via `Context.types`) to format `t`
	  using upstream's `s_type` layout (`hxhx.macro.MacroTypeText`).
	- `toComplexType(t)`: delegates to `Context.toComplexType` (`type.toComplexType`).
	- `follow(t, ?once)`: delegates to `Context.follow`.
	- `getClass(t)` / `getEnum(t)`: extracts the referenced `ClassType` / `EnumType`, or throws
	  upstream's `"Class instance expected"` / `"Enum instance expected"` message.
	- `applyTypeParameters(t, typeParameters, concreteTypes)`: recursively substitutes occurrences
	  of `typeParameters` in `t` with `concreteTypes` using upstream Haxe 4.3.7 semantics, without
	  binding or constructing `TLazy` so Stage3 OCaml plugins compile cleanly.
**/
class TypeTools {
	/** Format `t` using the compiler's type printer (`type.toString` host request). */
	public static function toString(t:Type):String
		return Context.types.toString(t);

	/** Convert `t` into a `ComplexType` via `Context.toComplexType`. */
	public static function toComplexType(t:Null<Type>):Null<haxe.macro.Expr.ComplexType>
		return Context.toComplexType(t);

	/** Resolve monomorphs, typedefs, and `Null<T>` via `Context.follow`. */
	public static function follow(t:Type, ?once:Bool):Type
		return Context.follow(t, once);

	/**
		Follow `t` and return the `ClassType` of a `TInst`, `null` when `t == null`, or throw
		`"Class instance expected"`.
	**/
	public static function getClass(t:Type):ClassType {
		if (t == null)
			return null;
		final followed = Context.follow(t, false);
		return switch followed {
			case TInst(c, _): c.get();
			case _: throw "Class instance expected";
		};
	}

	/**
		Follow `t` and return the `EnumType` of a `TEnum`, `null` when `t == null`, or throw
		`"Enum instance expected"`.
	**/
	public static function getEnum(t:Type):EnumType {
		if (t == null)
			return null;
		final followed = Context.follow(t, false);
		return switch followed {
			case TEnum(e, _): e.get();
			case _: throw "Enum instance expected";
		};
	}

	/**
		Substitute occurrences of `typeParameters` in `t` with the corresponding entries of
		`concreteTypes`, matching upstream Haxe 4.3.7's `TypeTools.applyTypeParameters`.

		- Throws upstream's `"Incompatible arguments: <N> type parameters and <M> concrete types"`
		  when `typeParameters.length != concreteTypes.length`.
		- Returns `t` unchanged when `typeParameters.length == 0` or `t == null`.
		- Performs simultaneous substitution across `TMono`, `TEnum`, `TInst`, `TType`, `TFun`,
		  `TAnonymous`, `TDynamic`, `TLazy`, and `TAbstract`.
		- Bound `TMono` values are unwrapped and substituted (matching upstream); unbound `TMono`
		  values stay unchanged.
		- `TLazy(_)` is matched with a wildcard and returned unchanged because the Stage3 OCaml
		  enum representation forbids binding or constructing `TLazy`'s function payload, and the
		  compiler forces lazy types before sending them to plugins.
	**/
	public static function applyTypeParameters(t:Type, typeParameters:Array<TypeParameter>, concreteTypes:Array<Type>):Type {
		if (typeParameters.length != concreteTypes.length) {
			final message:String = "Incompatible arguments: " + typeParameters.length + " type parameters and " + concreteTypes.length + " concrete types";
			throw message;
		}
		if (typeParameters.length == 0 || t == null)
			return t;
		return new TypeParameterSubstitution(typeParameters, concreteTypes).apply(t);
	}
}

/**
	One simultaneous type-parameter substitution pass for `TypeTools.applyTypeParameters`.

	Why
	- Upstream performs `applyTypeParameters` inside the compiler via `Context.load("apply_params", 3)`,
	  which does not exist in native project-macro plugins.
	- Matching checks physical `Ref<ClassType>` identity first and then `KTypeParameter` owner identity
	  (`pack`, `name`, `module`), so same-name type parameters from different declarations (for example
	  `First<T>` vs `Second<T>`, or a method type parameter shadowing a class type parameter) are not
	  conflated.

	How
	- Stores active parameter refs and replacements in parallel arrays (avoiding `Map` abstract
	  conversion differences in Stage3 plugins and avoiding nullable array elements).
	- Lazily fetches parameter `ClassType` records only when a `TInst(cl, [])` is a `KTypeParameter`
	  that did not already match by physical `Ref` identity.
	- Saves and restores `didChange` around every compound node so unchanged subtrees (in particular
	  unchanged `TAnonymous` records) retain their original compiler-issued `Ref` handles.
	- Uses statement `switch` with per-variant helpers to keep Stage3 OCaml emission small and fast.
**/
private class TypeParameterSubstitution {
	final paramRefs:Array<Ref<ClassType>>;
	final paramConcretes:Array<Type>;
	final paramClasses:Array<ClassType>;
	var classesLoaded:Bool = false;
	var didChange:Bool = false;

	public function new(typeParameters:Array<TypeParameter>, concreteTypes:Array<Type>) {
		paramRefs = [];
		paramConcretes = [];
		paramClasses = [];
		for (index in 0...typeParameters.length) {
			final parameter = typeParameters[index];
			if (parameter == null || parameter.t == null)
				continue;
			switch parameter.t {
				case TInst(ref, _):
					paramRefs.push(ref);
					paramConcretes.push(concreteTypes[index]);
				case _:
			}
		}
	}

	public function apply(t:Type):Type {
		if (t == null || paramRefs.length == 0)
			return t;
		switch t {
			case TMono(tm):
				return applyMono(t, tm);
			case TEnum(en, params):
				return applyEnum(t, en, params);
			case TInst(cl, params):
				return applyInst(t, cl, params);
			case TType(td, params):
				return applyDef(t, td, params);
			case TAbstract(ab, params):
				return applyAbstract(t, ab, params);
			case TFun(args, ret):
				return applyFun(t, args, ret);
			case TAnonymous(an):
				return applyAnonymous(t, an);
			case TDynamic(inner):
				return applyDynamic(t, inner);
			case TLazy(_):
				return t;
		}
	}

	function applyMono(original:Type, tm:Ref<Null<Type>>):Type {
		if (tm == null)
			return original;
		final bound:Null<Type> = tm.get();
		if (bound == null)
			return original;
		didChange = true;
		return apply(bound);
	}

	function applyEnum(original:Type, en:Ref<EnumType>, params:Array<Type>):Type {
		if (params.length == 0)
			return original;
		final outerChanged = didChange;
		didChange = false;
		final mapped = applyList(params);
		final nodeChanged = didChange;
		didChange = outerChanged || nodeChanged;
		return nodeChanged ? TEnum(en, mapped) : original;
	}

	function applyInst(original:Type, cl:Ref<ClassType>, params:Array<Type>):Type {
		if (params.length == 0)
			return substituteParameter(original, cl);
		final outerChanged = didChange;
		didChange = false;
		final mapped = applyList(params);
		final nodeChanged = didChange;
		didChange = outerChanged || nodeChanged;
		return nodeChanged ? TInst(cl, mapped) : original;
	}

	function applyDef(original:Type, td:Ref<DefType>, params:Array<Type>):Type {
		if (params.length == 0)
			return original;
		final outerChanged = didChange;
		didChange = false;
		final mapped = applyList(params);
		final nodeChanged = didChange;
		didChange = outerChanged || nodeChanged;
		return nodeChanged ? TType(td, mapped) : original;
	}

	function applyAbstract(original:Type, ab:Ref<AbstractType>, params:Array<Type>):Type {
		if (params.length == 0)
			return original;
		final outerChanged = didChange;
		didChange = false;
		final mapped = applyList(params);
		final nodeChanged = didChange;
		didChange = outerChanged || nodeChanged;
		return nodeChanged ? TAbstract(ab, mapped) : original;
	}

	function applyFun(original:Type, args:Array<{name:String, opt:Bool, t:Type}>, ret:Type):Type {
		final outerChanged = didChange;
		didChange = false;
		final mappedArgs:Array<{name:String, opt:Bool, t:Type}> = [];
		for (arg in args) {
			final mappedArgType = apply(arg.t);
			final entry:{name:String, opt:Bool, t:Type} = {name: arg.name, opt: arg.opt, t: mappedArgType};
			mappedArgs.push(entry);
		}
		final mappedRet = apply(ret);
		final nodeChanged = didChange;
		didChange = outerChanged || nodeChanged;
		return nodeChanged ? TFun(mappedArgs, mappedRet) : original;
	}

	function applyAnonymous(original:Type, an:Ref<AnonType>):Type {
		final outerChanged = didChange;
		didChange = false;
		final source = an.get();
		final mappedFields:Array<ClassField> = [];
		for (field in source.fields) {
			final mappedFieldType = apply(field.type);
			final mappedField:ClassField = {
				name: field.name,
				type: mappedFieldType,
				isPublic: field.isPublic,
				isExtern: field.isExtern,
				isFinal: field.isFinal,
				isAbstract: field.isAbstract,
				params: field.params,
				meta: field.meta,
				kind: field.kind,
				expr: field.expr,
				pos: field.pos,
				doc: field.doc,
				overloads: field.overloads
			};
			mappedFields.push(mappedField);
		}
		final nodeChanged = didChange;
		didChange = outerChanged || nodeChanged;
		if (!nodeChanged)
			return original;
		final updated:AnonType = {fields: mappedFields, status: source.status};
		return TAnonymous(localAnonRef(updated, an.toString()));
	}

	function applyDynamic(original:Type, inner:Null<Type>):Type {
		if (inner == null)
			return original;
		final outerChanged = didChange;
		didChange = false;
		final mapped = apply(inner);
		final nodeChanged = didChange;
		didChange = outerChanged || nodeChanged;
		return nodeChanged ? TDynamic(mapped) : original;
	}

	function applyList(types:Array<Type>):Array<Type> {
		final out:Array<Type> = [];
		for (item in types)
			out.push(apply(item));
		return out;
	}

	function substituteParameter(original:Type, candidate:Ref<ClassType>):Type {
		for (index in 0...paramRefs.length) {
			if (paramRefs[index] == candidate) {
				didChange = true;
				return paramConcretes[index];
			}
		}
		final cls = candidate.get();
		if (!isTypeParameterKind(cls.kind))
			return original;
		ensureParamClasses();
		for (index in 0...paramClasses.length) {
			final target = paramClasses[index];
			if (isTypeParameterKind(target.kind) && sameTypeParameter(cls, target)) {
				didChange = true;
				return paramConcretes[index];
			}
		}
		return original;
	}

	static function isTypeParameterKind(kind:ClassKind):Bool {
		switch kind {
			case KTypeParameter(_):
				return true;
			case _:
				return false;
		}
	}

	function ensureParamClasses():Void {
		if (classesLoaded)
			return;
		classesLoaded = true;
		for (ref in paramRefs)
			paramClasses.push(ref.get());
	}

	static function sameTypeParameter(left:ClassType, right:ClassType):Bool {
		if (left.name != right.name || left.module != right.module)
			return false;
		if (left.pack.length != right.pack.length)
			return false;
		for (index in 0...left.pack.length)
			if (left.pack[index] != right.pack[index])
				return false;
		return true;
	}

	static function localAnonRef(value:AnonType, label:String):Ref<AnonType> {
		final ref:Ref<AnonType> = {get: () -> value, toString: () -> label};
		return ref;
	}
}

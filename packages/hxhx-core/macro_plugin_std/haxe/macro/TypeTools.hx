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
	- `followWithAbstracts(t, ?once)`: delegates to `Context.followWithAbstracts`.
	- `unify(t1, t2)`: delegates to `Context.unify`.
	- `getClass(t)` / `getEnum(t)`: extracts the referenced `ClassType` / `EnumType`, or throws
	  upstream's `"Class instance expected"` / `"Enum instance expected"` message.
	- `applyTypeParameters(t, typeParameters, concreteTypes)`: recursively substitutes occurrences
	  of `typeParameters` in `t` with `concreteTypes` using upstream Haxe 4.3.7 semantics,
	  including forcing `TLazy` thunks with null and cycle protection.
	- `map(t, f)`: pure-Haxe shallow subtype mapper matching upstream Haxe 4.3.7 across `TMono`,
	  `TEnum`, `TInst`, `TType`, `TAbstract`, `TFun`, `TDynamic`, `TAnonymous`, and `TLazy`
	  (forcing `TLazy(ft)` once and passing the resolved type to `f`).
	- `iter(t, visit)`: pure-Haxe shallow subtype visitor matching upstream Haxe 4.3.7 in
	  declaration order.
**/
class TypeTools {
	/** Visit immediate child types in declaration order. Reflaxe owns recursion. */
	public static function iter(t:Type, visit:Type->Void):Void {
		switch (t) {
			case TFun(args, result):
				for (arg in args)
					visit(arg.t);
				visit(result);
			case TAnonymous(ref):
				for (field in ref.get().fields)
					visit(field.type);
			case TEnum(_, params) | TInst(_, params) | TType(_, params) | TAbstract(_, params):
				for (param in params)
					visit(param);
			case TMono(ref):
				final bound = ref.get();
				if (bound != null)
					visit(bound);
			case TLazy(resolve):
				visit(resolve());
			case TDynamic(inner):
				if (inner != t)
					visit(inner);
		}
	}

	/** Format `t` using the compiler's type printer (`type.toString` host request). */
	public static function toString(t:Type):String {
		#if reflaxe_host
		// A local graph has no native handles to send over the plugin wire.
		final hooks = ContextHost.hooks;
		if (hooks != null)
			return hooks.typeToString(t);
		#end
		return Context.types.toString(t);
	}

	/** Convert `t` into a `ComplexType` via `Context.toComplexType`. */
	public static function toComplexType(t:Null<Type>):Null<haxe.macro.Expr.ComplexType>
		return Context.toComplexType(t);

	/** Resolve monomorphs, typedefs, and `Null<T>` via `Context.follow`. */
	public static function follow(t:Type, ?once:Bool):Type
		return Context.follow(t, once);

	/** Resolve monomorphs, typedefs, `Null<T>`, and non-`@:coreType` abstracts via `Context.followWithAbstracts`. */
	public static function followWithAbstracts(t:Type, ?once:Bool = false):Type
		return Context.followWithAbstracts(t, once);

	/** Return whether `t1` unifies with `t2` via `Context.unify`. */
	public static function unify(t1:Type, t2:Type):Bool
		return Context.unify(t1, t2);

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
		- Bound `TMono` and `TLazy` values are unwrapped and substituted (matching upstream);
		  unbound `TMono` values and null/cyclic `TLazy` thunks stay unchanged.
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

	/**
		Transform the direct subtypes of `t` by applying `f` to each immediate component type.

		Why this lives in `macro_plugin_std`
		- Macro code passes a plugin-side closure `f:Type->Type` (for example calling `Context.getType`
		  while rewriting anonymous fields), so mapping must execute inside the plugin rather than
		  through an interpreter `Context.load("map_anon_ref", 2)` call.
		- `TLazy(ft)`: forces `ft()` once and applies `f` to the resolved type, matching upstream
		  Haxe 4.3.7 (`std/haxe/macro/TypeTools.map`).

		Behavior and invariants
		- Returns `null` when `t == null`.
		- `TMono`: returns `t` unchanged when unbound; returns `f(bound)` when bound.
		- `TEnum`, `TInst`, `TType`, `TAbstract`: applies `f` to each type parameter in order; keeps
		  `t` unchanged when there are no parameters or every mapped parameter is identical (`==`).
		- `TFun`: applies `f` to each argument type in order and then to the return type, preserving
		  argument names and optionality; keeps `t` unchanged when nothing changed.
		- `TDynamic`: returns `t` unchanged when untyped (`TDynamic(null)`) or self-referential;
		  otherwise maps the inner type and reconstructs `TDynamic(mapped)` if it changed.
		- `TAnonymous`: builds a fresh `Ref<AnonType>` (`{get: () -> mappedAnon, toString: anonRef.toString}`)
		  preserving `status` and copying every `ClassField` with `type: f(field.type)` so compiler
		  refs are never mutated. Acyclic plugin-constructed `TAnonymous` values also round-trip back
		  over `MacroTypeWire` via inline `TAnonymousInline` encoding.
		- `TLazy(ft)`: forces `ft()` and returns `f(ft())` (`null` if `ft()` resolves to `null`).
	**/
	public static function map(t:Type, f:Type->Type):Type {
		if (t == null)
			return null;
		final value:Type = t;
		return switch value {
			case TMono(monoRef):
				final bound = monoRef.get();
				bound == null ? t : f(bound);
			case TEnum(enumRef, params):
				final mapped = mapTypeList(params, f);
				mapped == null ? t : TEnum(enumRef, mapped);
			case TInst(classRef, params):
				final mapped = mapTypeList(params, f);
				mapped == null ? t : TInst(classRef, mapped);
			case TType(defRef, params):
				final mapped = mapTypeList(params, f);
				mapped == null ? t : TType(defRef, mapped);
			case TAbstract(abstractRef, params):
				final mapped = mapTypeList(params, f);
				mapped == null ? t : TAbstract(abstractRef, mapped);
			case TFun(args, ret):
				var changed = false;
				final mappedArgs:Array<{name:String, opt:Bool, t:Type}> = [];
				for (arg in args) {
					final mappedArgType = f(arg.t);
					if (mappedArgType != arg.t)
						changed = true;
					final mappedArg:{name:String, opt:Bool, t:Type} = {
						name: arg.name,
						opt: arg.opt,
						t: mappedArgType
					};
					mappedArgs.push(mappedArg);
				}
				final mappedRet = f(ret);
				if (mappedRet != ret)
					changed = true;
				changed ? TFun(mappedArgs, mappedRet) : t;
			case TAnonymous(anonRef):
				final original = anonRef.get();
				final mappedFields:Array<ClassField> = [];
				for (field in original.fields) {
					final mappedField:ClassField = {
						name: field.name,
						type: f(field.type),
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
				final mappedAnon:AnonType = {fields: mappedFields, status: original.status};
				final mappedRef:Ref<AnonType> = {get: () -> mappedAnon, toString: anonRef.toString};
				TAnonymous(mappedRef);
			case TDynamic(inner):
				if (inner == null || inner == t) {
					t;
				} else {
					final mapped = f(inner);
					mapped == inner ? t : TDynamic(mapped);
				}
			case TLazy(ft):
				if (ft == null)
					throw "Invalid null TLazy resolver";
				final resolved = ft();
				resolved == null ? null : f(resolved);
		};
	}

	/**
		Apply `f` to every element of `params` in order, returning `null` when `params` is empty or
		every mapped element is identical (`==`) to its input.
	**/
	static function mapTypeList(params:Array<Type>, f:Type->Type):Null<Array<Type>> {
		if (params.length == 0)
			return null;
		var changed = false;
		final out:Array<Type> = [];
		for (item in params) {
			final mapped = f(item);
			if (mapped != item)
				changed = true;
			out.push(mapped);
		}
		return changed ? out : null;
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
	- Tracks active `TMono`, `TLazy`, and `TAnonymous` entries to terminate cleanly on cyclic type
	  graphs, tying back substituted `TAnonymous` cycles through `AnonTieSlot`.
	- Uses statement `switch` with per-variant helpers to keep Stage3 OCaml emission small and fast.
**/
private class TypeParameterSubstitution {
	static inline final MAX_LAZY_DEPTH = 64;

	final paramRefs:Array<Ref<ClassType>>;
	final paramConcretes:Array<Type>;
	final paramClasses:Array<ClassType>;
	final activeMonoRefs:Array<Ref<Null<Type>>>;
	final activeLazy:Array<Void->Type>;
	final activeAnonRefs:Array<Ref<AnonType>>;
	final activeAnonPlaceholders:Array<Type>;
	var classesLoaded:Bool = false;
	var lazyDepth:Int = 0;
	var didChange:Bool = false;

	public function new(typeParameters:Array<TypeParameter>, concreteTypes:Array<Type>) {
		paramRefs = [];
		paramConcretes = [];
		paramClasses = [];
		activeMonoRefs = [];
		activeLazy = [];
		activeAnonRefs = [];
		activeAnonPlaceholders = [];
		for (index in 0...typeParameters.length) {
			final parameter = typeParameters[index];
			if (parameter == null || parameter.t == null)
				continue;
			switch parameter.t {
				case TInst(paramRef, _):
					paramRefs.push(paramRef);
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
			case TLazy(ft):
				return applyLazy(t, ft);
		}
	}

	function applyLazy(original:Type, ft:Void->Type):Type {
		if (ft == null || hasLazy(ft) || lazyDepth >= MAX_LAZY_DEPTH)
			return original;
		activeLazy.push(ft);
		lazyDepth++;
		final resolved = ft();
		if (resolved == null) {
			lazyDepth--;
			activeLazy.pop();
			return original;
		}
		didChange = true;
		final mapped = apply(resolved);
		lazyDepth--;
		activeLazy.pop();
		return mapped;
	}

	function hasLazy(candidate:Void->Type):Bool {
		for (seen in activeLazy)
			if (seen == candidate)
				return true;
		return false;
	}

	function applyMono(original:Type, tm:Ref<Null<Type>>):Type {
		if (tm == null || hasMonoRef(tm))
			return original;
		activeMonoRefs.push(tm);
		final bound:Null<Type> = tm.get();
		if (bound == null) {
			activeMonoRefs.pop();
			return original;
		}
		didChange = true;
		final mapped = apply(bound);
		activeMonoRefs.pop();
		return mapped;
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
		final activeIndex = findAnonRef(an);
		if (activeIndex >= 0)
			return activeAnonPlaceholders[activeIndex];
		final outerChanged = didChange;
		didChange = false;
		final source = an.get();
		final slot = new AnonTieSlot(source);
		final placeholder = TAnonymous(slotAnonRef(slot, an.toString()));
		activeAnonRefs.push(an);
		activeAnonPlaceholders.push(placeholder);
		final mappedFields:Array<ClassField> = [];
		for (field in source.fields)
			mappedFields.push(applyClassField(field));
		final mappedStatus = applyAnonStatus(source.status);
		activeAnonRefs.pop();
		activeAnonPlaceholders.pop();
		final nodeChanged = didChange;
		didChange = outerChanged || nodeChanged;
		if (!nodeChanged)
			return original;
		final updated:AnonType = {fields: mappedFields, status: mappedStatus};
		slot.set(updated);
		return placeholder;
	}

	function applyClassField(field:ClassField):ClassField {
		final mappedFieldType = apply(field.type);
		final mappedParams = applyTypeParamList(field.params);
		final mappedOverloads = applyOverloads(field.overloads);
		final mappedField:ClassField = {
			name: field.name,
			type: mappedFieldType,
			isPublic: field.isPublic,
			isExtern: field.isExtern,
			isFinal: field.isFinal,
			isAbstract: field.isAbstract,
			params: mappedParams,
			meta: field.meta,
			kind: field.kind,
			expr: field.expr,
			pos: field.pos,
			doc: field.doc,
			overloads: mappedOverloads
		};
		return mappedField;
	}

	function applyTypeParamList(params:Array<TypeParameter>):Array<TypeParameter> {
		if (params == null || params.length == 0)
			return params;
		final outerChanged = didChange;
		didChange = false;
		final mapped:Array<TypeParameter> = [];
		for (param in params) {
			final mappedDefault:Null<Type> = param.defaultType == null ? null : apply(param.defaultType);
			final entry:TypeParameter = {name: param.name, t: param.t, defaultType: mappedDefault};
			mapped.push(entry);
		}
		final paramsChanged = didChange;
		didChange = outerChanged || paramsChanged;
		return paramsChanged ? mapped : params;
	}

	function applyOverloads(overloadsRef:Ref<Array<ClassField>>):Ref<Array<ClassField>> {
		if (overloadsRef == null)
			return null;
		final overloads = overloadsRef.get();
		if (overloads == null || overloads.length == 0)
			return overloadsRef;
		final outerChanged = didChange;
		didChange = false;
		final mapped:Array<ClassField> = [];
		for (entry in overloads)
			mapped.push(applyClassField(entry));
		final overloadsChanged = didChange;
		didChange = outerChanged || overloadsChanged;
		return overloadsChanged ? localFieldsRef(mapped, overloadsRef.toString()) : overloadsRef;
	}

	function applyAnonStatus(status:AnonStatus):AnonStatus {
		switch status {
			case AExtend(tlRef):
				final outerChanged = didChange;
				didChange = false;
				final mapped = applyList(tlRef.get());
				final statusChanged = didChange;
				didChange = outerChanged || statusChanged;
				return statusChanged ? AExtend(localTypesRef(mapped, tlRef.toString())) : status;
			case _:
				return status;
		}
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

	function hasMonoRef(candidate:Ref<Null<Type>>):Bool {
		for (seen in activeMonoRefs)
			if (seen == candidate)
				return true;
		return false;
	}

	function findAnonRef(candidate:Ref<AnonType>):Int {
		for (index in 0...activeAnonRefs.length)
			if (activeAnonRefs[index] == candidate)
				return index;
		return -1;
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
		for (paramRef in paramRefs)
			paramClasses.push(paramRef.get());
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

	static function slotAnonRef(slot:AnonTieSlot, label:String):Ref<AnonType> {
		final anonRef:Ref<AnonType> = {get: slot.get, toString: () -> label};
		return anonRef;
	}

	static function localTypesRef(values:Array<Type>, label:String):Ref<Array<Type>> {
		final typesRef:Ref<Array<Type>> = {get: () -> values, toString: () -> label};
		return typesRef;
	}

	static function localFieldsRef(values:Array<ClassField>, label:String):Ref<Array<ClassField>> {
		final fieldsRef:Ref<Array<ClassField>> = {get: () -> values, toString: () -> label};
		return fieldsRef;
	}
}

/** Mutable cell used to tie back cyclic substituted `AnonType` graphs without block-bodied closures. */
private class AnonTieSlot {
	var target:AnonType;

	public function new(initial:AnonType) {
		target = initial;
	}

	public function set(next:AnonType):Void {
		target = next;
	}

	public function get():AnonType
		return target;
}

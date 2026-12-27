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
	  (preserving an unchanged lazy wrapper).
	- `iter(t, f)`: pure-Haxe shallow subtype visitor matching upstream Haxe 4.3.7 in
	  declaration order.
	- `findField(c, name, ?isStatic)` and `toModuleType(t)`: superclass-chain lookup and
	  module-declaration extraction matching upstream Haxe 4.3.7.
**/
class TypeTools {
	/**
		Visit just one level, in parameter, argument or field order. Callers can
		recurse in the callback. Bare TDynamic passes its null payload too.
	**/
	public static function iter(t:Type, f:Type->Void):Void {
		switch t {
			case TFun(args, ret):
				for (arg in args)
					f(arg.t);
				f(ret);
			case TAnonymous(ref):
				for (field in ref.get().fields)
					f(field.type);
			case TEnum(_, params) | TInst(_, params) | TType(_, params) | TAbstract(_, params):
				for (param in params)
					f(param);
			case TMono(ref):
				final bound = ref.get();
				if (bound != null)
					f(bound);
			case TLazy(ft):
				f(ft());
			case TDynamic(inner):
				if (!sameTypeRef(inner, t))
					f(inner);
		}
	}

	/** Both lookup modes search the nearest declaration on the superclass chain. */
	public static function findField(c:ClassType, name:String, isStatic:Bool = false):Null<ClassField> {
		var owner = c;
		while (owner != null) {
			final fields = isStatic ? owner.statics : owner.fields;
			for (field in fields.get())
				if (field.name == name)
					return field;
			final parent = owner.superClass;
			if (parent == null)
				break;
			owner = parent.t.get();
		}
		return null;
	}

	/**
		Extract the `ModuleType` declared by `t`, matching Haxe 4.3.7 (`TInst`, `TType`, `TEnum`,
		`TAbstract`, static-receiver `TAnonymous` statuses, and transparent `TLazy` / bound `TMono`).
	**/
	public static function toModuleType(t:Type):ModuleType {
		switch t {
			case TInst(c, _):
				return TClassDecl(c);
			case TType(d, _):
				return TTypeDecl(d);
			case TEnum(e, _):
				return TEnumDecl(e);
			case TAbstract(a, _):
				return ModuleType.TAbstract(a);
			case TAnonymous(a):
				switch a.get().status {
					case AClassStatics(c):
						return TClassDecl(c);
					case AEnumStatics(e):
						return TEnumDecl(e);
					case AAbstractStatics(ab):
						return ModuleType.TAbstract(ab);
					case _:
				}
			case TLazy(ft):
				return toModuleType(ft());
			case TMono(ref):
				final bound = ref.get();
				if (bound != null)
					return toModuleType(bound);
			case TFun(_, _) | TDynamic(_):
		}
		throw "Type has no module declaration";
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
	public static function getClass(t:Type):Null<ClassType> {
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
	public static function getEnum(t:Type):Null<EnumType> {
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
		Map immediate children inside the plugin so the callback can use local state.
		Haxe 4.3.7 rebuilds parameterized types, abstracts, functions and dynamics even
		for an identity callback. A lazy wrapper survives when its value is unchanged.
	**/
	public static function map(t:Type, f:Type->Type):Type {
		if (t == null)
			throw "Null Access";
		return switch t {
			case TMono(ref):
				final bound = ref.get();
				bound == null ? t : f(bound);
			case TEnum(ref, params):
				params.length == 0 ? t : TEnum(ref, mapTypeList(params, f));
			case TInst(ref, params):
				params.length == 0 ? t : TInst(ref, mapTypeList(params, f));
			case TType(ref, params):
				params.length == 0 ? t : TType(ref, mapTypeList(params, f));
			case TAbstract(ref, params):
				TAbstract(ref, mapTypeList(params, f));
			case TFun(args, ret):
				final mappedArgs:Array<{name:String, opt:Bool, t:Type}> = [];
				for (arg in args) {
					final mappedArg:{name:String, opt:Bool, t:Type} = {name: arg.name, opt: arg.opt, t: f(arg.t)};
					mappedArgs.push(mappedArg);
				}
				TFun(mappedArgs, f(ret));
			case TAnonymous(anonRef):
				final original = anonRef.get();
				final mappedFields = original.fields.copy();
				final fieldOrder = switch original.status {
					case AExtend(_):
						[for (i in 0...original.fields.length) i];
					case _:
						AnonFieldOrder.indices(original.fields);
				};
				for (index in fieldOrder) {
					final field = original.fields[index];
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
					mappedFields[index] = mappedField;
				}
				final mappedAnon:AnonType = {fields: mappedFields, status: original.status};
				final mappedRef:Ref<AnonType> = {get: () -> mappedAnon, toString: anonRef.toString};
				TAnonymous(mappedRef);
			case TDynamic(inner):
				sameTypeRef(inner, t) ? t : TDynamic(f(inner));
			case TLazy(ft):
				if (ft == null)
					throw "Invalid null TLazy resolver";
				final resolved = ft();
				final mapped = f(resolved);
				sameTypeRef(mapped, resolved) ? t : mapped;
		};
	}

	/**
		Physical reference equality for `Type` values.

		Erased generic `==` lowers to `HxRuntime.dynamic_equals` under Stage3 OCaml plugins (which
		uses OCaml physical `==` for enums) instead of OCaml structural `=` that raises
		`compare: functional value` on closure-bearing `Type` values such as `TLazy` or `Ref`
		records.
	**/
	static function sameTypeRef<T>(left:T, right:T):Bool
		return left == right;

	static function mapTypeList(params:Array<Type>, f:Type->Type):Array<Type> {
		final out:Array<Type> = [];
		for (item in params)
			out.push(f(item));
		return out;
	}
}

/**
	Stock anonymous mapping calls the callback in postorder of a height-balanced
	name tree (height difference at most two). The public array is in field order.
	For single-file non-extended structures (`status != AExtend`), recover insertion
	order from distinct declaration offsets so the output array stays in its original
	order. For `AExtend`, synthetic, or mixed-source fields whose insertion history
	is not recoverable from `AnonType`, fall back to the supplied array order.
**/
private class AnonFieldOrder {
	final index:Int;
	final name:String;
	var left:Null<AnonFieldOrder>;
	var right:Null<AnonFieldOrder>;
	var height:Int = 1;

	function new(index:Int, name:String) {
		this.index = index;
		this.name = name;
	}

	public static function indices(fields:Array<ClassField>):Array<Int> {
		final order:Array<Int> = [];
		for (i in 0...fields.length)
			order.push(i);
		if (fields.length < 2)
			return order;
		final offsets:Array<Int> = [];
		var file = "";
		for (field in fields) {
			if (field.pos == null)
				return order;
			final pos = Context.getPosInfos(field.pos);
			if (offsets.length > 0 && file != pos.file)
				return order;
			file = pos.file;
			offsets.push(pos.min);
		}
		final source = order.copy();
		source.sort((a, b) -> offsets[a] - offsets[b]);
		var root:Null<AnonFieldOrder> = null;
		for (i in 0...source.length) {
			final slot = source[i];
			if (i > 0 && offsets[slot] == offsets[source[i - 1]])
				return order;
			root = insert(root, new AnonFieldOrder(slot, fields[slot].name));
		}
		final result:Array<Int> = [];
		root.collect(result);
		return result;
	}

	static function depth(node:Null<AnonFieldOrder>):Int
		return node == null ? 0 : node.height;

	function refresh():Void {
		final l = depth(left);
		final r = depth(right);
		height = 1 + (l > r ? l : r);
	}

	function rotateLeft():AnonFieldOrder {
		final next = right;
		right = next.left;
		next.left = this;
		refresh();
		next.refresh();
		return next;
	}

	function rotateRight():AnonFieldOrder {
		final next = left;
		left = next.right;
		next.right = this;
		refresh();
		next.refresh();
		return next;
	}

	static function insert(node:Null<AnonFieldOrder>, item:AnonFieldOrder):AnonFieldOrder {
		if (node == null)
			return item;
		if (item.name < node.name)
			node.left = insert(node.left, item);
		else
			node.right = insert(node.right, item);
		node.refresh();
		final balance = depth(node.left) - depth(node.right);
		if (balance > 2) {
			if (depth(node.left.right) > depth(node.left.left))
				node.left = node.left.rotateLeft();
			return node.rotateRight();
		}
		if (balance < -2) {
			if (depth(node.right.left) > depth(node.right.right))
				node.right = node.right.rotateRight();
			return node.rotateLeft();
		}
		return node;
	}

	function collect(out:Array<Int>):Void {
		if (left != null)
			left.collect(out);
		if (right != null)
			right.collect(out);
		out.push(index);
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

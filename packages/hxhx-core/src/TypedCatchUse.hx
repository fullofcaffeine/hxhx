/** The value view that an admitted typed handler receives from its native carrier. */
enum TypedCatchView {
	Carrier;
	BaseException;
	ExceptionSubtype;
	OrdinaryValue;
}

/**
	Exact implicit runtime uses selected while the declaration index is still open.

	A catch can use standard-library declarations even when its local is never
	read. These facts keep those uses visible to dependency tracking and later
	backend preparation. They do not emit code or choose executable reachability.
	Neko and standalone C++ request this conversion contract during typing, while
	the loader can still discover the real providers. Runtime matching remains
	target-owned; these facts do not impose one target's numeric policy on another.
**/
class TypedCatchUse {
	public final binding:TyLocalBinding;
	public final view:TypedCatchView;
	public final target:Null<TypedRuntimeTypeTarget>;
	public final conversion:Null<TyDeclarationInfo>;
	public final payload:Null<TyFieldInfo>;
	public final unwrap:Null<TyDeclarationInfo>;

	function new(binding:TyLocalBinding, view:TypedCatchView, target:Null<TypedRuntimeTypeTarget>, conversion:Null<TyDeclarationInfo>,
			payload:Null<TyFieldInfo>, ?unwrap:TyDeclarationInfo) {
		this.binding = binding;
		this.view = view;
		this.target = target;
		this.conversion = conversion;
		this.payload = payload;
		this.unwrap = unwrap;
	}

	/** Select real providers through the request's normal, target-aware module loader. */
	public static function resolve(binding:TyLocalBinding, context:TyperContext):TypedCatchUse {
		if (binding == null || !binding.getKind().match(CatchVariable))
			throw "implicit catch use requires an exact catch binding";
		final isJs = context.hasDefine("js");
		final type = TyAliasExpansion.revealNonNullable(binding.getType());
		if (type.isDynamic())
			return isJs ? new TypedCatchUse(binding, Carrier, null, resolveCaught(context), null,
				resolveUnwrap(context)) : new TypedCatchUse(binding, Carrier, null, null, null);
		final identity = type.getNominalIdentity();
		if (identity != null && identity.getCanonicalName() == "Any") {
			final provider = requireProvider(context, "Any");
			final abstractInfo = context.getIndex().getAbstractByFullName(provider.getFullName());
			// The standard Any abstract preserves the thrown carrier on Neko/C++ and
			// unwraps via haxe.Exception.caught(raw).unwrap() on JavaScript.
			if (abstractInfo == null || !abstractInfo.getUnderlyingType().isDynamic())
				throw "implicit Any catch requires the standard Dynamic-backed abstract";
			return isJs ? new TypedCatchUse(binding, Carrier, null, resolveCaught(context), null,
				resolveUnwrap(context)) : new TypedCatchUse(binding, Carrier, null, null, null);
		}
		if (identity != null && identity.getCanonicalName() == "haxe.Exception")
			return new TypedCatchUse(binding, BaseException, null, resolveCaught(context), null);
		final target = switch (type.getSemanticKey()) {
			case "primitive:Int" | "nominal:StdTypes.Int": new TypedRuntimeTypeTarget(IntCore);
			case "primitive:Float" | "nominal:StdTypes.Float": new TypedRuntimeTypeTarget(FloatCore);
			case "primitive:Bool" | "nominal:StdTypes.Bool": new TypedRuntimeTypeTarget(BoolCore);
			case "primitive:String" | "nominal:String": new TypedRuntimeTypeTarget(StringCore);
			case _:
				if (identity == null)
					throw "unsupported implicit catch type: " + type.getSemanticKey();
				final selected = requireProvider(context, identity.getCanonicalName());
				if (!Std.isOfType(selected, TyClassInfo))
					throw "unsupported implicit catch target: " + type.getSemanticKey();
				if (selected.getIsEnum()) {
					if (!isJs)
						throw "unsupported implicit catch target: " + type.getSemanticKey();
					new TypedRuntimeTypeTarget(EnumDeclaration(identity));
				} else {
					identity.getCanonicalName() == "Array" ? new TypedRuntimeTypeTarget(ArrayCore) : new TypedRuntimeTypeTarget(Nominal(identity));
				}
		};
		if (target.getKind().match(Nominal(_))) {
			final selected = requireProvider(context, identity.getCanonicalName());
			final exception = requireProvider(context, "haxe.Exception");
			if (context.classIsOrExtends(selected, exception, true))
				return new TypedCatchUse(binding, ExceptionSubtype, target, isJs ? resolveCaught(context) : null, null);
		}
		final wrapper = requireProvider(context, "haxe.ValueException");
		final payload = wrapper.fieldInfo("value");
		// The selected standard field uses the Any carrier abstract. Retain its
		// exact declaration rather than replacing it with a guessed Dynamic field.
		if (payload == null
			|| payload.getIsStatic()
			|| payload.getType().getSemanticKey() != "nominal:Any"
			|| payload.getPropertyGet() != "default"
			|| payload.getOwner().getCanonicalName() != "haxe.ValueException")
			throw "implicit catch payload requires the real haxe.ValueException.value field; selected type: "
				+ (payload == null ? "missing" : payload.getType().getSemanticKey());
		return new TypedCatchUse(binding, OrdinaryValue, target, isJs ? resolveCaught(context) : null, payload, isJs ? resolveUnwrap(context) : null);
	}

	/**
		Wrap JavaScript `throw` operands through `haxe.Exception.thrown` except when
		upstream Haxe 4.3.7 JS throws the value directly (`new haxe.Exception(...)`,
		strict `haxe.Exception` subtypes, and `js.lib.Error` / subtypes).
	**/
	public static function wrapJsThrownValue(value:TypedExpr, context:TyperContext):TypedExpr {
		if (value == null)
			return value;
		if (isDirectJsThrow(value, context))
			return value;
		final declaration = resolveThrown(context);
		final signature = declaration.getSignature();
		final callable = TyType.functionType(signature.getArgs(), signature.getReturnType());
		final callee = TypedExpr.staticMethodRead("thrown", declaration, callable, value.getPosition(), true);
		return TypedExpr.call(callee, [value], declaration, signature.getReturnType(), value.getPosition(), true);
	}

	static function isDirectJsThrow(value:TypedExpr, context:TyperContext):Bool {
		final revealed = unwrapNonCoreAbstracts(value.getType(), context);
		final identity = revealed.getNominalIdentity();
		if (identity == null)
			return false;
		if (identity.getCanonicalName() == "haxe.Exception") {
			var inner = value;
			// Upstream Haxe erases parentheses, @:privateAccess, and same-type checks during
			// typing, so `(new haxe.Exception(...))` and `(new haxe.Exception(...) : haxe.Exception)`
			// still reach throw lowering as direct `TNew(haxe.Exception)`. Widening checks such as
			// `: Dynamic` or `: Any` change the outer type and do not reach this branch.
			while (inner.getTag() == Parenthesized || inner.getTag() == PrivateAccess || inner.getTag() == CheckType) {
				final children = inner.getExpressions();
				if (children.length != 1)
					break;
				inner = children[0];
			}
			if (inner.getTag() == NewValue) {
				final ctorId = TyAliasExpansion.revealNonNullable(inner.getType()).getNominalIdentity();
				if (ctorId != null && ctorId.getCanonicalName() == "haxe.Exception")
					return true;
			}
			return false;
		}
		final selected = resolveExactCanonical(context, identity.getCanonicalName());
		if (selected == null || !Std.isOfType(selected, TyClassInfo) || selected.getIsEnum())
			return false;
		final exception = requireProvider(context, "haxe.Exception");
		if (context.classIsOrExtends(selected, exception, true))
			return true;
		final jsError = resolveExactCanonical(context, "js.lib.Error");
		return jsError != null && context.classIsOrExtends(selected, jsError, true);
	}

	static function unwrapNonCoreAbstracts(type:TyType, context:TyperContext):TyType {
		var current = TyAliasExpansion.revealNonNullable(type);
		final seen = new haxe.ds.StringMap<Bool>();
		final index = context.getIndex();
		var depth = 0;
		while (current != null && depth < 32) {
			depth++;
			final identity = current.getNominalIdentity();
			if (identity == null)
				break;
			final semanticKey = current.getSemanticKey();
			if (seen.exists(semanticKey))
				break;
			seen.set(semanticKey, true);
			final name = identity.getCanonicalName();
			var abstractInfo = index == null ? null : index.getAbstractByFullName(name);
			if (abstractInfo == null) {
				final loaded = resolveExactCanonical(context, name);
				if (loaded != null && Std.isOfType(loaded, TyAbstractInfo))
					abstractInfo = cast loaded;
			}
			if (abstractInfo == null || abstractInfo.isCoreType())
				break;
			final parameters = abstractInfo.getTypeParameterIds();
			final arguments = current.getTypeArguments();
			final next = parameters.length > 0
				&& parameters.length == arguments.length ? TyTypeSubstitution.apply(abstractInfo.getUnderlyingType(),
					TyTypeSubstitution.bind(parameters, arguments, name)) : abstractInfo.getUnderlyingType();
			current = TyAliasExpansion.revealNonNullable(next);
		}
		return current;
	}

	static function resolveExactCanonical(context:TyperContext, identity:String):Null<TyNominalInfo> {
		final index = context.getIndex();
		if (index != null) {
			final indexed = index.getByFullName(identity);
			if (indexed != null && indexed.getIdentity().getCanonicalName() == identity)
				return indexed;
		}
		final loaded = context.resolveType(HxRootedPath.PREFIX + identity);
		return loaded != null && loaded.getIdentity().getCanonicalName() == identity ? loaded : null;
	}

	static function resolveCaught(context:TyperContext):TyDeclarationInfo {
		final provider = requireProvider(context, "haxe.Exception");
		final candidates = provider.staticMethodCandidates("caught");
		if (candidates.length != 1)
			throw "implicit catch conversion requires one exact haxe.Exception.caught declaration";
		final declaration = provider.declarationForSignature(candidates[0]);
		final arguments = candidates[0].getArgs();
		if (declaration == null
			|| arguments.length != 1
			|| arguments[0].getSemanticKey() != "nominal:Any"
			|| candidates[0].getReturnType().getSemanticKey() != "nominal:haxe.Exception")
			throw "implicit catch conversion has an unsupported signature: ("
				+ [for (arg in arguments) arg.getSemanticKey()].join(",") + ")->" + candidates[0].getReturnType().getSemanticKey();
		return declaration;
	}

	static function resolveUnwrap(context:TyperContext):TyDeclarationInfo {
		final provider = requireProvider(context, "haxe.Exception");
		final candidates = provider.instanceMethodCandidates("unwrap");
		if (candidates.length != 1)
			throw "implicit catch unwrap requires one exact haxe.Exception.unwrap declaration";
		final declaration = provider.declarationForSignature(candidates[0]);
		final arguments = candidates[0].getArgs();
		if (declaration == null || arguments.length != 0 || candidates[0].getReturnType().getSemanticKey() != "nominal:Any")
			throw "implicit catch unwrap has an unsupported signature: ("
				+ [for (arg in arguments) arg.getSemanticKey()].join(",") + ")->" + candidates[0].getReturnType().getSemanticKey();
		return declaration;
	}

	static function resolveThrown(context:TyperContext):TyDeclarationInfo {
		final provider = requireProvider(context, "haxe.Exception");
		final candidates = provider.staticMethodCandidates("thrown");
		if (candidates.length != 1)
			throw "implicit throw conversion requires one exact haxe.Exception.thrown declaration";
		final declaration = provider.declarationForSignature(candidates[0]);
		final arguments = candidates[0].getArgs();
		if (declaration == null
			|| arguments.length != 1
			|| arguments[0].getSemanticKey() != "nominal:Any"
			|| candidates[0].getReturnType().getSemanticKey() != "nominal:Any")
			throw "implicit throw conversion has an unsupported signature: ("
				+ [for (arg in arguments) arg.getSemanticKey()].join(",") + ")->" + candidates[0].getReturnType().getSemanticKey();
		return declaration;
	}

	static function requireProvider(context:TyperContext, identity:String):TyNominalInfo {
		final provider = resolveExactCanonical(context, identity);
		if (provider == null)
			throw "implicit catch provider is unavailable: " + identity;
		return provider;
	}

	/** Include implicit-use identity in semantic revisions, independent of emitted names. */
	public function getCanonicalIdentity():String {
		final kind = switch (view) {
			case Carrier: "carrier";
			case BaseException: "base-exception";
			case ExceptionSubtype: "exception-subtype";
			case OrdinaryValue: "ordinary-value";
		};
		final parts = [
			"typed-catch-use-v1",
			binding.getCanonicalIdentity(),
			kind,
			target == null ? null : target.getSemanticKey(),
			conversion == null ? null : conversion.getIdentity().getCanonicalKey(),
			payload == null ? null : payload.getCanonicalKey(),
			payload == null ? null : payload.getType().getSemanticKey()
		];
		if (unwrap != null)
			parts.push(unwrap.getIdentity().getCanonicalKey());
		return CompilerCacheIdentity.encode(parts);
	}
}

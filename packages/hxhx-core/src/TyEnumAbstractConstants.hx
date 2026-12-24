import haxe.ds.StringMap;
import TyFieldConstant.TyFieldConstantKind;

/**
	Resolve enum-abstract values after shared typing knows the backing type.
	Declaration order supplies omitted Int values; omitted String values use the
	field name. Resolution retains unresolved evidence for unsupported expressions
	and cycles, so a backend cannot silently emit an invented value.
**/
class TyEnumAbstractConstants {
	final owner:TyNominalTypeId;
	final underlying:TyType;
	final index:Null<TyperIndex>;
	final filePath:String;
	final modulePath:String;
	final packagePath:String;
	final directives:Array<HxModuleDirective>;
	final declarations = new StringMap<HxFieldDecl>();
	final previous = new StringMap<String>();
	final resolved = new StringMap<TyFieldConstant>();
	final active = new StringMap<Bool>();

	public function new(owner:TyNominalTypeId, underlying:TyType, fields:Array<HxFieldDecl>, ?index:TyperIndex, filePath:String = "", modulePath:String = "",
			packagePath:String = "", ?directives:Array<HxModuleDirective>) {
		this.owner = owner;
		this.underlying = underlying;
		this.index = index;
		this.filePath = filePath == null ? "" : filePath;
		this.modulePath = modulePath == null ? "" : modulePath;
		this.packagePath = packagePath == null ? "" : packagePath;
		this.directives = directives == null ? [] : directives.copy();
		var prior:Null<String> = null;
		for (field in fields) {
			if (HxFieldDecl.getMetadata(field).indexOf("__hxhx_enum_abstract_value") < 0)
				continue;
			final name = HxFieldDecl.getName(field);
			if (declarations.exists(name))
				throw "duplicate enum-abstract value " + owner.getCanonicalName() + "." + name;
			declarations.set(name, field);
			if (prior != null)
				previous.set(name, prior);
			prior = name;
		}
	}

	function unresolved(name:String, reason:String):TyFieldConstant
		return new TyFieldConstant(Unresolved(owner.getCanonicalName() + "." + name + ": " + reason));

	function isUIntUnderlying():Bool {
		final identity = underlying.getNominalIdentity();
		return identity != null && identity.getCanonicalName() == "UInt" && underlying.getTypeArguments().length == 0;
	}

	/**
		Resolve the effective primitive backing key (`primitive:Int`, `primitive:String`,
		`primitive:Float`, or `primitive:Bool`), unwrapping abstract backing types only when
		the underlying abstract admits a representation-preserving `from` conversion from
		that primitive (matching upstream Haxe 4.3.7 and `TypedFieldInitialization`).
	**/
	function resolvePrimitiveBackingKey():Null<String> {
		final direct = TyAliasExpansion.revealNonNullable(underlying);
		final directKey = direct.getSemanticKey();
		if (directKey == "primitive:Int" || directKey == "primitive:String" || directKey == "primitive:Float" || directKey == "primitive:Bool")
			return directKey;
		if (isUIntUnderlying())
			return "primitive:Int";
		if (index == null)
			return null;
		var cursor = direct;
		final seen = new StringMap<Bool>();
		var leafPrimitive:Null<String> = null;
		var leafUIntType:Null<TyType> = null;
		while (cursor != null) {
			final key = cursor.getSemanticKey();
			if (key == "primitive:Int" || key == "primitive:String" || key == "primitive:Float" || key == "primitive:Bool") {
				leafPrimitive = key;
				break;
			}
			final identity = cursor.getNominalIdentity();
			if (identity == null || seen.exists(identity.getCanonicalName()))
				break;
			if (identity.getCanonicalName() == "UInt" && cursor.getTypeArguments().length == 0) {
				leafPrimitive = "primitive:Int";
				leafUIntType = cursor;
				break;
			}
			seen.set(identity.getCanonicalName(), true);
			final abs = index.getAbstractByFullName(identity.getCanonicalName());
			if (abs == null)
				break;
			final params = abs.getTypeParameterIds();
			final args = cursor.getTypeArguments();
			final nextUnderlying = params.length == args.length
				&& params.length > 0 ? TyTypeSubstitution.apply(abs.getUnderlyingType(),
					TyTypeSubstitution.bind(params, args, identity.getCanonicalName())) : abs.getUnderlyingType();
			cursor = TyAliasExpansion.revealNonNullable(nextUnderlying);
		}
		if (leafPrimitive == null)
			return null;
		final primitiveType = switch (leafPrimitive) {
			case "primitive:Int": TyType.fromHintText("Int");
			case "primitive:String": TyType.fromHintText("String");
			case "primitive:Float": TyType.fromHintText("Float");
			case "primitive:Bool": TyType.fromHintText("Bool");
			case _: null;
		};
		if (primitiveType == null)
			return null;
		final conversion = TyImplicitConversionPlan.select(index, underlying, primitiveType);
		if (conversion != null && conversion.isRepresentationPreservingAbstractConversion())
			return leafPrimitive;
		if (leafUIntType != null) {
			final uintConversion = TyImplicitConversionPlan.select(index, underlying, leafUIntType);
			if (uintConversion != null && uintConversion.isRepresentationPreservingAbstractConversion())
				return leafPrimitive;
		}
		return null;
	}

	/** Resolve lazily so declaration references and omitted successors share one result. */
	public function resolve(name:String):TyFieldConstant {
		final cached = resolved.get(name);
		if (cached != null)
			return cached;
		final field = declarations.get(name);
		if (field == null)
			return unresolved(name, "constant declaration is not available");
		if (active.exists(name))
			return unresolved(name, "cyclic constant initializer");
		active.set(name, true);
		final checked = try {
			final backingKey = resolvePrimitiveBackingKey();
			final initializer = HxFieldDecl.getInit(field);
			final value = if (initializer != null) {
				evaluate(name, initializer, true);
			} else if (HxFieldDecl.getInitText(field).length > 0) {
				unresolved(name, "initializer could not be parsed");
			} else {
				switch (backingKey) {
					case "primitive:String": new TyFieldConstant(StringValue(name));
					case "primitive:Int":
						final prior = previous.get(name);
						if (prior == null) new TyFieldConstant(IntValue(0)) else switch (resolve(prior).getKind()) {
							case IntValue(value): new TyFieldConstant(IntValue(value + 1));
							case _: unresolved(name, "preceding Int constant is unresolved");
						}
					case _: unresolved(name, "implicit value requires String, Int, or UInt backing type");
				}
			};
			switch ([backingKey, value.getKind()]) {
				case [_, NullValue]: value;
				case ["primitive:String", StringValue(_)] | ["primitive:Int", IntValue(_)] | ["primitive:Float", FloatValue(_)] |
					["primitive:Bool", BoolValue(_)]: value;
				case ["primitive:Float", IntValue(v)]: new TyFieldConstant(FloatValue(HxFloatPatternText.of(null, v, false)));
				case [_, Unresolved(_)]: value;
				case _: unresolved(name, "initializer does not match the supported backing type " + underlying.getCanonicalDisplay());
			};
		} catch (error:TyperError) {
			active.remove(name);
			throw error;
		} catch (error:String) {
			active.remove(name);
			throw error;
		} catch (error:haxe.Exception) {
			active.remove(name);
			throw error;
		};
		active.remove(name);
		resolved.set(name, checked);
		return checked;
	}

	/** Evaluate one enum-abstract constant's kind for deferred `TyFieldConstant` resolution. */
	public function resolveKind(name:String):TyFieldConstantKind
		return resolve(name).getKind();

	function makeLookupContext():Null<TyperContext> {
		if (index == null)
			return null;
		return new TyperContext(index, filePath, modulePath, packagePath, directives, null, null);
	}

	function dottedPath(expression:HxExpr):Null<String> {
		return switch (expression) {
			case EIdent(name): name;
			case EField(inner, field):
				final prefix = dottedPath(inner);
				prefix == null ? null : prefix + "." + field;
			case _: null;
		};
	}

	function matchesAllowTargets(targets:Array<String>):Bool {
		if (targets == null || targets.length == 0)
			return false;
		final fullName = owner.getCanonicalName();
		for (target in targets) {
			if (target == fullName || (modulePath.length > 0 && target == modulePath) || (packagePath.length > 0 && target == packagePath))
				return true;
			final prefix = target + ".";
			if (StringTools.startsWith(fullName, prefix)
				|| (modulePath.length > 0 && StringTools.startsWith(modulePath, prefix))
				|| (packagePath.length > 0 && StringTools.startsWith(packagePath, prefix)))
				return true;
		}
		return false;
	}

	function canAccessExternalField(field:TyFieldInfo):Bool {
		if (field.getIsPublic() || field.getOwner().equals(owner))
			return true;
		if (matchesAllowTargets(field.getAllowTargets()))
			return true;
		final fieldOwner = index == null ? null : index.getByFullName(field.getOwner().getCanonicalName());
		return fieldOwner != null && matchesAllowTargets(fieldOwner.getAllowTargets());
	}

	/**
		Resolve an external `enum abstract` value or `static inline` constant referenced from
		an enum-abstract initializer, enforcing visibility and implicit convertibility when
		crossing enum abstracts.
	**/
	function resolveExternalField(name:String, field:TyFieldInfo, topLevel:Bool):TyFieldConstant {
		if (!canAccessExternalField(field))
			return unresolved(name, "Cannot access private field " + field.getName());
		if (!field.getIsStatic())
			return unresolved(name, "referenced field " + field.getCanonicalKey() + " is not static");
		final constant = field.getConstant();
		if (!constant.hasResolvedValue())
			return switch (constant.getKind()) {
				case Unresolved(reason): unresolved(name, reason);
				case _: unresolved(name, "referenced field " + field.getCanonicalKey() + " is not a resolved constant");
			};
		if (constant.isEnumValue() && !field.getOwner().equals(owner)) {
			final expectedTarget = topLevel ? underlying : constant.constantType();
			if (expectedTarget == null || index == null)
				return unresolved(name, "cannot verify conversion from " + field.getType().getCanonicalDisplay());
			final conversion = TyImplicitConversionPlan.select(index, expectedTarget, field.getType());
			final sameType = expectedTarget.getSemanticKey() == field.getType().getSemanticKey();
			if (!sameType && (conversion == null || !conversion.isRepresentationPreservingAbstractConversion()))
				return unresolved(name, field.getType().getCanonicalDisplay() + " should be " + expectedTarget.getCanonicalDisplay());
		}
		return new TyFieldConstant(constant.getKind());
	}

	function resolveIdentifierReference(name:String, reference:String, topLevel:Bool):TyFieldConstant {
		if (declarations.exists(reference))
			return resolve(reference);
		final lookup = makeLookupContext();
		if (lookup == null)
			return unresolved(name, "constant declaration is not available");
		final moduleEnumField = lookup.moduleEnumAbstractValueField(reference);
		if (moduleEnumField != null)
			return resolveExternalField(name, moduleEnumField, topLevel);
		final imported = lookup.importedStaticField(reference);
		if (imported != null)
			return resolveExternalField(name, imported, topLevel);
		return unresolved(name, "constant declaration is not available");
	}

	function resolveFieldReference(name:String, target:HxExpr, member:String, topLevel:Bool):TyFieldConstant {
		final targetPath = dottedPath(target);
		final lookup = targetPath == null ? null : makeLookupContext();
		if (lookup == null)
			return unresolved(name, "constant expression requires shared evaluation support");
		final targetOwner = lookup.resolveType(targetPath);
		if (targetOwner == null)
			return unresolved(name, "constant declaration is not available");
		if (targetOwner.getIdentity().equals(owner) && declarations.exists(member))
			return resolve(member);
		final field = targetOwner.fieldInfo(member);
		if (field == null)
			return unresolved(name, "constant declaration is not available");
		return resolveExternalField(name, field, topLevel);
	}

	/** Evaluate literal, constant reference, and pure unary/binary expressions without executing source code. */
	function evaluate(name:String, expression:HxExpr, topLevel:Bool = false):TyFieldConstant {
		return switch (expression) {
			case ENull: new TyFieldConstant(NullValue);
			case EInt(value): new TyFieldConstant(IntValue(value));
			case EFloat(value): Math.isFinite(value) ? new TyFieldConstant(FloatValue(HxFloatPatternText.of(null, value,
					false))) : unresolved(name, "non-finite Float constant");
			case EString(value): new TyFieldConstant(StringValue(value));
			case EBool(value): new TyFieldConstant(BoolValue(value));
			case EParenthesized(inner, _): evaluate(name, inner, topLevel);
			case EIdent(reference) | EEnumValue(reference): resolveIdentifierReference(name, reference, topLevel);
			case EField(target, member): resolveFieldReference(name, target, member, topLevel);
			case EUnop(op, Prefix, inner):
				final innerValue = evaluate(name, inner, false);
				switch (innerValue.getKind()) {
					case Unresolved(_): innerValue;
					case innerKind:
						final folded = TyInlineFieldConstants.foldUnary(op, innerKind);
						folded.match(Ordinary) ? unresolved(name, "constant expression requires shared evaluation support") : new TyFieldConstant(folded);
				}
			case EBinop(op, left, right):
				final leftValue = evaluate(name, left, false);
				if (leftValue.getKind().match(Unresolved(_)))
					return leftValue;
				final rightValue = evaluate(name, right, false);
				if (rightValue.getKind().match(Unresolved(_)))
					return rightValue;
				final folded = TyInlineFieldConstants.foldBinary(op, leftValue.getKind(), rightValue.getKind());
				folded.match(Ordinary) ? unresolved(name, "constant expression requires shared evaluation support") : new TyFieldConstant(folded);
			case _: unresolved(name, "constant expression requires shared evaluation support");
		};
	}
}

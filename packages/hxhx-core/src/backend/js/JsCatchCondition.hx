package backend.js;

import StringTools;

/**
	JavaScript catch-clause condition lowering for `js-native` statement emission.

	Why
	- JavaScript `try/catch` receives every thrown value in a single handler and
	  dispatches typed Haxe `catch (e:T)` clauses through runtime predicates.
	- Plain `instanceof` fails for interfaces (which do not participate in the JS
	  prototype chain) and throws a `TypeError` for enums (which emit as `$hxEnums`
	  descriptor objects rather than constructor functions).

	What
	- Resolves catch types from the exact semantic catch binding when available
	  (unwrapping `Null<T>` and typedef aliases via `TyAliasExpansion`), falling
	  back to normalized canonical type hints for standalone statement tests.
	- Emits `__hx_is_nominal(err, ref)` for classes and interfaces, keeping
	  prototype ancestry, transitive interface membership, null safety, and
	  compatibility with runtime interface metadata helpers.
	- Emits null- and object-guarded `$hxEnums[err.__enum__] === ref` checks for
	  enums, matching enum instances without matching unrelated enums, enum
	  descriptors, arrays, primitives, or `null`.
	- Preserves primitive (`Int`, `Float`, `Bool`, `String`), `Array`, and
	  catch-all (`Dynamic`, `Any`) checks matching upstream Haxe 4.3.7 JS.
**/
class JsCatchCondition {
	public static function emit(catchName:String, typeHint:String, errRef:String, scope:JsFunctionScope):String {
		final binding = scope == null ? null : scope.resolveLocalBinding(catchName);
		if (binding != null) {
			final bindingType = binding.getType();
			if (bindingType != null) {
				final revealed = TyAliasExpansion.revealNonNullable(bindingType);
				if (revealed.isDynamic())
					return "true";
				final identity = revealed.getNominalIdentity();
				if (identity != null)
					return emitForNormalized(identity.getCanonicalName(), true, errRef, scope);
				if (!revealed.isUnknown())
					return emitForNormalized(normalizeCatchType(revealed.getCanonicalDisplay()), false, errRef, scope);
			}
		}
		return emitForNormalized(normalizeCatchType(typeHint), false, errRef, scope);
	}

	static function normalizeCatchType(typeHint:String):String {
		if (typeHint == null)
			return "";
		var hint = StringTools.trim(typeHint);
		if (hint.length == 0)
			return "";
		hint = StringTools.replace(hint, " ", "");
		hint = StringTools.replace(hint, "\t", "");
		hint = StringTools.replace(hint, "\n", "");
		hint = StringTools.replace(hint, "\r", "");
		while (true) {
			if (StringTools.startsWith(hint, "Null<") && StringTools.endsWith(hint, ">")) {
				hint = hint.substr(5, hint.length - 6);
			} else if (StringTools.startsWith(hint, "StdTypes.Null<") && StringTools.endsWith(hint, ">")) {
				hint = hint.substr(14, hint.length - 15);
			} else {
				break;
			}
		}
		final genericAt = hint.indexOf("<");
		if (genericAt >= 0)
			hint = hint.substr(0, genericAt);
		return hint;
	}

	static function emitForNormalized(normalized:String, exactIdentity:Bool, errRef:String, scope:JsFunctionScope):String {
		if (normalized.length == 0 || normalized == "Dynamic" || normalized == "StdTypes.Dynamic" || normalized == "Any")
			return "true";

		return switch (normalized) {
			case "String" | "StdTypes.String":
				"(typeof " + errRef + " === \"string\" || " + errRef + " instanceof String)";
			case "Bool" | "StdTypes.Bool":
				"(typeof " + errRef + " === \"boolean\")";
			case "Int" | "StdTypes.Int":
				"(typeof " + errRef + " === \"number\" && ((" + errRef + " | 0) === " + errRef + "))";
			case "Float" | "StdTypes.Float":
				"(typeof " + errRef + " === \"number\")";
			case "Array" | "StdTypes.Array":
				"Array.isArray(" + errRef + ")";
			default:
				emitNominalCondition(normalized, exactIdentity, errRef, scope);
		};
	}

	static function emitNominalCondition(normalized:String, exactIdentity:Bool, errRef:String, scope:JsFunctionScope):String {
		final emitScope = scope == null ? null : scope.exprScope();
		final enumDeclarations = emitScope == null ? null : emitScope.enumDeclarations;
		if (enumDeclarations != null) {
			final enumNode = tryResolveEnum(normalized, enumDeclarations);
			if (enumNode != null)
				return emitEnumCondition(errRef, enumNode.reference);
			final reference = scope.resolveClassRef(normalized);
			if (reference == null)
				throw "JavaScript catch requires its resolved class owner: " + normalized;
			if (exactIdentity)
				return "__hx_is_nominal(" + errRef + ", " + reference + ")";
			return emitRuntimeDispatchedNominalCondition(errRef, reference);
		}
		final reference = scope == null ? null : scope.resolveClassRef(normalized);
		if (reference == null)
			throw "JavaScript catch requires its resolved class owner: " + normalized;
		return emitRuntimeDispatchedNominalCondition(errRef, reference);
	}

	static function emitEnumCondition(errRef:String, enumRef:String):String {
		return "("
			+ errRef
			+ " != null && typeof "
			+ errRef
			+ " === \"object\" && $hxEnums["
			+ errRef
			+ ".__enum__] === "
			+ enumRef
			+ ")";
	}

	static function emitRuntimeDispatchedNominalCondition(errRef:String, reference:String):String {
		return "(typeof " + reference + " === \"function\" ? __hx_is_nominal(" + errRef + ", " + reference + ") : " + emitEnumCondition(errRef, reference)
			+ ")";
	}

	static function tryResolveEnum(identity:String,
			resolve:String->JsClassInheritancePlan.JsClassInheritanceNode):Null<JsClassInheritancePlan.JsClassInheritanceNode> {
		return try {
			resolve(identity);
		} catch (_:String) {
			null;
		} catch (_:haxe.Exception) {
			null;
		};
	}
}

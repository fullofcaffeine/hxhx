package reflaxe.ocaml.macros;

#if (macro || reflaxe_host)
import haxe.macro.Type;
import haxe.macro.TypeTools;

/** Final declarations and their formal parameters, collected without reading parameter references. */
typedef NativeSurfaceCapture = {
	final declarations:Map<String, Bool>;
	final parameters:Array<TypeParameter>;
	@:optional final nominalIndex:Null<NativeSurfaceNominalIndex>;
}

private typedef CapturedClassNominal = {
	final identity:String;
	final ownMask:Int;
	final packLen:Int;
}

private typedef CapturedEnumNominal = {
	final identity:String;
	final ownMask:Int;
}

private typedef CapturedBodyNominal = {
	final identity:String;
	final ownMask:Int;
	final isDirectSelfLoop:Bool;
}

typedef NativeSurfaceNominalIndex = {
	final classes:Map<String, CapturedClassNominal>;
	final enums:Map<String, CapturedEnumNominal>;
	final typedefs:Map<String, CapturedBodyNominal>;
	final abstracts:Map<String, CapturedBodyNominal>;
}

private enum abstract DeclarationKind(String) {
	var Class = "class";
	var Enum = "enum";
	var Typedef = "typedef";
	var Abstract = "abstract";
}

/**
	Finds target-native type families within the existing validation depth limit.

	Only completed named-body queries may be reused. Haxe returns fresh macro
	wrappers when reading a declaration, so keys use its final program identity,
	remaining depth, and requested families. Actual type arguments are always
	visited separately. Ordinary queries never retain results across roots. The
	field-body scan may supply a body-owned result map under its stricter contract.

	The caller must supply identities from Haxe's complete generation capture.
	Those compiler-owned declarations have already been built and observed by
	the framework before synchronous target validation starts. This contract does
	not authorize fabricated reference getters or earlier typing callbacks.
	An uncaptured declaration, lazy thunk, or monomorph disables all reuse before
	later results can depend on the observation. Ordinary traversal then continues
	in its original order; it is not restarted after possible effects.

	Formal parameters are transparent only when Haxe's substitution API identifies
	them as parameters of an observed declaration or field. Their constraints and
	defaults are not traversed. Compiler-created type-expression wrappers are also
	transparent at the expression root, but their bodies are never cached.
**/
class OcamlNativeSurfaceQuery {
	public static inline final OCAML = 1;
	public static inline final ATOMIC = 2;

	final capturedDeclarations:Map<String, Bool>;
	final capturedParameters:Array<TypeParameter>;
	final nominalIndex:Null<NativeSurfaceNominalIndex>;
	final onObservationBarrier:Null<Void->Void>;
	var methodParameters:Null<Array<TypeParameter>> = null;
	var methodParameterReplacements:Null<Array<Type>> = null;
	var baseOwnedParameters:Null<Array<TypeParameter>> = null;
	var baseParameterReplacements:Null<Array<Type>> = null;
	var anonymousParameters:Null<Array<TypeParameter>> = null;
	var anonymousParameterReplacements:Null<Array<Type>> = null;
	var completedBodies:Map<String, Int> = [];
	var reuseEnabled = true;
	var enumPathsAllowed = false;

	#if reflaxe_lifecycle_test
	public var bodyExpansions(default, null) = 0;
	public var memoHits(default, null) = 0;
	public var enumPathReads(default, null) = 0;
	#end

	public function new(capture:NativeSurfaceCapture, ?onObservationBarrier:Void->Void) {
		this.capturedDeclarations = capture.declarations;
		this.capturedParameters = capture.parameters;
		this.nominalIndex = capture.nominalIndex;
		this.onObservationBarrier = onObservationBarrier;
	}

	/** Records declaration identities, not cached type facts or query results. */
	public static function captureDeclarations(types:Array<ModuleType>):NativeSurfaceCapture {
		final result:Map<String, Bool> = [];
		final parameters:Array<TypeParameter> = [];
		final classes:Map<String, CapturedClassNominal> = [];
		final ambiguousClasses:Map<String, Bool> = [];
		final enums:Map<String, CapturedEnumNominal> = [];
		final ambiguousEnums:Map<String, Bool> = [];
		final typedefs:Map<String, CapturedBodyNominal> = [];
		final ambiguousTypedefs:Map<String, Bool> = [];
		final abstracts:Map<String, CapturedBodyNominal> = [];
		final ambiguousAbstracts:Map<String, Bool> = [];
		function capture(kind:DeclarationKind, definition:BaseType):String {
			for (parameter in definition.params)
				parameters.push(parameter);
			return declarationKey(kind, definition);
		}
		for (type in types) {
			switch type {
				case TClassDecl(reference):
					final definition = reference.get();
					final key = capture(Class, definition);
					result.set(key, true);
					indexUnique(classes, ambiguousClasses, reference.toString(), {
						identity: key,
						ownMask: packageMask(definition.pack),
						packLen: definition.pack.length
					});
				case TEnumDecl(reference):
					final definition = reference.get();
					final key = capture(Enum, definition);
					result.set(key, true);
					indexUnique(enums, ambiguousEnums, reference.toString(), {
						identity: key,
						ownMask: packageMask(definition.pack)
					});
				case TTypeDecl(reference):
					final definition = reference.get();
					final key = capture(Typedef, definition);
					result.set(key, true);
					indexUnique(typedefs, ambiguousTypedefs, reference.toString(), {
						identity: key,
						ownMask: packageMask(definition.pack),
						isDirectSelfLoop: false
					});
				case TAbstract(reference):
					final definition = reference.get();
					final key = capture(Abstract, definition);
					result.set(key, true);
					final refKey = reference.toString();
					final ownMask = packageMask(definition.pack);
					final directSelfLoop = ownMask == 0 && switch definition.type {
						case TAbstract(bodyRef, bodyParams) if (bodyParams.length == 0 && bodyRef.toString() == refKey):
							declarationKey(Abstract, bodyRef.get()) == key;
						case _:
							false;
					};
					indexUnique(abstracts, ambiguousAbstracts, refKey, {
						identity: key,
						ownMask: ownMask,
						isDirectSelfLoop: directSelfLoop
					});
			}
		}
		return {
			declarations: result,
			parameters: parameters,
			nominalIndex: {
				classes: classes,
				enums: enums,
				typedefs: typedefs,
				abstracts: abstracts
			}
		};
	}

	/** Colliding Ref.toString() keys are dropped from the fast index so visit() falls back to reference.get(). */
	static function indexUnique<T>(entries:Map<String, T>, ambiguous:Map<String, Bool>, refKey:String, entry:T):Void {
		if (ambiguous.exists(refKey))
			return;
		if (entries.exists(refKey)) {
			entries.remove(refKey);
			ambiguous.set(refKey, true);
		} else {
			entries.set(refKey, entry);
		}
	}

	/** Starts an independent observation; even reuse of this object keeps no old result. */
	public function find(type:Type, depth:Int, requested:Int):Int {
		return start(type, depth, requested, false);
	}

	/**
		Queries a compiler-produced expression from the caller's final generation capture.
		The expression must be decoded by Haxe, without replacement reference getters;
		an assembled TypedExpr record is not sufficient to establish this boundary.
		TTypeExpr supplies a typed witness for its synthetic root alias. Its package,
		parameters, and static fields retain their original traversal and depth charges.
		No owner getter is added, and the witness does not admit nested unknown aliases.
		Compiler expression types permit nominal enum-path reads until the first observation barrier.
	**/
	public function findExpression(expression:TypedExpr, depth:Int, requested:Int):Int {
		return expressionQuery(expression, depth, requested);
	}

	/** Sets the enclosing field's already-observed formal parameters for the active body scan. */
	@:allow(reflaxe.ocaml.macros.OcamlNativeSurfaceScan)
	function setMethodParameters(parameters:Null<Array<TypeParameter>>):Void {
		if (parameters == null || parameters.length == 0) {
			methodParameters = null;
			methodParameterReplacements = null;
		} else {
			final copied = parameters.copy();
			methodParameters = copied;
			methodParameterReplacements = [for (_ in copied) TDynamic(null)];
		}
	}

	/** Shares only completed named bodies while the scan owns all intervening type observations. */
	@:allow(reflaxe.ocaml.macros.OcamlNativeSurfaceScan)
	function findBodyExpression(expression:TypedExpr, depth:Int, requested:Int, results:Map<String, Int>):Int {
		return expressionQuery(expression, depth, requested, results);
	}

	/** Variable and argument types retain ordinary reads but use the same body invalidation owner. */
	@:allow(reflaxe.ocaml.macros.OcamlNativeSurfaceScan)
	function findBodyType(type:Type, depth:Int, requested:Int, results:Map<String, Int>):Int {
		return start(type, depth, requested, false, false, results);
	}

	/** Expression-owned variable and argument types share the active expression's nominal permission. */
	@:allow(reflaxe.ocaml.macros.OcamlNativeSurfaceScan)
	function findBodyExpressionType(type:Type, depth:Int, requested:Int, compilerExpression:Bool, results:Map<String, Int>):Int {
		return start(type, depth, requested, false, compilerExpression, results);
	}

	function expressionQuery(expression:TypedExpr, depth:Int, requested:Int, ?results:Map<String, Int>):Int {
		final typeExpressionRoot = switch expression.expr {
			case TTypeExpr(_): true;
			case _: false;
		};
		return start(expression.t, depth, requested, typeExpressionRoot, true, results);
	}

	function start(type:Type, depth:Int, requested:Int, typeExpressionRoot:Bool, compilerExpression:Bool = false, ?results:Map<String, Int>):Int {
		completedBodies = results == null ? [] : results;
		reuseEnabled = true;
		enumPathsAllowed = compilerExpression;
		anonymousParameters = null;
		anonymousParameterReplacements = null;
		#if reflaxe_lifecycle_test
		bodyExpansions = 0;
		memoHits = 0;
		enumPathReads = 0;
		#end
		return visit(type, depth, requested, typeExpressionRoot);
	}

	static function matchesParameterList(type:Type, parameters:Array<TypeParameter>, replacements:Array<Type>):Bool {
		if (parameters.length == 0)
			return false;
		return switch TypeTools.applyTypeParameters(type, parameters, replacements) {
			case TDynamic(null): true;
			case _: false;
		};
	}

	/**
		Uses compiler parameter identity rather than fresh wrapper pointers or names.
		The caller has already observed a KTypeParameter at the original getter site.
		Substituting this single parameter does not follow its constraints or defaults.
		TDynamic is only a substitution marker here; it never enters the queried graph.
	**/
	function isOwnedParameter(type:Type):Bool {
		if (capturedParameters.length > 0) {
			var baseParams = baseOwnedParameters;
			var baseRepls = baseParameterReplacements;
			if (baseParams == null || baseRepls == null) {
				baseParams = capturedParameters.copy();
				baseRepls = [for (_ in baseParams) TDynamic(null)];
				baseOwnedParameters = baseParams;
				baseParameterReplacements = baseRepls;
			}
			if (matchesParameterList(type, baseParams, baseRepls))
				return true;
		}
		final extraAnon = anonymousParameters;
		final extraAnonRepls = anonymousParameterReplacements;
		if (extraAnon != null && extraAnonRepls != null && matchesParameterList(type, extraAnon, extraAnonRepls))
			return true;
		final extraMethod = methodParameters;
		final extraMethodRepls = methodParameterReplacements;
		return extraMethod != null && extraMethodRepls != null && matchesParameterList(type, extraMethod, extraMethodRepls);
	}

	static function declarationKey(kind:DeclarationKind, type:BaseType):String {
		return kind + ":" + type.module + ":" + type.pack.concat([type.name]).join(".");
	}

	/**
		Confirms that a `Ref<ClassType>` matching `entry` is a real captured class rather than
		a colliding `KTypeParameter` (which always has `pack.length >= 1` and formats with
		`pack: []` under `TypeTools.toComplexType`).
	**/
	function isConfirmedCapturedClass(reference:Ref<ClassType>, entry:CapturedClassNominal):Bool {
		if (!capturedDeclarations.exists(entry.identity))
			return false;
		if (entry.packLen == 0)
			return true;
		final syntax = try TypeTools.toComplexType(TInst(reference, [])) catch (_:haxe.Exception) null;
		return switch syntax {
			case TPath(path): path.pack.length == entry.packLen;
			case _: false;
		};
	}

	function observeDeclaration(kind:DeclarationKind, type:BaseType):String {
		final key = declarationKey(kind, type);
		if (!capturedDeclarations.exists(key))
			disableReuse();
		return key;
	}

	function disableReuse():Void {
		if (reuseEnabled && onObservationBarrier != null)
			onObservationBarrier();
		reuseEnabled = false;
		enumPathsAllowed = false;
		completedBodies.clear();
	}

	function capturedSyntaxIdentity(kind:DeclarationKind, type:Type):Null<String> {
		final syntax = try TypeTools.toComplexType(type) catch (_:haxe.Exception) null;
		return switch syntax {
			case TPath(path):
				final moduleName = path.pack.concat([path.name]).join(".");
				final typeName = path.pack.concat([path.sub == null ? path.name : path.sub]).join(".");
				final key = kind + ":" + moduleName + ":" + typeName;
				capturedDeclarations.exists(key) ? key : null;
			case _: null;
		};
	}

	/**
		Identifies the class denoted by an unmodified compiler-decoded class expression.
		The caller contract, not a matching name, permits nominal syntax conversion.
		A body-scoped caller can use this identity only while all intervening queries
		remain observable through onObservationBarrier and no other type work occurs.
	**/
	public function capturedClassIdentity(expression:TypedExpr):Null<String> {
		return switch expression.expr {
			case TTypeExpr(TClassDecl(reference)):
				final index = nominalIndex;
				if (index != null) {
					final entry = index.classes.get(reference.toString());
					if (entry != null && isConfirmedCapturedClass(reference, entry))
						return entry.identity;
				}
				capturedSyntaxIdentity(Class, TInst(reference, []));
			case _: null;
		};
	}

	/** Identifies a captured enum or abstract denoted by a compiler-decoded type expression. */
	@:allow(reflaxe.ocaml.macros.OcamlNativeSurfaceScan)
	function capturedModuleIdentity(expression:TypedExpr):Null<String> {
		final index = nominalIndex;
		return switch expression.expr {
			case TTypeExpr(TEnumDecl(reference)):
				if (index != null) {
					final entry = index.enums.get(reference.toString());
					if (entry != null && capturedDeclarations.exists(entry.identity))
						return entry.identity;
				}
				capturedSyntaxIdentity(Enum, TEnum(reference, []));
			case TTypeExpr(TAbstract(reference)):
				if (index != null) {
					final entry = index.abstracts.get(reference.toString());
					if (entry != null && capturedDeclarations.exists(entry.identity))
						return entry.identity;
				}
				capturedSyntaxIdentity(Abstract, TAbstract(reference, []));
			case _: null;
		};
	}

	/**
		Reads a captured enum's package without encoding all of its constructors.
		Only a compiler-decoded expression can establish this input boundary.
		Ordinary type queries cannot use it: syntax conversion can call toString on
		a fabricated reference before rejecting it. Every observation barrier ends
		this permission before its getter or thunk runs, including later siblings.

		The syntax conversion receives no actual arguments, so it cannot inspect
		their lazy or unresolved types. The normal walk still visits those arguments.
		Capture membership admits the returned nominal path; it does not authenticate
		arbitrary references. No result is stored across reads or root queries.
	**/
	function capturedEnumPackage(reference:Ref<EnumType>):Null<Int> {
		if (!enumPathsAllowed)
			return null;
		final index = nominalIndex;
		if (index != null) {
			final entry = index.enums.get(reference.toString());
			if (entry != null && capturedDeclarations.exists(entry.identity)) {
				#if reflaxe_lifecycle_test
				enumPathReads++;
				#end
				return entry.ownMask;
			}
			return null;
		}
		final syntax = try TypeTools.toComplexType(TEnum(reference, [])) catch (_:haxe.Exception) null;
		return switch syntax {
			case TPath(path):
				final moduleName = path.pack.concat([path.name]).join(".");
				final typeName = path.pack.concat([path.sub == null ? path.name : path.sub]).join(".");
				if (!capturedDeclarations.exists(Enum + ":" + moduleName + ":" + typeName)) {
					null;
				} else {
					#if reflaxe_lifecycle_test
					enumPathReads++;
					#end
					packageMask(path.pack);
				}
			case _: null;
		};
	}

	function body(type:Type, declaration:String, depth:Int, requested:Int):Int {
		if (depth <= 0 || requested == 0)
			return 0;
		final key = declaration + ":" + depth + ":" + requested;
		if (reuseEnabled) {
			final previous = completedBodies.get(key);
			if (previous != null) {
				#if reflaxe_lifecycle_test
				memoHits++;
				#end
				return previous;
			}
		}
		#if reflaxe_lifecycle_test
		bodyExpansions++;
		#end
		final result = visit(type, depth, requested);
		// A descendant may have disabled reuse while this body was being read.
		if (reuseEnabled)
			completedBodies.set(key, result);
		return result;
	}

	function tryReuseCapturedBody(entry:CapturedBodyNominal, depth:Int, bodyRequested:Int):Null<Int> {
		if (depth <= 0 || bodyRequested == 0)
			return 0;
		if (!reuseEnabled)
			return null;
		final bodyKey = entry.identity + ":" + depth + ":" + bodyRequested;
		final previous = completedBodies.get(bodyKey);
		if (previous != null) {
			#if reflaxe_lifecycle_test
			memoHits++;
			#end
			return previous;
		}
		if (entry.isDirectSelfLoop) {
			#if reflaxe_lifecycle_test
			bodyExpansions++;
			#end
			completedBodies.set(bodyKey, 0);
			return 0;
		}
		return null;
	}

	function visit(type:Type, depth:Int, requested:Int, typeExpressionRoot:Bool = false):Int {
		if (depth <= 0 || requested == 0)
			return 0;
		return switch type {
			case TInst(reference, parameters):
				final index = nominalIndex;
				if (enumPathsAllowed && index != null) {
					final entry = index.classes.get(reference.toString());
					if (entry != null && isConfirmedCapturedClass(reference, entry)) {
						final own = entry.ownMask & requested;
						return own | parametersMask(parameters, depth - 1, requested & ~own);
					}
				}
				final definition = reference.get();
				switch definition.kind {
					case KTypeParameter(_) if (reuseEnabled && parameters.length == 0 && isOwnedParameter(type)):
					case _: observeDeclaration(Class, definition);
				}
				final own = packageMask(definition.pack) & requested;
				own | parametersMask(parameters, depth - 1, requested & ~own);
			case TEnum(reference, parameters):
				var ownPackage = capturedEnumPackage(reference);
				if (ownPackage == null) {
					final definition = reference.get();
					observeDeclaration(Enum, definition);
					ownPackage = packageMask(definition.pack);
				}
				final own = ownPackage & requested;
				own | parametersMask(parameters, depth - 1, requested & ~own);
			case TType(reference, parameters):
				final index = nominalIndex;
				if (!typeExpressionRoot && enumPathsAllowed && index != null) {
					final entry = index.typedefs.get(reference.toString());
					if (entry != null && capturedDeclarations.exists(entry.identity)) {
						var found = entry.ownMask & requested;
						found |= parametersMask(parameters, depth - 1, requested & ~found);
						final bodyRequested = requested & ~found;
						final reused = tryReuseCapturedBody(entry, depth - 1, bodyRequested);
						if (reused != null)
							return found | reused;
						return found | body(reference.get().type, entry.identity, depth - 1, bodyRequested);
					}
				}
				final definition = reference.get();
				final identity = typeExpressionRoot ? declarationKey(Typedef, definition) : observeDeclaration(Typedef, definition);
				var found = packageMask(definition.pack) & requested;
				found |= parametersMask(parameters, depth - 1, requested & ~found);
				found | (typeExpressionRoot ? visit(definition.type, depth - 1,
					requested & ~found) : body(definition.type, identity, depth - 1, requested & ~found));
			case TAbstract(reference, parameters):
				final index = nominalIndex;
				if (enumPathsAllowed && index != null) {
					final entry = index.abstracts.get(reference.toString());
					if (entry != null && capturedDeclarations.exists(entry.identity)) {
						var found = entry.ownMask & requested;
						found |= parametersMask(parameters, depth - 1, requested & ~found);
						final bodyRequested = requested & ~found;
						final reused = tryReuseCapturedBody(entry, depth - 1, bodyRequested);
						if (reused != null)
							return found | reused;
						return found | body(reference.get().type, entry.identity, depth - 1, bodyRequested);
					}
				}
				final definition = reference.get();
				final identity = observeDeclaration(Abstract, definition);
				var found = packageMask(definition.pack) & requested;
				found |= parametersMask(parameters, depth - 1, requested & ~found);
				found | body(definition.type, identity, depth - 1, requested & ~found);
			case TFun(arguments, result):
				var found = 0;
				for (argument in arguments) {
					found |= visit(argument.t, depth - 1, requested & ~found);
					if (found == requested)
						break;
				}
				found | visit(result, depth - 1, requested & ~found);
			case TAnonymous(reference):
				var found = 0;
				for (field in reference.get().fields) {
					// These declarations came with the field already being visited; no extra getter runs.
					if (field.params.length > 0) {
						var extraAnon = anonymousParameters;
						var extraAnonRepls = anonymousParameterReplacements;
						if (extraAnon == null || extraAnonRepls == null) {
							extraAnon = [];
							extraAnonRepls = [];
							anonymousParameters = extraAnon;
							anonymousParameterReplacements = extraAnonRepls;
						}
						for (parameter in field.params) {
							extraAnon.push(parameter);
							extraAnonRepls.push(TDynamic(null));
						}
					}
					found |= visit(field.type, depth - 1, requested & ~found);
					if (found == requested)
						break;
				}
				found;
			case TDynamic(inner): inner == null ? 0 : visit(inner, depth - 1, requested);
			case TLazy(thunk):
				disableReuse();
				visit(thunk(), depth - 1, requested);
			case TMono(reference):
				disableReuse();
				final resolved = reference.get();
				resolved == null ? 0 : visit(resolved, depth - 1, requested);
		}
	}

	function parametersMask(parameters:Array<Type>, depth:Int, requested:Int):Int {
		var found = 0;
		for (parameter in parameters) {
			found |= visit(parameter, depth, requested & ~found);
			if (found == requested)
				break;
		}
		return found;
	}

	/** Preserves the module getter and notifies the body owner if its declaration is unknown. */
	public function findModule(type:ModuleType):Int {
		return findBodyModule(type, false);
	}

	/** Uses the captured nominal index only for unmodified compiler-decoded type expressions. */
	@:allow(reflaxe.ocaml.macros.OcamlNativeSurfaceScan)
	function findBodyModule(type:ModuleType, allowNominal:Bool):Int {
		final index = nominalIndex;
		if (allowNominal && enumPathsAllowed && index != null) {
			switch type {
				case TClassDecl(reference):
					final entry = index.classes.get(reference.toString());
					if (entry != null && isConfirmedCapturedClass(reference, entry))
						return entry.ownMask;
				case TEnumDecl(reference):
					final entry = index.enums.get(reference.toString());
					if (entry != null && capturedDeclarations.exists(entry.identity))
						return entry.ownMask;
				case TTypeDecl(reference):
					final entry = index.typedefs.get(reference.toString());
					if (entry != null && capturedDeclarations.exists(entry.identity))
						return entry.ownMask;
				case TAbstract(reference):
					final entry = index.abstracts.get(reference.toString());
					if (entry != null && capturedDeclarations.exists(entry.identity))
						return entry.ownMask;
			}
		}
		function observedMask(kind:DeclarationKind, definition:BaseType):Int {
			observeDeclaration(kind, definition);
			return packageMask(definition.pack);
		}
		return switch type {
			case TClassDecl(reference): observedMask(Class, reference.get());
			case TEnumDecl(reference): observedMask(Enum, reference.get());
			case TTypeDecl(reference): observedMask(Typedef, reference.get());
			case TAbstract(reference): observedMask(Abstract, reference.get());
		};
	}

	static function packageMask(pack:Array<String>):Int {
		var result = 0;
		if (pack.length > 0 && pack[0] == "ocaml")
			result |= OCAML;
		if (pack.length > 1 && pack[0] == "haxe" && pack[1] == "atomic")
			result |= ATOMIC;
		return result;
	}
}
#end

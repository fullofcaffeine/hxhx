import TyMacroCallSiteScope.TyMacroScopeFrame;

/**
	Reconstructs a speculative `TyFunctionEnv` for an expression-macro call site so
	`haxe.macro.Context.typeof`, `Context.typeExpr`, `Context.resolveType`, and instance/`@:resolve`
	receiver selection observe the real enclosing lexical scope.

	Why
	- `ExprMacroExpander` runs before full body typing. Recording a lightweight `TyMacroCallSiteScope`
	  snapshot at a selected call site lets us replay only the enclosing declaration header and the
	  already-expanded prefix statements/expressions on demand.
	- Macros that never inspect call-site types pay zero typing cost.

	Invariants
	- The built `baseScope` is always marked speculative (`TyFunctionEnv.markSpeculative`), so prefix
	  replay never publishes partial method-input or field-initializer refinements into `TyperIndex`.
	- `typeExpressionInScope` always forks `baseScope.copyForInference()` before typing and seals
	  only the fork, so a failing `Context.typeof` (such as `HelperMacros.typeError(...)`) or a
	  speculative monomorph refinement can never mutate `baseScope` for subsequent calls.
**/
@:access(TyperStage)
class TyMacroCallSiteBuilder {
	/**
		Return the class and method type parameters visible at `callSite` without replaying prefix
		statements. Matches `buildCallSiteScope(callSite, context, loader).getTypeParameters()`.
	**/
	public static function callSiteTypeParameters(callSite:TyMacroCallSiteScope, context:TyperContext):Array<TyTypeParameterId> {
		if (callSite == null || context == null)
			return [];
		final owner = context.currentClass();
		return switch callSite.getOwner() {
			case Method(declaration, _, _):
				final isMacro = HxFunctionDecl.getMetadata(declaration).indexOf("macro") >= 0;
				final effectiveStatic = HxFunctionDecl.getIsStatic(declaration) || (isMacro && !context.omitsMacroBodies());
				final out = effectiveStatic || owner == null ? [] : TyNominalApplication.parameterIds(owner);
				final semantic = resolveMethodDeclaration(declaration, context);
				if (semantic != null)
					for (parameter in semantic.getTypeParameterIds())
						out.push(parameter);
				out;
			case FieldInitializer(field, _): final isStatic = HxFieldDecl.getIsStatic(field); isStatic || owner == null ? [] : TyNominalApplication.parameterIds(owner);
		};
	}

	/**
		Build the speculative `TyFunctionEnv` active at `callSite`, replaying each recorded prefix
		frame from outermost to innermost through `TyperStage`'s real statement and expression typer.
	**/
	public static function buildCallSiteScope(callSite:TyMacroCallSiteScope, context:TyperContext, loader:Null<ModuleLoader>):TyFunctionEnv {
		TyperStage.configureLazyInference(context, loader);
		final scope = switch callSite.getOwner() {
			case Method(declaration, _, includeParameters):
				final semantic = resolveMethodDeclaration(declaration, context);
				final functionIdentity = semantic != null ? semantic.getIdentity().getCanonicalKey() : "<macro-call-site:"
					+ HxFunctionDecl.getName(declaration)
					+ ">";
				final env = TyperStage.setupFunctionEnv(declaration, context, functionIdentity, semantic, [], includeParameters, true);
				final controls = env.requireControlScope();
				controls.beginReturns(controls.getRoot(), null);
				env;
			case FieldInitializer(field, _):
				final owner = context.currentClass();
				final isStatic = HxFieldDecl.getIsStatic(field);
				final parameters = isStatic || owner == null ? [] : TyNominalApplication.parameterIds(owner);
				final fieldName = HxFieldDecl.getName(field);
				final fieldInfo = owner == null ? null : owner.fieldInfo(fieldName);
				final fieldType = fieldInfo != null ? fieldInfo.getType() : TyType.unknown();
				final key = fieldInfo != null ? fieldInfo.getCanonicalKey() : "<field-initializer:" + fieldName + ">";
				final env = new TyFunctionEnv("<field-initializer:" + fieldName + ">", [], [], fieldType, fieldType, key, null, false, 0, isStatic,
					new TyControlScope(key, "<macro-call-site-field>", Initializer), null, parameters);
				env.markSpeculative();
				env;
		};

		return probe(scope, context, () -> {
			for (frame in callSite.getFrames())
				replayFrame(frame, scope, context);
			return scope;
		});
	}

	/**
		Type `expression` inside an isolated fork of `baseScope` and return its inferred `TyType`.

		Forking guarantees that throwing `TyperError` (for example inside `HelperMacros.typeError`)
		or binding local monomorphs during one `Context.typeof` query never corrupts `baseScope` for
		later queries at the same call site.
	**/
	public static function typeExpressionInScope(expression:HxExpr, baseScope:TyFunctionEnv, context:TyperContext, loader:Null<ModuleLoader>,
			position:HxPos):TyType {
		TyperStage.configureLazyInference(context, loader);
		final forked = baseScope.copyForInference();
		return probe(baseScope, context, () -> {
			final result = TyperStage.inferExprType(expression, forked, context, position);
			forked.sealInference();
			return result;
		});
	}

	/** Reading an enclosing method with an inferred input or result must not re-enter
		its unexpanded body, even when the reference is in an earlier statement. */
	public static function probe<T>(scope:Null<TyFunctionEnv>, context:TyperContext, run:Void->T):T {
		final method = scope == null ? null : scope.getDeclaration();
		final results = context.getIndex().getMethodBodyResults();
		if (method != null && !results.isActive(method)) {
			final signature = method.getSignature();
			var open = signature.getReturnType().isUnknown();
			if (!open)
				for (arg in signature.getArgs())
					if (arg.isUnknown()) {
						open = true;
						break;
					}
			if (open)
				return results.trackDirect(method, _ -> run());
		}
		return run();
	}

	static function resolveMethodDeclaration(declaration:HxFunctionDecl, context:TyperContext):Null<TyDeclarationInfo> {
		final owner = context == null ? null : context.currentClass();
		if (owner == null || declaration == null)
			return null;
		final exact = owner.declarationForSource(declaration);
		if (exact != null)
			return exact;
		final name = HxFunctionDecl.getName(declaration);
		final isStatic = HxFunctionDecl.getIsStatic(declaration);
		for (candidate in owner.getDeclarations())
			if (candidate.getSignature().getName() == name && candidate.getIsStatic() == isStatic)
				return candidate;
		return null;
	}

	static function replayFrame(frame:TyMacroScopeFrame, scope:TyFunctionEnv, ctx:TyperContext):Void {
		switch frame {
			case BlockStatements(statements):
				scope.enterLexicalScope();
				for (statement in TypedBodyBuilder.expandStructuralStatements(statements))
					TyperStage.typeStatementInScope(statement, scope, ctx);
			case ExprBlock(expressions):
				scope.enterLexicalScope();
				for (expression in TyBlockElements.elements(expressions))
					TyperStage.inferExprType(expression, scope, ctx, HxPos.unknown());
			case ExprPrefix(expressions):
				for (expression in TyBlockElements.elements(expressions))
					TyperStage.inferExprType(expression, scope, ctx, HxPos.unknown());
			case LoopBody:
				scope.requireControlScope().enter(Loop, "<macro-call-site-loop>");
			case ForIn(name, iterable, position):
				final iterableType = TyperStage.inferExprType(iterable, scope, ctx, position);
				final inferProtocol = expression -> scope.withProtocolSource(iterable, iterableType,
					() -> TyperStage.inferExprType(expression, scope, ctx, position));
				final bindingTypes = TySourceFor.bindingTypes(Value(name), iterable, iterableType, inferProtocol,
					() -> scope.getInference()
						.iteratorProtocolSource(iterable,
							source -> TySourceFor.selectProtocol(source, inferProtocol, scope.getOwnerIdentity(), Values, iterableType, ctx.getIndex(), scope,
								(probeScope, expr) -> TyperStage.inferExprType(expr, probeScope, ctx, position))),
					scope, expression -> TyperStage.inferExprType(expression, scope, ctx, position));
				scope.requireControlScope().enter(Loop, "<macro-call-site-for-in:" + name + ">");
				scope.enterLexicalScope();
				scope.declareLocal(name, bindingTypes != null
					&& bindingTypes.length > 0 ? bindingTypes[0] : TyType.unknown(), LoopVariable);
			case ForKeyValue(keyName, valueName, iterable, position):
				final iterableType = TyperStage.inferExprType(iterable, scope, ctx, position);
				final inferProtocol = expression -> scope.withProtocolSource(iterable, iterableType,
					() -> TyperStage.inferExprType(expression, scope, ctx, position));
				final bindingTypes = TySourceFor.bindingTypes(KeyValue(keyName, valueName), iterable, iterableType, inferProtocol,
					() -> scope.getInference()
						.iteratorProtocolSource(iterable,
							source -> TySourceFor.selectProtocol(source, inferProtocol, scope.getOwnerIdentity(), KeyValues, iterableType, ctx.getIndex(),
								scope, (probeScope, expr) -> TyperStage.inferExprType(expr, probeScope, ctx, position))),
					scope, expression -> TyperStage.inferExprType(expression, scope, ctx, position));
				scope.requireControlScope().enter(Loop, "<macro-call-site-for-kv:" + keyName + ":" + valueName + ">");
				scope.enterLexicalScope();
				scope.declareLocal(keyName, bindingTypes != null
					&& bindingTypes.length > 0 ? bindingTypes[0] : TyType.fromHintText("String"), LoopVariable);
				scope.declareLocal(valueName, bindingTypes != null
					&& bindingTypes.length > 1 ? bindingTypes[1] : TyType.fromHintText("Dynamic"), LoopVariable);
			case Catch(name, typeHint, position):
				scope.enterLexicalScope();
				final written = StringTools.trim(typeHint == null ? "" : typeHint);
				final catchType = TyperStage.typeFromHintInContext(written.length == 0 ? "haxe.Exception" : written, ctx, scope, position);
				scope.declareLocal(name, catchType, CatchVariable);
			case SwitchCase(scrutinee, pattern, position):
				final scrutTy = TyperStage.inferSwitchInput(scrutinee, [pattern], scope, ctx, position);
				final subjectElements = TySwitchPatternBindings.literalElements(scrutinee, value -> TyperStage.inferExprType(value, scope, ctx, position));
				scope.enterLexicalScope();
				TyperStage.declarePatternBindings(scope, pattern, scrutTy, ctx, position, subjectElements);
				final guard = TypedSwitchGuards.condition(pattern);
				if (guard != null)
					TyperStage.inferSwitchGuard(guard, scope, ctx, position);
			case SourceFor(binding, iterable, position):
				final iterableType = TyperStage.inferExprType(iterable, scope, ctx, position);
				final inferProtocol = expression -> scope.withProtocolSource(iterable, iterableType,
					() -> TyperStage.inferExprType(expression, scope, ctx, position));
				final mode:TyIteratorProtocolSource.TyIteratorProtocolKind = switch binding {
					case Value(_): Values;
					case KeyValue(_, _): KeyValues;
				};
				final bindingTypes = TySourceFor.bindingTypes(binding, iterable, iterableType, inferProtocol,
					() -> scope.getInference()
						.iteratorProtocolSource(iterable,
							source -> TySourceFor.selectProtocol(source, inferProtocol, scope.getOwnerIdentity(), mode, iterableType, ctx.getIndex(), scope,
								(probeScope, expr) -> TyperStage.inferExprType(expr, probeScope, ctx, position))),
					scope, expression -> TyperStage.inferExprType(expression, scope, ctx, position));
				final names = HxForBinding.names(binding);
				scope.requireControlScope().enter(Loop, "<macro-call-site-source-for:" + names.join(",") + ">");
				scope.enterLexicalScope();
				for (index in 0...names.length) {
					final ty = bindingTypes != null && index < bindingTypes.length ? bindingTypes[index] : TyType.unknown();
					scope.declareLocal(names[index], ty, LoopVariable);
				}
			case LocalFunction(facts, defaults, position):
				replayLocalFunction(facts, defaults, position, scope, ctx);
			case Lambda(arguments, signature, position):
				final selectedArguments = [for (_ in arguments) TyType.unknown()];
				if (signature != null) {
					final parameters = signature.getParameters();
					if (parameters.length == arguments.length) {
						for (index in 0...parameters.length) {
							final parameter = parameters[index];
							if (parameter.typeHint != null) {
								var hint = parameter.typeHint;
								if (parameter.isRest
									&& !StringTools.startsWith(hint, "haxe.Rest<")
									&& !StringTools.startsWith(hint, "Rest<"))
									hint = "haxe.Rest<" + hint + ">";
								selectedArguments[index] = TyperStage.typeFromHintInContext(hint, ctx, scope, position);
							}
						}
					}
				}
				scope.enterLexicalScope();
				for (index in 0...arguments.length) {
					final symbol = scope.declareLocal(arguments[index], selectedArguments[index], LambdaParameter);
					if (symbol.getType().unwrapNull().isUnknown())
						scope.getInference().registerOmittedParameter(symbol);
				}
			case ArrayComprehension(name, iterable, guardExpr, position):
				final itTy = TyperStage.inferExprType(iterable, scope, ctx, position);
				var elemTy = TyperStage.arrayElementType(itTy);
				if (elemTy == null || elemTy.isUnknown()) {
					final inferProtocol = expression -> scope.withProtocolSource(iterable, itTy,
						() -> TyperStage.inferExprType(expression, scope, ctx, position));
					final bindingTypes = TySourceFor.bindingTypes(Value(name), iterable, itTy, inferProtocol,
						() -> scope.getInference()
							.iteratorProtocolSource(iterable,
								source -> TySourceFor.selectProtocol(source, inferProtocol, scope.getOwnerIdentity(), Values, itTy, ctx.getIndex(), scope,
									(probeScope, expr) -> TyperStage.inferExprType(expr, probeScope, ctx, position))),
						scope, expression -> TyperStage.inferExprType(expression, scope, ctx, position));
					if (bindingTypes != null && bindingTypes.length > 0)
						elemTy = bindingTypes[0];
				}
				scope.enterLexicalScope();
				scope.declareLocal(name, elemTy != null
					&& !elemTy.isUnknown() ? elemTy : TyType.fromHintText("Dynamic"), ComprehensionVariable);
				if (guardExpr != null)
					TyperStage.inferExprType(guardExpr, scope, ctx, position);
		}
	}

	static function replayLocalFunction(facts:HxSourceFunction, defaults:Array<HxExpr>, position:HxPos, scope:TyFunctionEnv, ctx:TyperContext):Void {
		final signature = facts.getSignature();
		final parameters = signature.getParameters();
		final names = facts.getArguments();
		final argumentTypes = new Array<TyType>();
		for (index in 0...parameters.length) {
			final parameter = parameters[index];
			final selected = TyperStage.sourceParameterType(parameter, null, ctx, scope, position);
			argumentTypes.push((parameter.isOptional || (parameter.hasDefault && facts.getKind() == Arrow))
				&& !selected.isNullable() ? TyType.nullable(selected) : selected);
		}
		final written = signature.getReturnTypeHint();
		final expected = written == null ? null : TyperStage.typeFromHintInContext(written, ctx, scope, position);
		final declaredName = facts.getDeclaredName();
		final declared = declaredName == null ? null : scope.declareLocal(declaredName,
			TyCallableSignature.sourceFunctionType(names, signature, argumentTypes, expected == null ? TyType.unknown() : expected), NamedFunction);
		final controls = scope.requireControlScope();
		final target = controls.enter(Function, "<macro-call-site-local-fn:" + (declaredName == null ? "anon" : declaredName) + ">");
		scope.enterLexicalScope();
		final parameterSymbols = [
			for (index in 0...names.length)
				scope.declareLocal(names[index], argumentTypes[index], LambdaParameter)
		];
		final defaultIndexes = facts.getDefaultParameterIndexes();
		for (index in 0...defaults.length) {
			if (index >= defaultIndexes.length)
				break;
			final valueType = TyperStage.inferExprType(defaults[index], scope, ctx, position);
			final parameterIndex = defaultIndexes[index];
			if (parameterIndex < 0 || parameterIndex >= argumentTypes.length)
				continue;
			final parameterType = argumentTypes[parameterIndex];
			if (parameterType.unwrapNull().isUnknown() && valueType.isNullLiteral()) {
				if (!parameterType.isNullable()) {
					argumentTypes[parameterIndex] = TyType.nullable(parameterType);
					parameterSymbols[parameterIndex].setType(argumentTypes[parameterIndex]);
				}
			} else if (parameterType.unwrapNull().isUnknown()) {
				final selected = parameterType.isNullable() && !valueType.isNullable() ? TyType.nullable(valueType) : valueType;
				argumentTypes[parameterIndex] = selected;
				parameterSymbols[parameterIndex].setType(selected);
			} else if (valueType.isNullLiteral() && !parameterType.isNullable()) {
				final selected = TyType.nullable(parameterType);
				argumentTypes[parameterIndex] = selected;
				parameterSymbols[parameterIndex].setType(selected);
			}
		}
		for (index in 0...parameterSymbols.length)
			scope.getInference().registerSourceParameter(parameterSymbols[index], parameters[index].isRest);
		if (declared != null && expected == null)
			scope.getInference().declareNamedFunction(declared, parameterSymbols);
		controls.beginReturns(target, expected);
	}
}

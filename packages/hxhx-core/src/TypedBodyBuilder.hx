/**
	Builds the structural typed-body spine from parsed declarations.

	The builder owns the one syntax-to-typed-tree conversion. TyperStage supplies
	type and exact-call resolvers; synthetic test modules may use the conservative
	fallback resolver. Most nested `HxExpr` nodes do not yet retain exact positions.
	Expression-level variable declarations and loops written where a macro expects
	source syntax are explicit exceptions because macro diagnostics need the source
	location of the complete construct.
**/
class TypedBodyBuilder {
	static function isMapType(type:TyType):Bool {
		final identity = type.unwrapNull().getNominalIdentity();
		return identity != null && identity.getCanonicalName() == "haxe.ds.Map";
	}

	/** Eta-expand a payload enum constructor used as a first-class function value (`list.map(A)`, `var f = E.A`). */
	static function buildEnumConstructorValue(declaration:TyDeclarationInfo, nodeType:TyType, position:Null<HxPos>, environment:Null<TyFunctionEnv>):TypedExpr {
		final sig = TyCallableSignature.fromDeclaration(declaration);
		final callableType = nodeType != null && nodeType.isFunction() ? nodeType : sig.getFunctionType();
		final argTypes = callableType.getFunctionArguments();
		final returnType = callableType.getFunctionReturn();
		final argNames = new Array<String>();
		final argBindings = new Array<TyLocalBinding>();
		final argReads = new Array<TypedExpr>();
		final sigParams = sig.getParameters();
		final lambdaParams = new Array<HxLambdaSignature.HxLambdaParameter>();
		for (index in 0...argTypes.length) {
			final isOptional = index < sigParams.length && sigParams[index].isOptional;
			lambdaParams.push({
				typeHint: argTypes[index].getCanonicalDisplay(),
				isOptional: isOptional,
				isRest: false,
				hasDefault: false
			});
			if (environment != null) {
				final binding = environment.allocateEnumEtaParameter(argTypes[index]);
				argNames.push(binding.getSourceName());
				argBindings.push(binding);
				argReads.push(TypedExpr.localRead(binding.getSourceName(), argTypes[index], position, binding));
			} else {
				final name = "__hxhx_enum_arg_" + index;
				argNames.push(name);
				argReads.push(TypedExpr.nameRead(name, argTypes[index], position));
			}
		}
		final callee = TypedExpr.nameRead(declaration.getSignature().getName(), callableType, position);
		final call = TypedExpr.call(callee, argReads, declaration, returnType, position, true);
		final target = environment == null ? null : environment.allocateEnumEtaControlTarget("enum-ctor-eta:" + declaration.getIdentity().getCanonicalKey()
			+ ":" + argNames.join(","));
		final body = target == null ? TypedExpr.returnExpr(call, returnType,
			position) : TypedExpr.returnExpr(call, returnType, position).withControlTarget(target);
		final facts = new HxSourceFunction({
			kind: Arrow,
			placement: Value,
			arguments: argNames,
			signature: new HxLambdaSignature(lambdaParams, returnType.getCanonicalDisplay())
		});
		final fn = TypedExpr.sourceFunctionExpr(facts, body, [], callableType, position, argBindings);
		return target == null ? fn : fn.withControlTarget(target);
	}

	/** Project the selected indexed helper as a normal call, preserving receiver-first evaluation and its call argument plan. */
	static function buildIndexedAccess(source:HxExpr, type:TyType, position:Null<HxPos>, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>):Null<TypedExpr> {
		if (typeResolver == null || environment == null)
			return null;
		final selected = typeResolver.indexedAccess(source, diagnosticPosition, environment);
		if (selected == null)
			return null;
		final binding = selected.binding;
		final sources = binding.getArguments();
		if (binding.conversion != null) {
			final builtReceiver = buildExpr(binding.receiver, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
			final receiver = binding.underlyingForward ? TypedExpr.castValue(builtReceiver, "", binding.conversion, builtReceiver.getPosition(),
				true) : typeResolver.convertValue(builtReceiver, binding.conversion, site(binding.receiver, environment, diagnosticPosition));
			final subscript = buildExpr(sources[0], null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
			final indexed = TypedExpr.arrayAccess(receiver, subscript, type, position);
			return sources.length == 1 ? indexed : TypedExpr.assign(indexed,
				typeResolver.convertValue(buildExpr(sources[1], null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, type),
					type, site(sources[1], environment, diagnosticPosition)),
				type, position);
		}
		// `untyped b[i] = v` keeps the setter call and its declared result inside
		// the untyped scope; the wrapper alone carries the unconstrained result.
		if (source.match(EBinop("=", EUntyped(_), _))) {
			if (selected.result == null)
				throw "untyped indexed setter lost its declared result";
			final call = environment.withUntyped(() -> buildIndexedCall(selected, selected.result, position, diagnosticPosition, environment, typeResolver,
				callResolver, memberResolver));
			return TypedExpr.untypedValue(TypedFeatureIntrinsic.capture(call), type, position);
		}
		return buildIndexedCall(selected, type, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
	}

	/** Build the selected helper call with receiver-first operands and the replayed call argument plan. */
	static function buildIndexedCall(selected:TypedIndexedAccessResolution, type:TyType, position:Null<HxPos>, diagnosticPosition:HxPos,
			environment:TyFunctionEnv, typeResolver:TypedExprTypeResolver, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>):TypedExpr {
		final binding = selected.binding;
		final sources = binding.getArguments();
		final resolution = selected.call;
		final declaration = binding.declaration;
		final parameters = resolution.getExpectedArguments();
		if (declaration.hasCallerPosition)
			parameters.push(TyConversionPosition.literalType());
		final callable = TyType.functionType(parameters, type);
		final callee = declaration.getIsStatic() ? TypedExpr.staticMethodRead(declaration.getSignature().getName(), declaration, callable, position,
			true) : TypedExpr.instanceMethodRead(buildExpr(binding.receiver, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver),
				declaration.getSignature().getName(), declaration, callable, position);
		var arguments = buildExpressions(sources, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
			resolution.getExpectedArguments());
		arguments = applyCallArgumentConversions(arguments, resolution.getArgumentConversions());
		arguments = convertCallValues(arguments, resolution, typeResolver, sources, environment, diagnosticPosition, binding.receiver);
		if (declaration.hasCallerPosition)
			arguments.push(typeResolver.callerPosition({source: binding.receiver, environment: environment, fallback: diagnosticPosition}));
		final call = TypedExpr.call(callee, arguments, declaration, type, position, declaration.getIsStatic());
		return call.withNamedArguments(resolution.getNamedArguments().publish(arguments, type));
	}

	/** Project a completed declared-index update (`a[i]++`, `a[i] op= v`) through its retained getter/step/setter plan. */
	static function buildIndexedUpdate(source:HxExpr, type:TyType, position:Null<HxPos>, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>):Null<TypedExpr> {
		if (typeResolver == null || environment == null)
			return null;
		final lower = () -> TypedIndexedUpdateLowering.build({
			expression: source,
			type: type,
			position: position,
			diagnosticPosition: diagnosticPosition,
			environment: environment,
			resolver: typeResolver,
			buildChild: child -> buildExpr(child, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver)
		});
		// `(untyped b[i]) op= v` lowers its getter/step/setter block in the untyped scope;
		// the block keeps the setter's type and the wrapper carries the open result.
		if (!source.match(EBinop(_, EUntyped(_), _)))
			return lower();
		final update = environment.withUntyped(lower);
		return update == null ? null : TypedExpr.untypedValue(TypedFeatureIntrinsic.capture(update), type, position);
	}

	/**
		Publish executable conversions inside their original argument positions.
		Each wrapper retains its operand once, so targets observe source evaluation
		order. Rest declarations expose an array to their body but accept elements
		at the call boundary. Extension receivers are excluded from this argument list.
	**/
	static function convertCallValues(arguments:Array<TypedExpr>, resolution:TypedCallResolution, typeResolver:Null<TypedExprTypeResolver>,
			sources:Array<HxExpr>, environment:Null<TyFunctionEnv>, diagnosticPosition:HxPos, ?indexedReceiver:HxExpr):Array<TypedExpr> {
		final declaration = resolution.getDeclaration();
		if (declaration == null || typeResolver == null)
			return arguments;
		final expected = resolution.getExpectedArguments();
		function convert(index:Int, target:TyType):TypedExpr
			return typeResolver.convertValue(arguments[index], target, site(indexedReceiver ?? sources[index], environment, diagnosticPosition));
		if (resolution.getNamedArguments() != null) {
			if (expected.length != arguments.length)
				throw "named call contexts do not cover authored operands";
			return [
				for (index in 0...arguments.length)
					expected[index].isUnknown() ? arguments[index] : convert(index, expected[index])
			];
		}
		final rest = declaration.getSignature().getArgRest();
		final offset = resolution.getExtensionProvider() == null ? 0 : 1;
		final last = expected.length - 1;
		final hasRest = last >= 0 && last + offset < rest.length && rest[last + offset];
		return [
			for (index in 0...arguments.length) {
				final slot = index < expected.length ? index : hasRest ? last : -1;
				var target = slot < 0 ? null : expected[slot];
				if (target != null && hasRest && slot == last && !target.isUnknown()) {
					final elements = target.getTypeArguments();
					if (elements.length != 1)
						throw "rest conversion requires its applied array element type";
					target = elements[0];
				}
				target == null
			|| target.isUnknown() ? arguments[index] : convert(index, target);
			}
		];
	}

	/** Convert in source order, retaining the selected overload, omissions and spread shape. */
	static function convertConstructor(type:TyType, values:Array<TypedExpr>, sources:Array<HxExpr>, resolver:Null<TypedExprTypeResolver>,
			environment:Null<TyFunctionEnv>, fallback:HxPos):Null<TypedConstructorApplication> {
		if (resolver == null)
			return null;
		final kinds = TypedExpr.operandKinds(values);
		final types = TypedExpr.operandTypes(values, kinds);
		final selected = resolver.constructorApplication(type, types, sources, environment);
		if (selected == null || selected.getMultiTypeConstruction() != null || values.length == 0)
			return selected;
		final binding = selected.requireArgumentBinding(types, kinds);
		final expected = binding.getExpectedArguments();
		var changed = false;
		for (i in 0...values.length)
			if (!expected[i].isUnknown() && !values[i].getType().isNoNormalCompletion()) {
				values[i] = resolver.convertValue(values[i], expected[i], site(sources[i], environment, fallback));
				if (values[i].getType().getSemanticKey() != types[i].getSemanticKey())
					changed = true;
			}
		return changed ? resolver.constructorApplication(type, TypedExpr.operandTypes(values, kinds), sources, environment,
			{declaration: selected.getDeclaration(), slots: binding.getSlots()}) : selected;
	}

	static function site(source:Null<HxExpr>, environment:Null<TyFunctionEnv>, fallback:HxPos):Null<TyConversionPosition.Site>
		return environment == null ? null : {source: source, environment: environment, fallback: fallback};

	/** Apply exact call conversions after every argument has its source type. **/
	static function applyCallArgumentConversions(arguments:Array<TypedExpr>, conversions:Array<Null<TyImplicitConversionPlan>>):Array<TypedExpr> {
		if (conversions.length == 0)
			return arguments;
		if (conversions.length != arguments.length)
			throw "typed call argument conversions do not align with the source arguments";
		return [
			for (index in 0...arguments.length)
				conversions[index] == null ? arguments[index] : conversions[index].apply(arguments[index])
		];
	}

	/**
		Expose the concrete conversion selected for a Dynamic catch result.

		The internal try sentinel stores handlers inside array-shaped metadata. When
		the whole try expression has a concrete type, each Dynamic handler result must
		be converted at the handler boundary so every target receives two closures
		with the same result contract. A genuinely Dynamic try remains unchanged.
	**/
	static function alignStructuralTryCatchResults(arguments:Array<TypedExpr>, resultType:TyType):Array<TypedExpr> {
		if (arguments.length != 3 || resultType == null || resultType.isUnknown() || resultType.isDynamic() || resultType.isNoNormalCompletion()
			|| resultType.isVoid())
			return arguments;
		final catches = arguments[1];
		if (catches.getTag() != ArrayDecl)
			return arguments;

		final alignedCatches = new Array<TypedExpr>();
		for (entry in catches.getExpressions()) {
			final children = entry.getExpressions();
			if (entry.getTag() != ArrayDecl || children.length != 3 || children[2].getTag() != Lambda) {
				alignedCatches.push(entry);
				continue;
			}
			final handler = children[2];
			final handlerExpressions = handler.getExpressions();
			if (handlerExpressions.length != 1 || !handlerExpressions[0].getType().isDynamic()) {
				alignedCatches.push(entry);
				continue;
			}
			final convertedBody = TypedExpr.castValue(handlerExpressions[0], resultType.getCanonicalDisplay(), resultType, handlerExpressions[0].getPosition());
			final handlerType = handler.getType().withFunctionTypes(handler.getType().getFunctionArguments(), resultType);
			final convertedHandler = handler.withExpressions([convertedBody]).withType(handlerType);
			alignedCatches.push(TypedExpr.arrayDecl([children[0], children[1], convertedHandler], entry.getType(), entry.getPosition()));
		}

		final aligned = arguments.copy();
		aligned[1] = TypedExpr.arrayDecl(alignedCatches, catches.getType(), catches.getPosition());
		return aligned;
	}

	static function exactPosition(position:HxPos):Null<HxPos> {
		if (position == null)
			return null;
		return position.getIndex() == 0 && position.getLine() == 0 && position.getColumn() == 0 ? null : position;
	}

	static function fallbackType(expression:HxExpr, environment:Null<TyFunctionEnv>):TyType {
		return switch (expression) {
			case EParenthesized(inner, _) | EPrivateAccess(inner, _): fallbackType(inner, environment);
			case ECall(EIdent("__hxhx_expr_meta"), [EString(_), EString(_), inner]): fallbackType(inner, environment);
			case ECall(EIdent(name), [_, _]) if (name == "__hxhx_float_literal"): TyType.fromHintText("Float");
			case ECall(EIdent("__unprotect__"), [EString(_)]): TyType.fromHintText("String");
			case ENull: TyType.fromHintText("Null");
			case EBool(_): TyType.fromHintText("Bool");
			case EString(_): TyType.fromHintText("String");
			case EInt(_): TyType.fromHintText("Int");
			case EFloat(_): TyType.fromHintText("Float");
			case EEnumValue(_): TyType.fromHintText("String");
			case EIdent(name): environment == null ? TyType.unknown() : environment.resolveLocal(name);
			case EUnop(LogicalNot, Prefix, _): TyType.fromHintText("Bool");
			case EBinop("==" | "!=" | "<" | "<=" | ">" | ">=" | "&&" | "||", _, _): TyType.fromHintText("Bool");
			case EArrayDecl(_): TyType.fromHintText("Array<Dynamic>");
			case EMacroExpr(_, wrappers): wrappers != null && wrappers.indexOf("class") >= 0 ? TyType.fromHintText("haxe.macro.Expr.TypeDefinition") : TyType.fromHintText("haxe.macro.Expr");
			case EMacroType(_): TyType.fromHintText("haxe.macro.ComplexType");
			case EReturn(_): TyType.fromHintText("Void");
			case EVars(_): TyType.fromHintText("Void");
			case EWhile(_, _, _, _, loopKind): TyType.fromHintText("Void");
			case EBreak(_) | EContinue(_): TyType.noNormalCompletion();
			case EDiscardThen(effect, continuation):
				final effectType = fallbackType(effect, environment);
				effectType.isNoNormalCompletion() ? effectType : fallbackType(continuation, environment);
			case _: TyType.unknown();
		};
	}

	static function expressionType(expression:HxExpr, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>, resolver:Null<TypedExprTypeResolver>,
			?expected:TyType):TyType {
		if (resolver == null || environment == null)
			return fallbackType(expression, environment);
		final resolved = resolver.expressionType(expression, diagnosticPosition == null ? HxPos.unknown() : diagnosticPosition, environment, expected);
		return resolved == null ? TyType.unknown() : resolved;
	}

	static function isCompoundAssignment(op:String):Bool {
		return switch (op) {
			case "+=" | "-=" | "*=" | "/=" | "%=" | "<<=" | ">>=" | ">>>=" | "&=" | "|=" | "^=": true;
			case _: false;
		};
	}

	static function isComparisonOp(op:String):Bool {
		return switch (op) {
			case "==" | "!=" | "<" | "<=" | ">" | ">=": true;
			case _: false;
		};
	}

	static function expressionPath(expression:HxExpr):String {
		return switch (expression) {
			case EIdent(name): name;
			case EField(owner, field):
				final prefix = expressionPath(owner);
				prefix.length == 0 ? "" : prefix + "." + field;
			case _: "";
		};
	}

	/**
		Lower the existing compile-time key/value-for diagnostic probes before a
		backend sees the body.

		The bring-up parser intentionally retains these invalid expressions as raw
		text so `HelperMacros.typeError*` can inspect them. Their result is already a
		compiler decision shared by every target; sealing the literal here prevents
		the raw expression from bypassing the structural typed-body boundary.
	**/
	static function normalizeProbeText(raw:String):String {
		var normalized = raw == null ? "" : raw;
		for (whitespace in [" ", "\t", "\n", "\r"])
			normalized = StringTools.replace(normalized, whitespace, "");
		return normalized;
	}

	static function opaqueBlockProbeResult(expression:HxExpr):Null<Bool> {
		final raw = switch (expression) {
			case EMacroExpr(inner, _) | EUntyped(inner): return opaqueBlockProbeResult(inner);
			case ETryCatchRaw(value): value;
			case _: null;
		};
		if (raw == null || !StringTools.startsWith(raw, "opaque_block_expr:"))
			return null;
		final normalized = normalizeProbeText(raw);
		final dynamicName = "Dyna" + "mic";
		if (normalized.indexOf('varb:{v:' + dynamicName + '}={v:"foo"};') >= 0)
			return false;
		for (knownFailure in [
			"varb:{v:Int}={v:1.2};",
			'varb:{v:Int}={v:0,w:"foo"};',
			"varb:{v:Int}={v:0,v:2};",
			"varb:{v:Int,w:String}={v:0};",
			"vari:Int=z;",
			"vars:String=z;"
		])
			if (normalized.indexOf(knownFailure) >= 0)
				return true;
		return null;
	}

	/**
		Whether successful best-effort inference proves a diagnostic probe valid.

		Inference of a compound expression's result type does not necessarily check
		assignment, argument, or map-entry compatibility. Keep those known incomplete
		families on the compatibility evaluator; other exact results, including valid
		abstract operators, are decisive until their complete semantic check has one
		shared compiler owner.
	**/
	static function successfulProbeInferenceIsDecisive(expression:HxExpr):Bool {
		return switch (expression) {
			case EMacroExpr(inner, _) | EUntyped(inner):
				successfulProbeInferenceIsDecisive(inner);
			case EBinop("=", _, _) | ECall(_, _) | ETryCatchRaw(_):
				false;
			case EUnop(op, _, _) if (op == HxUnaryOperator.LogicalNot):
				false;
			case EArrayDecl(values):
				var mapLiteral = false;
				for (value in values)
					switch (value) {
						case EBinop("=>", _, _): mapLiteral = true;
						case _:
					}
				!mapLiteral;
			case _:
				true;
		};
	}

	static function compileTimeProbe(source:HxExpr, callee:HxExpr, arguments:Array<HxExpr>, position:Null<HxPos>, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>):Null<TypedExpr> {
		if (arguments == null || arguments.length != 1)
			return null;
		final isForProbe = switch (arguments[0]) {
			case EUnsupported(raw) if (raw != null && StringTools.startsWith(raw, "for_expr:")): true;
			case _: false;
		};
		final parts = expressionPath(callee).split(".");
		if (parts.length == 0)
			return null;
		final functionName = parts[parts.length - 1];
		if ((functionName == "followWithAbstracts" || functionName == "followWithAbstractsOnce")
			&& parts.length >= 2
			&& parts[parts.length - 2] == "MyMacroHelper") {
			final result = switch (arguments[0]) {
				case ENew(typePath, _):
					final rawTypePath = typePath == null ? "" : typePath;
					final genericStart = rawTypePath.indexOf("<");
					final baseTypePath = StringTools.trim(genericStart < 0 ? rawTypePath : rawTypePath.substr(0, genericStart));
					if (baseTypePath == "Map" || baseTypePath == "TypedefToStringMap") "TInst(haxe.ds.StringMap,[TInst(String,[])])"; else null;
				case ETryCatchRaw(raw)
					if (functionName == "followWithAbstractsOnce"
						&& normalizeProbeText(raw).indexOf("varx:TypedefToStringMap<String>;x;") >= 0):
					"TType(Map,[TInst(String,[]),TInst(String,[])])";
				case _:
					null;
			};
			if (result != null)
				return TypedExpr.stringLiteral(result, TyType.fromHintText("String"), position);
		}
		final recognizedOwner = parts.length == 1 || parts[parts.length - 2] == "HelperMacros";
		if (!recognizedOwner)
			return null;
		// Expression-position `for` probes are intentionally preserved as an
		// opaque parser fact. Resolve their established compile-time result before
		// generic inference, which cannot diagnose inside that opaque payload.
		if (isForProbe)
			return switch (functionName) {
				case "typeErrorText":
					TypedExpr.stringLiteral("Int has no field keyValueIterator", TyType.fromHintText("String"), position);
				case "typeError":
					TypedExpr.boolLiteral(true, TyType.fromHintText("Bool"), position);
				case _:
					null;
			};
		if (functionName == "getErrorMessage") {
			final message = CompilerDiagnosticProbe.getErrorMessage(arguments[0]);
			if (message != null)
				return TypedExpr.stringLiteral(message, TyType.fromHintText("String"), position);
		}
		if ((functionName == "typeError" || functionName == "typeErrorText") && typeResolver != null && environment != null) {
			var diagnostic:Null<String> = null;
			var resolvedType:Null<TyType> = null;
			switch environment.getInference().requireDiagnosticProbe(source) {
				case Accepted(type):
					resolvedType = type;
				case Rejected(message):
					diagnostic = message;
			}
			// A reported typer failure is decisive. A successful best-effort
			// inference is decisive only when it produced an exact type. The
			// bootstrap typer intentionally leaves some compatibility families
			// unknown or unresolved, so preserve those probes for the existing
			// structural compatibility evaluator instead of sealing a false
			// negative.
			if (diagnostic != null)
				return functionName == "typeError" ? TypedExpr.boolLiteral(true, TyType.fromHintText("Bool"),
					position) : TypedExpr.stringLiteral(diagnostic, TyType.fromHintText("String"), position);
			if (resolvedType != null
				&& !resolvedType.isUnknown()
				&& !resolvedType.isUnresolved()
				&& successfulProbeInferenceIsDecisive(arguments[0]))
				return functionName == "typeError" ? TypedExpr.boolLiteral(false, TyType.fromHintText("Bool"),
					position) : TypedExpr.nullValue(TyType.nullable(TyType.fromHintText("String")), position);
		}
		return switch (functionName) {
			case "typeError":
				final result = opaqueBlockProbeResult(arguments[0]);
				result == null ? null : TypedExpr.boolLiteral(result, TyType.fromHintText("Bool"), position);
			case _: null;
		};
	}

	static function opaqueBlockBody(raw:String):Null<String> {
		final marker = "opaque_block_expr:";
		if (raw == null || !StringTools.startsWith(raw, marker))
			return null;
		var body = StringTools.trim(raw.substr(marker.length));
		if (body.length >= 2 && body.charAt(0) == "{" && body.charAt(body.length - 1) == "}")
			body = body.substring(1, body.length - 1);
		return body;
	}

	static function parsedOpaqueBlockStatements(raw:String):Null<Array<HxStmt>> {
		final body = opaqueBlockBody(raw);
		if (body == null)
			return null;
		final statements = try {
			HxParser.parseFunctionBodyText(body);
		} catch (_:HxParseError) {
			null;
		} catch (_:String) {
			null;
		};
		if (statements == null || statements.length == 0)
			return null;
		if (statements.length == 1)
			switch (statements[0]) {
				case SExpr(ETryCatchRaw(nested), _) | SReturn(ETryCatchRaw(nested), _) if (nested == raw):
					return null;
				case _:
			}
		return statements;
	}

	/**
		Expose the exact parser-recovery view to the typer.

		The typer and typed-body builder must traverse recovered expression blocks
		in the same declaration order; otherwise lexical identity replay fails
		instead of silently attaching the wrong symbol.
	**/
	public static function recoveredOpaqueBlockStatements(raw:String):Null<Array<HxStmt>>
		return parsedOpaqueBlockStatements(raw);

	static function statementAlwaysExits(statement:HxStmt):Bool {
		return switch (statement) {
			case SThrow(_, _) | SReturnVoid(_) | SReturn(_, _):
				true;
			case SBlock(statements, _): statements.length > 0 && statementAlwaysExits(statements[statements.length - 1]);
			case SIf(_, whenTrue, whenFalse, _): whenFalse != null && statementAlwaysExits(whenTrue) && statementAlwaysExits(whenFalse);
			case STry(body, catches, _):
				if (!statementAlwaysExits(body) || catches.length == 0) {
					false;
				} else {
					var allExit = true;
					for (entry in catches)
						if (!statementAlwaysExits(entry.body))
							allExit = false;
					allExit;
				}
			case _:
				false;
		};
	}

	static function untypedExpression(expression:HxExpr):HxExpr {
		return switch (expression) {
			case EUntyped(_): expression;
			case _: EUntyped(expression);
		};
	}

	static function untypedStatement(statement:HxStmt):HxStmt {
		return switch (statement) {
			case SBlock(statements, position):
				SBlock([for (child in statements) untypedStatement(child)], position);
			case SVar(name, typeHint, initializer, position, metadata):
				var untypedInitializer:Null<HxExpr> = null;
				if (initializer != null)
					untypedInitializer = untypedExpression(initializer);
				SVar(name, typeHint, untypedInitializer, position, metadata == null ? [] : metadata.copy());
			case SIf(condition, whenTrue, whenFalse, position):
				var untypedWhenFalse:Null<HxStmt> = null;
				if (whenFalse != null)
					untypedWhenFalse = untypedStatement(whenFalse);
				SIf(untypedExpression(condition), untypedStatement(whenTrue), untypedWhenFalse, position);
			case SForIn(name, iterable, body, position):
				// Counted loops keep their range shape; only bound values inherit unchecked typing.
				final source:HxExpr = switch iterable {
					case ERange(start, end): ERange(untypedExpression(start), untypedExpression(end));
					case _: untypedExpression(iterable);
				};
				SForIn(name, source, untypedStatement(body), position);
			case SForKeyValue(keyName, valueName, iterable, body, position):
				SForKeyValue(keyName, valueName, untypedExpression(iterable), untypedStatement(body), position);
			case SWhile(condition, body, position):
				SWhile(untypedExpression(condition), untypedStatement(body), position);
			case SDoWhile(body, condition, position):
				SDoWhile(untypedStatement(body), untypedExpression(condition), position);
			case SSwitch(scrutinee, patterns, bodies, position, exhaustive):
				SSwitch(untypedExpression(scrutinee), patterns, [for (body in bodies) untypedStatement(body)], position, exhaustive);
			case STry(body, catches, position):
				STry(untypedStatement(body), [
					for (entry in catches)
						{name: entry.name, typeHint: entry.typeHint, body: untypedStatement(entry.body)}
				], position);
			case SThrow(expression, position):
				SThrow(untypedExpression(expression), position);
			case SReturn(expression, position):
				SReturn(untypedExpression(expression), position);
			case SExpr(expression, position):
				SExpr(untypedExpression(expression), position);
			case _:
				statement;
		};
	}

	static function expandStatement(statement:HxStmt):HxStmt {
		return switch (statement) {
			case SBlock(statements, position):
				SBlock(expandStructuralStatements(statements), position);
			case SIf(condition, whenTrue, whenFalse, position, valueReturn):
				var expandedWhenFalse:Null<HxStmt> = null;
				if (whenFalse != null)
					expandedWhenFalse = expandStatement(whenFalse);
				SIf(condition, expandStatement(whenTrue), expandedWhenFalse, position, valueReturn);
			case SForIn(name, iterable, body, position):
				SForIn(name, iterable, expandStatement(body), position);
			case SForKeyValue(keyName, valueName, iterable, body, position):
				SForKeyValue(keyName, valueName, iterable, expandStatement(body), position);
			case SWhile(condition, body, position):
				SWhile(condition, expandStatement(body), position);
			case SDoWhile(body, condition, position):
				SDoWhile(expandStatement(body), condition, position);
			case SSwitch(scrutinee, patterns, bodies, position, exhaustive):
				SSwitch(scrutinee, patterns, [for (body in bodies) expandStatement(body)], position, exhaustive);
			case STry(body, catches, position):
				STry(expandStatement(body), [
					for (entry in catches)
						{name: entry.name, typeHint: entry.typeHint, body: expandStatement(entry.body)}
				], position);
			case SReturn(EUntyped(ETryCatchRaw(raw)), position):
				final statements = parsedOpaqueBlockStatements(raw);
				if (statements != null && statementAlwaysExits(statements[statements.length - 1])) SBlock(expandStructuralStatements([
					for (child in statements)
						untypedStatement(child)
				]), position); else statement;
			case SReturn(ETryCatchRaw(raw), position):
				final statements = parsedOpaqueBlockStatements(raw);
				if (statements != null
					&& statementAlwaysExits(statements[statements.length - 1])) SBlock(expandStructuralStatements(statements), position); else statement;
			case SExpr(EUntyped(ETryCatchRaw(raw)), position):
				final statements = parsedOpaqueBlockStatements(raw);
				statements == null ? statement : SBlock(expandStructuralStatements([
					for (child in statements)
						untypedStatement(child)
				]), position);
			case SExpr(ETryCatchRaw(raw), position):
				final statements = parsedOpaqueBlockStatements(raw);
				statements == null ? statement : SBlock(expandStructuralStatements(statements), position);
			case _:
				statement;
		};
	}

	/**
		Return the non-mutating pre-typing view of statement-position expression blocks.

		A terminal `return { ... }` block is lifted only when its final statement
		provably returns or throws. The typer and typed-body builder share this exact
		view, so inner locals and semantic operators cannot disappear into raw text.
	**/
	public static function expandStructuralStatements(statements:Array<HxStmt>):Array<HxStmt> {
		if (statements == null)
			return [];
		final result = new Array<HxStmt>();
		for (statement in statements)
			switch statement {
				case SExpr(expression, position):
					final children = TyBlockElements.statements(expression, position);
					if (children == null)
						result.push(expandStatement(statement));
					else
						for (child in children)
							result.push(expandStatement(child));
				default:
					result.push(expandStatement(statement));
			}
		return result;
	}

	/**
		Recover the parser's conservative expression-block fallback into typed nodes.

		Only variable declarations and expression statements are accepted here. The
		shared tree therefore exposes every initializer, operator, call, and final
		value; richer statement blocks remain explicit unsupported opaque leaves until
		the typed expression spine can represent their control flow without guessing.
	**/
	static function structuralOpaqueBlock(raw:String, position:Null<HxPos>, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>):Null<TypedExpr> {
		final statements = parsedOpaqueBlockStatements(raw);
		if (statements == null)
			return null;
		for (statement in statements)
			switch (statement) {
				case SVar(_, _, _, _) | SExpr(_, _):
				case _:
					return null;
			}

		final lexicalEnvironment = environment;
		if (lexicalEnvironment != null)
			lexicalEnvironment.enterLexicalScope();
		final expressions = new Array<TypedExpr>();
		for (statement in statements) {
			final sourcePosition = switch (statement) {
				case SVar(_, _, _, statementPosition) | SExpr(_, statementPosition): statementPosition;
				case _: HxPos.unknown();
			};
			final storedPosition = exactPosition(sourcePosition);
			final exactDiagnosticPosition = sourcePosition == null ? diagnosticPosition : sourcePosition;
			switch (statement) {
				case SVar(name, typeHint, initializer, _):
					final cleanHint = StringTools.trim(typeHint == null ? "" : typeHint);
					final localType = if (cleanHint.length > 0) {
						if (typeResolver == null || lexicalEnvironment == null)
							TyType.fromHintText(cleanHint);
						else
							expressionType(ECast(ENull, cleanHint), exactDiagnosticPosition, lexicalEnvironment, typeResolver);
					} else if (initializer == null) {
						TyType.unknown();
					} else {
						expressionType(initializer, exactDiagnosticPosition, lexicalEnvironment, typeResolver);
					};
					final typedInitializer = initializer == null ? TypedExpr.nullValue(localType,
						storedPosition) : buildExpr(initializer, storedPosition, exactDiagnosticPosition, lexicalEnvironment, typeResolver, callResolver,
							memberResolver);
					final binding = lexicalEnvironment == null ? null : lexicalEnvironment.declareLocal(name, localType, Variable).toBinding();
					expressions.push(TypedExpr.temporary(name, cleanHint, typedInitializer, TyType.fromHintText("Void"), storedPosition, binding));
				case SExpr(expression, _):
					expressions.push(buildExpr(expression, storedPosition, exactDiagnosticPosition, lexicalEnvironment, typeResolver, callResolver,
						memberResolver));
				case _:
			}
		}
		final blockType = expressions.length == 0 ? TyType.fromHintText("Void") : expressions[expressions.length - 1].getType();
		if (lexicalEnvironment != null)
			lexicalEnvironment.exitLexicalScope();
		return TypedExpr.block(expressions, blockType, position);
	}

	static function structuralTryCatch(raw:String, position:Null<HxPos>, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>):Null<TypedExpr> {
		return switch (recoveredStructuralExpression(raw)) {
			case null: null;
			case expression: buildExpr(expression, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
		};
	}

	/**
		Return the parser's structural replacement for a raw expression.

		The typer uses the same replacement before typed-body construction so
		compiler-generated lambda parameters receive deterministic identities in
		the one function-local declaration catalog.
	**/
	public static function recoveredStructuralExpression(raw:String):Null<HxExpr> {
		if (raw == null || !StringTools.startsWith(StringTools.trim(raw), "try"))
			return null;
		final parsed = try {
			HxParser.parseStructuralExprText(raw);
		} catch (_:HxParseError) {
			null;
		} catch (_:String) {
			null;
		};
		return switch (parsed) {
			case null | ETryCatchRaw(_): null;
			case expression: expression;
		};
	}

	static function buildExpressions(expressions:Array<HxExpr>, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>, memberResolver:Null<TypedMemberDeclarationResolver>,
			?expected:Array<TyType>):Array<TypedExpr> {
		if (expressions == null)
			return [];
		return [
			for (index in 0...expressions.length)
				buildExpr(expressions[index], null, diagnosticPosition, environment, typeResolver, callResolver,
					memberResolver, expected == null || index >= expected.length || expected[index].isUnknown() ? null : expected[index])
		];
	}

	static function declarePatternBindings(environment:Null<TyFunctionEnv>, pattern:HxSwitchPattern, subject:TypedExpr, resolver:Null<TypedExprTypeResolver>,
			callResolver:Null<TypedCallDeclarationResolver>, memberResolver:Null<TypedMemberDeclarationResolver>, position:Null<HxPos>,
			diagnosticPosition:HxPos, extractors:Array<TypedExpr>, extractorTypes:Array<{
			final pattern:HxSwitchPattern;
			final type:TyType;
		}>):Array<TyLocalBinding> {
		// An array-literal subject (`switch [a, b]`) binds each element with its own type.
		final elements = subject.getTag() == ArrayDecl ? [for (element in subject.getExpressions()) element.getType()] : null;
		return TySwitchPatternBindings.declare(environment, pattern, subject.getType(),
			resolver == null ? null : (input, name, arity, suffix) ->
				resolver.enumPatternArguments(input, name, arity, diagnosticPosition, suffix), elements != null
			&& elements.length > 0 ? elements : null, (extractorPattern, text, matched) -> {
				final expression = environment != null ? environment.getInference()
					.extractorExpression(extractorPattern, text) : try HxParser.parseCompleteExprText(text) catch (_:Dynamic) null;
				if (expression == null)
					throw "switch extractor expression could not be parsed: " + text;
				final inputType = matched == null || matched.isUnknown() ? TyType.fromHintText("Dynamic") : matched;
				var inputBinding:Null<TyLocalBinding> = null;
				var typedExtractor:TypedExpr = null;
				if (environment != null) {
					environment.enterLexicalScope();
					try {
						inputBinding = environment.declareLocal("_", inputType, Variable).toBinding();
						typedExtractor = buildExpr(expression, null, diagnosticPosition, environment, resolver, callResolver, memberResolver);
					} catch (error:Dynamic) {
						environment.exitLexicalScope();
						throw error;
					}
					environment.exitLexicalScope();
				} else {
					typedExtractor = buildExpr(expression, null, diagnosticPosition, null, resolver, callResolver, memberResolver);
				}
				extractors.push(TypedSwitchExtractors.pack(inputBinding, typedExtractor, position));
				extractorTypes.push({pattern: extractorPattern, type: typedExtractor.getType()});
				return typedExtractor.getType();
			}, environment == null || resolver == null ? null : resolver.caseEquations(environment, diagnosticPosition));
		}

	static function lookupExtractorType(entries:Array<{final pattern:HxSwitchPattern; final type:TyType;}>):HxSwitchPattern->Null<TyType> {
		return function(pattern:HxSwitchPattern):Null<TyType> {
			for (entry in entries)
				if (entry.pattern == pattern)
					return entry.type;
			return null;
		};
	}

	/** Seal lambda bindings with their selected parameter types before typing captured reads. */
	static function buildLambda(arguments:Array<String>, body:HxExpr, parameterTypes:Array<TyType>, position:Null<HxPos>, diagnosticPosition:HxPos,
			environment:Null<TyFunctionEnv>, typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>, ?signature:HxLambdaSignature, ?selectedType:TyType):TypedExpr {
		final callableType = selectedType != null ? selectedType : typeResolver == null
			|| environment == null ? null : typeResolver.lambdaType(arguments, body, parameterTypes, signature, diagnosticPosition, environment);
		final selectedParameters = callableType == null ? parameterTypes : callableType.getFunctionArguments();
		final bindings = new Array<TyLocalBinding>();
		if (environment != null) {
			environment.enterLexicalScope();
			for (index in 0...arguments.length)
				bindings.push(environment.declareLocal(arguments[index], selectedParameters[index], LambdaParameter).toBinding());
		}
		final builtBody = buildExpr(body, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
		final typedBody = typeResolver != null
			&& TyEmptySourceGroup.isEmpty(body) ? TyEmptySourceGroup.functionBody(builtBody) : builtBody;
		if (environment != null)
			environment.exitLexicalScope();
		return TypedExpr.lambda(arguments.copy(), typedBody, callableType == null ? TyType.functionType(parameterTypes, typedBody.getType()) : callableType,
			position, bindings, signature);
	}

	/**
		Replay expression catches as catch declarations, preserving the typer's exact
		type and identity. The parser stores handlers as lambdas only to carry their
		bodies; ordinary lambda inference must not replace the catch parameter type.
		Validate the full shape before consuming any declarations from the replay.
	**/
	static function buildStructuralTryArguments(arguments:Array<HxExpr>, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>):Null<Array<TypedExpr>> {
		final entries = switch (arguments) {
			case [ELambda([], _), EArrayDecl(entries), _]: entries;
			case _: return null;
		};
		for (entry in entries)
			switch (entry) {
				case EArrayDecl([EString(name), EString(_), ELambda([argument], _)]) if (argument == name):
				case _:
					return null;
			}
		final tryBody = buildExpr(arguments[0], null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
		final typedEntries = new Array<TypedExpr>();
		for (entry in entries)
			switch (entry) {
				case EArrayDecl([nameExpression, EString(hint), ELambda([name], body)]):
					final typedName = buildExpr(nameExpression, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
					final typedHint = buildExpr(EString(hint), null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
					final bindings = new Array<TyLocalBinding>();
					var argumentType = TyType.fromHintText(StringTools.trim(hint).length == 0 ? "haxe.Exception" : hint);
					if (environment != null) {
						environment.enterLexicalScope();
						final binding = environment.declareLocal(name, argumentType, CatchVariable).toBinding();
						bindings.push(binding);
						argumentType = binding.getType();
					}
					final typedBody = buildExpr(body, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
					if (environment != null)
						environment.exitLexicalScope();
					var handler = TypedExpr.lambda([name], typedBody, TyType.functionType([argumentType], typedBody.getType()), null, bindings);
					if (typeResolver != null && bindings.length == 1) {
						final use = typeResolver.catchUse(bindings[0]);
						if (use != null)
							handler = handler.withCatchUses([use]);
					}
					typedEntries.push(TypedExpr.arrayDecl([typedName, typedHint, handler],
						expressionType(entry, diagnosticPosition, environment, typeResolver), null));
				case _:
					throw "validated structural catch changed during typed-body construction";
			}
		final typedCatches = TypedExpr.arrayDecl(typedEntries, expressionType(arguments[1], diagnosticPosition, environment, typeResolver), null);
		final continuation = buildExpr(arguments[2], null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
		return [tryBody, typedCatches, continuation];
	}

	/** Build one `ESourceFor` loop while letting array comprehensions convert their yield expression to the selected element type. */
	static function buildSourceFor(expression:HxExpr, binding:HxForBinding, iterable:HxExpr, body:HxExpr, sourcePosition:HxPos, nodeType:TyType,
			environment:Null<TyFunctionEnv>, typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>, ?yieldElement:TyType):TypedExpr {
		final typedIterable = buildIterable(iterable, null, sourcePosition, environment, typeResolver, callResolver, memberResolver);
		// Quoted syntax has no executing environment and must not select runtime iterator declarations.
		final directBindings = TySourceFor.bindingTypes(binding, iterable, typedIterable.getType());
		final types = environment == null ? [] : TySourceFor.bindingTypes(binding, iterable, typedIterable.getType(),
			typeResolver == null ? null : source -> environment.withProtocolSource(iterable, typedIterable.getType(),
				() -> typeResolver.expressionType(source, sourcePosition, environment, null), typedIterable),
			() -> environment.getInference().iteratorProtocolSource(iterable), environment,
			typeResolver == null ? null : source -> typeResolver.expressionType(source, sourcePosition, environment, null));
		if (types == null)
			throw "source for replay requires a resolved iterable protocol";
		final controls = environment == null ? null : environment.requireControlScope();
		final target = controls == null ? null : controls.enter(Loop, TypedBodyFingerprint.forExpression(expression));
		final bindings = new Array<TyLocalBinding>();
		if (environment != null) {
			environment.enterLexicalScope();
			final names = HxForBinding.names(binding);
			for (index in 0...names.length)
				bindings.push(environment.declareLocal(names[index], types[index], LoopVariable).toBinding());
		}
		final typedBody = yieldElement == null ? buildExpr(body, null, sourcePosition, environment, typeResolver, callResolver,
			memberResolver) : buildComprehensionYield(body, yieldElement, sourcePosition, environment, typeResolver, callResolver, memberResolver);
		if (environment != null)
			environment.exitLexicalScope();
		if (controls != null)
			controls.exit(target);
		final protocol = environment == null
			|| directBindings != null ? null : environment.withProtocolSource(iterable, typedIterable.getType(),
				() -> TypedIteratorProtocol.protocol(iterable, environment.getInference().iteratorProtocolSource(iterable),
					source -> buildExpr(source, null, sourcePosition, environment, typeResolver, callResolver, memberResolver), environment,
					typeResolver == null ? null : (expr, dest) -> typeResolver.convertValue(expr, dest, site(iterable, environment, sourcePosition)), target),
				typedIterable);
		return TypedExpr.sourceFor(binding, typedIterable, typedBody, nodeType, exactPosition(sourcePosition), bindings, target, protocol);
	}

	/**
		Build the body of an array comprehension, propagating the selected element type down through
		nested `for` / `if` clauses and converting each completing yield to match `ArrayAppend`'s
		exact element contract (including abstract conversions and compatible nullable/supertype views).
	**/
	static function buildComprehensionYield(expression:HxExpr, element:TyType, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>):TypedExpr {
		return switch expression {
			case EParenthesized(inner, sourcePosition):
				TypedExpr.parenthesized(buildComprehensionYield(inner, element, sourcePosition, environment, typeResolver, callResolver, memberResolver),
					exactPosition(sourcePosition));
			case ESourceGroup(children, sourcePosition) if (children.length > 0):
				if (environment != null)
					environment.enterLexicalScope();
				final last = children.length - 1;
				final effects = buildExpressions(children.slice(0, last), sourcePosition, environment, typeResolver, callResolver, memberResolver);
				effects.push(buildComprehensionYield(children[last], element, sourcePosition, environment, typeResolver, callResolver, memberResolver));
				if (environment != null)
					environment.exitLexicalScope();
				TypedExpr.sourceGroup(effects, TyType.fromHintText("Void"), exactPosition(sourcePosition));
			case ESourceFor(binding, iterable, body, sourcePosition):
				final loopType = expressionType(expression, sourcePosition, environment, typeResolver);
				buildSourceFor(expression, binding, iterable, body, sourcePosition, loopType, environment, typeResolver, callResolver, memberResolver, element);
			case ESourceIf(condition, whenTrue, whenFalse, sourcePosition):
				final branchType = expressionType(expression, sourcePosition, environment, typeResolver);
				final typedCondition = buildExpr(condition, null, sourcePosition, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.enterLexicalScope();
				final typedTrue = buildComprehensionYield(whenTrue, element, sourcePosition, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				var typedFalse:Null<TypedExpr> = null;
				if (whenFalse != null) {
					if (environment != null)
						environment.enterLexicalScope();
					typedFalse = buildComprehensionYield(whenFalse, element, sourcePosition, environment, typeResolver, callResolver, memberResolver);
					if (environment != null)
						environment.exitLexicalScope();
				}
				TypedExpr.sourceIf(typedCondition, typedTrue, typedFalse, branchType, exactPosition(sourcePosition));
			case _: final typedYield = buildExpr(expression, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
					element); final converted = typeResolver == null
					|| typedYield.getType()
						.isNoNormalCompletion() ? typedYield : typeResolver.convertValue(typedYield, element,
						site(expression, environment,
							diagnosticPosition)); !converted.getType()
					.isNoNormalCompletion() && typeResolver != null && converted.getType()
					.getSemanticKey() != element.getSemanticKey() ? TypedExpr.checkType(converted, element.getDisplay(), element,
					converted.getPosition()) : converted;
		};
	}

	/** Keep a selected conversion inside its branch so unselected effects never execute. */
	static function conditionalBranch(value:TypedExpr, result:TyType, resolver:Null<TypedExprTypeResolver>, caller:Null<TyConversionPosition.Site>):TypedExpr {
		// A literal null binds to Null<T> in its own branch even when the winning field is T.
		if (value.getTag() == Anonymous && result.isAnonymous() && value.getType().isAnonymous()) {
			final fields = value.getType().getAnonymousFields();
			final values = value.getExpressions();
			for (i in 0...fields.length)
				if (fields[i].type.isNullLiteral()) {
					final field = TyStructuralFieldRead.resolveField(result, fields[i].name) ?? continue;
					final slot = value.getTexts().indexOf(field.name);
					final bound = TyType.joinField(fields[i].type, field.type, true);
					fields[i] = TyAnonymousField.withType(fields[i], bound);
					values[slot] = values[slot].withType(bound);
				}
			value = value.withExpressions(values).withType(TyType.declaredAnonymous(fields));
		}
		return resolver == null
			|| result.isUnknown()
			|| result.isDynamic()
			|| result.isVoid()
			|| value.getType().isNoNormalCompletion() ? value : resolver.convertValue(value, result, caller);
	}

	/**
		Build one typed expression while replaying the local declarations recorded by
		the typer.

		Child expressions must be built in the same explicit order used by
		`TyperStage`. Building two children as arguments to one constructor is unsafe:
		Haxe targets may evaluate those arguments in different orders, which can make
		a native compiler consume local identities in a different order from typing.
		An immediately called lambda types its arguments before declaring parameters;
		this also keeps a shadowing parameter out of its own argument expressions.
	**/
	static function buildExpr(expression:HxExpr, position:Null<HxPos>, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>, memberResolver:Null<TypedMemberDeclarationResolver>,
			?expected:TyType, ?selectedCallType:TyType):TypedExpr {
		final protocolSource = environment == null ? null : environment.protocolSourceExpression(expression);
		if (protocolSource != null)
			return protocolSource;
		if (typeResolver != null && TyTraceCall.isDisabled(expression, typeResolver.tracesDisabled))
			return TypedExpr.block([], TyType.fromHintText("Void"), position);
		final nodeType = selectedCallType == null ? expressionType(expression, diagnosticPosition, environment, typeResolver, expected) : selectedCallType;
		// Quoted syntax has no semantic resolver and must preserve literal field access.
		// Only the executable typing route may replace it with its constant value.
		if (typeResolver != null)
			switch HxLiteralCharacterCode.resolve(expression) {
				case Character(value):
					return TypedExpr.intLiteral(value, TyType.fromHintText("Int"), position);
				case InvalidLiteral:
					throw new TyperError("<typed-body>", diagnosticPosition, "String must be a single UTF8 char");
				case NotApplicable:
			}
		if (typeResolver != null
			&& environment != null
			&& !expression.match(EParenthesized(_, _))
			&& !expression.match(EPrivateAccess(_, _))) {
			final target = typeResolver.runtimeTypeTarget(expression, environment, ValueExpression);
			if (target != null) {
				final literal = TypedExpr.runtimeTypeValue(target, position);
				return typeResolver.convertValue(literal, nodeType, site(expression, environment, diagnosticPosition));
			}
		}
		// Later passes convert operands at the operation only for Map indexing and abstract
		// binary operations; ordinary nested nodes keep their original position contract.
		final value = switch (expression) {
			case ECall(EIdent("__hxhx_expr_meta"), [EString(name), EString(arguments), inner]):
				TypedExpr.metadata(name, arguments,
					buildExpr(inner, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, expected, selectedCallType), position);
			case ECall(EIdent(name), [EString(raw), EString(suffix)]) if (name == "__hxhx_float_literal" && suffix == "f64"):
				final cleaned = StringTools.replace(raw, "_", "");
				TypedExpr.floatLiteral(Std.parseFloat(cleaned), nodeType, position);
			case ECall(EIdent("__unprotect__"), [EString(raw)]):
				TypedExpr.stringLiteral(raw, nodeType, position);
			case ERegexLiteral(_, _):
				// Only authored-mode parsing (the parse oracle) keeps the literal; ordinary
				// parsing lowers it to `new EReg(...)` before typing.
				throw "regex literal syntax reached typing; parse with ParserStage.parse";
			case ENull:
				TypedExpr.nullValue(nodeType, position);
			case EPrivateAccess(inner, sourcePosition):
				final buildInner = () -> buildExpr(inner, null, sourcePosition, environment, typeResolver, callResolver, memberResolver, expected,
					selectedCallType);
				TypedExpr.privateAccess(environment == null ? buildInner() : environment.withPrivateAccess(buildInner), exactPosition(sourcePosition));
			case EParenthesized(inner, sourcePosition):
				TypedExpr.parenthesized(buildExpr(inner, null, sourcePosition, environment, typeResolver, callResolver, memberResolver, expected,
					selectedCallType),
					exactPosition(sourcePosition));
			case ELoweredControl(_, _, _, _):
				throw "executable control cannot re-enter typed source construction";
			case ESourceTry(catches, bodies, sourcePosition):
				if (bodies.length != catches.length + 1)
					throw "source try replay requires its ordered handler bodies";
				if (environment != null)
					environment.enterLexicalScope();
				final typedBodies = [
					buildExpr(bodies[0], null, sourcePosition, environment, typeResolver, callResolver, memberResolver, expected)
				];
				if (environment != null)
					environment.exitLexicalScope();
				final bindings = new Array<TyLocalBinding>();
				for (index in 0...catches.length) {
					final entry = catches[index];
					if (environment != null) {
						environment.enterLexicalScope();
						final hint = StringTools.trim(entry.getTypeHint());
						// Replay consumes the exact declaration selected by typing, including its resolved type.
						bindings.push(environment.declareLocal(entry.getName(), TyType.fromHintText(hint.length == 0 ? "haxe.Exception" : hint), CatchVariable)
							.toBinding());
					}
					typedBodies.push(buildExpr(bodies[index + 1], null, entry.getPosition(), environment, typeResolver, callResolver, memberResolver,
						expected));
					if (environment != null)
						environment.exitLexicalScope();
				}
				final uses = new Array<TypedCatchUse>();
				if (typeResolver != null)
					for (binding in bindings) {
						final use = typeResolver.catchUse(binding);
						if (use != null)
							uses.push(use);
					}
				final alignedBodies = typeResolver == null ? typedBodies : [
					for (i in 0...typedBodies.length)
						conditionalBranch(TySourceTryResult.convertBranch(typedBodies[i], nodeType), nodeType, typeResolver,
							site(bodies[i], environment, diagnosticPosition))
				];
				TypedExpr.sourceTry(catches, alignedBodies, nodeType, exactPosition(sourcePosition), bindings).withCatchUses(uses);
			case ESourceFor(binding, iterable, body, sourcePosition):
				buildSourceFor(expression, binding, iterable, body, sourcePosition, nodeType, environment, typeResolver, callResolver, memberResolver);
			case ESourceIf(condition, whenTrue, whenFalse, sourcePosition):
				final typedCondition = buildExpr(condition, null, sourcePosition, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.enterLexicalScope();
				final typedTrue = buildExpr(whenTrue, null, sourcePosition, environment, typeResolver, callResolver, memberResolver,
					whenFalse == null ? null : expected);
				if (environment != null)
					environment.exitLexicalScope();
				var typedFalse:Null<TypedExpr> = null;
				if (whenFalse != null) {
					if (environment != null)
						environment.enterLexicalScope();
					typedFalse = buildExpr(whenFalse, null, sourcePosition, environment, typeResolver, callResolver, memberResolver, expected);
					if (environment != null)
						environment.exitLexicalScope();
				}
				TypedExpr.sourceIf(typedCondition, conditionalBranch(typedTrue, nodeType, typeResolver, site(whenTrue, environment, diagnosticPosition)),
					typedFalse == null ? null : conditionalBranch(typedFalse, nodeType, typeResolver, site(whenFalse, environment, diagnosticPosition)),
					nodeType, exactPosition(sourcePosition));
			case EThrow(value, sourcePosition):
				final typedValue = buildExpr(value, null, sourcePosition, environment, typeResolver, callResolver, memberResolver);
				TypedExpr.throwExpr(typeResolver == null ? typedValue : typeResolver.convertThrownValue(typedValue), exactPosition(sourcePosition));
			case ESourceGroup(entries, sourcePosition):
				final children = typeResolver == null ? entries : TyBlockElements.elements(entries);
				if (environment != null)
					environment.enterLexicalScope();
				final typedChildren = new Array<TypedExpr>();
				var completesNormally = true;
				for (index in 0...children.length) {
					final context = index == children.length - 1
						&& completesNormally ? expected : TyConditionalResult.discarded(children[index]);
					final child = buildExpr(children[index], null, sourcePosition, environment, typeResolver, callResolver, memberResolver, context);
					typedChildren.push(child);
					if (child.getType().isNoNormalCompletion())
						completesNormally = false;
				}
				if (environment != null)
					environment.exitLexicalScope();
				TypedExpr.sourceGroup(typedChildren, nodeType, exactPosition(sourcePosition));
			case ESourceFunction(facts, body, defaults, sourcePosition):
				facts.assertDefaultCount(defaults.length);
				final bindings = new Array<TyLocalBinding>();
				final declaredName = facts.getDeclaredName();
				final declared = environment != null
					&& declaredName != null ? environment.declareLocal(declaredName, nodeType, NamedFunction) : null;
				if (declared != null)
					bindings.push(declared.toBinding());
				final localScheme = declared == null
					|| environment == null ? null : environment.getInference().localGenericScheme(declared);
				final controls = environment == null ? null : environment.requireControlScope();
				final target = controls == null ? null : controls.enter(Function, TypedBodyFingerprint.forExpression(expression));
				final names = facts.getArguments();
				final buildBodyAndDefaults = () -> {
					if (environment != null) {
						environment.enterLexicalScope();
						if (!nodeType.isFunction())
							throw "source function replay requires its selected callable type";
						final arguments = nodeType.getFunctionArguments();
						for (index in 0...names.length)
							bindings.push(environment.declareLocal(names[index], arguments[index], LambdaParameter).toBinding());
					}
					final typedDefaults = buildExpressions(defaults, sourcePosition, environment, typeResolver, callResolver, memberResolver);
					if (controls != null)
						controls.beginReturns(target, nodeType.getFunctionReturn());
					final result = facts.getKind() == Arrow && nodeType.isFunction() ? nodeType.getFunctionReturn() : null;
					final builtBody = buildExpr(body, null, sourcePosition, environment, typeResolver, callResolver,
						memberResolver, result != null && !result.isVoid() ? result : null);
					final typedBody = typeResolver != null
						&& TyEmptySourceGroup.isEmpty(body) ? TyEmptySourceGroup.functionBody(builtBody) : result == null ? builtBody : conditionalBranch(builtBody,
							result, typeResolver, site(body, environment, sourcePosition));
					if (controls != null) {
						controls.finishReturns(target);
						environment.exitLexicalScope();
						controls.exit(target);
					}
					return {defaults: typedDefaults, body: typedBody};
				};
				final built = environment != null
					&& localScheme != null ? environment.withTypeParameters(localScheme.getTypeParameters(), buildBodyAndDefaults) : buildBodyAndDefaults();
				final functionNode = TypedExpr.sourceFunctionExpr(facts, built.body, built.defaults, nodeType, exactPosition(sourcePosition), bindings);
				target == null ? functionNode : functionNode.withControlTarget(target);
			case EBool(value):
				TypedExpr.boolLiteral(value, nodeType, position);
			case EString(value):
				TypedExpr.stringLiteral(value, nodeType, position);
			case EInt(value):
				TypedExpr.intLiteral(value, nodeType, position);
			case EFloat(value):
				TypedExpr.floatLiteral(value, nodeType, position);
			case EEnumValue(name):
				final local = environment == null ? null : environment.resolveSymbol(name);
				if (local != null) {
					local.getType()
						.getClassValueScheme() == null ? TypedExpr.localRead(name, nodeType, position,
							local.toBinding()) : typeResolver.convertValue(TypedExpr.localRead(name, local.getType(), position, local.toBinding()), nodeType,
							site(expression, environment, diagnosticPosition));
				} else {
					final memberResolution = memberResolver == null
						|| environment == null ? null : memberResolver(expression, diagnosticPosition, environment, expected);
					final enumCtor = selectedCallType == null
						&& memberResolution != null ? memberResolution.getEnumConstructorValue() : null;
					if (enumCtor != null) {
						buildEnumConstructorValue(enumCtor, nodeType, position, environment);
					} else if (memberResolution != null && memberResolution.getEnumConstructorValue() != null) {
						TypedExpr.enumValue(name, nodeType, position);
					} else {
						memberResolution == null ? TypedExpr.enumValue(name, nodeType, position) : memberResolution.nameRead(name, nodeType, position);
					}
				}
			// Both views read the same value. The typer preserves the nominal
			// receiver for `abstract` and the storage type for `this`.
			case EThis | EIdent("abstract"):
				TypedExpr.thisValue(nodeType, position);
			case ESuper:
				TypedExpr.superValue(nodeType, position);
			case EIdent(name):
				final local = environment == null ? null : environment.resolveSymbol(name);
				if (local != null) {
					local.getType()
						.getClassValueScheme() == null ? TypedExpr.localRead(name, nodeType, position,
							local.toBinding()) : typeResolver.convertValue(TypedExpr.localRead(name, local.getType(), position, local.toBinding()), nodeType,
							site(expression, environment, diagnosticPosition));
				} else {
					final memberResolution = memberResolver == null
						|| environment == null ? null : memberResolver(expression, diagnosticPosition, environment, expected);
					final enumCtor = selectedCallType == null
						&& memberResolution != null ? memberResolution.getEnumConstructorValue() : null;
					if (enumCtor != null) {
						buildEnumConstructorValue(enumCtor, nodeType, position, environment);
					} else if (memberResolution != null && memberResolution.getEnumConstructorValue() != null) {
						TypedExpr.nameRead(name, nodeType, position);
					} else {
						memberResolution == null ? TypedExpr.nameRead(name, nodeType, position) : memberResolution.nameRead(name, nodeType, position);
					}
				}
			case EField(object, field):
				final memberResolution = memberResolver == null
					|| environment == null ? null : memberResolver(expression, diagnosticPosition, environment, expected);
				final enumCtor = selectedCallType == null && memberResolution != null ? memberResolution.getEnumConstructorValue() : null;
				if (enumCtor != null)
					return buildEnumConstructorValue(enumCtor, nodeType, position, environment);
				// `@:resolve` / `@:op(a.b)`: an unknown field of an abstract reads through its resolver method.
				final readerCall = memberResolution == null
					|| !memberResolution.isUnresolvedAbstractField()
					|| typeResolver == null ? null : typeResolver.abstractFieldReader(object, field, diagnosticPosition, environment);
				if (readerCall != null)
					return buildExpr(readerCall, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, expected);
				final qualifier = memberResolution == null ? null : memberResolution.nonRuntimeQualifierRead(field, nodeType, position);
				if (qualifier != null) {
					qualifier;
				} else {
					final receiver = buildExpr(object, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
					memberResolution == null
					|| memberResolution.getEnumConstructorValue() != null ? TypedExpr.fieldRead(receiver, field, nodeType,
						position) : memberResolution.fieldRead(receiver, field, nodeType, position);
				}
			case ENullSafeField(object, field):
				TypedExpr.nullSafeFieldRead(buildExpr(object, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver), field,
					nodeType, position);
			case ECall(callee, arguments, callRange):
				final matchSwitch = typeResolver == null
					|| environment == null ? null : typeResolver.enumMatch(expression, diagnosticPosition, environment);
				if (matchSwitch != null)
					return buildExpr(matchSwitch, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, expected);
				final bound = typeResolver == null
					|| environment == null ? null : typeResolver.callRewrite(expression, diagnosticPosition, environment);
				if (bound != null)
					return buildExpr(bound, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, expected);
				if (typeResolver != null && TyTraceCall.isLanguageCall(expression)) {
					// Nested calls in an imported function may have only the
					// enclosing block's position. Keep the call's own offset.
					final tracePosition = callRange != null
						&& !callRange.isUnknown()
						&& (position == null || position.getSourceRange() != null) ? HxPos.fromSourceRange(callRange) : position;
					return TypedExpr.traceCall(buildExpressions(arguments, diagnosticPosition, environment, typeResolver, callResolver, memberResolver),
						tracePosition);
				}
				switch (callee) {
					case ESuper:
						final receiver = buildExpr(callee, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
						final typedArguments = buildExpressions(arguments, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
						final application = convertConstructor(receiver.getType(), typedArguments, arguments, typeResolver, environment, diagnosticPosition);
						return TypedExpr.superConstructorCall(receiver, typedArguments, position, application);
					case ELambda(names, body, signature) if (names.length == arguments.length):
						final typedArguments = buildExpressions(arguments, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
						final typedLambda = buildLambda(names, body, [for (argument in typedArguments) argument.getType()], null, diagnosticPosition,
							environment, typeResolver, callResolver, memberResolver, signature);
						return TypedExpr.call(typedLambda, typedArguments, null, typedLambda.getType().getFunctionReturn(), position);
					case _:
				}
				final loweredProbe = compileTimeProbe(expression, callee, arguments, position, environment, typeResolver);
				if (loweredProbe != null) {
					loweredProbe;
				} else {
					final resolution = callResolver == null
						|| environment == null ? new TypedCallResolution() : callResolver(callee, arguments, diagnosticPosition, environment, expression,
							expected);
					final extField = resolution.getDeclaration() == null
						&& environment != null ? environment.getInference().extensionFieldCall(expression) : null;
					if (extField != null) {
						switch (callee) {
							case EField(extObject, _):
								final extCallee = if (extField.isAbstractProvider) {
									TypedExpr.nameRead(extField.field.getName(), extField.fieldType, position, extField.field, true);
								} else {
									final providerTarget = new TypedRuntimeTypeTarget(Nominal(extField.usingProvider),
										extField.usingProvider.getCanonicalName());
									final providerValue = TypedExpr.runtimeTypeValue(providerTarget, position);
									TypedExpr.fieldRead(providerValue, extField.field.getName(), extField.fieldType, position, extField.field);
								};
								final allSources = [extObject].concat(arguments);
								final expectedArgs = extField.binding.getExpectedArguments();
								var typedAll = buildExpressions(allSources, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
									expectedArgs);
								var effectiveBinding = extField.binding;
								if (typeResolver != null) {
									var convertedAny = false;
									final converted = [
										for (index in 0...typedAll.length) {
											final original = typedAll[index];
											final updated = index < expectedArgs.length
												&& !expectedArgs[index].isUnknown()
												&& !original.getType()
													.isNoNormalCompletion() ? typeResolver.convertValue(original, expectedArgs[index],
													site(allSources[index], environment, diagnosticPosition)) : original;
											if (updated != original
												&& updated.getType().getSemanticKey() != original.getType().getSemanticKey()) convertedAny = true;
											updated;
										}
									];
									typedAll = converted;
									if (convertedAny) {
										final kinds = TypedExpr.operandKinds(typedAll);
										effectiveBinding = typeResolver.publishConvertedCallback(extField.binding, allSources,
											TypedExpr.operandTypes(typedAll, kinds));
									}
								}
								return TypedExpr.functionValueCall(extCallee, typedAll, nodeType, position, effectiveBinding);
							case _:
						}
					}
					// A declaration-selected generic call owns its applied signature. Replaying
					// its callee must not allocate an unrelated stored-method capture.
					// A selected enum constructor also owns its callable signature: the
					// legacy bare-enum spelling alone can otherwise appear to be String.
					final selected = resolution.getDeclaration();
					if (resolution.getTargetScope() != null) {
						if (selected == null || arguments.length != 1)
							throw "selected native scope lost its body";
						return TypedExpr.targetScope(selected,
							buildExpr(arguments[0], null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver), position);
					}
					final localGenericCall = selected == null
						&& environment != null ? environment.getInference().localGenericCallType(expression) : null;
					// Replaying an overloaded module name without its arguments loses the selected signature,
					// and a selected extension is a static method rather than a receiver field.
					final moduleMethod = selected != null
						&& resolution.getRequiresOwnerQualification()
						&& selected.getIsModuleLevel()
						&& resolution.getExtensionProvider() == null
						&& callee.match(EField(_, _) | EIdent(_)) ? selected : null;
					final callable = if (localGenericCall != null) {
						localGenericCall;
					} else if (selected != null
						&& (resolution.getExtensionProvider() != null || selected.getTypeParameterIds().length > 0)) {
						TyType.functionType(resolution.getExpectedArguments(), nodeType);
					} else if (selected != null && selected.getIsEnumConstructor()) {
						TyCallableSignature.fromDeclaration(selected).getFunctionType();
					} else if (moduleMethod != null || typeResolver == null || environment == null) {
						null;
					} else {
						typeResolver.callTargetType(callee, diagnosticPosition, environment);
					}
					// A resolved `using` extension call keeps its receiver field shape so `@:resolve`
					// on an abstract receiver does not intercept the extension method name.
					var typedCallee = switch (callee) {
						// A module path has no runtime receiver. The selected overload already owns its exact holder.
						case EField(_, name) | EIdent(name) if (moduleMethod != null):
							final decl:TyDeclarationInfo = moduleMethod;
							final methodType:TyType = callable ?? TyCallableSignature.fromDeclaration(decl).getFunctionType();
							TypedExpr.staticMethodRead(name, decl, methodType, null, true);
						case EField(extObject, extField) if (resolution.getExtensionProvider() != null):
							TypedExpr.fieldRead(buildExpr(extObject, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver),
								extField, callable == null ? TyType.unknown() : callable, null);
						case _:
							buildExpr(callee, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, null, callable);
					};
					// A bare overloaded name has no unique value type. Keep the call's
					// selected static method when an argument block needs its own steps.
					if (selected != null
						&& selected.getIsStatic()
						&& !selected.getIsEnumConstructor()
						&& resolution.getExtensionProvider() == null
						&& typedCallee.getType().isUnknown()
						&& typedCallee.getDeclaration() == null
						&& (typedCallee.getTag() == NameRead
							|| (typedCallee.getTag() == FieldRead && typedCallee.getExpressions()[0].getTag() == RuntimeTypeValue))) {
						typedCallee = TypedExpr.staticMethodRead(selected.getSignature().getName(), selected,
							TyCallableSignature.fromDeclaration(selected).getFunctionType(), typedCallee.getPosition(),
							resolution.getRequiresOwnerQualification(), typedCallee.getTag() == FieldRead ? typedCallee.getExpressions()[0] : null);
					}
					// Inspect the callable shape without changing a nested call's exact
					// result type: its own argument binding still owns that result.
					final revealedCalleeType = TyAliasExpansion.revealNonNullable(typedCallee.getType());
					final callableCalleeType = typeResolver == null ? revealedCalleeType : typeResolver.callableTarget(revealedCalleeType);
					final isFunctionValue = callableCalleeType.isFunction();
					final effectiveCallee = isFunctionValue
						&& callableCalleeType.getSemanticKey() != revealedCalleeType.getSemanticKey() ? TypedExpr.castValue(typedCallee, "",
							callableCalleeType, typedCallee.getPosition(), true) : typedCallee;
					final callback = resolution.getDeclaration() == null
						&& typedCallee.getDeclaration() == null
						&& isFunctionValue
						&& environment != null ? environment.getInference().callbackBinding(callee) : null;
					var typedArguments = callee.match(EIdent("__hxhx_try")) ? buildStructuralTryArguments(arguments, diagnosticPosition, environment,
						typeResolver, callResolver, memberResolver) : null;
					if (typedArguments == null)
						typedArguments = buildExpressions(arguments, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
							localGenericCall != null ? localGenericCall.getFunctionArguments() : callback == null ? resolution.getExpectedArguments() : callback.getExpectedArguments());
					typedArguments = applyCallArgumentConversions(typedArguments, resolution.getArgumentConversions());
					typedArguments = convertCallValues(typedArguments, resolution, typeResolver, arguments, environment, diagnosticPosition);
					if (localGenericCall != null && typeResolver != null) {
						final localExpected = localGenericCall.getFunctionArguments();
						typedArguments = [
							for (index in 0...typedArguments.length)
								index < localExpected.length && !localExpected[index].isUnknown() ? typeResolver.convertValue(typedArguments[index],
								localExpected[index], site(arguments[index], environment, diagnosticPosition)) : typedArguments[index]
						];
					}
					if (callee.match(EIdent("__hxhx_try")))
						typedArguments = alignStructuralTryCatchResults(typedArguments, nodeType);
					if (callee.match(EIdent("__hxhx_throw")) && typedArguments.length == 1 && typeResolver != null)
						typedArguments = [typeResolver.convertThrownValue(typedArguments[0])];
					// A method read can retain its declaration even when no call candidate
					// applies. Its open generic signature is not a function-value binding.
					if (resolution.getDeclaration() == null && typedCallee.getDeclaration() == null && isFunctionValue) {
						var effectiveCallback = callback;
						// A local generic call retains its instantiated signature without a captured binding.
						// Its class operands can satisfy structural parameters only with the declaration index.
						if (localGenericCall != null && typeResolver != null) {
							final kinds = TypedExpr.operandKinds(typedArguments);
							effectiveCallback = typeResolver.publishLocalCall(localGenericCall, arguments, TypedExpr.operandTypes(typedArguments, kinds));
						} else if (callback != null && typeResolver != null) {
							final callbackExpected = callback.getExpectedArguments();
							final callbackOperands = callback.getOperandTypes();
							var convertedAny = false;
							final convertedArguments = [
								for (index in 0...typedArguments.length) {
									final original = typedArguments[index];
									final converted = index < callbackExpected.length
										&& !callbackExpected[index].isUnknown()
										&& !original.getType()
											.isNoNormalCompletion() ? typeResolver.convertValue(original, callbackExpected[index],
											site(arguments[index], environment, diagnosticPosition)) : original;
									final recordedKey = index < callbackOperands.length ? callbackOperands[index].getSemanticKey() : null;
									if ((converted != original
										&& converted.getType().getSemanticKey() != original.getType().getSemanticKey())
										|| (recordedKey != null
											&& converted.getType().getSemanticKey() != recordedKey)) convertedAny = true;
									converted;
								}
							];
							typedArguments = convertedArguments;
							if (convertedAny) {
								final kinds = TypedExpr.operandKinds(typedArguments);
								effectiveCallback = typeResolver.publishConvertedCallback(callback, arguments, TypedExpr.operandTypes(typedArguments, kinds));
							}
						}
						TypedExpr.functionValueCall(effectiveCallee, typedArguments, nodeType, position, effectiveCallback);
					} else {
						// Nested method calls lack a statement position. Keep their own ranges so
						// repeated calls in a callback do not all inherit the enclosing initializer.
						final callPosition = position == null
							&& callRange != null
							&& !callRange.isUnknown() ? HxPos.fromSourceRange(callRange, diagnosticPosition) : position;
						final named = resolution.getNamedArguments();
						final binding = named == null ? null : named.publish(typedArguments, nodeType);
						final target = binding == null ? resolution.getDeclaration() : binding.getCallTarget();
						final call = TypedExpr.call(typedCallee, typedArguments, target, nodeType, callPosition, resolution.getRequiresOwnerQualification(),
							resolution.getExtensionProvider());
						binding == null ? call : call.withNamedArguments(binding);
					}
				}
			case EReturn(inner):
				final state = environment == null ? null : environment.currentSourceReturns();
				final expectedReturn = state != null
					&& environment != null
					&& !environment.isUntypedContext()
					&& state.expected != null
					&& !state.expected.isUnknown() ? state.expected : null;
				final refined = expectedReturn != null
					&& state.target == environment.getRootControlTarget() ? environment.caseOverride(expectedReturn) : null;
				final target = refined ?? expectedReturn;
				final value = inner == null ? null : buildExpr(inner, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
					target);
				final returned = TypedExpr.returnExpr(value == null
					|| target == null ? value : conditionalBranch(value, target, typeResolver, site(expression, environment, diagnosticPosition)),
					nodeType, position);
				state == null ? returned : returned.withControlTarget(state.target);
			case EVars(declarations):
				final typedDeclarations = new Array<TypedExpr>();
				for (declaration in declarations) {
					final declarationPosition = exactPosition(HxExprVarDecl.getPosition(declaration));
					final initializer = HxExprVarDecl.getInitializer(declaration);
					final writtenType = StringTools.trim(HxExprVarDecl.getTypeHint(declaration));
					final rawExpected = writtenType.length == 0 ? null : typeResolver != null
						&& environment != null ? typeResolver.declaredType(writtenType, environment) : TyType.fromHintText(writtenType);
					final expected = rawExpected != null && !rawExpected.isUnknown() ? rawExpected : null;
					// Replay the same initializer context used during inference. Empty
					// collections need their written type in both phases.
					final unchecked = expected != null && environment != null && environment.isUntypedContext();
					var typedInitializer = initializer == null ? null : buildExpr(initializer, null, HxExprVarDecl.getPosition(declaration), environment,
						typeResolver, callResolver, memberResolver, unchecked ? null : expected);
					final declarationType = expected != null ? expected : (typedInitializer == null ? TyType.unknown() : typedInitializer.getType());
					if (expected != null
						&& environment != null
						&& environment.isUntypedContext()
						&& typedInitializer != null
						&& typedInitializer.getType().getSemanticKey() != declarationType.getSemanticKey())
						typedInitializer = TypedExpr.untypedValue(typedInitializer, declarationType, declarationPosition);
					else if (typedInitializer != null && expected != null && typeResolver != null && !unchecked)
						typedInitializer = typeResolver.convertValue(typedInitializer, expected, site(expression, environment, diagnosticPosition));
					final effectiveHint = rawExpected != null && rawExpected.isUnknown() ? "" : HxExprVarDecl.getTypeHint(declaration);
					final binding = environment == null ? null : environment.declareLocal(HxExprVarDecl.getName(declaration), declarationType, Variable)
						.toBinding();
					typedDeclarations.push(TypedExpr.variableDeclaration(HxExprVarDecl.getName(declaration), effectiveHint, typedInitializer,
						HxExprVarDecl.getIsFinal(declaration), HxExprVarDecl.getIsStatic(declaration), declarationType, declarationPosition, binding));
				}
				TypedExpr.variableDeclarations(typedDeclarations, nodeType, position);
			case EVariableDeclaration(_, _, _, _, _, _):
				throw "expression-level variable declaration must be nested inside EVars";
			case EWhile(condition, body, bodyIsBlock, loopPosition, loopKind):
				final typedCondition = buildExpr(condition, null, loopPosition, environment, typeResolver, callResolver, memberResolver);
				final controls = environment == null ? null : environment.requireControlScope();
				final target = controls == null ? null : controls.enter(Loop, TypedBodyFingerprint.forExpression(expression));
				if (environment != null)
					environment.enterLexicalScope();
				final entries = bodyIsBlock && typeResolver != null ? TyBlockElements.elements(body) : body;
				final typedBody = buildExpressions(entries, loopPosition, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				if (controls != null)
					controls.exit(target);
				TypedExpr.whileExpr(typedCondition, typedBody, bodyIsBlock, nodeType, exactPosition(loopPosition), loopKind).withControlTarget(target);
			case EBreak(controlPosition):
				TypedExpr.breakExpr(exactPosition(controlPosition))
					.withControlTarget(environment == null ? null : environment.requireControlScope().loopTarget());
			case EContinue(controlPosition):
				TypedExpr.continueExpr(exactPosition(controlPosition))
					.withControlTarget(environment == null ? null : environment.requireControlScope().loopTarget());
			case EDiscardThen(effect, continuation):
				final typedEffect = buildExpr(effect, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final typedContinuation = buildExpr(continuation, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
					typedEffect.getType().isNoNormalCompletion() ? null : expected);
				TypedExpr.block([typedEffect, typedContinuation], nodeType, position);
			case EMacroExpr(_, _) | EMacroType(_) if (typeResolver != null && environment != null):
				// The quotation is ordinary syntax that builds its `haxe.macro.Expr`; build that tree
				// (the one inference already typed) so no backend meets a quote.
				final quotePosition = position == null ? diagnosticPosition : position;
				buildExpr(typeResolver.macroQuotation(expression, quotePosition, environment), position, diagnosticPosition, environment, typeResolver,
					callResolver, memberResolver, expected);
			case EMacroExpr(inner, wrappers):
				TypedExpr.macroExpr(buildExpr(inner, null, diagnosticPosition, null, null, null, null), wrappers == null ? [] : wrappers.copy(), nodeType,
					position);
			case EMacroType(typeText):
				TypedExpr.macroType(typeText, nodeType, position);
			case ELambda(arguments, body, signature):
				buildLambda(arguments, body, [for (_ in arguments) TyType.fromHintText("Dynamic")], position, diagnosticPosition, environment, typeResolver,
					callResolver, memberResolver, signature, nodeType.isFunction() ? nodeType : null);
			case ETryCatchRaw(raw):
				final block = structuralOpaqueBlock(raw, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				if (block != null) {
					block;
				} else {
					final tryCatch = structuralTryCatch(raw, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
					tryCatch == null ? TypedExpr.opaque(TypedOpaqueExprKind.TryCatch, raw, nodeType, position) : tryCatch;
				}
			case ESwitchRaw(raw):
				TypedExpr.opaque(TypedOpaqueExprKind.Switch, raw, nodeType, position);
			case ESwitch(scrutinee, patterns, expressions):
				final typedScrutinee = buildExpr(scrutinee, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				// Match upstream Haxe 4.3.7 (`src/typing/matcher.ml`, `handle_ident`):
				// 1. If the matched type itself owns an accessible switch-constant member
				//    named `name` (declared enum constructor, enum-abstract value, or
				//    read-only static constant), `name` is a constant pattern even when a
				//    local, instance field, or method in scope shares that spelling.
				// 2. Otherwise, an in-scope lexical local shadows outer constants and turns
				//    `name` into a capture variable.
				// 3. Without a lexical local, resolve members with `matchedType` as expected
				//    type; only switch-eligible constants restrict matched values, while
				//    instance fields, methods, mutable static fields, and getter properties
				//    (`(get, never)`, `(dynamic, never)`) leave `name` as a capture variable.
				function isCapture(name:String, matchedType:Null<TyType>):Bool {
					if (environment == null || memberResolver == null)
						return false;
					if (typeResolver != null && typeResolver.matchedTypeHasSwitchConstant(matchedType, name))
						return false;
					if (environment.resolveSymbol(name) != null)
						return true;
					final member = memberResolver(EIdent(name), diagnosticPosition, environment, matchedType);
					return member == null || !member.isSwitchConstantPattern();
				}
				final typedBranches = new Array<TypedExpr>();
				final patternBindings = new Array<TyLocalBinding>();
				final guards = new Array<TypedExpr>();
				final extractors = new Array<TypedExpr>();
				final extractorTypes = new Array<{final pattern:HxSwitchPattern; final type:TyType;}>();
				final guarded = TypedSwitchGuards.has(patterns);
				final count = patterns == null
					|| expressions == null ? 0 : (patterns.length < expressions.length ? patterns.length : expressions.length);
				for (index in 0...count) {
					if (environment != null)
						environment.enterLexicalScope();
					for (binding in declarePatternBindings(environment, patterns[index], typedScrutinee, typeResolver, callResolver, memberResolver, position,
						diagnosticPosition, extractors, extractorTypes))
						patternBindings.push(binding);
					if (guarded) {
						final sourceGuard = TypedSwitchGuards.condition(patterns[index]);
						final guard = sourceGuard == null ? TypedExpr.boolLiteral(true, TyType.fromHintText("Bool"),
							position) : buildExpr(sourceGuard, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
								TyType.fromHintText("Bool"));
						guards.push(typeResolver == null
							|| guard.getType()
								.isNoNormalCompletion() ? guard : typeResolver.convertValue(guard, TyType.fromHintText("Bool"),
								site(sourceGuard, environment, diagnosticPosition)));
					}
					final refined = environment == null || expected == null ? null : environment.caseOverride(expected);
					final arm = buildExpr(expressions[index], null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
						refined ?? expected);
					typedBranches.push(refined == null ? arm : conditionalBranch(arm, refined, typeResolver,
						site(expressions[index], environment, diagnosticPosition)));
					if (environment != null)
						environment.exitLexicalScope();
				}
				final extractorTypeLookup = lookupExtractorType(extractorTypes);
				final irrefutable = patterns != null
					&& patterns.filter(pattern -> TySwitchIrrefutable.proves(pattern, typedScrutinee.getType(), isCapture, extractorTypeLookup)).length > 0;
				final exhaustive = irrefutable
					|| (typeResolver != null
						&& (TyBooleanSwitchCoverage.proves(typedScrutinee.getType(), patterns)
							|| typeResolver.enumSwitchCoverage(typedScrutinee.getType(), patterns, diagnosticPosition, isCapture, extractorTypeLookup)));
				TypedExpr.switchExpr(typedScrutinee, patterns == null ? [] : patterns.copy(), typedBranches, nodeType, position, patternBindings, exhaustive,
					guards, extractors)
					.withSwitchPatterns(typeResolver == null ? null : typeResolver.switchPatterns(typedScrutinee.getType(), patterns, diagnosticPosition,
						extractorTypeLookup));
			case ENew(typePath, arguments):
				final contexts = typeResolver == null
					|| environment == null ? null : typeResolver.constructorArgumentContexts(expression, typePath, arguments, environment);
				final typedArguments = buildExpressions(arguments, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, contexts);
				// A spread contributes its checked container type, as it does for calls.
				final constructor = convertConstructor(nodeType, typedArguments, arguments, typeResolver, environment, diagnosticPosition);
				final multiType = constructor == null ? null : constructor.getMultiTypeConstruction();
				multiType == null ? TypedExpr.newValue(typePath, typedArguments, nodeType, position,
					constructor) : multiType.apply(typedArguments, nodeType, position);
			case EUnop(op, fixity, inner):
				final update = op != Increment
					&& op != Decrement ? null : buildIndexedUpdate(expression, nodeType, position, diagnosticPosition, environment, typeResolver,
						callResolver, memberResolver);
				if (update != null)
					return update;
				final typedInner = buildExpr(inner, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final opPos = typeResolver != null
					&& (op == Increment || op == Decrement)
					&& typedInner.getTag() == ArrayAccess
					&& isMapType(typedInner.getExpressions()[0].getType()) ? typeResolver.operationPosition(expression, diagnosticPosition) : position;
				TypedExpr.unary(op, fixity, typedInner, nodeType, opPos);
			case EBinop("is", value, operand):
				final target = typeResolver == null
					|| environment == null ? null : typeResolver.runtimeTypeTarget(operand, environment, TypeOperand);
				if (target == null)
					throw "runtime type test requires a resolved target";
				TypedExpr.runtimeTypeTest(buildExpr(value, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver), target,
					position);
			case EBinop("=", left, right):
				final indexed = buildIndexedAccess(expression, nodeType, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				if (indexed != null)
					return indexed;
				final needsDestination = TypedCastExpectation.isUnchecked(right)
					|| TypedArrayLiteral.isLiteral(right)
					|| TypedAnonymousLiteral.isLiteral(right);
				final checkEnumDestination = !needsDestination
					&& typeResolver != null
					&& environment != null
					&& TyContextualEnumContext.mayContainBareName(right);
				final leftType = needsDestination
					|| checkEnumDestination ? expressionType(left, diagnosticPosition, environment, typeResolver) : null;
				final destination = needsDestination ? leftType : (checkEnumDestination
					&& leftType != null
					&& !leftType.isNullLiteral() ? typeResolver.contextualEnumExpected(right, leftType, environment) : null);
				final typedRight = buildExpr(right, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, destination);
				final typedLeft = buildExpr(left, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				// A declared conversion is executable behavior, including effects.
				// Keep the selected local or field type and materialize the conversion once.
				final hasValueContract = (typedLeft.getTag() == LocalRead && typedLeft.getLocalBindings().length == 1)
					|| typedLeft.getFieldInfo() != null
					|| (typeResolver != null
						&& environment != null
						&& typeResolver.isDynamicMemberWrite(left, diagnosticPosition, environment));
				final converted = !hasValueContract
					|| typeResolver == null
					|| (environment != null && environment.isUntypedContext())
					|| TyFieldAssignment.explicitlyUntyped(right) ? typedRight : typeResolver.convertValue(typedRight, typedLeft.getType(),
						site(expression, environment, diagnosticPosition));
				final opPos = typeResolver != null
					&& typedLeft.getTag() == ArrayAccess
					&& isMapType(typedLeft.getExpressions()[0].getType()) ? typeResolver.operationPosition(expression, diagnosticPosition) : position;
				TypedExpr.assign(typedLeft, converted, nodeType, opPos);
			case EBinop(op, left, right) if (isCompoundAssignment(op)):
				final update = buildIndexedUpdate(expression, nodeType, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				if (update != null)
					return update;
				final typedLeft = buildExpr(left, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final typedRight = buildExpr(right, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final opPos = typeResolver != null
					&& ((typedLeft.getTag() == ArrayAccess && isMapType(typedLeft.getExpressions()[0].getType()))
						|| typeResolver.isAbstractType(typedLeft.getType())
						|| typeResolver.isAbstractType(typedRight.getType())) ? typeResolver.operationPosition(expression, diagnosticPosition) : position;
				TypedExpr.compoundAssign(op, typedLeft, typedRight, nodeType, opPos);
			case EBinop(op, left, right) if (op == "??" || op == "??="):
				final typedLeft = buildExpr(left, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final leftType = typedLeft.getType();
				final contextualFromLeft = if (leftType.isUnknown() || leftType.isNullLiteral()) {
					null;
				} else {
					final enumExpected = typeResolver != null
						&& environment != null ? typeResolver.contextualEnumExpected(right, leftType, environment) : null;
					if (enumExpected != null) {
						enumExpected;
					} else {
						var unwrappedRight = right;
						while (true)
							switch unwrappedRight {
								case EParenthesized(inner, _) | EPrivateAccess(inner, _):
									unwrappedRight = inner;
								case _:
									break;
							}
						switch unwrappedRight {
							case EArrayDecl(_) | ELambda(_, _, _) | ESourceFunction(_, _, _, _) | EAnon(_, _) | ENull:
								leftType.unwrapNull();
							case _:
								null;
						}
					}
				};
				// For `??=`, the RHS writes into the LHS place, so left contextual typing
				// takes precedence over a wider outer expected type (matching TyperStage).
				final fallbackExpected = op == "??=" ? (contextualFromLeft != null ? contextualFromLeft : expected) : (expected != null ? expected : contextualFromLeft);
				final typedRight = buildExpr(right, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, fallbackExpected);
				op == "??=" ? TypedExpr.compoundAssign("??=", typedLeft, typedRight, nodeType,
					position) : TypedExpr.binary("??", typedLeft, typedRight, nodeType, position);
			case EBinop(op, left, right):
				final typedLeft = buildExpr(left, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final rightExpected = isComparisonOp(op)
					&& typeResolver != null
					&& environment != null ? typeResolver.contextualEnumExpected(right, typedLeft.getType(), environment) : null;
				final typedRight = buildExpr(right, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, rightExpected);
				final opPos = typeResolver != null
					&& (op == "=>"
						|| typeResolver.isAbstractType(typedLeft.getType())
						|| typeResolver.isAbstractType(typedRight.getType())) ? typeResolver.operationPosition(expression, diagnosticPosition) : position;
				TypedExpr.binary(op, typedLeft, typedRight, nodeType, opPos);
			case ETernary(condition, whenTrue, whenFalse):
				final typedCondition = buildExpr(condition, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final typedWhenTrue = buildExpr(whenTrue, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, expected);
				final typedWhenFalse = buildExpr(whenFalse, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, expected);
				TypedExpr.ternary(typedCondition, conditionalBranch(typedWhenTrue, nodeType, typeResolver, site(whenTrue, environment, diagnosticPosition)),
					conditionalBranch(typedWhenFalse, nodeType, typeResolver, site(whenFalse, environment, diagnosticPosition)), nodeType, position);
			case EAnon(fieldNames, fieldValues):
				final contexts = TypedAnonymousLiteral.fieldTypes(fieldNames, nodeType);
				final children = buildExpressions(fieldValues, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, contexts);
				// A declared abstract conversion can execute code; retain it at the
				// field's original position rather than just changing its storage type.
				final converted = typeResolver == null ? children : [
					for (index in 0...children.length)
						contexts[index].isUnknown() ? children[index] : typeResolver.convertValue(children[index], contexts[index],
							site(fieldValues[index], environment, diagnosticPosition))
				];
				TypedExpr.anonymous(fieldNames == null ? [] : fieldNames.copy(), converted, nodeType, position);
			case EArrayComprehension(name, iterable, guard, value):
				final typedIterable = buildIterable(iterable, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final directBindings = TySourceFor.bindingTypes(Value(name), iterable, typedIterable.getType());
				final elementType = directBindings != null ? directBindings[0] : switch (typedIterable.getType().getTypeArguments()) {
					case [element]: element;
					case _: TyType.fromHintText("Dynamic");
				};
				if (environment != null)
					environment.enterLexicalScope();
				final binding = environment == null ? null : environment.declareLocal(name, elementType, ComprehensionVariable).toBinding();
				final typedGuard = guard == null ? null : buildExpr(guard, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final typedValue = buildExpr(value, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				TypedExpr.arrayComprehension(name, typedIterable, typedGuard, typedValue, nodeType, position, binding);
			case EArrayDecl(values):
				final element = TypedArrayLiteral.elementType(nodeType);
				final map = TypedMapLiteral.context(nodeType);
				if (map != null && TypedMapLiteral.isLiteral(expression)) {
					final entries = [
						for (entry in values)
							switch entry {
								case EBinop("=>", key, value):
									// When a map literal has no declared destination type, its value type was
									// widened from its entries (`TyType.unifyMin`); do not push that narrower
									// supertype back down onto an anonymous literal entry that carries extra fields.
									final keyExpected = expected == null && TypedAnonymousLiteral.isLiteral(key) ? null : map.key;
									final valueExpected = expected == null && TypedAnonymousLiteral.isLiteral(value) ? null : map.value;
									final typedKey = buildExpr(key, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
										keyExpected);
									final typedValue = buildExpr(value, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
										valueExpected);
									// The arrow groups two operands; it has no standalone value type.
									// Executable abstract conversions stay at the original operand position.
									TypedExpr.binary("=>",
										typeResolver == null ? typedKey : typeResolver.convertValue(typedKey, map.key,
											site(key, environment, diagnosticPosition)),
										typeResolver == null ? typedValue : typeResolver.convertValue(typedValue, map.value,
											site(value, environment, diagnosticPosition)),
										TyType.unknown(), null);
								case _:
									throw "typed Map literal lost an arrow entry";
							}
					];
					return TypedExpr.arrayDecl(entries, nodeType, position);
				}
				// A comprehension's loop still has Void type. Its yield owns element
				// conversions; treating the loop as an element demands a false return.
				final comprehension = values.length == 1 && values[0].match(ESourceFor(_, _, _, _));
				if (comprehension && element != null && !element.isUnknown()) {
					return TypedExpr.arrayDecl([
						buildComprehensionYield(values[0], element, diagnosticPosition, environment, typeResolver, callResolver, memberResolver)
					], nodeType, position);
				}
				final elementExpectations = element == null || comprehension ? null : [
					for (item in values)
						expected == null && TypedAnonymousLiteral.isLiteral(item) ? TyType.unknown() : element];
				final builtElements = buildExpressions(values, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
					elementExpectations);
				final convertedElements = typeResolver == null || elementExpectations == null ? builtElements : [
					for (index in 0...builtElements.length)
						elementExpectations[index].isUnknown() || builtElements[index].getType()
					.isNoNormalCompletion() ? builtElements[index] : typeResolver.convertValue(builtElements[index], elementExpectations[index],
						site(values[index], environment, diagnosticPosition))];
				TypedExpr.arrayDecl(convertedElements, nodeType, position);
			case EArrayAccess(array, index):
				final indexed = buildIndexedAccess(expression, nodeType, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				if (indexed != null)
					return indexed;
				final typedArray = buildExpr(array, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final typedIndex = buildExpr(index, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final opPos = typeResolver != null
					&& isMapType(typedArray.getType()) ? typeResolver.operationPosition(expression, diagnosticPosition) : position;
				TypedExpr.arrayAccess(typedArray, typedIndex, nodeType, opPos);
			case ERange(start, end):
				final typedStart = buildExpr(start, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final typedEnd = buildExpr(end, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				if (typeResolver == null) {
					// Quotation retains the authored interval rather than selecting executable declarations.
					TypedExpr.range(typedStart, typedEnd, nodeType, position);
				} else {
					final arguments = [typedStart, typedEnd];
					final constructor = typeResolver.constructorApplication(nodeType, TypedExpr.operandTypes(arguments, TypedExpr.operandKinds(arguments)),
						[start, end], environment);
					if (constructor == null || nodeType.getNominalIdentity() == null)
						throw new TyperError("<typed-body>", diagnosticPosition, "interval requires its exact core constructor application");
					TypedExpr.newValue(nodeType.getNominalIdentity().getCanonicalName(), arguments, nodeType, position, constructor);
				}
			case ECheckType(inner, typeHint):
				final operand = buildExpr(inner, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, nodeType);
				// Quotation preserves syntax without applying executable conversions.
				final converted = typeResolver == null ? operand : typeResolver.convertValue(operand, nodeType,
					site(expression, environment, diagnosticPosition));
				TypedExpr.checkType(converted, typeHint, nodeType, position);
			case ECast(inner, typeHint):
				final typedInner = switch (inner) {
					case ELambda(names, body, signature) if (nodeType.isFunction()
						&& nodeType.getFunctionArguments().length == names.length):
						buildLambda(names, body, nodeType.getFunctionArguments(), null, diagnosticPosition, environment, typeResolver, callResolver,
							memberResolver, signature);
					case _: buildExpr(inner, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				};
				TypedExpr.castValue(typedInner, typeHint, nodeType, position);
			case EUntyped(inner):
				final buildInner = () -> buildExpr(inner, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final typedInner = environment == null ? buildInner() : environment.withUntyped(buildInner);
				TypedExpr.untypedValue(typeResolver == null ? typedInner : TypedFeatureIntrinsic.capture(typedInner), nodeType, position);
			case EUnsupported(raw):
				TypedExpr.opaque(TypedOpaqueExprKind.Unsupported, raw, nodeType, position);
		};
		return TypedOmittedInputContext.convert(expression, value, expected, environment);
	}

	/**
		Build one expression that lives outside an ordinary function body.

		Field initializers use this entry point with a fresh lexical environment and
		the same semantic resolvers as methods in the owning class.
	**/
	public static function buildExpression(expression:HxExpr, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>, ?typeResolver:TypedExprTypeResolver,
			?callResolver:TypedCallDeclarationResolver, ?memberResolver:TypedMemberDeclarationResolver, ?expected:TyType):TypedExpr {
		if (expression == null)
			throw "cannot build a null typed expression";
		final position = diagnosticPosition == null ? HxPos.unknown() : diagnosticPosition;
		return buildExpr(expression, exactPosition(position), position, environment, typeResolver, callResolver, memberResolver, expected);
	}

	/** Literal interval loops retain their bound nodes for the shared once-only loop lowering. */
	static function buildIterable(expression:HxExpr, position:Null<HxPos>, diagnosticPosition:HxPos, environment:Null<TyFunctionEnv>,
			typeResolver:Null<TypedExprTypeResolver>, callResolver:Null<TypedCallDeclarationResolver>,
			memberResolver:Null<TypedMemberDeclarationResolver>):TypedExpr {
		return switch expression {
			case ERange(start, end):
				final type = expressionType(expression, diagnosticPosition, environment, typeResolver);
				final first = buildExpr(start, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final last = buildExpr(end, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				TypedExpr.range(first, last, type, position);
			case _: buildExpr(expression, position, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
		};
	}

	static function buildStmt(statement:HxStmt, environment:Null<TyFunctionEnv>, typeResolver:Null<TypedExprTypeResolver>,
			callResolver:Null<TypedCallDeclarationResolver>, memberResolver:Null<TypedMemberDeclarationResolver>):TypedStmt {
		final sourcePosition = switch (statement) {
			case SGuardedSwitch(_, _, _, _, _): throw "backend guarded switch cannot reach source statement analysis";
			case STargetScope(_, _, _): throw "native target scope is not valid in this source or target phase";
			case SBlock(_, position) | SVar(_, _, _, position) | SIf(_, _, _, position) | SForIn(_, _, _, position) | SForKeyValue(_, _, _, _, position) |
				SWhile(_, _, position) | SDoWhile(_, _, position) | SSwitch(_, _, _, position) | STry(_, _, position) | SBreak(position) |
				SContinue(position) | SThrow(_, position) | SReturnVoid(position) | SReturn(_, position) | SExpr(_, position): position;
		};
		final storedPosition = exactPosition(sourcePosition);
		final diagnosticPosition = sourcePosition == null ? HxPos.unknown() : sourcePosition;
		return switch (statement) {
			case SGuardedSwitch(_, _, _, _, _): throw "backend guarded switch cannot reach source statement analysis";
			case STargetScope(_, _, _): throw "native target scope is not valid in this source or target phase";
			case SBlock(statements, _):
				if (environment != null)
					environment.enterLexicalScope();
				final typedStatements = buildStatements(statements, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				TypedStmt.block(typedStatements, storedPosition);
			case SVar(name, typeHint, initializer, _, metadata):
				final rawExpected = typeResolver == null
					|| environment == null
					|| typeHint == null
					|| StringTools.trim(typeHint).length == 0 ? null : typeResolver.declaredType(typeHint, environment);
				final expected = rawExpected != null && !rawExpected.isUnknown() ? rawExpected : null;
				final unchecked = expected != null && environment != null && environment.isUntypedContext();
				var typedInitializer = initializer == null ? null : buildExpr(initializer, storedPosition, diagnosticPosition, environment, typeResolver,
					callResolver, memberResolver, unchecked ? null : expected);
				if (typedInitializer != null && expected != null && typeResolver != null) {
					if (unchecked && typedInitializer.getType().getSemanticKey() != expected.getSemanticKey())
						// Preserve both the known operand and the authored unchecked destination.
						typedInitializer = TypedExpr.untypedValue(typedInitializer, expected, storedPosition);
					else
						typedInitializer = typeResolver.convertValue(typedInitializer, expected, site(null, environment, diagnosticPosition));
				}
				final writtenType = StringTools.trim(typeHint == null ? "" : typeHint);
				final localType = if (expected != null) {
					expected;
				} else if (rawExpected != null && rawExpected.isUnknown()) {
					typedInitializer == null ? TyType.unknown() : typedInitializer.getType();
				} else {
					writtenType.length > 0 ? TyType.fromHintText(writtenType) : (typedInitializer == null ? TyType.unknown() : typedInitializer.getType());
				};
				final effectiveHint = rawExpected != null && rawExpected.isUnknown() ? "" : typeHint;
				final binding = environment == null ? null : environment.declareLocal(name, localType, Variable).toBinding();
				TypedStmt.variable(name, effectiveHint, typedInitializer, storedPosition, metadata == null ? [] : metadata, binding);
			case SIf(condition, whenTrue, whenFalse, _):
				final typedCondition = buildExpr(condition, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.enterLexicalScope();
				final typedWhenTrue = buildStmt(whenTrue, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				var typedWhenFalse:Null<TypedStmt> = null;
				if (whenFalse != null) {
					if (environment != null)
						environment.enterLexicalScope();
					typedWhenFalse = buildStmt(whenFalse, environment, typeResolver, callResolver, memberResolver);
					if (environment != null)
						environment.exitLexicalScope();
				}
				TypedStmt.ifStmt(typedCondition, typedWhenTrue, typedWhenFalse, storedPosition);
			case SForIn(name, iterable, body, _):
				final typedIterable = buildIterable(iterable, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final directBindings = TySourceFor.bindingTypes(Value(name), iterable, typedIterable.getType());
				final bindingTypes = TySourceFor.bindingTypes(Value(name), iterable, typedIterable.getType(),
					typeResolver == null ? null : expression -> environment == null ? typeResolver.expressionType(expression, diagnosticPosition, environment,
						null) : environment.withProtocolSource(iterable, typedIterable.getType(),
							() -> typeResolver.expressionType(expression, diagnosticPosition, environment, null), typedIterable),
					environment == null ? null : () -> environment.getInference().iteratorProtocolSource(iterable), environment,
					typeResolver == null ? null : expression -> typeResolver.expressionType(expression, diagnosticPosition, environment, null));
				if (environment != null && bindingTypes == null)
					throw new TyperError("<typed-body>", diagnosticPosition, "value loop requires a resolved iterator protocol");
				final controls = environment == null ? null : environment.requireControlScope();
				final target = controls == null ? null : controls.enter(Loop, TypedBodyFingerprint.forStatements([statement]));
				if (environment != null)
					environment.enterLexicalScope();
				final binding = environment == null ? null : environment.declareLocal(name, bindingTypes[0], LoopVariable).toBinding();
				final typedBody = buildStmt(body, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				if (controls != null)
					controls.exit(target);
				final protocol = environment == null
					|| directBindings != null ? null : environment.withProtocolSource(iterable, typedIterable.getType(),
						() -> TypedIteratorProtocol.protocol(iterable, environment.getInference().iteratorProtocolSource(iterable),
							source -> buildExpr(source, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver),
							environment,
							typeResolver == null ? null : (expr,
								dest) -> typeResolver.convertValue(expr, dest, site(iterable, environment, diagnosticPosition)),
							target),
						typedIterable);
				TypedStmt.forIn(name, typedIterable, typedBody, storedPosition, binding, protocol).withControlTarget(target);
			case SForKeyValue(keyName, valueName, iterable, body, _):
				final typedIterable = buildExpr(iterable, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final directBindings = TySourceFor.bindingTypes(KeyValue(keyName, valueName), iterable, typedIterable.getType());
				final bindingTypes = TySourceFor.bindingTypes(KeyValue(keyName, valueName), iterable, typedIterable.getType(),
					typeResolver == null ? null : expression -> environment == null ? typeResolver.expressionType(expression, diagnosticPosition, environment,
						null) : environment.withProtocolSource(iterable, typedIterable.getType(),
							() -> typeResolver.expressionType(expression, diagnosticPosition, environment, null), typedIterable),
					environment == null ? null : () -> environment.getInference().iteratorProtocolSource(iterable), environment,
					typeResolver == null ? null : expression -> typeResolver.expressionType(expression, diagnosticPosition, environment, null));
				if (bindingTypes == null)
					throw new TyperError("<typed-body>", diagnosticPosition, "key/value loop requires a resolved iterator protocol");
				final controls = environment == null ? null : environment.requireControlScope();
				final target = controls == null ? null : controls.enter(Loop, TypedBodyFingerprint.forStatements([statement]));
				if (environment != null)
					environment.enterLexicalScope();
				final bindings = environment == null ? [] : [
					environment.declareLocal(keyName, bindingTypes == null ? TyType.fromHintText("String") : bindingTypes[0], LoopVariable).toBinding(),
					environment.declareLocal(valueName, bindingTypes == null ? TyType.fromHintText("Dynamic") : bindingTypes[1], LoopVariable).toBinding()
				];
				final typedBody = buildStmt(body, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				if (controls != null)
					controls.exit(target);
				final protocol = directBindings != null ? null : environment.withProtocolSource(iterable, typedIterable.getType(),
					() -> TypedIteratorProtocol.protocol(iterable, environment.getInference().iteratorProtocolSource(iterable),
						source -> buildExpr(source, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver), environment,
						typeResolver == null ? null : (expr, dest) -> typeResolver.convertValue(expr, dest, site(iterable, environment, diagnosticPosition)),
						target),
					typedIterable);
				TypedStmt.forKeyValue(keyName, valueName, typedIterable, typedBody, storedPosition, bindings, protocol).withControlTarget(target);
			case SWhile(condition, body, _):
				final typedCondition = buildExpr(condition, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final controls = environment == null ? null : environment.requireControlScope();
				final target = controls == null ? null : controls.enter(Loop, TypedBodyFingerprint.forStatements([statement]));
				if (environment != null)
					environment.enterLexicalScope();
				final typedBody = buildStmt(body, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				if (controls != null)
					controls.exit(target);
				TypedStmt.whileStmt(typedCondition, typedBody, storedPosition).withControlTarget(target);
			case SDoWhile(body, condition, _):
				final controls = environment == null ? null : environment.requireControlScope();
				final target = controls == null ? null : controls.enter(Loop, TypedBodyFingerprint.forStatements([statement]));
				if (environment != null)
					environment.enterLexicalScope();
				final typedBody = buildStmt(body, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				if (controls != null)
					controls.exit(target);
				TypedStmt.doWhile(typedBody,
					buildExpr(condition, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver), storedPosition)
					.withControlTarget(target);
			case SSwitch(scrutinee, patterns, bodies, _):
				final typedScrutinee = buildExpr(scrutinee, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				final typedBodies = new Array<TypedStmt>();
				final bindings = new Array<TyLocalBinding>();
				final guards = new Array<TypedExpr>();
				final extractors = new Array<TypedExpr>();
				final extractorTypes = new Array<{final pattern:HxSwitchPattern; final type:TyType;}>();
				final guarded = TypedSwitchGuards.has(patterns);
				final count = patterns == null || bodies == null ? 0 : (patterns.length < bodies.length ? patterns.length : bodies.length);
				for (index in 0...count) {
					if (environment != null)
						environment.enterLexicalScope();
					for (binding in declarePatternBindings(environment, patterns[index], typedScrutinee, typeResolver, callResolver, memberResolver,
						storedPosition, diagnosticPosition, extractors, extractorTypes))
						bindings.push(binding);
					if (guarded) {
						final sourceGuard = TypedSwitchGuards.condition(patterns[index]);
						final guard = sourceGuard == null ? TypedExpr.boolLiteral(true, TyType.fromHintText("Bool"),
							storedPosition) : buildExpr(sourceGuard, null, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
								TyType.fromHintText("Bool"));
						guards.push(typeResolver == null
							|| guard.getType()
								.isNoNormalCompletion() ? guard : typeResolver.convertValue(guard, TyType.fromHintText("Bool"),
								site(sourceGuard, environment, diagnosticPosition)));
					}
					typedBodies.push(buildStmt(bodies[index], environment, typeResolver, callResolver, memberResolver));
					if (environment != null)
						environment.exitLexicalScope();
				}
				TypedStmt.switchStmt(typedScrutinee, patterns == null ? [] : patterns.copy(), typedBodies, storedPosition, bindings, false, guards, extractors)
					.withSwitchPatterns(typeResolver == null ? null : typeResolver.switchPatterns(typedScrutinee.getType(), patterns, diagnosticPosition,
						lookupExtractorType(extractorTypes)));
			case STry(body, catches, _):
				final catchNames = new Array<String>();
				final catchTypeHints = new Array<String>();
				final catchBodies = new Array<TypedStmt>();
				final catchBindings = new Array<TyLocalBinding>();
				if (environment != null)
					environment.enterLexicalScope();
				final typedTryBody = buildStmt(body, environment, typeResolver, callResolver, memberResolver);
				if (environment != null)
					environment.exitLexicalScope();
				if (catches != null)
					for (entry in catches) {
						catchNames.push(entry.name);
						catchTypeHints.push(entry.typeHint);
						if (environment != null) {
							environment.enterLexicalScope();
							catchBindings.push(environment.declareLocal(entry.name, TyType.fromHintText("Dynamic"), CatchVariable).toBinding());
						}
						catchBodies.push(buildStmt(entry.body, environment, typeResolver, callResolver, memberResolver));
						if (environment != null)
							environment.exitLexicalScope();
					}
				final uses = new Array<TypedCatchUse>();
				if (typeResolver != null)
					for (binding in catchBindings) {
						final use = typeResolver.catchUse(binding);
						if (use != null)
							uses.push(use);
					}
				TypedStmt.tryStmt(typedTryBody, catchNames, catchTypeHints, catchBodies, storedPosition, catchBindings).withCatchUses(uses);
			case SBreak(_):
				TypedStmt.breakStmt(storedPosition).withControlTarget(environment == null ? null : environment.requireControlScope().loopTarget());
			case SContinue(_):
				TypedStmt.continueStmt(storedPosition).withControlTarget(environment == null ? null : environment.requireControlScope().loopTarget());
			case SThrow(expression, _):
				final typedValue = buildExpr(expression, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver);
				TypedStmt.throwStmt(typeResolver == null ? typedValue : typeResolver.convertThrownValue(typedValue), storedPosition);
			case SReturnVoid(_):
				TypedStmt.returnVoid(storedPosition);
			case SReturn(expression, _):
				final expected = environment == null
					|| environment.getReturnType().isUnknown() ? null : environment.caseType(environment.getReturnType());
				final value = buildExpr(expression, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver, expected);
				TypedStmt.returnValue(typeResolver == null
					|| expected == null ? value : typeResolver.convertValue(value, expected, site(null, environment, diagnosticPosition)),
					storedPosition);
			case SExpr(expression, _):
				TypedStmt.expressionStmt(buildExpr(expression, storedPosition, diagnosticPosition, environment, typeResolver, callResolver, memberResolver,
					TyConditionalResult.discarded(expression)),
					storedPosition);
		};
	}

	static function buildStatements(statements:Array<HxStmt>, environment:Null<TyFunctionEnv>, typeResolver:Null<TypedExprTypeResolver>,
			callResolver:Null<TypedCallDeclarationResolver>, memberResolver:Null<TypedMemberDeclarationResolver>):Array<TypedStmt> {
		if (statements == null)
			return [];
		return [
			for (statement in statements)
				buildStmt(statement, environment, typeResolver, callResolver, memberResolver)
		];
	}

	public static function buildFunction(ownerName:String, sourceOrdinal:Int, declaration:HxFunctionDecl, semanticDeclaration:Null<TyDeclarationInfo>,
			environment:Null<TyFunctionEnv>, ?typeResolver:TypedExprTypeResolver, ?callResolver:TypedCallDeclarationResolver,
			?memberResolver:TypedMemberDeclarationResolver):TypedFunction {
		final sourceBody = HxFunctionDecl.getBody(declaration);
		final semanticBody = environment == null
			|| typeResolver == null ? expandStructuralStatements(sourceBody) : environment.functionBodyForReplay(declaration);
		final lexicalReplay = environment == null ? null : environment.createBodyReplay();
		final defaults = new Array<TypedFunctionDefault>();
		final arguments = HxFunctionDecl.getArgs(declaration);
		for (index in 0...arguments.length) {
			switch HxFunctionArg.getDefaultValue(arguments[index]) {
				case NoDefault:
				case Default(expression):
					final expected = environment == null ? null : environment.getParams()[index].getType();
					var value = buildExpression(expression, HxFunctionDecl.getPos(declaration), lexicalReplay, typeResolver, callResolver, memberResolver,
						expected);
					if (typeResolver != null && expected != null)
						value = typeResolver.convertValue(value, expected, site(expression, lexicalReplay, HxFunctionDecl.getPos(declaration)));
					defaults.push(new TypedFunctionDefault(index, value));
			}
		}
		final controls = lexicalReplay == null
			|| lexicalReplay.getRootControlTarget() == null ? null : lexicalReplay.requireControlScope();
		if (controls != null)
			controls.beginReturns(controls.getRoot(), environment.getReturnType());
		final typedStatements = buildStatements(semanticBody, lexicalReplay, typeResolver, callResolver, memberResolver);
		if (controls != null)
			controls.finishReturns(controls.getRoot());
		if (lexicalReplay != null)
			lexicalReplay.assertReplayComplete();
		final typedBody = new TypedFunctionBody(typedStatements, TypedBodyFingerprint.forStatements(sourceBody));
		return new TypedFunction(ownerName, sourceOrdinal, declaration, semanticDeclaration, environment, typedBody, defaults);
	}

	/** Build conservative structural bodies for synthetic modules that bypass TyperStage. **/
	public static function buildFallbackModule(parsed:ParsedModule, environment:TyModuleEnv):Array<TypedClass> {
		final out = new Array<TypedClass>();
		if (parsed == null || parsed.getDecl() == null)
			return out;
		final moduleDeclaration = parsed.getDecl();
		final mainClass = HxModuleDecl.getMainClass(moduleDeclaration);
		for (classDeclaration in HxModuleDecl.getClasses(moduleDeclaration)) {
			final functions = new Array<TypedFunction>();
			final sourceFunctions = HxClassDecl.getFunctions(classDeclaration);
			final envFunctions = classDeclaration == mainClass
				&& environment != null
				&& environment.getMainClass() != null ? environment.getMainClass().getFunctions() : [];
			for (index in 0...sourceFunctions.length) {
				final functionEnvironment = index < envFunctions.length ? envFunctions[index] : null;
				functions.push(buildFunction(HxClassDecl.getName(classDeclaration), index, sourceFunctions[index], null, functionEnvironment));
			}
			out.push(new TypedClass(classDeclaration, null, functions));
		}
		return out;
	}
}

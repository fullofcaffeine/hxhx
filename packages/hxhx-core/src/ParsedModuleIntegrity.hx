/**
	Detects accidental mutation of a parsed module retained by the native server.

	Haxe arrays are mutable even when the field holding them is final. The parser
	cache therefore records this deterministic structural description when it
	admits a module and rechecks it before every reuse. This is an internal
	lifecycle guard, not the cache key: exact source and parser-configuration
	identities decide whether a lookup is eligible.
**/
class ParsedModuleIntegrity {
	public static function revision(parsed:ParsedModule):String {
		if (parsed == null)
			return "parsed-module:null";
		final out = new StringBuf();
		add(out, parsed.getFilePath());
		add(out, parsed.getSource());
		addMacroQuoteSpans(out, parsed.getMacroQuoteSpans());
		addModule(out, parsed.getDecl());
		return out.toString();
	}

	static function addMacroQuoteSpans(out:StringBuf, spans:Array<Int>):Void {
		add(out, Std.string(spans.length));
		for (offset in spans)
			add(out, Std.string(offset));
	}

	static function addModule(out:StringBuf, module:HxModuleDecl):Void {
		add(out, HxModuleDecl.getPackagePath(module));
		final directives = HxModuleDecl.getDirectives(module);
		add(out, Std.string(directives.length));
		for (directive in directives)
			add(out, HxModuleDirective.canonicalIdentity(directive));
		add(out, HxModuleDecl.getHeaderOnly(module) ? "header" : "complete");
		add(out, HxModuleDecl.getHasToplevelMain(module) ? "toplevel-main" : "class-main");
		final classes = HxModuleDecl.getClasses(module);
		add(out, Std.string(classes.length));
		for (parsedClass in classes)
			addClass(out, parsedClass);
		final typedefs = HxModuleDecl.getTypedefs(module);
		add(out, Std.string(typedefs.length));
		for (declaration in typedefs)
			ParsedTypedefIntegrity.appendDeclaration(out, declaration);
	}

	static function addClass(out:StringBuf, parsedClass:HxClassDecl):Void {
		add(out, HxClassDecl.getName(parsedClass));
		final sourceRange = HxClassDecl.getSourceRange(parsedClass);
		add(out, sourceRange == null ? "no-source-range" : '${sourceRange.start}:${sourceRange.end}');
		add(out, HxClassDecl.getHasStaticMain(parsedClass) ? "static-main" : "no-static-main");
		add(out, HxClassDecl.getExtendsPath(parsedClass));
		add(out, HxClassDecl.getIsInterface(parsedClass) ? "interface" : "class");
		add(out, HxClassDecl.getIsExtern(parsedClass) ? "extern" : "generated");
		final enumDeclaration = HxClassDecl.getEnumDeclaration(parsedClass);
		add(out, enumDeclaration == null ? "not-enum" : enumDeclaration.getCanonicalIdentity());
		add(out, HxClassDecl.getVisibility(parsedClass) == HxVisibility.Public ? "public" : "private");
		addStrings(out, HxClassDecl.getImplementsPaths(parsedClass));
		addStrings(out, HxClassDecl.getInterfaceExtendsPaths(parsedClass));
		addStrings(out, HxClassDecl.getMetadata(parsedClass));

		final fields = HxClassDecl.getFields(parsedClass);
		add(out, Std.string(fields.length));
		for (field in fields) {
			add(out, HxFieldDecl.getName(field));
			add(out, visibilityName(HxFieldDecl.getVisibility(field)));
			add(out, HxFieldDecl.getIsStatic(field) ? "static" : "instance");
			add(out, HxFieldDecl.getIsModuleLevel(field) ? "module-field" : "class-member");
			add(out, HxFieldDecl.getTypeHint(field));
			add(out, HxFieldDecl.getIsFinal(field) ? "final" : "mutable");
			add(out, HxFieldDecl.getPropertyGet(field));
			add(out, HxFieldDecl.getPropertySet(field));
			add(out, HxFieldDecl.getInitText(field));
			addStrings(out, HxFieldDecl.getMetadata(field));
			addPosition(out, HxFieldDecl.getPos(field));
			addPosition(out, HxFieldDecl.getEndPos(field));
			final init = HxFieldDecl.getInit(field);
			add(out, TypedBodyFingerprint.forExpression(init));
			addExpressionRanges(out, init);
		}

		final functions = HxClassDecl.getFunctions(parsedClass);
		add(out, Std.string(functions.length));
		for (fn in functions) {
			add(out, HxFunctionDecl.getName(fn));
			add(out, visibilityName(HxFunctionDecl.getVisibility(fn)));
			add(out, HxFunctionDecl.getIsStatic(fn) ? "static" : "instance");
			add(out, HxFunctionDecl.getIsModuleLevel(fn) ? "module-function" : "class-member");
			add(out, HxFunctionDecl.getReturnTypeHint(fn));
			add(out, HxFunctionDecl.getReturnStringLiteral(fn));
			add(out, HxFunctionDecl.getBodyText(fn));
			add(out, HxFunctionDecl.getHasBody(fn) ? "body" : "declaration");
			addStrings(out, HxFunctionDecl.getMetadata(fn));
			addPosition(out, HxFunctionDecl.getPos(fn));
			addPosition(out, HxFunctionDecl.getEndPos(fn));
			final args = HxFunctionDecl.getArgs(fn);
			add(out, Std.string(args.length));
			for (arg in args) {
				add(out, HxFunctionArg.getName(arg));
				add(out, HxFunctionArg.getTypeHint(arg));
				add(out, HxFunctionArg.getIsOptional(arg) ? "optional" : "required");
				add(out, HxFunctionArg.getIsRest(arg) ? "rest" : "ordinary");
				add(out, HxFunctionArg.getDefaultValueText(arg));
				addStrings(out, HxFunctionArg.getMetadata(arg));
				switch (HxFunctionArg.getDefaultValue(arg)) {
					case NoDefault:
						add(out, "no-default");
					case Default(expression):
						add(out, TypedBodyFingerprint.forExpression(expression));
						addExpressionRanges(out, expression);
				}
			}
			final body = HxFunctionDecl.getBody(fn);
			add(out, TypedBodyFingerprint.forStatements(body));
			addStatementRanges(out, body);
		}
	}

	/**
		Record every admitted `HxSourceRange` across statements and expressions so cached-module
		reuse catches range mutations even while `TypedBodyFingerprint` stays range-invariant (D5).
	**/
	static function addSourceRange(out:StringBuf, range:Null<HxSourceRange>):Void {
		if (range == null) {
			add(out, "no-range");
			return;
		}
		add(out, range.file);
		add(out, Std.string(range.min));
		add(out, Std.string(range.max));
	}

	static function addExpressionListRanges(out:StringBuf, expressions:Null<Array<HxExpr>>):Void {
		add(out, expressions == null ? "-1" : Std.string(expressions.length));
		if (expressions != null)
			for (expression in expressions)
				addExpressionRanges(out, expression);
	}

	static function addPatternListRanges(out:StringBuf, patterns:Null<Array<HxSwitchPattern>>):Void {
		add(out, patterns == null ? "-1" : Std.string(patterns.length));
		if (patterns != null)
			for (pattern in patterns)
				addPatternRanges(out, pattern);
	}

	static function addPatternRanges(out:StringBuf, pattern:Null<HxSwitchPattern>):Void {
		if (pattern == null)
			return;
		switch (pattern) {
			case PGuard(inner, guard):
				addPatternRanges(out, inner);
				addExpressionRanges(out, guard);
			case PEnumExtract(_, arguments, _) | PArray(arguments) | POr(arguments, _) | PObject(_, arguments):
				addPatternListRanges(out, arguments);
			case PCapture(_, inner) | PExtractor(_, inner) | PUnsupportedPattern(inner):
				addPatternRanges(out, inner);
			case PNull | PWildcard | PBool(_) | PString(_) | PInt(_, _) | PFloat(_) | PEnumValue(_, _) | PBind(_):
		}
	}

	static function addExpressionRanges(out:StringBuf, expression:Null<HxExpr>):Void {
		if (expression == null) {
			add(out, "null-expr");
			return;
		}
		switch (expression) {
			case EBool(_, range) | EString(_, _, range) | EInt(_, range) | EFloat(_, range) | EIdent(_, range) | EEnumValue(_, range) | EMacroType(_, range) |
				ERegexLiteral(_, _, range):
				addSourceRange(out, range);
			case ECall(callee, args, range):
				addSourceRange(out, range);
				addExpressionRanges(out, callee);
				addExpressionListRanges(out, args);
			case EArrayDecl(values, range):
				addSourceRange(out, range);
				addExpressionListRanges(out, values);
			case EMacroExpr(inner, _, range) | EUnop(_, _, inner, range) | ECast(inner, _, range) | ECheckType(inner, _, range) | EUntyped(inner, range) |
				EReturn(inner, range):
				addSourceRange(out, range);
				addExpressionRanges(out, inner);
			case EParenthesized(inner, _) | EPrivateAccess(inner, _) | EThrow(inner, _) | ELambda(_, inner, _):
				addExpressionRanges(out, inner);
			case EField(owner, _, range) | ENullSafeField(owner, _, range):
				addSourceRange(out, range);
				addExpressionRanges(out, owner);
			case EBinop(_, left, right, range) | EArrayAccess(left, right, range) | ERange(left, right, range):
				addSourceRange(out, range);
				addExpressionRanges(out, left);
				addExpressionRanges(out, right);
			case EDiscardThen(left, right):
				addExpressionRanges(out, left);
				addExpressionRanges(out, right);
			case ETernary(condition, whenTrue, whenFalse, range):
				addSourceRange(out, range);
				addExpressionRanges(out, condition);
				addExpressionRanges(out, whenTrue);
				addExpressionRanges(out, whenFalse);
			case ESourceIf(condition, whenTrue, whenFalse, _):
				addExpressionRanges(out, condition);
				addExpressionRanges(out, whenTrue);
				addExpressionRanges(out, whenFalse);
			case ESourceFor(_, iterable, body, _):
				addExpressionRanges(out, iterable);
				addExpressionRanges(out, body);
			case ENew(_, bodies, range) | EAnon(_, bodies, range) | EVars(bodies, range):
				addSourceRange(out, range);
				addExpressionListRanges(out, bodies);
			case ESourceTry(_, bodies, _) | ESourceGroup(bodies, _):
				addExpressionListRanges(out, bodies);
			case ELoweredControl(kind, _, expressions, _):
				switch (kind) {
					case Switch(patterns, _):
						addPatternListRanges(out, patterns);
					case PatternAttempts(plan):
						addPatternListRanges(out, plan.getPatterns());
					case _:
				}
				addExpressionListRanges(out, expressions);
			case ESourceFunction(_, body, defaults, _):
				addExpressionRanges(out, body);
				addExpressionListRanges(out, defaults);
			case EVariableDeclaration(_, _, initializer, _, _, _):
				addExpressionRanges(out, initializer);
			case EWhile(condition, body, _, _, _):
				addExpressionRanges(out, condition);
				addExpressionListRanges(out, body);
			case ESwitch(scrutinee, patterns, branches, _, range):
				addSourceRange(out, range);
				addExpressionRanges(out, scrutinee);
				addPatternListRanges(out, patterns);
				addExpressionListRanges(out, branches);
			case EArrayComprehension(_, iterable, guardExpr, yieldExpr):
				addExpressionRanges(out, iterable);
				addExpressionRanges(out, guardExpr);
				addExpressionRanges(out, yieldExpr);
			case ENull | EThis | ESuper | ETryCatchRaw(_) | ESwitchRaw(_) | EUnsupported(_) | EBreak(_) | EContinue(_):
		}
	}

	static function addStatementRanges(out:StringBuf, statements:Null<Array<HxStmt>>):Void {
		add(out, statements == null ? "-1" : Std.string(statements.length));
		if (statements != null)
			for (statement in statements)
				addStatementRange(out, statement);
	}

	static function addStatementRange(out:StringBuf, statement:Null<HxStmt>):Void {
		if (statement == null)
			return;
		switch (statement) {
			case SGuardedSwitch(scrutinee, enabled, plan, bodies, _):
				addExpressionRanges(out, scrutinee);
				addExpressionRanges(out, enabled);
				addPatternListRanges(out, plan.getPatterns());
				addStatementRanges(out, bodies);
			case STargetScope(_, body, _):
				addStatementRange(out, body);
			case SBlock(statements, _, _):
				addStatementRanges(out, statements);
			case SVar(_, _, initializer, _, _):
				addExpressionRanges(out, initializer);
			case SIf(condition, whenTrue, whenFalse, _, _):
				addExpressionRanges(out, condition);
				addStatementRange(out, whenTrue);
				addStatementRange(out, whenFalse);
			case SForIn(_, iterable, body, _) | SForKeyValue(_, _, iterable, body, _):
				addExpressionRanges(out, iterable);
				addStatementRange(out, body);
			case SWhile(condition, body, _):
				addExpressionRanges(out, condition);
				addStatementRange(out, body);
			case SDoWhile(body, condition, _):
				addStatementRange(out, body);
				addExpressionRanges(out, condition);
			case SSwitch(scrutinee, patterns, bodies, _, _):
				addExpressionRanges(out, scrutinee);
				addPatternListRanges(out, patterns);
				addStatementRanges(out, bodies);
			case STry(body, catches, _):
				addStatementRange(out, body);
				if (catches != null)
					for (entry in catches)
						addStatementRange(out, entry.body);
			case SThrow(expression, _) | SReturn(expression, _) | SExpr(expression, _):
				addExpressionRanges(out, expression);
			case SBreak(_) | SContinue(_) | SReturnVoid(_):
		}
	}

	static function addStrings(out:StringBuf, values:Array<String>):Void {
		add(out, values == null ? "-1" : Std.string(values.length));
		if (values != null)
			for (value in values)
				add(out, value);
	}

	static function addPosition(out:StringBuf, position:HxPos):Void {
		if (position == null) {
			add(out, "unknown-position");
			return;
		}
		add(out, '${position.getIndex()}:${position.getLine()}:${position.getColumn()}');
	}

	static function visibilityName(visibility:HxVisibility):String {
		return switch (visibility) {
			case Public: "public";
			case Private: "private";
		}
	}

	static function add(out:StringBuf, value:Null<String>):Void {
		if (value == null) {
			out.add("-1:");
			return;
		}
		out.add(value.length);
		out.add(":");
		out.add(value);
	}
}

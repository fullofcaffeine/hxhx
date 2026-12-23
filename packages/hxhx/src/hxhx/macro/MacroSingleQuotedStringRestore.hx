package hxhx.macro;

import haxe.ds.StringMap;

/**
	Restore single-quoted string literals inside arguments passed to a selected expression macro.

	Why this boundary exists
	- Ordinary parsing (`ParserStage.parse`) eagerly expands `'hello $w'` into string
	  concatenation so typing and target backends never encounter unexpanded interpolations.
	- In upstream Haxe 4.3.7, expression macros observe single-quoted strings before interpolation:
	  `Expr` parameters receive `EConst(CString(raw, SingleQuotes))` and `String` constant
	  parameters receive the raw unexpanded text (including `$$` and `$ident`).
	- `HxParser` (and `MacroSyntaxImport` for built/defined modules) records each single-quoted
	  literal's `"file:min:max"` Unicode code-point key alongside its raw decoded text on
	  `ParsedModule`. Qualifying keys by file prevents collisions across files while still
	  allowing macro-injected single-quoted literals from foreign files to restore cleanly.
**/
class MacroSingleQuotedStringRestore {
	/** Restore single-quoted string literals across all `arguments` of one selected macro call. */
	public static function restoreAll(arguments:Array<HxExpr>, singleQuotedStrings:Null<StringMap<String>>):Array<HxExpr> {
		if (arguments == null || arguments.length == 0 || singleQuotedStrings == null)
			return arguments;
		return restoreArray(arguments, singleQuotedStrings);
	}

	/** Restore recorded single-quoted literals within one expression tree, preserving identity if unchanged. */
	public static function restore(expression:Null<HxExpr>, singleQuotedStrings:Null<StringMap<String>>):Null<HxExpr> {
		if (expression == null || singleQuotedStrings == null)
			return expression;
		inline function rec(node:Null<HxExpr>):Null<HxExpr>
			return restore(node, singleQuotedStrings);
		inline function recArr(nodes:Array<HxExpr>):Array<HxExpr>
			return restoreArray(nodes, singleQuotedStrings);
		return switch (expression) {
			case EBinop("+", left, right, range):
				final raw = lookup(singleQuotedStrings, range);
				if (raw != null) {
					EString(raw, true, range);
				} else {
					final nextLeft = rec(left);
					final nextRight = rec(right);
					nextLeft == left
					&& nextRight == right ? expression : EBinop("+", nextLeft, nextRight, range);
				}
			case EString(_, singleQuoted, range) if (singleQuoted != true):
				final raw = lookup(singleQuotedStrings, range);
				raw != null ? EString(raw, true, range) : expression;
			case EParenthesized(inner, pos):
				final next = rec(inner);
				next == inner ? expression : EParenthesized(next, pos);
			case ESourceTry(catches, bodies, pos):
				final next = recArr(bodies);
				next == bodies ? expression : ESourceTry(catches, next, pos);
			case ESourceFor(binding, iterable, body, pos): final nextIterable = rec(iterable); final nextBody = rec(body); nextIterable == iterable && nextBody == body ? expression : ESourceFor(binding,
					nextIterable, nextBody, pos);
			case ELoweredControl(kind, targetIdentity, expressions, pos):
				final next = recArr(expressions);
				next == expressions ? expression : ELoweredControl(kind, targetIdentity, next, pos);
			case EField(obj, field, range):
				final next = rec(obj);
				next == obj ? expression : EField(next, field, range);
			case ENullSafeField(obj, field, range):
				final next = rec(obj);
				next == obj ? expression : ENullSafeField(next, field, range);
			case ECall(callee, args, range): final nextCallee = rec(callee); final nextArgs = recArr(args); nextCallee == callee && nextArgs == args ? expression : ECall(nextCallee,
					nextArgs, range);
			case EMacroExpr(inner, wrappers, range):
				final next = rec(inner);
				next == inner ? expression : EMacroExpr(next, wrappers, range);
			case ELambda(args, body, signature):
				final next = rec(body);
				next == body ? expression : ELambda(args, next, signature);
			case ESwitch(scrutinee, patterns, exprs, defaultArm, range): final nextScrutinee = rec(scrutinee); final nextPatterns = restorePatterns(patterns,
					singleQuotedStrings); final nextExprs = recArr(exprs); nextScrutinee == scrutinee && nextPatterns == patterns && nextExprs == exprs ? expression : ESwitch(nextScrutinee,
					nextPatterns, nextExprs, defaultArm, range);
			case ENew(typePath, args, range):
				final nextArgs = recArr(args);
				nextArgs == args ? expression : ENew(typePath, nextArgs, range);
			case EUnop(op, fixity, inner, range):
				final next = rec(inner);
				next == inner ? expression : EUnop(op, fixity, next, range);
			case EBinop(op, left, right, range): final nextLeft = rec(left); final nextRight = rec(right); nextLeft == left && nextRight == right ? expression : EBinop(op,
					nextLeft, nextRight, range);
			case ETernary(cond, thenExpr, elseExpr, range): final nextCond = rec(cond); final nextThen = rec(thenExpr); final nextElse = rec(elseExpr); nextCond == cond && nextThen == thenExpr && nextElse == elseExpr ? expression : ETernary(nextCond,
					nextThen, nextElse, range);
			case ESourceIf(condition, whenTrue, whenFalse, pos): final nextCond = rec(condition); final nextTrue = rec(whenTrue); final nextFalse = rec(whenFalse); nextCond == condition && nextTrue == whenTrue && nextFalse == whenFalse ? expression : ESourceIf(nextCond,
					nextTrue, nextFalse, pos);
			case EThrow(value, pos):
				final next = rec(value);
				next == value ? expression : EThrow(next, pos);
			case EAnon(fieldNames, fieldValues, range):
				final next = recArr(fieldValues);
				next == fieldValues ? expression : EAnon(fieldNames, next, range);
			case EArrayComprehension(name, iterable, guardExpr, yieldExpr): final nextIter = rec(iterable); final nextGuard = rec(guardExpr); final nextYield = rec(yieldExpr); nextIter == iterable && nextGuard == guardExpr && nextYield == yieldExpr ? expression : EArrayComprehension(name,
					nextIter, nextGuard, nextYield);
			case EArrayDecl(values, range):
				final next = recArr(values);
				next == values ? expression : EArrayDecl(next, range);
			case EArrayAccess(array, index, range): final nextArray = rec(array); final nextIndex = rec(index); nextArray == array && nextIndex == index ? expression : EArrayAccess(nextArray,
					nextIndex, range);
			case ERange(start, end, range): final nextStart = rec(start); final nextEnd = rec(end); nextStart == start && nextEnd == end ? expression : ERange(nextStart,
					nextEnd, range);
			case ECast(inner, typeHint, range):
				final next = rec(inner);
				next == inner ? expression : ECast(next, typeHint, range);
			case ECheckType(inner, typeHint, range):
				final next = rec(inner);
				next == inner ? expression : ECheckType(next, typeHint, range);
			case EUntyped(inner, range):
				final next = rec(inner);
				next == inner ? expression : EUntyped(next, range);
			case EReturn(inner, range):
				final next = rec(inner);
				next == inner ? expression : EReturn(next, range);
			case EVars(declarations, range):
				final next = recArr(declarations);
				next == declarations ? expression : EVars(next, range);
			case EVariableDeclaration(name, typeHint, initializer, pos, isFinal, isStatic):
				final next = rec(initializer);
				next == initializer ? expression : EVariableDeclaration(name, typeHint, next, pos, isFinal, isStatic);
			case EWhile(condition, body, bodyIsBlock, pos, loopKind): final nextCond = rec(condition); final nextBody = recArr(body); nextCond == condition && nextBody == body ? expression : EWhile(nextCond,
					nextBody, bodyIsBlock, pos, loopKind);
			case EDiscardThen(effect, continuation): final nextEffect = rec(effect); final nextCont = rec(continuation); nextEffect == effect && nextCont == continuation ? expression : EDiscardThen(nextEffect,
					nextCont);
			case ESourceGroup(expressions, pos):
				final next = recArr(expressions);
				next == expressions ? expression : ESourceGroup(next, pos);
			case ESourceFunction(facts, body, defaults, pos): final nextBody = rec(body); final nextDefaults = recArr(defaults); nextBody == body && nextDefaults == defaults ? expression : ESourceFunction(facts,
					nextBody, nextDefaults, pos);
			case EPrivateAccess(inner, pos):
				final next = rec(inner);
				next == inner ? expression : EPrivateAccess(next, pos);
			case ENull | EBool(_, _) | EString(_, _, _) | EInt(_, _) | EFloat(_, _) | EEnumValue(_, _) | EThis | ESuper | EIdent(_, _) | EMacroType(_, _) |
				ETryCatchRaw(_) | ESwitchRaw(_) | EUnsupported(_) | EBreak(_) | EContinue(_) | ERegexLiteral(_, _, _):
				expression;
		};
	}

	static function restoreArray(values:Array<HxExpr>, singleQuotedStrings:StringMap<String>):Array<HxExpr> {
		if (values == null || values.length == 0)
			return values;
		var changed = false;
		final out = new Array<HxExpr>();
		for (value in values) {
			final next = restore(value, singleQuotedStrings);
			if (next != value)
				changed = true;
			out.push(next);
		}
		return changed ? out : values;
	}

	static function restorePatterns(patterns:Array<HxSwitchPattern>, singleQuotedStrings:StringMap<String>):Array<HxSwitchPattern> {
		if (patterns == null || patterns.length == 0)
			return patterns;
		var changed = false;
		final out = new Array<HxSwitchPattern>();
		for (pattern in patterns) {
			final next = restorePattern(pattern, singleQuotedStrings);
			if (next != pattern)
				changed = true;
			out.push(next);
		}
		return changed ? out : patterns;
	}

	static function restorePattern(pattern:HxSwitchPattern, singleQuotedStrings:StringMap<String>):HxSwitchPattern {
		if (pattern == null)
			return null;
		return switch (pattern) {
			case PGuard(inner, condition): final nextInner = restorePattern(inner,
					singleQuotedStrings); final nextCond = restore(condition,
					singleQuotedStrings); nextInner == inner && nextCond == condition ? pattern : PGuard(nextInner, nextCond);
			case POr(items, caseList):
				final next = restorePatterns(items, singleQuotedStrings);
				next == items ? pattern : POr(next, caseList);
			case PEnumExtract(name, args, bareWildcardSuffix):
				final next = restorePatterns(args, singleQuotedStrings);
				next == args ? pattern : PEnumExtract(name, next, bareWildcardSuffix);
			case PObject(fieldNames, fieldPatterns):
				final next = restorePatterns(fieldPatterns, singleQuotedStrings);
				next == fieldPatterns ? pattern : PObject(fieldNames, next);
			case PCapture(name, inner):
				final next = restorePattern(inner, singleQuotedStrings);
				next == inner ? pattern : PCapture(name, next);
			case PArray(items):
				final next = restorePatterns(items, singleQuotedStrings);
				next == items ? pattern : PArray(next);
			case PExtractor(text, resultPattern):
				final next = restorePattern(resultPattern, singleQuotedStrings);
				next == resultPattern ? pattern : PExtractor(text, next);
			case PUnsupportedPattern(inner):
				final next = restorePattern(inner, singleQuotedStrings);
				next == inner ? pattern : PUnsupportedPattern(next);
			case PNull | PWildcard | PBool(_) | PString(_) | PInt(_, _) | PFloat(_) | PEnumValue(_, _) | PBind(_):
				pattern;
		};
	}

	/** Canonical key matching `HxParser` and `MacroSyntaxImport`: `"<file>:<min>:<max>"`. */
	public static inline function keyOf(range:HxSourceRange):String
		return range.file + ":" + range.min + ":" + range.max;

	static function lookup(singleQuotedStrings:StringMap<String>, range:Null<HxSourceRange>):Null<String> {
		if (range == null || range.isUnknown() || range.max <= range.min)
			return null;
		return singleQuotedStrings.get(keyOf(range));
	}
}

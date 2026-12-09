package hxhx.macro;

import hxhx.macro.ExprMacroDispatch;

/**
	Compiler-side evaluator for deterministic standard-library expression macros.

	Why
	- Upstream Haxe marks several target-facing standard-library helpers with `macro` (for
	  example `haxe.macro.Compiler.getDefine`) so the compiler evaluates them at compile time
	  without requiring a user project-macro plugin or emitting macro-host calls into the
	  target program.
	- Standard-library declarations also include target-syntax / backend-lowered macros such as
	  `python.Syntax.*`, `python.internal.Internal.*`, `php.Syntax.customArrayDecl`, and
	  `cpp.Prime.load`, whose lowering belongs to each target backend rather than pre-typing
	  expansion.
	- Keeping this evaluator strictly stateless — reading only request-scoped compiler defines in
	  `MacroState` and the call request itself — ensures identical behavior across one-shot
	  in-process compiles, external macro hosts, and persistent `--wait` / `--connect` compilation
	  server requests without spawning plugins or leaking per-request state.

	What
	- Separates standard-library `macro` declarations into two explicit groups:
	  1. Compiler-evaluated stdlib expression macros (`isCompilerEvaluated`): currently
		 `haxe.macro.Compiler.getDefine` (cleanly extensible for `haxe.macro.Compiler.includeFile`
		 or `haxe.macro.PositionTools.here`).
	  2. Backend-lowered target-syntax macros (`isBackendLoweredTargetSyntax`) and any remaining
		 unhandled stdlib macros: `tryExpand` returns `null`, letting `Stage3ProjectMacroPlugins`
		 keep its standard-library `Unavailable` marker so ordinary typing and target lowering
		 handle them.

	How
	- Callers invoke `tryExpand` only after confirming the selected declaration's owner lies in
	  the standard library (`Stage3ProjectMacroPlugins.isStandardLibraryFile`), so shadowed user
	  `Compiler` classes retain project-macro behavior.
	- For `haxe.macro.Compiler.getDefine`:
	  - Rejects macro-in-macro calls (`isMacroCompilation == true`) with the upstream
		`"macro-in-macro: ..."` reason so `Stage3ProjectMacroPlugins.unexecutedError` treats them
		as errors instead of exempting them.
	  - Detects literal `null` (including parenthesized `(null)`) before constant binding and
		raises a positioned `TyperError` (`InProcMacroSession.reportedAt`) containing
		`"Uncaught exception Null Access"`, matching upstream Haxe 4.3.7.
	  - Validates remaining calls through `ProjectMacroArguments.bind` so arity, non-constant,
		and wrong-constant errors match upstream diagnostics.
	  - Normalizes `-` to `_` via `MacroState.normalizeDefineName`, looks up
		`MacroState.contextDefinedValue`, and expands to `ENull` when undefined or `EString(value)`
		when defined (including `"1"` for bare `-D KEY` and `""` for `-D KEY=`).
**/
class StdlibExprMacros {
	public static inline final COMPILER_GET_DEFINE:String = "haxe.macro.Compiler.getDefine";

	/** Return `true` when `declarationKey` is evaluated directly by the compiler here. */
	public static function isCompilerEvaluated(declarationKey:String):Bool {
		return switch declarationKey {
			case COMPILER_GET_DEFINE: true;
			case _: false;
		};
	}

	/**
		Return `true` when `declarationKey` belongs to backend-lowered target syntax whose calls
		must stay unexpanded for ordinary typing and target backend emission.
	**/
	public static function isBackendLoweredTargetSyntax(declarationKey:String):Bool {
		if (declarationKey == null || declarationKey.length == 0)
			return false;
		if (StringTools.startsWith(declarationKey, "python.Syntax.")
			|| StringTools.startsWith(declarationKey, "python.internal.Internal."))
			return true;
		return switch declarationKey {
			case "php.Syntax.customArrayDecl" | "cpp.Prime.load": true;
			case _: false;
		};
	}

	/**
		Evaluate a supported compiler-side standard-library expression macro, or return `null` when
		`declarationKey` should fall through to standard-library / target-backend handling.
	**/
	public static function tryExpand(declarationKey:String, request:ExprMacroDispatchRequest, isMacroCompilation:Bool):Null<ExprMacroDispatchResult> {
		if (declarationKey == null || request == null)
			return null;
		if (isBackendLoweredTargetSyntax(declarationKey) || !isCompilerEvaluated(declarationKey))
			return null;
		if (isMacroCompilation)
			return Unavailable("macro-in-macro: macro code cannot call another macro function (upstream Haxe rejects this too)");
		return switch declarationKey {
			case COMPILER_GET_DEFINE:
				expandCompilerGetDefine(request);
			case _:
				null;
		};
	}

	static function expandCompilerGetDefine(request:ExprMacroDispatchRequest):ExprMacroDispatchResult {
		final arguments = request.getArguments();
		final filePath = request.getFilePath();
		if (arguments.length == 1) {
			final nullLiteral = unwrapNullLiteralWithPosition(arguments[0], filePath);
			if (nullLiteral.isNull)
				throw InProcMacroSession.reportedAt("Uncaught exception Null Access", nullLiteral.position, filePath);
		}
		final source = request.getDeclaration().getSourceDeclaration();
		if (source == null)
			throw filePath + ": expression macro " + COMPILER_GET_DEFINE + ": missing source declaration";
		final bound = ProjectMacroArguments.bind(COMPILER_GET_DEFINE, source, arguments, filePath);
		final rawKey = switch bound[0] {
			case Constant(EConst(CString(value, _))):
				value;
			case other:
				throw filePath + ": expression macro " + COMPILER_GET_DEFINE + ": expected String constant, got " + Std.string(other);
		};
		final normalizedKey = MacroState.normalizeDefineName(rawKey);
		final value = MacroState.contextDefinedValue(normalizedKey);
		return value == null ? Expanded(HxExpr.ENull) : Expanded(HxExpr.EString(value));
	}

	static function unwrapNullLiteralWithPosition(expr:HxExpr, filePath:String):{isNull:Bool, position:haxe.macro.Expr.Position} {
		var current = expr;
		var knownPos:Null<HxPos> = null;
		while (current != null) {
			switch current {
				case EParenthesized(inner, pos):
					if (MacroSyntaxPositions.isKnown(pos))
						knownPos = pos;
					current = inner;
				case ENull:
					final offset = knownPos != null ? knownPos.getIndex() : 0;
					return {
						isNull: true,
						position: {file: filePath, min: offset, max: offset}
					};
				case _:
					return {
						isNull: false,
						position: {file: filePath, min: 0, max: 0}
					};
			}
		}
		return {
			isNull: false,
			position: {file: filePath, min: 0, max: 0}
		};
	}
}

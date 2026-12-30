/**
	How a target compile sees a macro function.

	What
	- Upstream Haxe 4.3.7 types a macro function's body only in its macro context. Every other
	  compile sees the function without a body and with a rewritten signature (`typeloadFields.ml`,
	  lines 1298-1336):
	  - an instance macro loses its first argument, which receives the `this` expression;
	  - an argument or result written `ExprOf<T>` or `haxe.macro.Expr.ExprOf<T>` becomes `T`;
	  - every other written type, and a missing one, becomes `Dynamic`;
	  - defaults are dropped, so an argument stays optional only when it is written with `?`;
	  - a type written `haxe.PosInfos` is an error.
	- The rule reads the type as written: `Null<ExprOf<T>>` and an imported bare `PosInfos` both
	  become `Dynamic`.

	How
	- `declaration` builds that bodyless declaration from the written one. In a target compile the
	  index types it as the declaration's signature (`TyDeclarationInfo.getSignature()`), and
	  `TyperStage` types it in place of the function. Call sites keep the written signature
	  (`TyDeclarationInfo.getMacroSignature()`), because a call passes syntax to the macro.
	- hxhx's macro context is the project-macro plugin build (`MacroCompilationContext`), where
	  macro functions keep their written signatures and bodies.
**/
final class TyMacroTargetView {
	public static inline final POS_INFOS_ERROR = "haxe.PosInfos is not allowed on macro functions, use Context.currentPos() instead";

	/**
		Whether a compile that does not type this module's macro bodies
		(`MacroCompilationContext.typesMacroBodies`) sees `fn`, a function of class `className` in
		`filePath`, through its target view. Only a host without interpreted expansion retains the
		bundled-sources macro body and written signature (`MacroCompilationContext.isBundledSourcesMacro`).
	**/
	public static function applies(fn:HxFunctionDecl, className:String, filePath:Null<String>, ?context:MacroCompilationContext):Bool {
		return HxFunctionDecl.getMetadata(fn).indexOf("macro") >= 0
			&& HxFunctionDecl.getHasBody(fn)
			&& (context?.interpretsMacros == true
				|| !MacroCompilationContext.isBundledSourcesMacro(className + "." + HxFunctionDecl.getName(fn), filePath));
	}

	/** The bodyless declaration that a target compile types for the macro function `fn`. */
	public static function declaration(fn:HxFunctionDecl):HxFunctionDecl {
		final written = HxFunctionDecl.getArgs(fn);
		final args = [
			for (index in (HxFunctionDecl.getIsStatic(fn) ? 0 : 1)...written.length) {
				final arg = written[index];
				// The parser marks `...rest:T` optional; upstream's rest argument is a `haxe.Rest<T>`
				// type, so its target view is a required `Dynamic`.
				final optional = HxFunctionArg.getIsOptional(arg) && !HxFunctionArg.getIsRest(arg);
				new HxFunctionArg(HxFunctionArg.getName(arg), typeHint(HxFunctionArg.getTypeHint(arg)), HxDefaultValue.NoDefault, optional, false, "",
					HxFunctionArg.getMetadata(arg));
			}
		];
		return new HxFunctionDecl(HxFunctionDecl.getName(fn), HxFunctionDecl.getVisibility(fn), HxFunctionDecl.getIsStatic(fn), args,
			typeHint(HxFunctionDecl.getReturnTypeHint(fn)), [], "", HxFunctionDecl.getMetadata(fn), HxFunctionDecl.getPos(fn), HxFunctionDecl.getEndPos(fn),
			"", true, HxFunctionDecl.getIsModuleLevel(fn), true);
	}

	/** The written type `hint` in the target view: `T` for `ExprOf<T>`, `Dynamic` for anything else. */
	public static function typeHint(hint:Null<String>):String {
		final text = hint == null ? "" : StringTools.trim(hint);
		final parsed = TyType.fromHintText(text);
		if (parsed.isUnresolved() && parsed.getTypeArguments().length == 1) {
			final path = parsed.getUnresolvedPath();
			// The parser joins a hint's tokens, so the argument is the text between the outer `<` and `>`.
			if (path == "ExprOf" || path == "haxe.macro.Expr.ExprOf")
				return StringTools.trim(text.substring(text.indexOf("<") + 1, text.length - 1));
		}
		return "Dynamic";
	}

	/**
		Return `source` with omitted macro function bodies replaced by spaces (preserving line
		breaks and offsets) for implicit dependency scanning, without mutating parsed syntax.

		Why
		- In non-macro compiles, `macro` function bodies (such as `haxe.macro.Compiler.getDefine`
		  referencing `haxe.macro.Context`) are never typed or emitted (`typesMacroBodies` is false).
		- Heuristic qualified-type scanning (`HxImplicitDependencies`, `ResolverStage`, `ModuleLoader`)
		  runs on filtered source text; blanking omitted macro bodies keeps target compiles from
		  pulling macro-only modules like `haxe.macro.Context` and `eval.vm.Context`.
	**/
	public static function sourceWithoutOmittedMacroBodies(source:String, decl:HxModuleDecl, filePath:Null<String>,
			macroContext:Null<MacroCompilationContext>, modulePath:Null<String>):String {
		if (source == null || source.length == 0 || decl == null)
			return source;
		if (macroContext != null && macroContext.typesMacroBodies(modulePath, filePath))
			return source;
		final spans = new Array<{start:Int, end:Int}>();
		for (cls in HxModuleDecl.getClasses(decl)) {
			final className = HxClassDecl.getName(cls);
			for (fn in HxClassDecl.getFunctions(cls)) {
				if (!applies(fn, className, filePath, macroContext))
					continue;
				final span = omittedBodySpan(source, fn);
				if (span != null)
					spans.push(span);
			}
		}
		if (spans.length == 0)
			return source;
		spans.sort((a, b) -> a.start < b.start ? -1 : (a.start > b.start ? 1 : 0));
		final out = new StringBuf();
		var cursor = 0;
		for (span in spans) {
			final start = span.start < cursor ? cursor : span.start;
			final end = span.end > source.length ? source.length : span.end;
			if (end <= start)
				continue;
			if (start > cursor)
				out.addSub(source, cursor, start - cursor);
			for (i in start...end) {
				final c = source.charCodeAt(i);
				out.addChar(c == "\n".code ? "\n".code : (c == "\r".code ? "\r".code : " ".code));
			}
			cursor = end;
		}
		if (cursor < source.length)
			out.addSub(source, cursor, source.length - cursor);
		return out.toString();
	}

	/**
		Return the implicit-dependency scan view of `parsed`, blanking both omitted macro function
		bodies (when this compile does not type macro bodies) and parser-recorded quoted `macro`
		spans (in every compile, including macro plugin builds).

		Why
		- Quoted syntax (`macro { ... }`, `macro :Type`, `macro class ... { ... }`, and
		  `case macro ...:`) describes target-side AST to construct or match, not a compile-time
		  dependency of the macro module itself. Masking those spans keeps target-only modules such
		  as `utest.Assert`, `js.Browser`, or `cpp.NativeGc` out of the macro module graph while
		  preserving unquoted splices (`${...}`, `$v{...}`, `@:pos(...)`, ...) and macro helpers.
	**/
	public static function sourceForImplicitDependencies(parsed:ParsedModule, macroContext:Null<MacroCompilationContext>, modulePath:Null<String>):String {
		if (parsed == null)
			return "";
		final withoutBodies = sourceWithoutOmittedMacroBodies(parsed.getSource(), parsed.getDecl(), parsed.getFilePath(), macroContext, modulePath);
		return HxMacroQuotationMask.maskSpans(withoutBodies, parsed.getMacroQuoteSpans());
	}

	static function omittedBodySpan(source:String, fn:HxFunctionDecl):Null<{start:Int, end:Int}> {
		final bodyText = HxFunctionDecl.getBodyText(fn);
		if (bodyText == null || bodyText.length == 0)
			return null;
		final fnStartPos = HxFunctionDecl.getPos(fn);
		final fnEndPos = HxFunctionDecl.getEndPos(fn);
		final fnStart = !isKnownPos(fnStartPos) || fnStartPos.getIndex() < 0 ? 0 : fnStartPos.getIndex();
		final rawEnd = !isKnownPos(fnEndPos) || fnEndPos.getIndex() < 0 ? source.length : fnEndPos.getIndex();
		final fnEnd = rawEnd > source.length ? source.length : rawEnd;
		if (fnEnd <= fnStart)
			return null;
		final directIdx = source.lastIndexOf(bodyText, fnEnd);
		if (directIdx >= fnStart && directIdx + bodyText.length <= fnEnd)
			return {start: directIdx, end: directIdx + bodyText.length};
		if (!HxFunctionDecl.getBodyBraced(fn) && StringTools.startsWith(bodyText, "return ")) {
			final tail = bodyText.substr(7);
			if (tail.length > 0) {
				final tailIdx = source.lastIndexOf(tail, fnEnd);
				if (tailIdx >= fnStart && tailIdx + tail.length <= fnEnd)
					return {start: tailIdx, end: tailIdx + tail.length};
			}
		}
		return null;
	}

	/** Keep macro-body blanking free of `MacroSyntaxPositions` (`haxe.macro.Expr.Position`), which is opaque in `#if macro` / `hxhx-macro-host` builds. */
	static inline function isKnownPos(position:Null<HxPos>):Bool
		return position != null && position.getLine() > 0;

	/** Whether the written type `hint` is `haxe.PosInfos`, which a macro function may not declare. */
	public static function rejectsTypeHint(hint:Null<String>):Bool
		return hint != null && StringTools.trim(hint) == "haxe.PosInfos";
}

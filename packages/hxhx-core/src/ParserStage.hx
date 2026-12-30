/**
	Build the compiler's parsed-module facts from Haxe source.

	`HxParser` is the single language parser for native and bootstrap builds.
	This stage adds module-local declaration facts needed by the current typed
	pipeline, then wraps the immutable declaration in a `ParsedModule`.
**/
class ParserStage {
	public function new() {}

	static function expectedMainClassFromFile(filePath:Null<String>):Null<String> {
		if (filePath == null || filePath.length == 0)
			return null;
		final name = haxe.io.Path.withoutDirectory(filePath);
		final dot = name.lastIndexOf(".");
		return dot <= 0 ? name : name.substr(0, dot);
	}

	public static function parse(source:String, ?filePath:String):ParsedModule {
		return parseFilteredSource({originalSource: source, filteredSource: source, filePath: filePath == null ? "<memory>" : filePath});
	}

	/**
		Parse with upstream syntax kept as written, for the parse oracle: syntax that ordinary
		parsing lowers for the typer and backends stays in its authored form (`HxExpr.ERegexLiteral`).
		Method bodies the scanner path re-parses (helper enums and abstracts) receive the same flag,
		passed as an argument: a process-wide flag would be request state in HxParser.
	**/
	public static function parseAuthored(source:String, ?filePath:String):ParsedModule {
		return parseFilteredSource({originalSource: source, filteredSource: source, filePath: filePath == null ? "<memory>" : filePath}, true);
	}

	/** Parse active text with exact Unicode positions from its original source. */
	public static function parseFilteredSource(input:CompilerParseInput, authoredSyntax:Bool = false):ParsedModule {
		if (input == null || input.originalSource == null || input.filteredSource == null)
			throw "parser requires original and filtered source text";
		final source = input.filteredSource;
		final path = input.filePath == null || input.filePath.length == 0 ? "<memory>" : input.filePath;
		final expectedMainClass = expectedMainClassFromFile(input.filePath);
		final parser = new HxParser(source, authoredSyntax, path, input.originalSource);
		final parsedDecl = parser.parseModule(expectedMainClass, input.originalSource);
		final quoteSpans = parser.getMacroQuoteSpans();
		final singleQuotedStrings = parser.getSingleQuotedStrings();
		final decl = enrichPureParserDecl(source, expectedMainClass, parsedDecl, authoredSyntax, path, input.originalSource, quoteSpans);
		return new ParsedModule(source, decl, path, quoteSpans, singleQuotedStrings);
	}

	static function enrichPureParserDecl(source:String, expectedMainClass:Null<String>, parsed:HxModuleDecl, authoredSyntax:Bool = false, ?filePath:String,
			?originalSource:String, ?outQuoteSpans:Array<Int>):HxModuleDecl {
		final enumDecls = ParserStageScanHelpers.scanModuleLocalHelperEnums(source, null, authoredSyntax, outQuoteSpans);
		final abstractDecls = ParserStageScanHelpers.scanModuleLocalHelperAbstracts(source, null, authoredSyntax, filePath, originalSource, outQuoteSpans);
		if ((enumDecls == null || enumDecls.length == 0) && (abstractDecls == null || abstractDecls.length == 0))
			return parsed;

		final scannedOverlayByName:Map<String, HxClassDecl> = new Map();
		for (c in abstractDecls) {
			final nm = c == null ? null : HxClassDecl.getName(c);
			if (nm != null && nm.length > 0 && !scannedOverlayByName.exists(nm))
				scannedOverlayByName.set(nm, c);
		}
		for (c in enumDecls) {
			final nm = c == null ? null : HxClassDecl.getName(c);
			if (nm != null
				&& nm.length > 0
				&& HxClassDecl.getMetadata(c).indexOf("__hxhx_abstract") >= 0
				&& !scannedOverlayByName.exists(nm))
				scannedOverlayByName.set(nm, c);
		}

		function hasMetadata(values:Array<String>, marker:String):Bool {
			if (values == null)
				return false;
			for (value in values)
				if (value == marker)
					return true;
			return false;
		}

		function mergeMetadata(existing:Array<String>, scanned:Array<String>):Array<String> {
			function metadataKey(raw:String):String {
				var text = raw == null ? "" : StringTools.trim(raw);
				if (StringTools.startsWith(text, "@"))
					text = text.substr(1);
				if (StringTools.startsWith(text, ":"))
					text = text.substr(1);
				final paren = text.indexOf("(");
				if (paren >= 0)
					text = text.substr(0, paren);
				return StringTools.trim(text);
			}

			final out = existing == null ? [] : existing.copy();
			if (scanned == null)
				return out;
			for (value in scanned) {
				final key = metadataKey(value);
				var exists = hasMetadata(out, value);
				if (!exists && key.length > 0) {
					for (existingValue in out) {
						if (metadataKey(existingValue) == key) {
							exists = true;
							break;
						}
					}
				}
				if (!exists)
					out.push(value);
			}
			return out;
		}

		function scannedFnsByName(scanned:HxClassDecl):Map<String, HxFunctionDecl> {
			final out:Map<String, HxFunctionDecl> = new Map();
			for (fn in HxClassDecl.getFunctions(scanned)) {
				final name = HxFunctionDecl.getName(fn);
				if (name != null && name.length > 0 && !out.exists(name))
					out.set(name, fn);
			}
			return out;
		}

		function scannedFieldsByName(scanned:HxClassDecl):Map<String, HxFieldDecl> {
			final out:Map<String, HxFieldDecl> = new Map();
			for (field in HxClassDecl.getFields(scanned)) {
				final name = HxFieldDecl.getName(field);
				if (name != null && name.length > 0 && !out.exists(name))
					out.set(name, field);
			}
			return out;
		}

		var changed = false;
		function overlayScannedDecl(cls:HxClassDecl):HxClassDecl {
			if (cls == null)
				return cls;
			final scanned = scannedOverlayByName.get(HxClassDecl.getName(cls));
			if (scanned == null)
				return cls;

			final scannedFns = scannedFnsByName(scanned);
			final patchedFns = new Array<HxFunctionDecl>();
			final existingFns:Map<String, Bool> = new Map();
			var overlayChanged = false;
			for (fn in HxClassDecl.getFunctions(cls)) {
				final scannedFn = scannedFns.get(HxFunctionDecl.getName(fn));
				if (scannedFn == null) {
					patchedFns.push(fn);
					final name = HxFunctionDecl.getName(fn);
					if (name != null && name.length > 0)
						existingFns.set(name, true);
					continue;
				}
				final isStatic = HxFunctionDecl.getIsStatic(scannedFn);
				final metadata = mergeMetadata(HxFunctionDecl.getMetadata(fn), HxFunctionDecl.getMetadata(scannedFn));
				final returnType = HxFunctionDecl.getReturnTypeHint(fn)
					.length == 0 ? HxFunctionDecl.getReturnTypeHint(scannedFn) : HxFunctionDecl.getReturnTypeHint(fn);
				final hasBody = HxFunctionDecl.getHasBody(scannedFn);
				if (isStatic != HxFunctionDecl.getIsStatic(fn)
					|| metadata.length != HxFunctionDecl.getMetadata(fn).length
					|| returnType != HxFunctionDecl.getReturnTypeHint(fn)
					|| hasBody != HxFunctionDecl.getHasBody(fn))
					overlayChanged = true;
				patchedFns.push(new HxFunctionDecl(HxFunctionDecl.getName(fn), HxFunctionDecl.getVisibility(fn), isStatic, HxFunctionDecl.getArgs(fn),
					returnType, HxFunctionDecl.getBody(fn), HxFunctionDecl.getReturnStringLiteral(fn), metadata, HxFunctionDecl.getPos(fn),
					HxFunctionDecl.getEndPos(fn), HxFunctionDecl.getBodyText(fn), hasBody, HxFunctionDecl.getIsModuleLevel(fn),
					HxFunctionDecl.getBodyBraced(fn)));
				final name = HxFunctionDecl.getName(fn);
				if (name != null && name.length > 0)
					existingFns.set(name, true);
			}
			// Authored parsing keeps all bodies. Ordinary typing needs every declared
			// signature for overload selection, but the frozen OCaml path
			// can own only the first body (haxe_ocaml-95co6). Keep later overloads
			// as separate declarations so they cannot select the first body by mistake.
			final appended:Map<String, Bool> = new Map();
			for (fn in HxClassDecl.getFunctions(scanned)) {
				final name = HxFunctionDecl.getName(fn);
				if (name != null && name.length > 0 && !existingFns.exists(name) && (authoredSyntax || !appended.exists(name))) {
					patchedFns.push(fn);
					appended.set(name, true);
					overlayChanged = true;
				} else if (!authoredSyntax && appended.exists(name) && HxFunctionDecl.getMetadata(fn).indexOf("overload") >= 0) {
					patchedFns.push(new HxFunctionDecl(name, HxFunctionDecl.getVisibility(fn), HxFunctionDecl.getIsStatic(fn), HxFunctionDecl.getArgs(fn),
						HxFunctionDecl.getReturnTypeHint(fn), [], "", HxFunctionDecl.getMetadata(fn), HxFunctionDecl.getPos(fn), HxFunctionDecl.getEndPos(fn),
						"", false));
				}
			}

			final scannedFields = scannedFieldsByName(scanned);
			final patchedFields = new Array<HxFieldDecl>();
			final existingFields:Map<String, Bool> = new Map();
			for (field in HxClassDecl.getFields(cls)) {
				final scannedField = scannedFields.get(HxFieldDecl.getName(field));
				if (scannedField == null) {
					patchedFields.push(field);
					final name = HxFieldDecl.getName(field);
					if (name != null && name.length > 0)
						existingFields.set(name, true);
					continue;
				}
				final isStatic = HxFieldDecl.getIsStatic(scannedField);
				final metadata = mergeMetadata(HxFieldDecl.getMetadata(field), HxFieldDecl.getMetadata(scannedField));
				final typeHint = HxFieldDecl.getTypeHint(field).length == 0 ? HxFieldDecl.getTypeHint(scannedField) : HxFieldDecl.getTypeHint(field);
				if (isStatic != HxFieldDecl.getIsStatic(field)
					|| metadata.length != HxFieldDecl.getMetadata(field).length
					|| typeHint != HxFieldDecl.getTypeHint(field))
					overlayChanged = true;
				patchedFields.push(new HxFieldDecl(HxFieldDecl.getName(field), HxFieldDecl.getVisibility(field), isStatic, typeHint,
					HxFieldDecl.getInit(field), metadata, HxFieldDecl.getPos(field), HxFieldDecl.getEndPos(field), HxFieldDecl.getIsFinal(field),
					HxFieldDecl.getPropertyGet(field), HxFieldDecl.getPropertySet(field), HxFieldDecl.getInitText(field), HxFieldDecl.getIsModuleLevel(field)));
				final name = HxFieldDecl.getName(field);
				if (name != null && name.length > 0)
					existingFields.set(name, true);
			}
			for (field in HxClassDecl.getFields(scanned)) {
				final name = HxFieldDecl.getName(field);
				if (name != null && name.length > 0 && !existingFields.exists(name)) {
					patchedFields.push(field);
					existingFields.set(name, true);
					overlayChanged = true;
				}
			}

			final metadata = mergeMetadata(HxClassDecl.getMetadata(cls), HxClassDecl.getMetadata(scanned));
			if (metadata.length != HxClassDecl.getMetadata(cls).length)
				overlayChanged = true;
			if (overlayChanged)
				changed = true;
			return overlayChanged ? new HxClassDecl(HxClassDecl.getName(cls), HxClassDecl.getHasStaticMain(cls), patchedFns, patchedFields,
				HxClassDecl.getExtendsPath(cls), metadata, HxClassDecl.getIsInterface(cls), HxClassDecl.getImplementsPaths(cls),
				HxClassDecl.getVisibility(cls), HxClassDecl.getInterfaceExtendsPaths(cls), HxClassDecl.getIsExtern(cls), HxClassDecl.getEnumDeclaration(cls),
				HxClassDecl.getTypeParameters(cls), HxClassDecl.getSourceRange(cls)) : cls;
		}

		final parsedMain = HxModuleDecl.getMainClass(parsed);
		final parsedMainIsPlaceholder = HxModuleDecl.getClasses(parsed).indexOf(parsedMain) < 0;
		var main = parsedMain;
		var mainName = main == null ? "" : HxClassDecl.getName(main);
		if (expectedMainClass != null && expectedMainClass.length > 0) {
			for (c in enumDecls) {
				final nm = HxClassDecl.getName(c);
				if (nm == expectedMainClass) {
					main = c;
					mainName = nm;
					changed = true;
					break;
				}
			}
			for (c in abstractDecls) {
				final nm = HxClassDecl.getName(c);
				// Prefer the parser-owned header, enriched below, so selecting
				// an abstract as the module entry cannot discard its metadata.
				if (nm == expectedMainClass && mainName != expectedMainClass) {
					main = Lambda.find(HxModuleDecl.getClasses(parsed), header -> HxClassDecl.getName(header) == nm) ?? c;
					mainName = nm;
					changed = true;
					break;
				}
			}
		}

		// Enrich the entry only once. Reapplying the first scanned declaration
		// by name would give its body flag and return hint to every overload.
		main = overlayScannedDecl(main);
		final classes = new Array<HxClassDecl>();
		final seen:Map<String, Bool> = new Map();
		function pushUnique(c:HxClassDecl):Void {
			if (c == null)
				return;
			final nm = HxClassDecl.getName(c);
			if (nm != null && nm.length > 0 && seen.exists(nm))
				return;
			classes.push(c == main ? c : overlayScannedDecl(c));
			if (nm != null && nm.length > 0)
				seen.set(nm, true);
		}

		if (!parsedMainIsPlaceholder || main != parsedMain)
			pushUnique(main);
		for (c in HxModuleDecl.getClasses(parsed))
			pushUnique(c);
		for (c in enumDecls) {
			final nm = HxClassDecl.getName(c);
			if (nm != null && nm.length > 0 && !seen.exists(nm)) {
				changed = true;
				pushUnique(c);
			}
		}
		for (c in abstractDecls) {
			final nm = HxClassDecl.getName(c);
			if (nm != null && nm.length > 0 && !seen.exists(nm)) {
				changed = true;
				pushUnique(c);
			}
		}

		// Declaration enrichment can discover an enum without finding
		// an ordinary class. Use that real declaration instead of a fallback header.
		if (parsedMainIsPlaceholder && main == parsedMain && classes.length > 0)
			main = classes[0];
		return changed ? new HxModuleDecl(HxModuleDecl.getPackagePath(parsed), HxModuleDecl.getDirectives(parsed), main, classes,
			HxModuleDecl.getHeaderOnly(parsed), HxModuleDecl.getHasToplevelMain(parsed), HxModuleDecl.getTypedefs(parsed)) : parsed;
	}

	/**
		Return the deterministic identity of the Haxe-authored parser pipeline.

		The value changes when parser behavior or its reusable artifact schema
		changes. It has no request-varying environment component because one
		compiler process now has exactly one parser.
	**/
	public static function cacheConfigurationRevision():String {
		return "hxhx-parser-schema-v16|frontend=haxe";
	}
}

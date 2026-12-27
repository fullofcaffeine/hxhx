package hxhx.macro;

import haxe.macro.Expr;

/**
	Export compiler-side call-site syntax and class build fields into public `haxe.macro.Expr` values.

	Why
	- Stage3 native project-macro plugins run in a separate OCaml world from the compiler and cannot
	  read `HxClassDecl`, `HxModuleDirective`, or `HxExpr` AST nodes directly.
	- When a macro calls `Context.getLocalImports()`, `Context.getCallArguments()`, or
	  `Context.getBuildFields()`, the compiler converts its parser/typer syntax structures into the
	  public `haxe.macro.Expr` shapes (`ImportExpr`, `Expr`, `Field`) before sending them across
	  `MacroContextWire`.
	- Keeping this conversion in its own module prevents `MacroContextHostServices` from growing into
	  a mega-file while keeping all syntax-export rules in one place.

	What
	- `exportLocalImports(context, fallbackFile)`: converts `TyperContext.getDirectives()` into
	  `Array<ImportExpr>`, skipping `using` directives and reversing declaration order to match
	  upstream Haxe 4.3.7 (where `import A; import B;` yields `[B, A]`, verified by `Issue3560`).
	- `exportCallArguments(arguments, filePath, anchor)`: converts raw `Array<HxExpr>` call-site
	  arguments into `Array<Expr>` using `MacroSyntaxExport`, preserving any known node positions
	  and falling back to the call anchor position for nodes without their own recorded span.
	- `exportClass(source, filePath)`: converts an `HxClassDecl`'s variables, properties, methods,
	  constructors, access modifiers, type parameters, metadata, and bodies into `Array<Field>` for
	  `Context.getBuildFields()`.

	Invariants & Limits
	- Internal parser bridge entries (`__hxhx_*`) are never leaked into `Field.meta`; method generic
	  parameter metadata is decoded back into `Function.params`.
	- Unexported expression or statement shapes fail loudly with a `MacroContextExportError` rather
	  than flattening syntax into fake placeholders.
**/
class MacroBuildFieldsExport {
	/**
		Export active module `import` directives from `context` in upstream Haxe 4.3.7 order.

		Example: for a module containing `import String; import haxe.Template as T; import haxe.macro.*;
		using StringTools;`, this skips `using StringTools;` and returns
		`[IAll(haxe.macro), IAsName(T, haxe.Template), INormal(String)]`.
	**/
	public static function exportLocalImports(context:TyperContext, fallbackFile:String):Array<ImportExpr> {
		final out = new Array<ImportExpr>();
		if (context == null)
			return out;
		final directives = context.getDirectives();
		final contextFile = context.getFilePath();
		final importFile = contextFile != null && contextFile.length > 0 && contextFile != "<unknown>" ? contextFile : fallbackFile;
		final position:Position = {file: importFile, min: 0, max: 0};
		// Upstream prepends each module import to an OCaml list, so `Context.getLocalImports()`
		// returns imports in reverse source order (most recent import first; see `Issue3560`).
		var index = directives.length - 1;
		while (index >= 0) {
			final directive = directives[index];
			index--;
			switch HxModuleDirective.getKind(directive) {
				case Using:
					continue;
				case ImportNormal:
					out.push({path: importPathSegments(directive, position), mode: INormal});
				case ImportAlias(alias):
					out.push({path: importPathSegments(directive, position), mode: IAsName(alias)});
				case ImportAll:
					out.push({path: importPathSegments(directive, position), mode: IAll});
			}
		}
		return out;
	}

	/**
		Export raw call-site argument expressions into `haxe.macro.Expr` values.

		Nodes with a known parser `HxPos` retain their start offset; nodes without one inherit the
		call anchor position `{file: filePath, min: start, max: start}`.
	**/
	public static function exportCallArguments(arguments:Array<HxExpr>, filePath:String, anchor:Null<HxPos>):Array<Expr> {
		final start = anchor == null || !MacroSyntaxPositions.isKnown(anchor) ? 0 : anchor.getIndex();
		final fallbackPos:Position = {file: filePath, min: start, max: start};
		final exporter = new MacroSyntaxExport(new MacroSyntaxPositions(filePath));
		final out = new Array<Expr>();
		for (argument in arguments) {
			try {
				out.push(exporter.quotation(argument, fallbackPos));
			} catch (error:String) {
				throw new MacroContextExportError(error);
			}
		}
		return out;
	}

	/**
		Export all fields, properties, methods, and constructors of `source` as build-macro `Field`s.

		When every member carries a known parser start offset, members are returned in source order
		matching Haxe 4.3.7; otherwise fields precede functions in declaration order.
	**/
	public static function exportClass(source:HxClassDecl, filePath:String):Array<Field> {
		final effectiveFile = filePath == null || filePath.length == 0 ? "<unknown>" : filePath;
		final positions = new MacroSyntaxPositions(effectiveFile);
		final exporter = new MacroSyntaxExport(positions);
		final defaultPublic = HxClassDecl.getIsExtern(source) || HxClassDecl.getIsInterface(source);
		final entries = new Array<ExportedBuildFieldEntry>();
		var order = 0;

		for (field in HxClassDecl.getFields(source)) {
			// Module-level fields live on `<Module>_Fields_` in Haxe 4.3.7 and never belong to
			// the primary class's `Context.getBuildFields()` view.
			if (HxFieldDecl.getIsModuleLevel(field))
				continue;
			final startPos = HxFieldDecl.getPos(field);
			final hasPos = MacroSyntaxPositions.isKnown(startPos);
			entries.push({
				order: order++,
				start: hasPos ? startPos.getIndex() : 0,
				hasPos: hasPos,
				field: exportFieldDecl(field, effectiveFile, defaultPublic, exporter)
			});
		}
		for (fn in HxClassDecl.getFunctions(source)) {
			// Module-level functions live on `<Module>_Fields_` in Haxe 4.3.7 and never belong to
			// the primary class's `Context.getBuildFields()` view.
			if (HxFunctionDecl.getIsModuleLevel(fn))
				continue;
			final startPos = HxFunctionDecl.getPos(fn);
			final hasPos = MacroSyntaxPositions.isKnown(startPos);
			entries.push({
				order: order++,
				start: hasPos ? startPos.getIndex() : 0,
				hasPos: hasPos,
				field: exportFunctionDecl(fn, effectiveFile, defaultPublic, exporter)
			});
		}

		var allKnown = true;
		for (entry in entries)
			if (!entry.hasPos) {
				allKnown = false;
				break;
			}
		if (allKnown) {
			entries.sort((left, right) -> {
				if (left.start < right.start)
					return -1;
				if (left.start > right.start)
					return 1;
				return left.order - right.order;
			});
		}
		return [for (entry in entries) entry.field];
	}

	static function importPathSegments(directive:HxModuleDirective, position:Position):Array<{pos:Position, name:String}> {
		final segments = HxModuleDirective.getPath(directive).split(".");
		return [for (segment in segments) {pos: position, name: segment}];
	}

	static function exportFieldDecl(field:HxFieldDecl, filePath:String, defaultPublic:Bool, exporter:MacroSyntaxExport):Field {
		final pos = spanPosition(filePath, HxFieldDecl.getPos(field), HxFieldDecl.getEndPos(field));
		final rawMeta = HxFieldDecl.getMetadata(field);
		final access = buildAccess(HxFieldDecl.getVisibility(field), HxFieldDecl.getIsStatic(field), HxFieldDecl.getIsFinal(field), defaultPublic, rawMeta);
		final meta = parseMetadataEntries(rawMeta, pos);
		final fieldType = typeOrNull(HxFieldDecl.getTypeHint(field), exporter, pos);
		final init = HxFieldDecl.getInit(field);
		final initExpr = init == null ? null : exportExpr(exporter, init, pos);
		final propGet = HxFieldDecl.getPropertyGet(field);
		final propSet = HxFieldDecl.getPropertySet(field);
		final kind:FieldType = propGet.length > 0
			|| propSet.length > 0 ? FProp(propGet, propSet, fieldType, initExpr) : FVar(fieldType, initExpr);
		return {
			name: HxFieldDecl.getName(field),
			doc: null,
			access: access,
			kind: kind,
			pos: pos,
			meta: meta
		};
	}

	@:allow(hxhx.macro.MacroMethodExpression)
	static function exportFunctionDecl(fn:HxFunctionDecl, filePath:String, defaultPublic:Bool, exporter:MacroSyntaxExport):Field {
		final pos = spanPosition(filePath, HxFunctionDecl.getPos(fn), HxFunctionDecl.getEndPos(fn));
		final rawMeta = HxFunctionDecl.getMetadata(fn);
		final access = buildAccess(HxFunctionDecl.getVisibility(fn), HxFunctionDecl.getIsStatic(fn), false, defaultPublic, rawMeta);
		final meta = parseMetadataEntries(rawMeta, pos);
		final args = new Array<FunctionArg>();
		for (argument in HxFunctionDecl.getArgs(fn)) {
			final isRest = HxFunctionArg.getIsRest(argument);
			final parsedType = typeOrNull(HxFunctionArg.getTypeHint(argument), exporter, pos);
			// `HxFunctionSyntaxParser.methodArgument` already stores `...r:T` with `typeHint =
			// "haxe.Rest<T>"` and `isOptional = true`. Avoid double-wrapping `haxe.Rest<...>` and
			// export `opt = false` to match upstream Haxe 4.3.7 (`FunctionArg.opt` for `...r:T`).
			final argType:Null<ComplexType> = if (isRest) {
				if (parsedType == null) {
					TPath({
						pack: ["haxe"],
						name: "Rest",
						params: [TPType(TPath({pack: [], name: "Dynamic", params: []}))]
					});
				} else if (isHaxeRestType(parsedType)) {
					parsedType;
				} else {
					TPath({
						pack: ["haxe"],
						name: "Rest",
						params: [TPType(parsedType)]
					});
				}
			} else {
				parsedType;
			};
			final argValue:Null<Expr> = switch HxFunctionArg.getDefaultValue(argument) {
				case NoDefault: null;
				case Default(defaultExpr): exportExpr(exporter, defaultExpr, pos);
			};
			final argMeta = parseMetadataEntries(HxFunctionArg.getMetadata(argument), pos);
			args.push({
				name: HxFunctionArg.getName(argument),
				opt: isRest ? false : HxFunctionArg.getIsOptional(argument),
				type: argType,
				value: argValue,
				meta: argMeta
			});
		}
		final ret = typeOrNull(HxFunctionDecl.getReturnTypeHint(fn), exporter, pos);
		final params = functionTypeParams(rawMeta, exporter, pos);
		final expr = exportFunctionBody(fn, filePath, pos, exporter);
		return {
			name: HxFunctionDecl.getName(fn),
			doc: null,
			access: access,
			kind: FFun({
				args: args,
				ret: ret,
				expr: expr,
				params: params
			}),
			pos: pos,
			meta: meta
		};
	}

	static function isHaxeRestType(type:ComplexType):Bool {
		return switch type {
			case TPath(path) if (path != null && path.sub == null && path.name == "Rest"):
				final pack = path.pack;
				final params = path.params;
				pack != null
				&& pack.length == 1
				&& pack[0] == "haxe"
				&& params != null
				&& params.length == 1
				&& params[0] != null
				&& switch params[0] {
					case TPType(_): true;
					case TPExpr(_): false;
				};
			case _:
				false;
		};
	}

	static function exportFunctionBody(fn:HxFunctionDecl, filePath:String, fallbackPos:Position, exporter:MacroSyntaxExport):Null<Expr> {
		if (!HxFunctionDecl.getHasBody(fn))
			return null;
		final statements = HxFunctionDecl.getBody(fn);
		if (HxFunctionDecl.getBodyBraced(fn) || statements.length != 1) {
			if (statements.length == 1) {
				switch statements[0] {
					case SExpr(ESourceGroup(_, _), _):
						// Macro-imported braced function bodies store their outer `EBlock` directly
						// as `SExpr(ESourceGroup(...))`; export it directly to avoid double-wrapping.
						return exportStmt(statements[0], filePath, fallbackPos, exporter);
					case _:
				}
			}
			return {
				expr: EBlock([for (stmt in statements) exportStmt(stmt, filePath, fallbackPos, exporter)]),
				pos: fallbackPos
			};
		}
		return exportStmt(statements[0], filePath, fallbackPos, exporter);
	}

	static function exportStmt(stmt:HxStmt, filePath:String, inherited:Position, exporter:MacroSyntaxExport):Expr {
		return switch stmt {
			case SBlock(statements, pos, _):
				final p = stmtPosition(filePath, pos, inherited);
				{expr: EBlock([for (entry in statements) exportStmt(entry, filePath, p, exporter)]), pos: p};
			case SVar(name, typeHint, init, pos, metadata):
				final p = stmtPosition(filePath, pos, inherited);
				final rawMeta = metadata == null ? [] : metadata;
				{
					expr: EVars([
						{
							name: name,
							namePos: p,
							type: typeOrNull(typeHint, exporter, p),
							expr: init == null ? null : exportExpr(exporter, init, p),
							isFinal: rawMeta.indexOf("__hxhx_local_final") >= 0,
							isStatic: rawMeta.indexOf("__hxhx_local_static") >= 0,
							meta: parseMetadataEntries(rawMeta, p)
						}
					]),
					pos: p
				};
			case SIf(cond, thenBranch, elseBranch, pos, _):
				final p = stmtPosition(filePath, pos, inherited);
				{
					expr: EIf(exportExpr(exporter, cond, p), exportStmt(thenBranch, filePath, p, exporter),
						elseBranch == null ? null : exportStmt(elseBranch, filePath, p, exporter)),
					pos: p
				};
			case SForIn(name, iterable, body, pos):
				final p = stmtPosition(filePath, pos, inherited);
				final iterator:Expr = {
					expr: EBinop(OpIn, {expr: EConst(CIdent(name)), pos: p}, exportExpr(exporter, iterable, p)),
					pos: p
				};
				{expr: EFor(iterator, exportStmt(body, filePath, p, exporter)), pos: p};
			case SForKeyValue(keyName, valueName, iterable, body, pos):
				final p = stmtPosition(filePath, pos, inherited);
				final valueIn:Expr = {
					expr: EBinop(OpIn, {expr: EConst(CIdent(valueName)), pos: p}, exportExpr(exporter, iterable, p)),
					pos: p
				};
				final iterator:Expr = {
					expr: EBinop(OpArrow, {expr: EConst(CIdent(keyName)), pos: p}, valueIn),
					pos: p
				};
				{expr: EFor(iterator, exportStmt(body, filePath, p, exporter)), pos: p};
			case SWhile(cond, body, pos):
				final p = stmtPosition(filePath, pos, inherited);
				{expr: EWhile(exportExpr(exporter, cond, p), exportStmt(body, filePath, p, exporter), true), pos: p};
			case SDoWhile(body, cond, pos):
				final p = stmtPosition(filePath, pos, inherited);
				{expr: EWhile(exportExpr(exporter, cond, p), exportStmt(body, filePath, p, exporter), false), pos: p};
			case STry(tryBody, catches, pos):
				final p = stmtPosition(filePath, pos, inherited);
				final convertedCatches:Array<Catch> = [
					for (entry in catches)
						{
							name: entry.name,
							type: typeOrNull(entry.typeHint, exporter, p),
							expr: exportStmt(entry.body, filePath, p, exporter)
						}
				];
				{expr: ETry(exportStmt(tryBody, filePath, p, exporter), convertedCatches), pos: p};
			case SSwitch(scrutinee, patterns, bodies, pos, _):
				final p = stmtPosition(filePath, pos, inherited);
				final cases = new Array<Case>();
				final count = patterns.length < bodies.length ? patterns.length : bodies.length;
				for (index in 0...count) {
					var pattern = patterns[index];
					var guard:Null<Expr> = null;
					switch pattern {
						case PGuard(inner, condition):
							pattern = inner;
							guard = exportExpr(exporter, condition, p);
						case _:
					}
					final values:Array<Expr> = switch pattern {
						case POr(alternatives, true):
							[for (alternative in alternatives) exportPattern(exporter, alternative, p)];
						case _:
							[exportPattern(exporter, pattern, p)];
					};
					cases.push({
						values: values,
						guard: guard,
						expr: exportStmt(bodies[index], filePath, p, exporter)
					});
				}
				{expr: ESwitch(exportExpr(exporter, scrutinee, p), cases, null), pos: p};
			case SBreak(pos):
				{expr: EBreak, pos: stmtPosition(filePath, pos, inherited)};
			case SContinue(pos):
				{expr: EContinue, pos: stmtPosition(filePath, pos, inherited)};
			case SThrow(value, pos):
				final p = stmtPosition(filePath, pos, inherited);
				{expr: EThrow(exportExpr(exporter, value, p)), pos: p};
			case SReturnVoid(pos):
				{expr: EReturn(null), pos: stmtPosition(filePath, pos, inherited)};
			case SReturn(value, pos):
				final p = stmtPosition(filePath, pos, inherited);
				{expr: EReturn(exportExpr(exporter, value, p)), pos: p};
			case SExpr(value, pos):
				final p = stmtPosition(filePath, pos, inherited);
				exportExpr(exporter, value, p);
			case SGuardedSwitch(_, _, _, _, _) | STargetScope(_, _, _):
				throw new MacroContextExportError("macro build fields export: backend-only statement cannot be exported as build syntax");
		};
	}

	static function buildAccess(visibility:HxVisibility, isStatic:Bool, isFinal:Bool, defaultPublic:Bool, rawMeta:Array<String>):Array<Access> {
		final out = new Array<Access>();
		if (visibility == HxVisibility.Public)
			out.push(APublic)
		else if (defaultPublic && visibility == HxVisibility.Private)
			out.push(APrivate);
		if (isStatic)
			out.push(AStatic);
		if (isFinal)
			out.push(AFinal);
		if (rawMeta != null) {
			for (entry in rawMeta) {
				if (entry == null)
					continue;
				switch StringTools.trim(entry) {
					case "inline":
						out.push(AInline);
					case "dynamic":
						out.push(ADynamic);
					case "macro":
						out.push(AMacro);
					case "extern":
						out.push(AExtern);
					case "abstract":
						out.push(AAbstract);
					case "overload":
						out.push(AOverload);
					case "override":
						out.push(AOverride);
					case _:
				}
			}
		}
		return out;
	}

	static function functionTypeParams(rawMeta:Array<String>, exporter:MacroSyntaxExport, pos:Position):Array<TypeParamDecl> {
		final names = HxFunctionTypeParamMetadata.typeParamNames(rawMeta);
		if (names.length == 0)
			return [];
		final constraintsByName = HxFunctionTypeParamMetadata.constraints(rawMeta);
		final out = new Array<TypeParamDecl>();
		for (name in names) {
			final constraints = new Array<ComplexType>();
			if (constraintsByName.exists(name)) {
				final rawConstraints = constraintsByName.get(name);
				if (rawConstraints != null) {
					for (hint in HxFunctionTypeParamMetadata.constraintHints(rawConstraints)) {
						final parsed = typeOrNull(hint, exporter, pos);
						if (parsed != null)
							constraints.push(parsed);
					}
				}
			}
			out.push({
				name: name,
				constraints: constraints,
				defaultType: null,
				params: [],
				meta: []
			});
		}
		return out;
	}

	/**
		Parse raw parser metadata strings (such as `@:timeout(500)` or `@:depends(A, B)`) into public
		`haxe.macro.Expr.Metadata` entries with parsed argument expressions.

		Non-metadata entries (modifier tags like `"override"`, `"inline"`, or internal compiler
		markers like `"__hxhx_local_static"`) do not start with `@` and are skipped. Shared by both
		build-field export (`Context.getBuildFields`) and type-metadata export (`BaseType.meta`).
	**/
	public static function parseMetadataEntries(rawMeta:Array<String>, pos:Position):Metadata {
		final out:Metadata = [];
		if (rawMeta == null)
			return out;
		for (entry in rawMeta) {
			if (entry == null)
				continue;
			final trimmed = StringTools.trim(entry);
			if (!StringTools.startsWith(trimmed, "@"))
				continue;
			final body = trimmed.substr(1);
			final open = body.indexOf("(");
			if (open < 0) {
				if (body.length > 0)
					out.push({name: body, params: [], pos: pos});
				continue;
			}
			final name = StringTools.trim(body.substr(0, open));
			if (name.length == 0)
				continue;
			final close = body.lastIndexOf(")");
			final argText = close > open ? body.substring(open + 1, close) : "";
			final params = new Array<Expr>();
			for (part in splitTopLevelCommas(argText)) {
				final clean = StringTools.trim(part);
				if (clean.length == 0)
					continue;
				params.push(parseMetadataArgument(name, clean, pos));
			}
			out.push({name: name, params: params, pos: pos});
		}
		return out;
	}

	/**
		Parse one metadata parameter expression, handling Haxe metadata forms that are not standalone
		expressions in `HxParser`:
		- Bare keyword identifiers such as `@:forward(new)` -> `EConst(CIdent("new"))`, matching
		  upstream Haxe 4.3.7.
		- Bodyless extern overload signatures `@:overload(function(x:Int):Void)` -> `EFunction` with
		  `expr: null`.
	**/
	static function parseMetadataArgument(metaName:String, clean:String, pos:Position):Expr {
		if (isBareMetadataKeyword(clean))
			return {expr: EConst(CIdent(clean)), pos: pos};
		final metaExporter = new MacroSyntaxExport(new MacroSyntaxPositions(pos.file.length > 0 ? pos.file : "<unknown>"), null, false, true);
		try {
			return exportExpr(metaExporter, HxParser.parseCompleteExprText(clean), pos);
		} catch (error:MacroContextExportError) {
			final overloadSignature = tryParseBodylessOverload(metaName, clean, metaExporter, pos);
			if (overloadSignature != null)
				return overloadSignature;
			throw error;
		} catch (error:HxParseError) {
			final overloadSignature = tryParseBodylessOverload(metaName, clean, metaExporter, pos);
			if (overloadSignature != null)
				return overloadSignature;
			throw new MacroContextExportError("macro build fields export: could not parse metadata argument `" + clean + "`: " + error.message);
		} catch (error:String) {
			final overloadSignature = tryParseBodylessOverload(metaName, clean, metaExporter, pos);
			if (overloadSignature != null)
				return overloadSignature;
			throw new MacroContextExportError("macro build fields export: could not parse metadata argument `" + clean + "`: " + error);
		}
	}

	static function tryParseBodylessOverload(metaName:String, clean:String, exporter:MacroSyntaxExport, pos:Position):Null<Expr> {
		if (metaName != ":overload" || !StringTools.startsWith(clean, "function") || StringTools.endsWith(clean, "}"))
			return null;
		final parsed = try {
			HxParser.parseCompleteExprText(clean + " {}");
		} catch (_:HxParseError) {
			return null;
		} catch (_:String) {
			return null;
		};
		final exported = exportExpr(exporter, parsed, pos);
		return switch exported.expr {
			case EFunction(kind, fn):
				{
					expr: EFunction(kind, {
						args: fn.args,
						ret: fn.ret,
						expr: null,
						params: fn.params
					}),
					pos: exported.pos
				};
			case _:
				null;
		};
	}

	static function isBareMetadataKeyword(text:String):Bool {
		return switch text {
			case "new" | "default" | "function" | "var" | "final" | "static" | "public" | "private" | "override" | "inline" | "dynamic" | "macro" | "extern" |
				"class" | "interface" | "enum" | "typedef" | "abstract" | "extends" | "implements" | "import" | "using" | "package" | "if" | "else" |
				"switch" | "case" | "for" | "while" | "do" | "try" | "catch" | "return" | "break" | "continue" | "throw" | "cast" | "untyped" | "in" |
				"operator" | "overload":
				true;
			case _:
				false;
		};
	}

	static function splitTopLevelCommas(text:String):Array<String> {
		final out = new Array<String>();
		if (text == null || StringTools.trim(text).length == 0)
			return out;
		var depth = 0;
		var angleDepth = 0;
		var quote = 0;
		var escaped = false;
		var start = 0;
		for (index in 0...text.length) {
			final code = StringTools.fastCodeAt(text, index);
			if (quote != 0) {
				if (escaped) {
					escaped = false;
				} else if (code == "\\".code) {
					escaped = true;
				} else if (code == quote) {
					quote = 0;
				}
				continue;
			}
			if (code == "\"".code || code == "'".code) {
				quote = code;
			} else if (code == "(".code || code == "[".code || code == "{".code) {
				depth++;
			} else if (code == ")".code || code == "]".code || code == "}".code) {
				if (depth > 0)
					depth--;
			} else if (code == "<".code && depth == 0) {
				// Track generic parameter/argument lists in metadata (such as
				// `@:overload(function<A, B:Array<A>>(...):Map<A, B> {})` or `new Map<K, V>()`)
				// without confusing ordinary `<` comparison operators.
				if (angleDepth > 0 || precedesGenericAngleList(text, index))
					angleDepth++;
			} else if (code == ">".code
				&& depth == 0
				&& angleDepth > 0
				&& (index == 0 || StringTools.fastCodeAt(text, index - 1) != "-".code)) {
				angleDepth--;
			} else if (code == ",".code && depth == 0 && angleDepth == 0) {
				out.push(text.substring(start, index));
				start = index + 1;
			}
		}
		out.push(text.substr(start));
		return out;
	}

	static function isIdentChar(code:Int):Bool {
		return (code >= "a".code && code <= "z".code)
			|| (code >= "A".code && code <= "Z".code)
			|| (code >= "0".code && code <= "9".code)
			|| code == "_".code;
	}

	static function skipSpacesBack(text:String, index:Int):Int {
		var i = index;
		while (i >= 0) {
			final ch = StringTools.fastCodeAt(text, i);
			if (ch == " ".code || ch == "\t".code || ch == "\n".code || ch == "\r".code)
				i--;
			else
				break;
		}
		return i;
	}

	static function hasKeywordEndingAt(text:String, end:Int, keyword:String):Bool {
		final start = end - keyword.length + 1;
		if (start < 0 || text.substring(start, end + 1) != keyword)
			return false;
		return start == 0 || !isIdentChar(StringTools.fastCodeAt(text, start - 1));
	}

	static function precedesGenericAngleList(text:String, ltIndex:Int):Bool {
		final end = skipSpacesBack(text, ltIndex - 1);
		if (end < 0)
			return false;
		if (hasKeywordEndingAt(text, end, "function"))
			return true;
		if (!isIdentChar(StringTools.fastCodeAt(text, end)))
			return false;
		var segStart = end;
		while (segStart > 0 && isIdentChar(StringTools.fastCodeAt(text, segStart - 1)))
			segStart--;
		final lastSegFirst = StringTools.fastCodeAt(text, segStart);
		var pathStart = segStart;
		while (pathStart >= 2
			&& StringTools.fastCodeAt(text, pathStart - 1) == ".".code
			&& isIdentChar(StringTools.fastCodeAt(text, pathStart - 2))) {
			pathStart -= 2;
			while (pathStart > 0 && isIdentChar(StringTools.fastCodeAt(text, pathStart - 1)))
				pathStart--;
		}
		final before = skipSpacesBack(text, pathStart - 1);
		if (before < 0)
			return false;
		if (pathStart == segStart && hasKeywordEndingAt(text, before, "function"))
			return true;
		final isUpperType = lastSegFirst >= "A".code && lastSegFirst <= "Z".code;
		return isUpperType && (StringTools.fastCodeAt(text, before) == ":".code || hasKeywordEndingAt(text, before, "new"));
	}

	static function typeOrNull(typeHint:Null<String>, exporter:MacroSyntaxExport, pos:Position):Null<ComplexType> {
		final text = typeHint == null ? "" : StringTools.trim(typeHint);
		if (text.length == 0)
			return null;
		final parsed = try {
			HxTypedefParser.parseTypeHint(text);
		} catch (error:HxParseError) {
			throw new MacroContextExportError("macro build fields export: written type `" + text + "` could not be read: " + error.message);
		};
		return HxMacroTypeSyntax.convert(parsed, pos, entries -> parseMetadataEntries(entries, pos));
	}

	static function exportExpr(exporter:MacroSyntaxExport, expression:HxExpr, pos:Position):Expr {
		return try {
			exporter.quotation(expression, pos);
		} catch (error:String) {
			throw new MacroContextExportError(error);
		};
	}

	static function exportPattern(exporter:MacroSyntaxExport, pattern:HxSwitchPattern, pos:Position):Expr {
		return try {
			exporter.switchPattern(pattern, pos);
		} catch (error:String) {
			throw new MacroContextExportError(error);
		};
	}

	static function spanPosition(filePath:String, startPos:Null<HxPos>, endPos:Null<HxPos>):Position {
		if (!MacroSyntaxPositions.isKnown(startPos))
			return {file: filePath, min: 0, max: 0};
		final min = startPos.getIndex();
		final max = MacroSyntaxPositions.isKnown(endPos) && endPos.getIndex() >= min ? endPos.getIndex() : min;
		return {file: filePath, min: min, max: max};
	}

	static function stmtPosition(filePath:String, pos:Null<HxPos>, fallback:Position):Position {
		if (!MacroSyntaxPositions.isKnown(pos))
			return fallback;
		final index = pos.getIndex();
		return {file: filePath, min: index, max: index};
	}
}

/** Syntax export failure reported back to the plugin as `unsupported`. */
class MacroContextExportError {
	public final message:String;

	public function new(message:String) {
		this.message = message;
	}
}

private typedef ExportedBuildFieldEntry = {
	final order:Int;
	final start:Int;
	final hasPos:Bool;
	final field:Field;
}

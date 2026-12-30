package hxhx.macro;

import haxe.io.Path;
import haxe.macro.Expr;
import hxhx.Stage3BuildMacroPreparationError;
import hxhx.macro.MacroBuildFieldsExport.MacroContextExportError;
import hxhx.macro.MacroDefinitionImport.MacroDefinitionError;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroContextWire.MacroWireMessage;

/**
	The compiler's answers to the Context requests of one macro call.

	Each field is one `haxe.macro.Context` service of `hxhx-macro-context.v1`. A plugin sends the
	request through the native host; `MacroContextHostServices.handle` decodes it, calls the
	field, and encodes the answer.
**/
typedef MacroContextServices = {
	/** The position of the macro call. */
	final currentPos:() -> Position;

	/** Active `import` directives of the calling module (`Context.getLocalImports`). */
	final getLocalImports:() -> Array<ImportExpr>;

	/** Authored call-site arguments (`Context.getCallArguments`), or `null` outside a call. */
	final getCallArguments:() -> Null<Array<Expr>>;

	/** Fields of the class currently being built (`Context.getBuildFields`), or `null` outside a build macro. */
	final getBuildFields:() -> Null<Array<Field>>;

	/** Whether the compilation defines `name`, after upstream's `-` to `_` conversion. */
	final defined:(name:String) -> Bool;

	/** The value of define `name`, or `null` when it is not defined. */
	final definedValue:(name:String) -> Null<String>;

	/** Record a compiler warning at `position`. */
	final warning:(message:String, position:Position) -> Void;

	/** Record a compiler info message at `position`. */
	final info:(message:String, position:Position) -> Void;

	/** Return recorded compiler warning/info messages. */
	final getMessages:() -> Array<MacroWireMessage>;

	/** Replace recorded compiler warning/info messages (used by `Context.filterMessages`). */
	final replaceMessages:(messages:Array<MacroWireMessage>) -> Void;

	/** Allocate and register a hook ID for `kind` (`afterTyping`, `onGenerate`, `afterGenerate`). */
	final registerHook:(kind:String, persistent:Bool) -> Int;

	/** Record an external file dependency for `modulePath`. */
	final registerModuleDependency:(modulePath:String, externFile:String) -> Void;

	/** Set a compiler define (`Compiler.define`). */
	final compilerDefine:(flag:String, value:Null<String>) -> Void;

	/** Add a compiler classpath (`Compiler.addClassPath`). */
	final compilerAddClassPath:(path:String) -> Void;

	/** Include a module or package (`Compiler.include`); throws `MacroContextIncludeError` when `strict` finds nothing. */
	final compilerInclude:(pack:String, rec:Bool, ignored:Null<Array<String>>, classPaths:Null<Array<String>>, strict:Bool) -> Void;

	/** Register a global metadata rule (`Compiler.addGlobalMetadata`). */
	final compilerAddGlobalMetadata:(pathFilter:String, metadata:String, recursive:Bool, toTypes:Bool, toFields:Bool) -> Void;

	/** Queue a generated OCaml module (`Compiler.emitOcamlModule`). */
	final compilerEmitOcamlModule:(name:String, source:String) -> Void;

	/** One expression parsed from `code`; throws `MacroContextParseError` for invalid code. */
	final parse:(code:String, position:Position) -> Expr;

	/**
		Add module `modulePath` with these types to the request; throws `MacroDefinitionError` for a
		definition hxhx cannot build yet or an invalid one.
	**/
	final defineModule:(modulePath:String, types:Array<TypeDefinition>, imports:Null<Array<ImportExpr>>, usings:Null<Array<TypePath>>) -> Void;

	/** `typeof`, `follow`, and `Ref.get`, bound to the call site's typer; null when the call has none. */
	final types:Null<MacroTypeServices>;
}

/** Invalid code given to `Context.parse` or `Context.parseInlineString`. */
class MacroContextParseError {
	public final message:String;

	public function new(message:String) {
		this.message = message;
	}
}

/** Package/module not found during strict `Compiler.include`. */
class MacroContextIncludeError {
	public final message:String;

	public function new(message:String) {
		this.message = message;
	}
}

/**
	Answer plugin Context requests (`hxhx-macro-context.v1`) for one selected macro call.

	The services follow upstream Haxe 4.3.7 (`src/macro/macroApi.ml`):
	- `defined` and `definedValue` read the compilation's defines after `-` becomes `_`
	  (`Common.external_defined`, `src/context/common.ml`, lines 454-463); an undefined value is
	  `null`. They are the calling compilation's defines, including the target's (`sys`,
	  `target.*`), as upstream's macro API uses `ctx.com` (`MacroState.contextDefined`).
	- `parse` and `parseInlineString` apply conditional compilation (`#if`, `#elseif`, `#else`,
	  `#end`) to the text with those defines, as upstream's lexer does.
	- `parse` gives every node of the parsed syntax the position the macro passed.
	  `parseInlineString` does the same for now; upstream places each node inside the string,
	  which waits on per-node source ranges (`haxe_ocaml-9sj5p.2`).
	- `currentPos` is the call's file and the start of its first argument when the parser
	  recorded one. Upstream gives the whole call's range; that also waits on `haxe_ocaml-9sj5p.2`.
	- `getLocalImports` exports active `import` directives from `TyperContext.getDirectives()` in
	  upstream's reverse declaration order (skipping `using`, returning `[]` outside a module).
	- `getCallArguments` exports raw call-site argument syntax (`MacroBuildFieldsExport`), returning
	  `null` outside a call (such as init or non-call build hooks).
	- `getBuildFields` exports the target class's parsed members (`MacroBuildFieldsExport`),
	  returning `null` outside a build macro, matching Haxe 4.3.7.
	- `getLocalType` and `getExpectedType` answer via `MacroTypeServices` (returning `null` outside
	  a typing context without counting `unsupported`).
	- `defineModule` and `defineType` build parser declarations (`MacroDefinitionImport`) and queue
	  the module for the request (`MacroState.defineModule`); the expression macro pass types it.
	  `defineType` defines module `pack.name`, as upstream does.
	- `typeof`, `typeExpr`, `resolveType`, `getType`, `follow`, `followWithAbstracts`, `unify`,
	  `TypeTools.toString`, `toComplexType`, and `Ref.get` are `MacroTypeServices`, over the
	  handles of `MacroTypeHandles`. `getTypedExpr` and `storeTypedExpr` are `unsupported`: hxhx
	  sends no typed bodies yet (`haxe_ocaml-2k0b2`).

	A failure never escapes as an exception: invalid code is an `error` at the given position, a
	service this version does not provide is `unsupported`, and a malformed request or a stale type
	handle is `invalid`. Each `unsupported` answer is counted (`MacroState.noteContextUnsupported`),
	and the compiler prints the count, so a macro that catches the failure does not hide it.
**/
class MacroContextHostServices {
	/** Answer one encoded request with one encoded response. */
	public static function handle(services:MacroContextServices, request:String):String {
		final response = answer(services, request);
		final failure = MacroContextWire.failureOf(response);
		if (failure.failed && failure.kind == MacroContextWire.UNSUPPORTED)
			MacroState.noteContextUnsupported();
		return response;
	}

	static function answer(services:MacroContextServices, request:String):String {
		try {
			final opened = MacroContextWire.openRequest(request);
			final reader = opened.reader;
			switch opened.name {
				case MacroContextWire.CURRENT_POS:
					reader.finish();
					return MacroContextWire.respondPosition(services.currentPos());
				case MacroContextWire.GET_LOCAL_IMPORTS:
					reader.finish();
					return MacroContextWire.respondImportExprs(services.getLocalImports());
				case MacroContextWire.GET_CALL_ARGUMENTS:
					reader.finish();
					try {
						return MacroContextWire.respondOptionalExprs(services.getCallArguments());
					} catch (error:MacroContextExportError) {
						return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
					}
				case MacroContextWire.GET_LOCAL_TYPE:
					reader.finish();
					return services.types == null ? MacroContextWire.respondAbsent() : services.types.localType();
				case MacroContextWire.GET_EXPECTED_TYPE:
					reader.finish();
					return services.types == null ? MacroContextWire.respondAbsent() : services.types.expectedType();
				case MacroContextWire.GET_BUILD_FIELDS:
					reader.finish();
					try {
						return MacroContextWire.respondOptionalFields(services.getBuildFields());
					} catch (error:MacroContextExportError) {
						return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, error.message);
					}
				case MacroContextWire.DEFINED:
					final name = reader.string();
					reader.finish();
					return MacroContextWire.respondBool(services.defined(name));
				case MacroContextWire.DEFINED_VALUE:
					final name = reader.string();
					reader.finish();
					return MacroContextWire.respondOptionalString(services.definedValue(name));
				case MacroContextWire.WARNING:
					final message = reader.string();
					final position = reader.position();
					reader.finish();
					services.warning(message, position);
					return MacroContextWire.respondUnit();
				case MacroContextWire.INFO:
					final message = reader.string();
					final position = reader.position();
					reader.finish();
					services.info(message, position);
					return MacroContextWire.respondUnit();
				case MacroContextWire.GET_MESSAGES:
					reader.finish();
					return MacroContextWire.respondMessages(services.getMessages());
				case MacroContextWire.REPLACE_MESSAGES:
					final messages = MacroContextWire.readMessagesFrom(reader);
					reader.finish();
					services.replaceMessages(messages);
					return MacroContextWire.respondUnit();
				case MacroContextWire.HOOK_TYPES:
					reader.finish();
					return services.types == null ? noTyping(opened.name) : services.types.hookTypes();
				case MacroContextWire.REGISTER_HOOK:
					final kind = reader.string();
					final persistent = kind != "onGenerate" || reader.bool();
					reader.finish();
					return MacroContextWire.respondInt(services.registerHook(kind, persistent));
				case MacroContextWire.REGISTER_MODULE_DEPENDENCY:
					final modulePath = reader.string();
					final externFile = reader.string();
					reader.finish();
					services.registerModuleDependency(modulePath, externFile);
					return MacroContextWire.respondUnit();
				case MacroContextWire.COMPILER_DEFINE:
					final flag = reader.string();
					final value = reader.optionalString();
					reader.finish();
					services.compilerDefine(flag, value);
					return MacroContextWire.respondUnit();
				case MacroContextWire.COMPILER_ADD_CLASS_PATH:
					final path = reader.string();
					reader.finish();
					services.compilerAddClassPath(path);
					return MacroContextWire.respondUnit();
				case MacroContextWire.COMPILER_INCLUDE:
					final pack = reader.string();
					final rec = reader.bool();
					final ignored = MacroContextWire.readOptionalStringsFrom(reader);
					final classPaths = MacroContextWire.readOptionalStringsFrom(reader);
					final strict = reader.bool();
					reader.finish();
					try {
						services.compilerInclude(pack, rec, ignored, classPaths, strict);
						return MacroContextWire.respondUnit();
					} catch (error:MacroContextIncludeError) {
						return MacroContextWire.respondError(MacroContextWire.ERROR, error.message, services.currentPos());
					}
				case MacroContextWire.COMPILER_ADD_GLOBAL_METADATA:
					final pathFilter = reader.string();
					final metadata = reader.string();
					final recursive = reader.bool();
					final toTypes = reader.bool();
					final toFields = reader.bool();
					reader.finish();
					services.compilerAddGlobalMetadata(pathFilter, metadata, recursive, toTypes, toFields);
					return MacroContextWire.respondUnit();
				case MacroContextWire.COMPILER_EMIT_OCAML_MODULE:
					final name = reader.string();
					final source = reader.string();
					reader.finish();
					services.compilerEmitOcamlModule(name, source);
					return MacroContextWire.respondUnit();
				case MacroContextWire.PARSE | MacroContextWire.PARSE_INLINE_STRING:
					final code = reader.string();
					final position = reader.position();
					reader.finish();
					try {
						return MacroContextWire.respondExpr(services.parse(code, position), position);
					} catch (error:MacroContextParseError) {
						return MacroContextWire.respondError(MacroContextWire.ERROR, error.message, position);
					}
				case MacroContextWire.DEFINE_MODULE:
					final modulePath = reader.string();
					final types = reader.typeDefinitions();
					final imports = reader.optionalImportExprs();
					final usings = reader.optionalTypePaths();
					reader.finish();
					return define(() -> services.defineModule(modulePath, types, imports, usings), types);
				case MacroContextWire.DEFINE_TYPE:
					final definition = reader.typeDefinition();
					// Upstream records `moduleDependency` for its module cache; a defined module has none here.
					reader.optionalString();
					reader.finish();
					final pack = definition.pack == null ? [] : definition.pack;
					return define(() -> services.defineModule(pack.concat([definition.name]).join("."), [definition], null, null), [definition]);
				case MacroContextWire.TYPEOF:
					final expression = reader.expr();
					reader.finish();
					return services.types == null ? noTyping(opened.name) : services.types.typeof(expression);
				case MacroContextWire.TYPE_EXPR:
					final expression = reader.expr();
					reader.finish();
					return services.types == null ? noTyping(opened.name) : services.types.typeExpr(expression);
				case MacroContextWire.RESOLVE_TYPE:
					return services.types == null ? noTyping(opened.name) : services.types.resolveType(reader);
				case MacroContextWire.GET_TYPE:
					final name = reader.string();
					reader.finish();
					return services.types == null ? noTyping(opened.name) : services.types.getType(name);
				case MacroContextWire.FOLLOW:
					return services.types == null ? noTyping(opened.name) : services.types.follow(reader);
				case MacroContextWire.FOLLOW_WITH_ABSTRACTS:
					return services.types == null ? noTyping(opened.name) : services.types.followWithAbstracts(reader);
				case MacroContextWire.MAKE_MONOMORPH:
					reader.finish();
					return services.types == null ? noTyping(opened.name) : services.types.makeMonomorph();
				case MacroContextWire.UNIFY:
					return services.types == null ? noTyping(opened.name) : services.types.unify(reader);
				case MacroContextWire.TYPE_TO_STRING:
					return services.types == null ? noTyping(opened.name) : services.types.typeString(reader);
				case MacroContextWire.TO_COMPLEX_TYPE:
					return services.types == null ? noTyping(opened.name) : services.types.toComplexType(reader);
				case MacroContextWire.REF_GET:
					final handle = reader.int();
					reader.finish();
					return services.types == null ? noTyping(opened.name) : services.types.refGet(handle);
				case MacroContextWire.TYPE_META_ADD:
					return services.types == null ? noTyping(opened.name) : services.types.metaAdd(reader);
				case MacroContextWire.TYPE_META_REMOVE:
					return services.types == null ? noTyping(opened.name) : services.types.metaRemove(reader);
				case MacroContextWire.PUSH_IMPORTS:
					final imports = MacroContextWire.readStringsFrom(reader);
					final usings = MacroContextWire.readStringsFrom(reader);
					reader.finish();
					return services.types == null ? noTyping(opened.name) : services.types.pushImports(imports, usings);
				case MacroContextWire.POP_IMPORTS:
					reader.finish();
					return services.types == null ? noTyping(opened.name) : services.types.popImports();
				case other:
					return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, "Context service `" + other + "` is not available in hxhx yet");
			}
		} catch (error:Stage3BuildMacroPreparationError) {
			if (error.cancelled)
				throw error;
			return MacroContextWire.respondError(MacroContextWire.ERROR, error.message);
		} catch (error:String) {
			return MacroContextWire.respondError(MacroContextWire.INVALID, error);
		}
	}

	static function noTyping(service:String):String
		return MacroContextWire.respondError(MacroContextWire.UNSUPPORTED, "Context service `" + service + "` has no typing context for this macro call");

	/** Run one definition; its failure is answered at the first type's position. */
	static function define(run:() -> Void, types:Array<TypeDefinition>):String {
		final position = types.length > 0 ? types[0].pos : null;
		try {
			run();
		} catch (error:MacroDefinitionError) {
			return MacroContextWire.respondError(error.kind, error.message, error.kind == MacroContextWire.ERROR ? position : null);
		}
		return MacroContextWire.respondUnit();
	}

	/**
		The services of one selected call: its file, the start of its first argument (when known),
		the compilation's defines in `MacroState`, the modules it defines (`MacroState.defineModule`),
		and, with `typer`, the types at the call site. Type handles of earlier calls become stale.
	**/
	public static function forCall(filePath:String, anchor:Null<HxPos>, ?typer:MacroCallTyper, ?baseClassPaths:Array<String>,
			?onHookRegistered:(kind:String, id:Int) -> Void, ?callArguments:Array<HxExpr>, ?hookTypes:MacroTypeServices):MacroContextServices {
		// A lifecycle is one logical call. Ordinary calls still get independent handle scopes.
		if (hookTypes == null)
			MacroTypeHandles.beginCall();
		final effectiveCallArguments:Null<Array<HxExpr>> = callArguments != null ? callArguments : (typer == null ? null : typer.callArguments);
		final typeServices = typer == null ? hookTypes : new MacroTypeServices(typer.context, typer.loader, filePath, typer.localType, typer.expectedType,
			typer.metadataOverlay, typer.callSite, typer.useScope, typer.generationPhase == true, typer.variables);
		return {
			currentPos: () -> {
				final start = anchor == null || !MacroSyntaxPositions.isKnown(anchor) ? 0 : anchor.getIndex();
				final position:Position = {file: filePath, min: start, max: start};
				return position;
			},
			getLocalImports: () -> typeServices == null ? [] : MacroBuildFieldsExport.exportLocalImports(typeServices.getActiveContext(), filePath),
			getCallArguments: () -> effectiveCallArguments == null ? null : MacroBuildFieldsExport.exportCallArguments(effectiveCallArguments, filePath,
				anchor),
			getBuildFields: () -> {
				if (typer == null)
					return null;
				if (typer.buildFields != null)
					return typer.buildFields;
				if (typer.buildTargetClass != null)
					return MacroBuildFieldsExport.exportClass(typer.buildTargetClass, filePath);
				return null;
			},
			defined: name -> MacroState.contextDefined(defineName(name)),
			definedValue: name -> MacroState.contextDefinedValue(defineName(name)),
			warning: (message, position) -> recordMessage("warning", message, position, filePath),
			info: (message, position) -> recordMessage("info", message, position, filePath),
			getMessages: () -> readRecordedMessages(),
			replaceMessages: messages -> writeRecordedMessages(messages, filePath),
			registerHook: (kind, persistent) -> {
				final id = allocateHook(kind, persistent);
				if (onHookRegistered != null)
					onHookRegistered(kind, id);
				return id;
			},
			registerModuleDependency: (modulePath, externFile) -> MacroState.registerModuleDependency(modulePath, externFile),
			compilerDefine: (flag, value) -> MacroState.setDefine(flag, value == null ? "1" : value),
			compilerAddClassPath: path -> MacroState.addClassPath(path),
			compilerInclude: (pack, rec, ignored, classPaths, strict) -> includePackageOrModule(pack, rec, ignored, classPaths, strict, baseClassPaths),
			compilerAddGlobalMetadata: (pathFilter, metadata, recursive, toTypes,
				toFields) -> MacroState.registerGlobalMetadata(pathFilter, metadata, recursive, toTypes, toFields),
			compilerEmitOcamlModule: (name, source) -> MacroState.emitOcamlModule(name, source),
			parse: (code, position) -> {
				// Upstream's lexer evaluates `#if` in the text with the same defines (haxe_ocaml-w1zmu).
				// The filter keeps every offset, so positions inside the text stay where they were.
				final active = HxConditionalCompilation.filterSource(code, MacroState.contextDefines());
				final parsed = try {
					final parser = new HxParser(active, false, position.file);
					final syntax = parser.parseStandaloneExpression();
					MacroSingleQuotedStringRestore.restore(syntax, parser.getSingleQuotedStrings());
				} catch (error:HxParseError) {
					throw new MacroContextParseError(error.message);
				} catch (error:String) {
					throw new MacroContextParseError(error);
				}
				final exporter = new MacroSyntaxExport(new MacroSyntaxPositions(position.file.length > 0 ? position.file : filePath), null, false, true);
				return try {
					exporter.quotation(parsed, position);
				} catch (error:String) {
					throw new MacroContextParseError(error);
				}
			},
			defineModule: (modulePath, types, imports, usings) -> {
				final module = try {
					MacroDefinitionImport.module(modulePath, types, imports, usings, filePath);
				} catch (error:String) {
					// The importer rejects syntax it has no parser form for yet.
					throw new MacroDefinitionError(MacroContextWire.UNSUPPORTED, error);
				}
				try {
					MacroState.defineModule(module);
				} catch (error:String) {
					throw new MacroDefinitionError(MacroContextWire.INVALID, error);
				}
			},
			types: typeServices
		};
	}

	/** Upstream's define name conversion: `-` becomes `_`. */
	static function defineName(name:String):String
		return name == null ? "" : StringTools.replace(name, "-", "_");

	static function recordMessage(kind:String, message:String, position:Null<Position>, fallbackFile:String):Void {
		final file = position == null || position.file == null || position.file.length == 0 ? fallbackFile : position.file;
		final min = position == null || position.min < 0 ? 0 : position.min;
		final max = position == null || position.max < min ? min : position.max;
		MacroState.addMessage(kind, message, {file: file, min: min, max: max});
	}

	static function readRecordedMessages():Array<MacroWireMessage> {
		final out = new Array<MacroWireMessage>();
		for (entry in MacroState.listMessages()) {
			final pos:Position = {file: entry.pos.file, min: entry.pos.min, max: entry.pos.max};
			out.push({kind: entry.kind, msg: entry.msg, pos: pos});
		}
		return out;
	}

	static function writeRecordedMessages(messages:Array<MacroWireMessage>, fallbackFile:String):Void {
		final next = new Array<MacroState.MacroMessageSnapshot>();
		for (entry in messages) {
			final file = entry.pos == null || entry.pos.file == null || entry.pos.file.length == 0 ? fallbackFile : entry.pos.file;
			final min = entry.pos == null || entry.pos.min < 0 ? 0 : entry.pos.min;
			final max = entry.pos == null || entry.pos.max < min ? min : entry.pos.max;
			next.push({kind: entry.kind, msg: entry.msg, pos: {file: file, min: min, max: max}});
		}
		MacroState.replaceMessages(next);
	}

	/**
		Allocate the next unused integer ID for hook `kind` and register it in `MacroState`.
		Computing `max(existing) + 1` avoids adding extra static counter state while staying
		disjoint from any builtin hook already registered in the same request.
	**/
	static function allocateHook(kind:String, persistent:Bool):Int {
		final existing = switch kind {
			case "afterTyping": MacroState.listAfterTypingHookIds();
			case "onGenerate": MacroState.listOnGenerateHookIds();
			case "afterGenerate": MacroState.listAfterGenerateHookIds();
			case _:
				throw "unsupported macro hook kind `" + kind + "`";
		};
		var nextId = 0;
		for (id in existing)
			if (id >= nextId)
				nextId = id + 1;
		MacroState.registerHook(kind, nextId, persistent);
		return nextId;
	}

	/**
		Enumerate `.hx` modules matching `Compiler.include(pack, rec, ignore, classPaths, strict)`
		and register each discovered module path with `MacroState.includeModule`.

		Why
		- `ResolverStage.parseProjectRoots` resolves `.hx` module paths, not raw package directories.
		  Passing a package name like `"my.pkg"` directly to `MacroState.includeModule` would fail
		  resolution with `import_missing my.pkg`.
		- Enumerating modules on the compiler side respects `rec`, exact and trailing-`*` `ignore`
		  filters, explicit `classPaths` overrides, single-module includes, and `strict` failure
		  reporting matching upstream Haxe 4.3.7 (`std/haxe/macro/Compiler.hx`).
	**/
	static function includePackageOrModule(pack:String, rec:Bool, ignored:Null<Array<String>>, explicitClassPaths:Null<Array<String>>, strict:Bool,
			baseClassPaths:Null<Array<String>>):Void {
		final normalizedPack = normalizeModulePath(pack);
		final ignoreExact = new Array<String>();
		final ignoreWildcard = new Array<String>();
		if (ignored != null) {
			for (rawRule in ignored) {
				final rule = normalizeModulePath(rawRule);
				if (rule.length == 0)
					continue;
				if (StringTools.endsWith(rule, "*"))
					ignoreWildcard.push(rule.substr(0, rule.length - 1))
				else
					ignoreExact.push(rule);
			}
		}
		function shouldIgnore(candidate:String):Bool {
			if (ignoreExact.indexOf(candidate) >= 0)
				return true;
			for (prefix in ignoreWildcard)
				if (StringTools.startsWith(candidate, prefix))
					return true;
			return false;
		}

		final configuredCwd = readConfiguredCwd(MacroState.getCompilerConfigurationSnapshot().args);
		final searchPaths = explicitClassPaths != null ? normalizeClassPathList(explicitClassPaths, configuredCwd) : defaultIncludeClassPaths(baseClassPaths);
		final matched = new Array<String>();
		final seen = new Map<String, Bool>();
		var found = false;

		function recordModule(modulePath:String):Void {
			if (modulePath.length == 0 || shouldIgnore(modulePath) || seen.exists(modulePath))
				return;
			seen.set(modulePath, true);
			matched.push(modulePath);
		}

		function walkPackageDirectory(dirPath:String, prefix:String):Void {
			final entries = sys.FileSystem.readDirectory(dirPath);
			entries.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
			for (entry in entries) {
				if (entry == null || entry.length == 0 || entry == "import.hx")
					continue;
				final full = Path.join([dirPath, entry]);
				if (StringTools.endsWith(entry, ".hx")) {
					final stem = entry.substr(0, entry.length - 3);
					if (stem.length > 0 && stem.indexOf(".") < 0 && !sys.FileSystem.isDirectory(full))
						recordModule(prefix + stem);
				} else if (rec && sys.FileSystem.exists(full) && sys.FileSystem.isDirectory(full)) {
					final subPack = prefix + entry;
					if (!shouldIgnore(subPack))
						walkPackageDirectory(full, subPack + ".");
				}
			}
		}

		final relParts = normalizedPack.length == 0 ? [] : normalizedPack.split(".");
		for (cp in searchPaths) {
			if (normalizedPack.length > 0) {
				final moduleFile = Path.join([cp].concat(relParts)) + ".hx";
				if (sys.FileSystem.exists(moduleFile) && !sys.FileSystem.isDirectory(moduleFile)) {
					found = true;
					recordModule(normalizedPack);
				}
			}
			final dirPath = normalizedPack.length == 0 ? cp : Path.join([cp].concat(relParts));
			if (sys.FileSystem.exists(dirPath) && sys.FileSystem.isDirectory(dirPath)) {
				found = true;
				walkPackageDirectory(dirPath, normalizedPack.length == 0 ? "" : normalizedPack + ".");
			}
		}

		if (strict && !found)
			throw new MacroContextIncludeError('Package "' + normalizedPack + '" was not found in any of class paths');
		for (modulePath in matched)
			MacroState.includeModule(modulePath);
	}

	static function normalizeModulePath(raw:Null<String>):String {
		if (raw == null)
			return "";
		return StringTools.trim(StringTools.replace(StringTools.replace(raw, "\\", "."), "/", "."));
	}

	static function normalizeClassPath(raw:Null<String>):String {
		if (raw == null)
			return "";
		var cp = StringTools.trim(StringTools.replace(raw, "\\", "/"));
		while (cp.length > 1 && StringTools.endsWith(cp, "/"))
			cp = cp.substr(0, cp.length - 1);
		return cp.length == 0 ? "." : cp;
	}

	static function readConfiguredCwd(args:Array<String>):Null<String> {
		var cwd:Null<String> = null;
		var i = 0;
		while (i < args.length) {
			final arg = args[i];
			if ((arg == "--cwd" || arg == "-C") && i + 1 < args.length) {
				cwd = args[i + 1];
				i += 2;
				continue;
			}
			i++;
		}
		return cwd;
	}

	static function resolveWithCwd(raw:String, cwd:Null<String>):String {
		if (cwd != null && cwd.length > 0 && !Path.isAbsolute(raw))
			return Path.join([cwd, raw]);
		return raw;
	}

	static function normalizeClassPathList(paths:Array<String>, cwd:Null<String>):Array<String> {
		final out = new Array<String>();
		for (raw in paths) {
			if (raw == null)
				continue;
			final normalized = normalizeClassPath(resolveWithCwd(raw, cwd));
			if (out.indexOf(normalized) < 0)
				out.push(normalized);
		}
		return out;
	}

	static function defaultIncludeClassPaths(baseClassPaths:Null<Array<String>>):Array<String> {
		final out = new Array<String>();
		function pushNormalized(raw:Null<String>):Void {
			if (raw == null)
				return;
			final normalized = normalizeClassPath(raw);
			if (out.indexOf(normalized) < 0)
				out.push(normalized);
		}
		final cfg = MacroState.getCompilerConfigurationSnapshot();
		final cwd = readConfiguredCwd(cfg.args);
		for (cp in MacroState.listClassPaths())
			pushNormalized(resolveWithCwd(cp, cwd));
		if (baseClassPaths != null) {
			for (cp in baseClassPaths)
				pushNormalized(resolveWithCwd(cp, cwd));
		}
		var i = 0;
		while (i < cfg.args.length) {
			final arg = cfg.args[i];
			if ((arg == "-cp" || arg == "-p" || arg == "--class-path") && i + 1 < cfg.args.length) {
				pushNormalized(resolveWithCwd(cfg.args[i + 1], cwd));
				i += 2;
				continue;
			}
			i++;
		}
		for (cp in cfg.stdPath)
			pushNormalized(cp);
		return out;
	}
}

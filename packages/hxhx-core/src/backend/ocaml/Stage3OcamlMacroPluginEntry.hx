package backend.ocaml;

/**
	Generates the load-time entry of a project-macro plugin built by the Stage3 OCaml emitter.

	Input (compiler defines):
	- `-D ocaml_plugin_register_macro=<plugin id>`
	- `-D ocaml_plugin_macro_declarations=<pack.Type.method>[,<pack.Type.method>...]`

	For each listed declaration the entry registers one adapter with
	`HxHxMacroModuleHost.register_macro_declaration`. The adapter is the typed bridge
	`Array<haxe.macro.Expr> -> haxe.macro.Expr` that calls the real macro method compiled into the
	plugin, for example:

	```ocaml
	HxHxMacroModuleHost.register_macro_declaration "my.plugin" "Identity.preserve"
	  (fun payload -> Hxhxmacrohost_MacroDeclarationPlugin.invoke payload 1
		(fun args -> Identity.preserve (HxBootArray.get (Obj.magic args) 0)));
	```

	`MacroDeclarationPlugin.invoke` (Haxe-authored) decodes the argument payload, checks the count,
	calls the adapter, and encodes the result or the macro's failure. The declaration is checked
	against the parsed program first (`unsupportedDeclarationShape`), so a plugin never registers a
	callback with the wrong shape.

	Every argument travels as an `Expr` (trailing `Array<Expr>` and `Rest<Expr>` arguments are packed
	into one wire `EArrayDecl` expression). Constant parameters (`String`, `Int`, `Float`, `Bool`,
	`Array<String|Int|Float|Bool>`, `{}`, `Dynamic`, `Any`, and `Null<...>` / optional forms) are
	checked at the call site (`ProjectMacroArguments`) and decoded by the matching
	`MacroDeclarationPlugin.*Argument` adapter, for example
	`(Hxhxmacrohost_MacroDeclarationPlugin.stringArgument (HxBootArray.get (Obj.magic args) 0))`.

	The old `-D ocaml_plugin_macro_expr` / `-D ocaml_plugin_macro_handler` pair registered a
	`unit -> string` source-text handler. It was removed with plugin ABI version 2 and is rejected.
**/
/**
	How a project-macro plugin passes one macro parameter.

	Upstream Haxe 4.3.7 (`src/typing/macroContext.ml`, `type_macro`, lines 723-797) passes a parameter
	whose type unifies with `haxe.macro.Expr` (or trailing `Array<Expr>` / `Rest<Expr>`) as syntax,
	and evaluates the argument of any other parameter as a constant value (`Texpr.is_constant_value`,
	`src/core/texpr.ml` lines 577-605). hxhx supports syntax, trailing variadic syntax, optional and
	default parameters, and constant values (`String`, `Int`, `Float`, `Bool`,
	`Array<String|Int|Float|Bool>`, `{}`, `Dynamic`, `Any`, and `Null<...>`).
**/
enum MacroPluginParameter {
	/**
		An `haxe.macro.Expr` (or `ExprOf<T>`, `Null<Expr>`, or omitted) parameter: the macro
		receives syntax. When `optional` is true and `hasNonNullDefault` is false (`?e:Expr` or
		`e:Expr = null`), an omitted call argument travels as `EConst(CIdent("null"))`. When
		`hasNonNullDefault` is true (`e:Expr = macro 42`), an omitted call argument travels as a
		sentinel decoded to `null` so Stage3's default-parameter entry activates the authored default.
	**/
	SyntaxParameter(optional:Bool, hasNonNullDefault:Bool);

	/** Trailing `Array<Expr>` / `Array<haxe.macro.Expr>` / `Array<ExprOf<...>>` variadic syntax parameter. */
	SyntaxArrayRestParameter;

	/** Trailing `...args:Expr` / `Rest<Expr>` / `haxe.Rest<Expr>` / `haxe.extern.Rest<Expr>` variadic syntax parameter. */
	SyntaxRestParameter;

	/**
		A constant-value parameter (`String`, `Int`, `Float`, `Bool`, `Array<String|Int|Float|Bool>`,
		`{}`, `Dynamic`, `Any`, or `Null<...>`). Optional and default-value constant parameters
		always promote `type` to their nullable OCaml ABI carrier (`Null<...>`, or `Dynamic`/`Any`).
	**/
	ConstantParameter(type:String, optional:Bool);
}

/** Return kind of a `--macro` init macro declaration registered in a project-macro plugin. */
enum MacroInitReturnKind {
	VoidReturn;
	StringReturn;
}

typedef MacroInitSignature = {
	final parameters:Array<MacroPluginParameter>;
	final returnKind:MacroInitReturnKind;
}

class Stage3OcamlMacroPluginEntry {
	public static inline final DECLARATIONS_DEFINE:String = "ocaml_plugin_macro_declarations";
	public static inline final INIT_DECLARATIONS_DEFINE:String = "ocaml_plugin_init_macros";
	public static inline final BUILD_DECLARATIONS_DEFINE:String = "ocaml_plugin_build_macros";
	public static inline final GENERIC_BUILD_DECLARATIONS_DEFINE:String = "ocaml_plugin_generic_build_macros";
	public static inline final HOOK_RUNNER_DEFINE:String = "ocaml_plugin_hook_runner";
	public static inline final PLUGIN_ENTRY_TYPE:String = "hxhxmacrohost.MacroDeclarationPlugin";
	public static inline final CONTEXT_TYPE:String = "haxe.macro.Context";

	/**
		The dune library name of a project-macro plugin, derived from its plugin id.

		Dynlink refuses to load a compilation unit whose name is already loaded, and a plugin
		compiles standard-library modules such as `StringBuf` that the compiler binary also
		contains. Building the plugin as a wrapped dune library gives every generated module a
		library-qualified unit name (`<library>__StringBuf`). The shared runtime library stays a
		separate dependency, so the plugin registers into the compiler's own registration table.
	**/
	public static function libraryName(pluginId:String):String {
		final out = new StringBuf();
		out.add("hxhx_macro_plugin_");
		for (index in 0...pluginId.length) {
			final code = pluginId.charCodeAt(index);
			final keep = code >= "a".code && code <= "z".code || code >= "0".code && code <= "9".code;
			final upper = code >= "A".code && code <= "Z".code;
			out.add(keep ? String.fromCharCode(code) : upper ? String.fromCharCode(code + 32) : "_");
		}
		return out.toString();
	}

	/**
		The dune stanza for a project-macro plugin library; it builds `<library>.cma` and `<library>.cmxs`.

		The current Stage3 function emitter can conservatively write `let rec` for the selected
		macro methods, and a plugin also compiles standard-library modules whose generated
		placeholder bodies leave parameters unused. Dune's dev profile promotes those warnings to
		errors; the ordinary Stage3 executable build does not. This bounded plugin form therefore
		keeps warnings visible but not fatal, and silences only the unused `rec` warning.
	**/
	public static function duneStanza(library:String):String {
		return "; -warn-error -a is deliberate: this library is generated code, so warnings stay visible but never fail the build.\n"
			+ "(library\n (name "
			+ library
			+
			")\n (modules :standard)\n (libraries hx_runtime unix str threads dynlink)\n (flags (:standard -w -39 -warn-error -a)))\n\n; Generated by hxhx(stage3)\n";
	}

	/** The configured expression-macro declaration keys, in order; empty when the define is absent. */
	public static function declarations(raw:Null<String>):Array<String>
		return parseKeyList(raw, DECLARATIONS_DEFINE);

	/** The configured `--macro` init declaration keys, in order; empty when the define is absent. */
	public static function initDeclarations(raw:Null<String>):Array<String>
		return parseKeyList(raw, INIT_DECLARATIONS_DEFINE);

	/** The configured `@:build` / `@:autoBuild` declaration keys, in order; empty when the define is absent. */
	public static function buildDeclarations(raw:Null<String>):Array<String>
		return parseKeyList(raw, BUILD_DECLARATIONS_DEFINE);

	/** The configured `@:genericBuild` declaration keys, in order; empty when the define is absent. */
	public static function genericBuildDeclarations(raw:Null<String>):Array<String>
		return parseKeyList(raw, GENERIC_BUILD_DECLARATIONS_DEFINE);

	/** Whether `-D ocaml_plugin_hook_runner` enables the compiler-hook dispatch adapter. */
	public static function hookRunnerEnabled(raw:Null<String>):Bool {
		if (raw == null)
			return false;
		final trimmed = StringTools.trim(raw);
		return trimmed.length > 0 && trimmed != "0" && trimmed != "false";
	}

	static function parseKeyList(raw:Null<String>, defineName:String):Array<String> {
		final out = new Array<String>();
		if (raw == null)
			return out;
		for (entry in raw.split(",")) {
			final key = StringTools.trim(entry);
			if (key.length == 0)
				continue;
			if (!isTypePath(key) || key.indexOf(".") <= 0)
				throw "invalid -D " + defineName + " entry `" + key + "`; expected <pack.Type.method>";
			if (out.indexOf(key) >= 0)
				throw "duplicate -D " + defineName + " entry `" + key + "`";
			out.push(key);
		}
		return out;
	}

	/** Type paths the plugin compilation must parse so the macro owners are compiled into it. */
	public static function ownerTypePaths(raw:Null<String>):Array<String>
		return ownerTypePathsFor(raw, null, false, null, null);

	/**
		Map a canonical Haxe type path to its owning `.hx` module path.

		Secondary types declared inside another module file carry the enclosing module name as a
		segment (for example `unit.MyMacro.MyMacroHelper` lives in `unit/MyMacro.hx`). Taking the
		prefix through the first uppercase segment yields the module file path (`unit.MyMacro`),
		while leaving primary types (`ExprM`, `pkg.BuildM`) unchanged.
	**/
	public static function modulePathForOwner(owner:String):String {
		final segments = owner.split(".");
		for (index in 0...segments.length) {
			if (isTypeSegment(segments[index]))
				return segments.slice(0, index + 1).join(".");
		}
		return owner;
	}

	/** True for a Haxe type or module segment (`MyMacro`, `_MyMod`), false for lowercase package segments. */
	static function isTypeSegment(segment:String):Bool {
		var cursor = 0;
		while (cursor < segment.length && segment.charCodeAt(cursor) == "_".code)
			cursor++;
		if (cursor >= segment.length)
			return false;
		final code = segment.charCodeAt(cursor);
		return code >= "A".code && code <= "Z".code;
	}

	/** Type paths for expression, `--macro` init, `@:build`, `@:genericBuild` macros, and optional hook dispatch (`haxe.macro.Context`). */
	public static function ownerTypePathsFor(rawExpr:Null<String>, rawInit:Null<String>, hookRunner:Bool, ?rawBuild:Null<String>,
			?rawGenericBuild:Null<String>):Array<String> {
		final out = new Array<String>();
		for (key in declarations(rawExpr).concat(initDeclarations(rawInit))
			.concat(buildDeclarations(rawBuild))
			.concat(genericBuildDeclarations(rawGenericBuild))) {
			final owner = key.substr(0, key.lastIndexOf("."));
			final modulePath = modulePathForOwner(owner);
			if (out.indexOf(modulePath) < 0)
				out.push(modulePath);
		}
		if (hookRunner && out.indexOf(CONTEXT_TYPE) < 0)
			out.push(CONTEXT_TYPE);
		return out;
	}

	/**
		Render the registration statements for one plugin.

		`moduleName` maps a Haxe type path to its emitted OCaml module, `valueIdent` maps a method
		name to its OCaml identifier, and `quote` escapes an OCaml string literal body; all three
		are the emitter's own naming functions.
	**/
	public static function render(pluginId:String, keys:Array<String>, modules:Array<TypedModule>, moduleName:String->String, valueIdent:String->String,
			quote:String->String, ?initKeys:Array<String>, hookRunner:Bool = false, ?buildKeys:Array<String>, ?genericBuildKeys:Array<String>):Array<String> {
		final initList = initKeys == null ? [] : initKeys;
		final buildList = buildKeys == null ? [] : buildKeys;
		final genericBuildList = genericBuildKeys == null ? [] : genericBuildKeys;
		if (keys.length == 0 && initList.length == 0 && buildList.length == 0 && genericBuildList.length == 0 && !hookRunner)
			throw "project macro plugin entry requires -D " + DECLARATIONS_DEFINE + "=<pack.Type.method>, -D " + INIT_DECLARATIONS_DEFINE
				+ "=<pack.Type.method>, -D " + BUILD_DECLARATIONS_DEFINE + "=<pack.Type.method>, or -D " + GENERIC_BUILD_DECLARATIONS_DEFINE
				+ "=<pack.Type.method>";
		final entryModule = moduleName(PLUGIN_ENTRY_TYPE);
		final contextModule = moduleName(CONTEXT_TYPE);
		final useCallScope = hasContextCallScope(modules);
		final useReset = !useCallScope && hasContextReset(modules);
		final lines = new Array<String>();
		for (key in keys) {
			final separator = key.lastIndexOf(".");
			final owner = key.substr(0, separator);
			final method = key.substr(separator + 1);
			final found = lookupFunction(key, owner, method, modules);
			final parameters = parameters(key, found.decl);
			final arity = parameters.length;
			final call = renderCall(found.canonicalOwner, method, parameters, entryModule, moduleName, valueIdent);
			final body = entryModule + "." + valueIdent("invoke") + " payload " + arity + " (fun args -> " + call + ")";
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \"" + quote(pluginId) + "\" \"" + quote(key) + "\"");
			lines.push("    (fun payload -> " + wrapCallScope(body, useCallScope, useReset, contextModule, valueIdent) + ");");
		}
		for (key in initList) {
			if (keys.indexOf(key) >= 0)
				throw "project macro plugin cannot register `" + key + "` as both an expression macro and an init macro";
			final separator = key.lastIndexOf(".");
			final owner = key.substr(0, separator);
			final method = key.substr(separator + 1);
			final found = lookupFunction(key, owner, method, modules);
			final signature = initSignature(key, found.decl);
			final arity = signature.parameters.length;
			final call = renderCall(found.canonicalOwner, method, signature.parameters, entryModule, moduleName, valueIdent);
			final helper = switch signature.returnKind {
				case VoidReturn: "invokeInit";
				case StringReturn: "invokeInitString";
			};
			final body = entryModule + "." + valueIdent(helper) + " payload " + arity + " (fun args -> " + call + ")";
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \"" + quote(pluginId) + "\" \"" + quote(key) + "\"");
			lines.push("    (fun payload -> " + wrapCallScope(body, useCallScope, useReset, contextModule, valueIdent) + ");");
		}
		for (key in buildList) {
			if (keys.indexOf(key) >= 0 || initList.indexOf(key) >= 0)
				throw "project macro plugin cannot register `" + key + "` under multiple macro kinds";
			final separator = key.lastIndexOf(".");
			final owner = key.substr(0, separator);
			final method = key.substr(separator + 1);
			final found = lookupFunction(key, owner, method, modules);
			final parameters = buildParameters(key, found.decl);
			final arity = parameters.length;
			final call = renderCall(found.canonicalOwner, method, parameters, entryModule, moduleName, valueIdent);
			final body = entryModule + "." + valueIdent("invokeBuild") + " payload " + arity + " (fun args -> " + call + ")";
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \"" + quote(pluginId) + "\" \"" + quote(key) + "\"");
			lines.push("    (fun payload -> " + wrapCallScope(body, useCallScope, useReset, contextModule, valueIdent) + ");");
		}
		for (key in genericBuildList) {
			if (keys.indexOf(key) >= 0 || initList.indexOf(key) >= 0 || buildList.indexOf(key) >= 0)
				throw "project macro plugin cannot register `" + key + "` under multiple macro kinds";
			final separator = key.lastIndexOf(".");
			final owner = key.substr(0, separator);
			final method = key.substr(separator + 1);
			final found = lookupFunction(key, owner, method, modules);
			final parameters = genericBuildParameters(key, found.decl);
			final arity = parameters.length;
			final call = renderCall(found.canonicalOwner, method, parameters, entryModule, moduleName, valueIdent);
			final body = entryModule + "." + valueIdent("invokeGenericBuild") + " payload " + arity + " (fun args -> " + call + ")";
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \"" + quote(pluginId) + "\" \"" + quote(key) + "\"");
			lines.push("    (fun payload -> " + wrapCallScope(body, useCallScope, useReset, contextModule, valueIdent) + ");");
		}
		if (hookRunner) {
			final body = entryModule + "." + valueIdent("dispatchHook") + " payload " + contextModule + "." + valueIdent("__runHook");
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \""
				+ quote(pluginId)
				+ "\" \""
				+ quote(hxhxmacrohost.MacroDeclarationPlugin.HOOK_DISPATCH_KEY)
				+ "\"");
			lines.push("    (fun payload -> " + wrapCallScope(body, useCallScope, useReset, contextModule, valueIdent) + ");");
		}
		lines.push("  ()");
		return lines;
	}

	/**
		Wrap one generated plugin invocation body in `Context.__enterCallScope` / `__exitCallScope`
		(falling back to legacy `__resetCallState` when targeting an older `Context` stub) so
		nested re-entrant macro calls keep outer `MacroTypeWire` `Ref` handles alive until the
		outermost call finishes or unwinds.
	**/
	static function wrapCallScope(body:String, useCallScope:Bool, useReset:Bool, contextModule:String, valueIdent:String->String):String {
		if (useCallScope) {
			final enter = contextModule + "." + valueIdent("__enterCallScope") + " ()";
			final exit = contextModule + "." + valueIdent("__exitCallScope") + " ()";
			return enter
				+ "; let __hxhx_res = try ("
				+ body
				+ ") with __hxhx_exn -> ("
				+ exit
				+ "; raise __hxhx_exn) in "
				+ exit
				+ "; __hxhx_res";
		}
		if (useReset)
			return contextModule + "." + valueIdent("__resetCallState") + " (); " + body;
		return body;
	}

	static function renderCall(owner:String, method:String, parameters:Array<MacroPluginParameter>, entryModule:String, moduleName:String->String,
			valueIdent:String->String):String {
		final arity = parameters.length;
		final arguments = [
			for (index in 0...arity) {
				final argument = "(HxBootArray.get (Obj.magic args) " + index + ")";
				switch parameters[index] {
					case SyntaxParameter(optional, hasNonNullDefault): optional && hasNonNullDefault ? "(" + entryModule + "." + valueIdent("optionalSyntaxDefaultArgument") + " " + argument + ")" : argument;
					case SyntaxArrayRestParameter:
						"(" + entryModule + "." + valueIdent("exprArrayArgument") + " " + argument + ")";
					case SyntaxRestParameter:
						"(" + entryModule + "." + valueIdent("exprRestArgument") + " " + argument + ")";
					case ConstantParameter(type, _):
						"(" + entryModule + "." + valueIdent(constantDecoder(type)) + " " + argument + ")";
				}
			}
		];
		return moduleName(owner) + "." + valueIdent(method) + " " + (arity == 0 ? "()" : arguments.join(" "));
	}

	/** Select the same authored declaration for reachability and registration, including secondary owners. */
	public static function registeredSource(key:String, modules:Array<TypedModule>):HxFunctionDecl {
		final separator = key.lastIndexOf(".");
		return lookupFunction(key, key.substr(0, separator), key.substr(separator + 1), modules).decl;
	}

	/**
		Find macro `owner.method` in the compiled modules, reading only class/method headers (never
		bodies or declaration-only backend views). Matches exact canonical owner names
		(`pack.Type` or `pack.Module.SubType`) across all compiled modules first, falling back to
		package-relative short names only when no canonical match exists so a secondary class in
		another module can never shadow a primary class of the same short name.
	**/
	static function lookupFunction(key:String, owner:String, method:String, modules:Array<TypedModule>):{decl:HxFunctionDecl, canonicalOwner:String} {
		var fallbackClass:Null<{source:HxClassDecl, canonicalOwner:String}> = null;
		for (typed in modules) {
			final packagePath = typed.getEnv().getPackagePath();
			final parsed = typed.getParsed();
			final filePath = parsed == null ? "" : parsed.getFilePath();
			final fromFile = filePath != null
				&& filePath.length > 0 ? haxe.io.Path.withoutExtension(haxe.io.Path.withoutDirectory(filePath)) : "";
			final mainClassEnv = typed.getEnv().getMainClass();
			final fallbackName = mainClassEnv == null ? "" : mainClassEnv.getName();
			final moduleName = fromFile.length > 0 && fromFile != "Unknown" ? fromFile : fallbackName;
			for (typedClass in typed.getTypedClasses()) {
				final source = typedClass.getSourceDeclaration();
				final name = HxClassDecl.getName(source);
				final primaryName = packagePath.length == 0 ? name : packagePath + "." + name;
				final semanticInfo = typedClass.getSemanticInfo();
				final canonicalOwner = if (semanticInfo != null) {
					semanticInfo.getIdentity().getCanonicalName();
				} else if (moduleName.length > 0 && moduleName != "Unknown" && name.length > 0 && name != moduleName) {
					packagePath.length == 0 ? moduleName + "." + name : packagePath + "." + moduleName + "." + name;
				} else {
					primaryName;
				};
				if (canonicalOwner == owner) {
					for (candidate in HxClassDecl.getFunctions(source)) {
						if (HxFunctionDecl.getName(candidate) != method)
							continue;
						return {decl: candidate, canonicalOwner: canonicalOwner};
					}
					throw "project macro declaration `" + key + "` names no method of " + owner;
				}
				if (fallbackClass == null && primaryName == owner)
					fallbackClass = {source: source, canonicalOwner: canonicalOwner};
			}
		}
		if (fallbackClass != null) {
			for (candidate in HxClassDecl.getFunctions(fallbackClass.source)) {
				if (HxFunctionDecl.getName(candidate) != method)
					continue;
				return {decl: candidate, canonicalOwner: fallbackClass.canonicalOwner};
			}
			throw "project macro declaration `" + key + "` names no method of " + owner;
		}
		throw "project macro declaration `" + key + "` names no compiled class " + owner;
	}

	/**
		Why `--macro` init declaration `key` cannot be registered in a project-macro plugin, or `null` when it can.
	**/
	public static function unsupportedInitDeclarationShape(key:String, candidate:HxFunctionDecl):Null<String> {
		try {
			initSignature(key, candidate);
		} catch (reason:String) {
			return reason;
		}
		return null;
	}

	/**
		The constant parameters and return kind of `--macro` init declaration `key`, or throws why
		the plugin cannot register it. Init macros do not require `macro` metadata and may return
		`Void` (explicit or omitted) or `String`.
	**/
	public static function initSignature(key:String, candidate:HxFunctionDecl):MacroInitSignature {
		if (!HxFunctionDecl.getIsStatic(candidate))
			throw "project init macro `" + key + "` is not a static method";
		final out = new Array<MacroPluginParameter>();
		for (argument in HxFunctionDecl.getArgs(candidate)) {
			final label = "project init macro `" + key + "` parameter `" + HxFunctionArg.getName(argument) + "`";
			if (HxFunctionArg.getIsRest(argument))
				throw label + " is a rest parameter; rest parameters are not supported yet";
			if (HxFunctionArg.getIsOptional(argument) || !HxFunctionArg.getDefaultValue(argument).match(NoDefault))
				throw label + " is optional; optional init parameters are not supported yet";
			final typeHint = HxFunctionArg.getTypeHint(argument);
			final constant = constantType(typeHint);
			if (constant != null)
				out.push(ConstantParameter(constant, false));
			else
				throw label + " must be declared String, Int, Float, or Bool; other init parameter types are not supported yet";
		}
		final rawReturn = HxFunctionDecl.getReturnTypeHint(candidate);
		final trimmedReturn = rawReturn == null ? "" : StringTools.trim(rawReturn);
		final returnKind = if (trimmedReturn.length == 0 || trimmedReturn == "Void") {
			VoidReturn;
		} else if (trimmedReturn == "String") {
			StringReturn;
		} else {
			throw "project init macro `" + key + "` must return Void or String; `" + trimmedReturn + "` is not supported yet";
		};
		return {parameters: out, returnKind: returnKind};
	}

	/**
		Why the declaration `key` cannot be registered in a project-macro plugin, or `null` when it can.

		A plugin adapter has the shape `Array<haxe.macro.Expr> -> haxe.macro.Expr`, so the declaration
		must be a static or instance `macro` method whose result is `Expr` / `ExprOf<T>` / `Null<...>`
		or left to inference. Instance macros require at least one parameter (`ethis`). Each parameter
		may be syntax (`Expr`, `ExprOf<T>`, `Null<...>`, omitted), trailing variadic syntax
		(`Array<Expr>` / `...e:Expr` / `Rest<Expr>`), or a supported constant type (`String`, `Int`,
		`Float`, `Bool`, `Array<String|Int|Float|Bool>`, `{}`, `Dynamic`, `Any`, and `Null<...>`),
		including optional and default-value forms.
	**/
	public static function unsupportedDeclarationShape(key:String, candidate:HxFunctionDecl):Null<String> {
		try {
			parameters(key, candidate);
		} catch (reason:String) {
			return reason;
		}
		return null;
	}

	/**
		The parameters of expression-macro declaration `key` in order, or throws why the plugin
		cannot register it.
	**/
	public static function parameters(key:String, candidate:HxFunctionDecl):Array<MacroPluginParameter> {
		if (HxFunctionDecl.getMetadata(candidate).indexOf("macro") < 0)
			throw "project macro declaration `" + key + "` is not a macro method";
		final args = HxFunctionDecl.getArgs(candidate);
		if (!HxFunctionDecl.getIsStatic(candidate) && args.length == 0)
			throw "project instance macro declaration `" + key + "` requires at least one receiver expression parameter";
		final out = new Array<MacroPluginParameter>();
		for (index in 0...args.length) {
			final argument = args[index];
			final isLast = index == args.length - 1;
			final label = "project macro declaration `" + key + "` parameter `" + HxFunctionArg.getName(argument) + "`";
			final typeHint = HxFunctionArg.getTypeHint(argument);
			final compact = stripWhitespace(typeHint);
			final defaultValue = HxFunctionArg.getDefaultValue(argument);
			final isOptional = HxFunctionArg.getIsOptional(argument) || !defaultValue.match(NoDefault);
			final restInner = unwrapRestHint(compact);
			if (HxFunctionArg.getIsRest(argument) || restInner != null) {
				if (!isLast)
					throw label + " is a rest parameter; rest parameters must be the last parameter";
				final elem = restInner != null ? restInner : compact;
				if (!isExprType(elem))
					throw label + " is a rest parameter; only Rest<haxe.macro.Expr> rest parameters are supported yet";
				out.push(SyntaxRestParameter);
				continue;
			}
			if (isSyntaxArrayType(compact)) {
				if (!isLast)
					throw label + " is an Array<Expr> parameter; Array<Expr> is only supported as the last parameter";
				out.push(SyntaxArrayRestParameter);
				continue;
			}
			if (compact.length == 0) {
				final inferred = constantTypeFromDefault(defaultValue);
				if (inferred != null)
					out.push(ConstantParameter(abiConstantType(inferred, true), true));
				else if (isOmittedHintSyntaxDefault(defaultValue))
					out.push(SyntaxParameter(isOptional, hasNonNullDefault(defaultValue)));
				else
					throw label + " has an unannotated non-scalar default value; add an explicit type hint";
				continue;
			}
			if (isExprType(compact)) {
				out.push(SyntaxParameter(isOptional, hasNonNullDefault(defaultValue)));
				continue;
			}
			final constant = extendedConstantType(compact);
			if (constant != null)
				out.push(ConstantParameter(abiConstantType(constant, isOptional), isOptional));
			else
				throw label + " must be declared haxe.macro.Expr or a supported constant type; other parameter types are not supported yet";
		}
		final result = HxFunctionDecl.getReturnTypeHint(candidate);
		if (result != null && StringTools.trim(result).length > 0 && !isExprType(result))
			throw "project macro declaration `" + key + "` must declare an haxe.macro.Expr result";
		return out;
	}

	/**
		Why `@:build` / `@:autoBuild` declaration `key` cannot be registered in a project-macro
		plugin, or `null` when it can.
	**/
	public static function unsupportedBuildDeclarationShape(key:String, candidate:HxFunctionDecl):Null<String> {
		try {
			buildParameters(key, candidate);
		} catch (reason:String) {
			return reason;
		}
		return null;
	}

	/**
		The parameters of `@:build` / `@:autoBuild` declaration `key`, or throws why the plugin
		cannot register it.

		Unlike expression macros, the `macro` modifier is optional on build macros in Haxe 4.3.7
		(for example `utest.utils.TestBuilder.build` carries `macro`, while
		`unit.issues.misc.Issue12030Macro.build` is a plain `public static function build()` with an
		inferred return type). Parameters may be `Expr` / `ExprOf<T>` (or omitted, defaulting to
		`Expr`) or supported constants (`String`, `Int`, `Float`, `Bool`, `Array<...>`, `{}`,
		`Dynamic`, `Any`, and `Null<...>`), including optional and default-value forms. The return
		type may be `Array<Field>`, `Null<Array<Field>>`, qualified `haxe.macro.Expr.Field` forms,
		or omitted/inferred.
	**/
	public static function buildParameters(key:String, candidate:HxFunctionDecl):Array<MacroPluginParameter> {
		if (!HxFunctionDecl.getIsStatic(candidate))
			throw "project build macro `" + key + "` is not a static method";
		final out = new Array<MacroPluginParameter>();
		for (argument in HxFunctionDecl.getArgs(candidate)) {
			final label = "project build macro `" + key + "` parameter `" + HxFunctionArg.getName(argument) + "`";
			if (HxFunctionArg.getIsRest(argument))
				throw label + " is a rest parameter; rest parameters are not supported yet";
			final defaultValue = HxFunctionArg.getDefaultValue(argument);
			final isOptional = HxFunctionArg.getIsOptional(argument) || !defaultValue.match(NoDefault);
			final typeHint = HxFunctionArg.getTypeHint(argument);
			final compact = stripWhitespace(typeHint);
			if (compact.length == 0) {
				final inferred = constantTypeFromDefault(defaultValue);
				if (inferred != null)
					out.push(ConstantParameter(abiConstantType(inferred, true), true));
				else if (isOmittedHintSyntaxDefault(defaultValue))
					out.push(SyntaxParameter(isOptional, hasNonNullDefault(defaultValue)));
				else
					throw label + " has an unannotated non-scalar default value; add an explicit type hint";
				continue;
			}
			if (isExprType(compact)) {
				out.push(SyntaxParameter(isOptional, hasNonNullDefault(defaultValue)));
				continue;
			}
			final constant = extendedConstantType(compact);
			if (constant != null)
				out.push(ConstantParameter(abiConstantType(constant, isOptional), isOptional));
			else
				throw label + " must be declared haxe.macro.Expr or a supported constant type; other build parameter types are not supported yet";
		}
		final result = HxFunctionDecl.getReturnTypeHint(candidate);
		if (!isBuildReturnType(result))
			throw "project build macro `"
				+ key
				+ "` must return Array<haxe.macro.Expr.Field> or Null<Array<haxe.macro.Expr.Field>>; `"
				+ StringTools.trim(result)
				+ "` is not supported";
		return out;
	}

	/**
		Why `@:genericBuild` declaration `key` cannot be registered in a project-macro plugin, or
		`null` when it can.
	**/
	public static function unsupportedGenericBuildDeclarationShape(key:String, candidate:HxFunctionDecl):Null<String> {
		try {
			genericBuildParameters(key, candidate);
		} catch (reason:String) {
			return reason;
		}
		return null;
	}

	/**
		The parameters of `@:genericBuild` declaration `key`, or throws why the plugin cannot
		register it.

		As with `@:build` macros in Haxe 4.3.7, the `macro` modifier and `public` visibility are
		both optional on `@:genericBuild` callbacks (for example `static function build()`).
		Parameters follow the same `Expr` or constant (`String`, `Int`, `Float`, `Bool`, and
		`Null<...>`) rules as `@:build`, and the return type may be `ComplexType`,
		`Null<ComplexType>`, qualified `haxe.macro.Expr.ComplexType` forms, or omitted/inferred.
	**/
	public static function genericBuildParameters(key:String, candidate:HxFunctionDecl):Array<MacroPluginParameter> {
		if (!HxFunctionDecl.getIsStatic(candidate))
			throw "project genericBuild macro `" + key + "` is not a static method";
		final out = new Array<MacroPluginParameter>();
		for (argument in HxFunctionDecl.getArgs(candidate)) {
			final label = "project genericBuild macro `" + key + "` parameter `" + HxFunctionArg.getName(argument) + "`";
			if (HxFunctionArg.getIsRest(argument))
				throw label + " is a rest parameter; rest parameters are not supported yet";
			final defaultValue = HxFunctionArg.getDefaultValue(argument);
			final isOptional = HxFunctionArg.getIsOptional(argument) || !defaultValue.match(NoDefault);
			final typeHint = HxFunctionArg.getTypeHint(argument);
			final compact = stripWhitespace(typeHint);
			if (compact.length == 0) {
				final inferred = constantTypeFromDefault(defaultValue);
				if (inferred != null)
					out.push(ConstantParameter(abiConstantType(inferred, true), true));
				else if (isOmittedHintSyntaxDefault(defaultValue))
					out.push(SyntaxParameter(isOptional, hasNonNullDefault(defaultValue)));
				else
					throw label + " has an unannotated non-scalar default value; add an explicit type hint";
				continue;
			}
			if (isExprType(compact)) {
				out.push(SyntaxParameter(isOptional, hasNonNullDefault(defaultValue)));
				continue;
			}
			final constant = extendedConstantType(compact);
			if (constant != null)
				out.push(ConstantParameter(abiConstantType(constant, isOptional), isOptional));
			else
				throw label + " must be declared haxe.macro.Expr or a supported constant type; other genericBuild parameter types are not supported yet";
		}
		final result = HxFunctionDecl.getReturnTypeHint(candidate);
		if (!isGenericBuildReturnType(result))
			throw "project genericBuild macro `"
				+ key
				+ "` must return haxe.macro.Expr.ComplexType or Null<haxe.macro.Expr.ComplexType>; `"
				+ StringTools.trim(result)
				+ "` is not supported";
		return out;
	}

	/** The basic constant type a parameter declares (`String`, `Int`, `Float`, `Bool`), or `null`. */
	public static function constantType(typeHint:Null<String>):Null<String> {
		final text = typeHint == null ? "" : StringTools.trim(typeHint);
		return switch text {
			case "String" | "Int" | "Float" | "Bool": text;
			case _: null;
		};
	}

	/** Basic or nullable constant type (`String`/`Int`/`Float`/`Bool` or `Null<...>`). */
	public static function buildConstantType(typeHint:Null<String>):Null<String> {
		final direct = constantType(typeHint);
		if (direct != null)
			return direct;
		final compact = stripWhitespace(typeHint);
		final inner = unwrapNullHint(compact);
		if (inner == compact)
			return null;
		final base = constantType(inner);
		return base == null ? null : "Null<" + base + ">";
	}

	/** Extended constant parameter type (`String`/`Int`/`Float`/`Bool`, `Array<...>`, `{}`, `Dynamic`, `Any`, and `Null<...>`). */
	public static function extendedConstantType(typeHint:Null<String>):Null<String> {
		final compact = stripWhitespace(typeHint);
		if (compact.length == 0)
			return null;
		final inner = unwrapNullHint(compact);
		final base = switch inner {
			case "String" | "Int" | "Float" | "Bool" | "Array<String>" | "Array<Int>" | "Array<Float>" | "Array<Bool>" | "{}" | "Dynamic" | "Any":
				inner;
			case "StdTypes.Int": "Int";
			case "StdTypes.Float": "Float";
			case "StdTypes.Bool": "Bool";
			case "StdTypes.Dynamic": "Dynamic";
			case _: null;
		};
		if (base == null)
			return null;
		if (inner != compact && base != "Dynamic" && base != "Any")
			return "Null<" + base + ">";
		return base;
	}

	/** Promote optional/default constant parameters to their nullable OCaml ABI carrier (`Null<...>`). */
	static function abiConstantType(type:String, optional:Bool):String {
		if (!optional || type == "Dynamic" || type == "Any")
			return type;
		if (StringTools.startsWith(type, "Null<") && StringTools.endsWith(type, ">"))
			return type;
		return "Null<" + type + ">";
	}

	static function unwrapParensDefault(expr:HxExpr):HxExpr {
		var current = expr;
		while (current != null) {
			switch current {
				case EParenthesized(inner, _):
					current = inner;
				case _:
					break;
			}
		}
		return current;
	}

	static function hasNonNullDefault(defaultValue:HxDefaultValue):Bool {
		return switch defaultValue {
			case NoDefault: false;
			case Default(expr):
				switch unwrapParensDefault(expr) {
					case ENull: false;
					case _: true;
				};
		};
	}

	/**
		Whether an omitted parameter type hint defaults to syntax (`haxe.macro.Expr`). Matches
		`TyperIndex.macroOmittedHintDefaultsToExpr`: only required, `?e`, `e = null`, and
		`e = macro ...` default to syntax; unannotated non-scalar defaults like `xs = [1, 2]` fail
		closed until annotated.
	**/
	static function isOmittedHintSyntaxDefault(defaultValue:HxDefaultValue):Bool {
		return switch defaultValue {
			case NoDefault: true;
			case Default(expr):
				switch unwrapParensDefault(expr) {
					case ENull | EMacroExpr(_, _): true;
					case _: false;
				};
		};
	}

	static function constantTypeFromDefault(defaultValue:HxDefaultValue):Null<String> {
		return switch defaultValue {
			case NoDefault: null;
			case Default(expr):
				switch unwrapParensDefault(expr) {
					case EString(_): "String";
					case EInt(_) | EUnop(Negate, Prefix, EInt(_)): "Int";
					case EFloat(_) | EUnop(Negate, Prefix, EFloat(_)): "Float";
					case EBool(_): "Bool";
					case _: null;
				};
		};
	}

	/** Whether `modules` includes `haxe.macro.Context` declaring static `__enterCallScope` and `__exitCallScope`. */
	static function hasContextCallScope(modules:Array<TypedModule>):Bool {
		if (modules == null)
			return false;
		for (typed in modules) {
			final packagePath = typed.getEnv().getPackagePath();
			if (packagePath != "haxe.macro")
				continue;
			for (typedClass in typed.getTypedClasses()) {
				final source = typedClass.getSourceDeclaration();
				if (HxClassDecl.getName(source) != "Context")
					continue;
				var hasEnter = false;
				var hasExit = false;
				for (fn in HxClassDecl.getFunctions(source)) {
					if (!HxFunctionDecl.getIsStatic(fn))
						continue;
					final name = HxFunctionDecl.getName(fn);
					if (name == "__enterCallScope")
						hasEnter = true;
					else if (name == "__exitCallScope")
						hasExit = true;
				}
				if (hasEnter && hasExit)
					return true;
			}
		}
		return false;
	}

	/** Whether `modules` includes `haxe.macro.Context` declaring static `__resetCallState`. */
	static function hasContextReset(modules:Array<TypedModule>):Bool {
		if (modules == null)
			return false;
		for (typed in modules) {
			final packagePath = typed.getEnv().getPackagePath();
			if (packagePath != "haxe.macro")
				continue;
			for (typedClass in typed.getTypedClasses()) {
				final source = typedClass.getSourceDeclaration();
				if (HxClassDecl.getName(source) != "Context")
					continue;
				for (fn in HxClassDecl.getFunctions(source))
					if (HxFunctionDecl.getIsStatic(fn) && HxFunctionDecl.getName(fn) == "__resetCallState")
						return true;
			}
		}
		return false;
	}

	static function stripWhitespace(raw:Null<String>):String {
		if (raw == null || raw.length == 0)
			return "";
		var out = StringTools.replace(raw, " ", "");
		out = StringTools.replace(out, "\t", "");
		out = StringTools.replace(out, "\r", "");
		out = StringTools.replace(out, "\n", "");
		return out;
	}

	/** The `MacroDeclarationPlugin` function that turns a checked constant `Expr` into a value of `type`. */
	static function constantDecoder(type:String):String {
		return switch type {
			case "String": "stringArgument";
			case "Int": "intArgument";
			case "Float": "floatArgument";
			case "Bool": "boolArgument";
			case "Null<String>": "nullableStringArgument";
			case "Null<Int>": "nullableIntArgument";
			case "Null<Float>": "nullableFloatArgument";
			case "Null<Bool>": "nullableBoolArgument";
			case "Array<String>": "stringArrayArgument";
			case "Array<Int>": "intArrayArgument";
			case "Array<Float>": "floatArrayArgument";
			case "Array<Bool>": "boolArrayArgument";
			case "Null<Array<String>>": "nullableStringArrayArgument";
			case "Null<Array<Int>>": "nullableIntArrayArgument";
			case "Null<Array<Float>>": "nullableFloatArrayArgument";
			case "Null<Array<Bool>>": "nullableBoolArrayArgument";
			case "{}": "objectArgument";
			case "Null<{}>": "nullableObjectArgument";
			case "Dynamic": "dynamicArgument";
			case "Any": "anyArgument";
			case _: throw "no constant decoder for parameter type " + type;
		};
	}

	static function isRawExprType(compact:String):Bool {
		if (compact == "Expr" || compact == "haxe.macro.Expr" || compact == "haxe.macro.Expr.Expr")
			return true;
		final open = compact.indexOf("<");
		if (open <= 0 || !hasBalancedAngleEnvelope(compact, open))
			return false;
		final head = compact.substr(0, open);
		return head == "ExprOf" || head == "Expr.ExprOf" || head == "haxe.macro.ExprOf" || head == "haxe.macro.Expr.ExprOf";
	}

	static function isExprType(typeHint:Null<String>):Bool {
		final compact = stripWhitespace(typeHint);
		if (compact.length == 0)
			return false;
		return isRawExprType(unwrapNullHint(compact));
	}

	static function isSyntaxArrayType(compact:String):Bool {
		if (!StringTools.startsWith(compact, "Array<") || !hasBalancedAngleEnvelope(compact, 5))
			return false;
		return isExprType(compact.substr(6, compact.length - 7));
	}

	static function unwrapRestHint(compact:String):Null<String> {
		for (prefix in ["Rest<", "haxe.Rest<", "haxe.extern.Rest<"]) {
			if (StringTools.startsWith(compact, prefix) && hasBalancedAngleEnvelope(compact, prefix.length - 1))
				return compact.substr(prefix.length, compact.length - prefix.length - 1);
		}
		return null;
	}

	static function isBuildReturnType(typeHint:Null<String>):Bool {
		final compact = stripWhitespace(typeHint);
		if (compact.length == 0)
			return true;
		final inner = unwrapNullHint(compact);
		return inner == "Array<Field>"
			|| inner == "Array<haxe.macro.Expr.Field>"
			|| inner == "Array<Expr.Field>"
			|| inner == "Array<haxe.macro.Field>";
	}

	static function isGenericBuildReturnType(typeHint:Null<String>):Bool {
		final compact = stripWhitespace(typeHint);
		if (compact.length == 0)
			return true;
		final inner = unwrapNullHint(compact);
		return inner == "ComplexType"
			|| inner == "haxe.macro.Expr.ComplexType"
			|| inner == "Expr.ComplexType"
			|| inner == "haxe.macro.ComplexType";
	}

	static function unwrapNullHint(compact:String):String {
		if (StringTools.startsWith(compact, "Null<") && hasBalancedAngleEnvelope(compact, 4))
			return compact.substr(5, compact.length - 6);
		if (StringTools.startsWith(compact, "StdTypes.Null<") && hasBalancedAngleEnvelope(compact, 13))
			return compact.substr(14, compact.length - 15);
		return compact;
	}

	/**
		True when `compact` has `<` at `openIndex`, ends with `>`, and its angle-bracket nesting
		depth stays strictly positive before the final `>`. Rejects top-level function types such as
		`ExprOf<Int>->ExprOf<String>` or `Null<Int>->Null<String>`.
	**/
	static function hasBalancedAngleEnvelope(compact:String, openIndex:Int):Bool {
		if (openIndex < 0
			|| openIndex >= compact.length - 1
			|| compact.charCodeAt(openIndex) != "<".code
			|| compact.charCodeAt(compact.length - 1) != ">".code)
			return false;
		var depth = 0;
		for (index in openIndex...compact.length) {
			final code = compact.charCodeAt(index);
			if (code == "<".code)
				depth++;
			else if (code == ">".code)
				depth--;
			if (index < compact.length - 1 && depth <= 0)
				return false;
		}
		return depth == 0;
	}

	static function isTypePath(value:String):Bool {
		for (part in value.split(".")) {
			if (part.length == 0)
				return false;
			for (index in 0...part.length) {
				final code = part.charCodeAt(index);
				final valid = code >= "A".code && code <= "Z".code || code >= "a".code && code <= "z".code || code == "_".code || index > 0
					&& code >= "0".code && code <= "9".code;
				if (!valid)
					return false;
			}
		}
		return true;
	}
}

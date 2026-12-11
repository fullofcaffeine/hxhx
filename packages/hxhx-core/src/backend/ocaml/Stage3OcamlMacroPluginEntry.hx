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

	Every argument travels as an `Expr`. A parameter declared `String`, `Int`, `Float`, or `Bool`
	receives the value of the constant the compiler checked at the call (`MacroPluginParameter`), so
	its adapter argument is wrapped, for example
	`(Hxhxmacrohost_MacroDeclarationPlugin.stringArgument (HxBootArray.get (Obj.magic args) 0))`.

	The old `-D ocaml_plugin_macro_expr` / `-D ocaml_plugin_macro_handler` pair registered a
	`unit -> string` source-text handler. It was removed with plugin ABI version 2 and is rejected.
**/
/**
	How a project-macro plugin passes one macro parameter.

	Upstream Haxe 4.3.7 (`src/typing/macroContext.ml`, `type_macro`, lines 723-797) passes a parameter
	whose type unifies with `haxe.macro.Expr` as the argument's syntax, and evaluates the argument of
	any other parameter as a constant value (`Texpr.is_constant_value`, `src/core/texpr.ml` lines
	577-605). hxhx supports the second form for the four basic constant types.
**/
enum MacroPluginParameter {
	/** A required `haxe.macro.Expr` parameter: the macro receives the argument's syntax. */
	SyntaxParameter;

	/** A required parameter of type `String`, `Int`, `Float`, or `Bool`: the macro receives the constant's value. */
	ConstantParameter(type:String);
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
		return ownerTypePathsFor(raw, null, false, null);

	/** Type paths for expression macros, `--macro` init macros, `@:build` macros, and optional hook dispatch (`haxe.macro.Context`). */
	public static function ownerTypePathsFor(rawExpr:Null<String>, rawInit:Null<String>, hookRunner:Bool, ?rawBuild:Null<String>):Array<String> {
		final out = new Array<String>();
		for (key in declarations(rawExpr).concat(initDeclarations(rawInit)).concat(buildDeclarations(rawBuild))) {
			final owner = key.substr(0, key.lastIndexOf("."));
			if (out.indexOf(owner) < 0)
				out.push(owner);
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
			quote:String->String, ?initKeys:Array<String>, hookRunner:Bool = false, ?buildKeys:Array<String>):Array<String> {
		final initList = initKeys == null ? [] : initKeys;
		final buildList = buildKeys == null ? [] : buildKeys;
		if (keys.length == 0 && initList.length == 0 && buildList.length == 0 && !hookRunner)
			throw "project macro plugin entry requires -D " + DECLARATIONS_DEFINE + "=<pack.Type.method>, -D " + INIT_DECLARATIONS_DEFINE
				+ "=<pack.Type.method>, or -D " + BUILD_DECLARATIONS_DEFINE + "=<pack.Type.method>";
		final entryModule = moduleName(PLUGIN_ENTRY_TYPE);
		final resetPrefix = hasContextReset(modules) ? moduleName(CONTEXT_TYPE) + "." + valueIdent("__resetCallState") + " (); " : "";
		final lines = new Array<String>();
		for (key in keys) {
			final separator = key.lastIndexOf(".");
			final owner = key.substr(0, separator);
			final method = key.substr(separator + 1);
			final parameters = checkedParameters(key, owner, method, modules);
			final arity = parameters.length;
			final call = renderCall(owner, method, parameters, entryModule, moduleName, valueIdent);
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \"" + quote(pluginId) + "\" \"" + quote(key) + "\"");
			lines.push("    (fun payload -> " + resetPrefix + entryModule + "." + valueIdent("invoke") + " payload " + arity + " (fun args -> " + call + "));");
		}
		for (key in initList) {
			if (keys.indexOf(key) >= 0)
				throw "project macro plugin cannot register `" + key + "` as both an expression macro and an init macro";
			final separator = key.lastIndexOf(".");
			final owner = key.substr(0, separator);
			final method = key.substr(separator + 1);
			final signature = checkedInitSignature(key, owner, method, modules);
			final arity = signature.parameters.length;
			final call = renderCall(owner, method, signature.parameters, entryModule, moduleName, valueIdent);
			final helper = switch signature.returnKind {
				case VoidReturn: "invokeInit";
				case StringReturn: "invokeInitString";
			};
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \"" + quote(pluginId) + "\" \"" + quote(key) + "\"");
			lines.push("    (fun payload -> "
				+ resetPrefix
				+ entryModule
				+ "."
				+ valueIdent(helper)
				+ " payload "
				+ arity
				+ " (fun args -> "
				+ call
				+ "));");
		}
		for (key in buildList) {
			if (keys.indexOf(key) >= 0 || initList.indexOf(key) >= 0)
				throw "project macro plugin cannot register `" + key + "` under multiple macro kinds";
			final separator = key.lastIndexOf(".");
			final owner = key.substr(0, separator);
			final method = key.substr(separator + 1);
			final parameters = checkedBuildParameters(key, owner, method, modules);
			final arity = parameters.length;
			final call = renderCall(owner, method, parameters, entryModule, moduleName, valueIdent);
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \"" + quote(pluginId) + "\" \"" + quote(key) + "\"");
			lines.push("    (fun payload -> " + resetPrefix + entryModule + "." + valueIdent("invokeBuild") + " payload " + arity + " (fun args -> " + call
				+ "));");
		}
		if (hookRunner) {
			final contextModule = moduleName(CONTEXT_TYPE);
			lines.push("  HxHxMacroModuleHost.register_macro_declaration \""
				+ quote(pluginId)
				+ "\" \""
				+ quote(hxhxmacrohost.MacroDeclarationPlugin.HOOK_DISPATCH_KEY)
				+ "\"");
			lines.push("    (fun payload -> " + resetPrefix + entryModule + "." + valueIdent("dispatchHook") + " payload " + contextModule + "."
				+ valueIdent("__runHook") + ");");
		}
		lines.push("  ()");
		return lines;
	}

	static function renderCall(owner:String, method:String, parameters:Array<MacroPluginParameter>, entryModule:String, moduleName:String->String,
			valueIdent:String->String):String {
		final arity = parameters.length;
		final arguments = [
			for (index in 0...arity) {
				final argument = "(HxBootArray.get (Obj.magic args) " + index + ")";
				switch parameters[index] {
					case SyntaxParameter:
						argument;
					case ConstantParameter(type):
						"(" + entryModule + "." + valueIdent(constantDecoder(type)) + " " + argument + ")";
				}
			}
		];
		return moduleName(owner) + "." + valueIdent(method) + " " + (arity == 0 ? "()" : arguments.join(" "));
	}

	/**
		The parameters of macro `owner.method`, read from its declaration as written. The lookup
		needs only class and method names, argument type hints, and the result hint, so it reads each
		typed class's source declaration, not the declaration-only backend view, which rejects any
		module with a runtime type operand (`haxe.Exception.caught`, or a macro's own `Std.isOfType`)
		(haxe_ocaml-kbtmo). It reads no function body.
	**/
	static function checkedParameters(key:String, owner:String, method:String, modules:Array<TypedModule>):Array<MacroPluginParameter>
		return parameters(key, lookupFunction(key, owner, method, modules));

	static function checkedInitSignature(key:String, owner:String, method:String, modules:Array<TypedModule>):MacroInitSignature
		return initSignature(key, lookupFunction(key, owner, method, modules));

	static function checkedBuildParameters(key:String, owner:String, method:String, modules:Array<TypedModule>):Array<MacroPluginParameter>
		return buildParameters(key, lookupFunction(key, owner, method, modules));

	static function lookupFunction(key:String, owner:String, method:String, modules:Array<TypedModule>):HxFunctionDecl {
		for (typed in modules) {
			final packagePath = typed.getEnv().getPackagePath();
			for (typedClass in typed.getTypedClasses()) {
				final source = typedClass.getSourceDeclaration();
				final name = HxClassDecl.getName(source);
				final fullName = packagePath.length == 0 ? name : packagePath + "." + name;
				if (fullName != owner)
					continue;
				for (candidate in HxClassDecl.getFunctions(source)) {
					if (HxFunctionDecl.getName(candidate) != method)
						continue;
					return candidate;
				}
				throw "project macro declaration `" + key + "` names no method of " + owner;
			}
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
				throw label + " is optional; optional and default-value parameters are not supported yet";
			final typeHint = HxFunctionArg.getTypeHint(argument);
			final constant = constantType(typeHint);
			if (constant != null)
				out.push(ConstantParameter(constant));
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
		must be a static `macro` method whose result is `Expr`, declared or left to inference as
		upstream allows (an inferred result that is not `Expr` fails the plugin build). Each parameter
		must be required and either omit its type annotation (upstream defaults required macro
		parameters to `haxe.macro.Expr`, `haxe_ocaml-v9f07`) or be declared `Expr`, `String`, `Int`,
		`Float`, or `Bool`. The compiler asks this before it builds a plugin, so an unsupported
		declaration is reported at its call instead of failing a plugin build.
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
		The parameters of declaration `key` in order, or throws why the plugin cannot register it.

		Not yet supported, each with its own reason: optional and default-value parameters (upstream
		passes `null` for an omitted argument), rest parameters, and every other parameter type
		(upstream also evaluates arrays, objects, and functions).
	**/
	public static function parameters(key:String, candidate:HxFunctionDecl):Array<MacroPluginParameter> {
		if (!HxFunctionDecl.getIsStatic(candidate) || HxFunctionDecl.getMetadata(candidate).indexOf("macro") < 0)
			throw "project macro declaration `" + key + "` is not a static macro method";
		final out = new Array<MacroPluginParameter>();
		for (argument in HxFunctionDecl.getArgs(candidate)) {
			final label = "project macro declaration `" + key + "` parameter `" + HxFunctionArg.getName(argument) + "`";
			if (HxFunctionArg.getIsRest(argument))
				throw label + " is a rest parameter; rest parameters are not supported yet";
			if (HxFunctionArg.getIsOptional(argument) || !HxFunctionArg.getDefaultValue(argument).match(NoDefault))
				throw label + " is optional; optional and default-value parameters are not supported yet";
			final typeHint = HxFunctionArg.getTypeHint(argument);
			final trimmed = typeHint == null ? "" : StringTools.trim(typeHint);
			final constant = constantType(trimmed);
			if (trimmed.length == 0 || isExprType(trimmed))
				out.push(SyntaxParameter);
			else if (constant != null)
				out.push(ConstantParameter(constant));
			else
				throw label + " must be declared haxe.macro.Expr, String, Int, Float, or Bool; other parameter types are not supported yet";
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
		inferred return type). Parameters may be `Expr` (or omitted, defaulting to `Expr`) or basic
		constants (`String`, `Int`, `Float`, `Bool`, and their `Null<...>` forms). The return type
		may be `Array<Field>`, `Null<Array<Field>>`, qualified `haxe.macro.Expr.Field` forms, or
		omitted/inferred.
	**/
	public static function buildParameters(key:String, candidate:HxFunctionDecl):Array<MacroPluginParameter> {
		if (!HxFunctionDecl.getIsStatic(candidate))
			throw "project build macro `" + key + "` is not a static method";
		final out = new Array<MacroPluginParameter>();
		for (argument in HxFunctionDecl.getArgs(candidate)) {
			final label = "project build macro `" + key + "` parameter `" + HxFunctionArg.getName(argument) + "`";
			if (HxFunctionArg.getIsRest(argument))
				throw label + " is a rest parameter; rest parameters are not supported yet";
			if (HxFunctionArg.getIsOptional(argument) || !HxFunctionArg.getDefaultValue(argument).match(NoDefault))
				throw label + " is optional; optional and default-value parameters are not supported yet";
			final typeHint = HxFunctionArg.getTypeHint(argument);
			final trimmed = typeHint == null ? "" : StringTools.trim(typeHint);
			final constant = buildConstantType(trimmed);
			if (trimmed.length == 0 || isExprType(trimmed))
				out.push(SyntaxParameter);
			else if (constant != null)
				out.push(ConstantParameter(constant));
			else
				throw label + " must be declared haxe.macro.Expr, String, Int, Float, Bool, or Null<...>; other build parameter types are not supported yet";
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

	/** The basic constant type a parameter declares (`String`, `Int`, `Float`, `Bool`), or `null`. */
	public static function constantType(typeHint:Null<String>):Null<String> {
		final text = typeHint == null ? "" : StringTools.trim(typeHint);
		return switch text {
			case "String" | "Int" | "Float" | "Bool": text;
			case _: null;
		};
	}

	/** Basic or nullable constant type for build-macro parameters (`String`/`Int`/`Float`/`Bool` or `Null<...>`). */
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
			case _: throw "no constant decoder for parameter type " + type;
		};
	}

	static function isExprType(typeHint:Null<String>):Bool {
		final text = typeHint == null ? "" : StringTools.trim(typeHint);
		return text == "Expr" || text == "haxe.macro.Expr" || text == "haxe.macro.Expr.Expr";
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

	static function unwrapNullHint(compact:String):String {
		if (StringTools.startsWith(compact, "Null<") && StringTools.endsWith(compact, ">"))
			return compact.substr(5, compact.length - 6);
		if (StringTools.startsWith(compact, "StdTypes.Null<") && StringTools.endsWith(compact, ">"))
			return compact.substr(14, compact.length - 15);
		return compact;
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

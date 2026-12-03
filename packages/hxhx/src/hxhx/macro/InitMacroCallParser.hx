package hxhx.macro;

import haxe.macro.Expr.ExprDef;
import hxhxmacrohost.NativeMacroModuleHostAbi;

/**
	Classification of one `--macro <expr>` or library initialization macro expression.

	`hxhx` runs built-in bring-up macros and bare constant `--macro` probes directly inside
	`MacroRuntimeSession.run`, while project initialization calls such as `--macro Macro.init()`
	or `--macro hxhxmacros.ArgsMacros.setArg("ok")` are compiled into a project-macro plugin and
	invoked through its generated init adapter (`Stage3OcamlMacroPluginEntry`).
**/
enum InitMacroCall {
	/** Built-in CLI macro, `include(...)`, or bare constant expression handled in-session. */
	Builtin(expr:String);

	/**
		A project static init-macro call `<pack.>Type.method(constArgs...)`.

		- `declarationKey` is the canonical `<owner>.<method>` key accepted by
		  `NativeMacroModuleHostAbi.requireDeclarationKey`.
		- `arguments` holds each call argument encoded as a `haxe.macro.Expr.ExprDef`
		  constant (`CString`, `CInt`, `CFloat`, or `CIdent("true" | "false")`).
	**/
	ProjectCall(declarationKey:String, arguments:Array<ExprDef>);

	/** A non-builtin `--macro` expression that cannot be lowered to a project init call yet. */
	Unsupported(reason:String);
}

/**
	Parses and classifies `--macro <expr>` initialization expressions using `HxParser`.

	Why
	- Before PR 5b (`haxe_ocaml-9sj5p.7`), `InProcMacroSession.run` matched a hardcoded table of
	  fixture strings (`InProcGeneratedEntrypoints`) and silently returned `"ran:" + expr` for
	  every other call.
	- To execute real user `--macro` initialization functions such as `Macro.init()` (Gate 1 Lite)
	  or `ArgsMacros.setArg("hello")` through the native project-macro plugin, the driver must
	  separate built-in CLI forms from real project static calls and extract the canonical
	  declaration key plus constant arguments using the real Haxe-authored parser.

	What
	- Built-in expressions (`BuiltinMacros.*`, `hxhxmacrohost.BuiltinMacros.*`, `nullSafety(...)`,
	  `Validator.register(...)`, `include(...)`) and bare constant literals (such as `--macro 0`)
	  classify as `Builtin`.
	- Static calls `<pack.>Type.method(arg0, ...)` whose key satisfies
	  `NativeMacroModuleHostAbi.requireDeclarationKey` and whose arguments are `String`, `Int`,
	  `Float`, or `Bool` constants classify as `ProjectCall`.
	- Malformed syntax, non-call expressions, invalid target keys, or unsupported argument shapes
	  classify as `Unsupported` with a specific explanation instead of silently succeeding.
**/
class InitMacroCallParser {
	/**
		Classify one raw `--macro` expression string.

		Example inputs:
		- `"BuiltinMacros.smoke()"` -> `Builtin("BuiltinMacros.smoke()")`
		- `"include(\"Extra\")"` -> `Builtin("include(\"Extra\")")`
		- `"0"` -> `Builtin("0")`
		- `"Macro.init()"` -> `ProjectCall("Macro.init", [])`
		- `"hxhxmacros.ArgsMacros.setArg(\"ok\")"` -> `ProjectCall("hxhxmacros.ArgsMacros.setArg", [EConst(CString("ok", DoubleQuotes))])`
	**/
	public static function parse(rawExpr:String):InitMacroCall {
		final trimmed = StringTools.trim(rawExpr == null ? "" : rawExpr);
		if (trimmed.length == 0)
			return Unsupported("empty --macro expression");
		if (isBuiltinCliForm(trimmed))
			return Builtin(trimmed);

		final parsed = try {
			HxParser.parseCompleteExprText(trimmed, false);
		} catch (error:HxParseError) {
			return Unsupported("invalid --macro expression `" + trimmed + "`: " + error.message);
		} catch (error:String) {
			return Unsupported("invalid --macro expression `" + trimmed + "`: " + error);
		} catch (error:haxe.Exception) {
			return Unsupported("invalid --macro expression `" + trimmed + "`: " + error.message);
		};

		final expr = unwrapParens(parsed);
		if (isBareConstant(expr))
			return Builtin(trimmed);

		return switch (expr) {
			case ECall(callee, args):
				switch (unwrapParens(callee)) {
					case EIdent("include"):
						if (args.length == 1) {
							switch (unwrapParens(args[0])) {
								case EString(value) if (StringTools.trim(value).length > 0):
									return Builtin(trimmed);
								case _:
							}
						}
						return Unsupported("unsupported --macro include(...) call `" + trimmed + "`; expected `include(\"pack.Mod\")`");
					case _:
				}
				final key = flattenCalleePath(unwrapParens(callee));
				if (key == null) {
					Unsupported("unsupported --macro callee in `" + trimmed + "`; expected `<pack.>Type.method(...)`");
				} else {
					try {
						NativeMacroModuleHostAbi.requireDeclarationKey(key, "init macro");
					} catch (error:String) {
						return Unsupported("unsupported --macro target `" + key + "`: " + error);
					}
					final encodedArgs = new Array<ExprDef>();
					for (index in 0...args.length) {
						switch (encodeConstantArgument(args[index])) {
							case ConstantValue(def):
								encodedArgs.push(def);
							case ConstantUnsupported(detail):
								return Unsupported("--macro " + key + ": argument " + index + " " + detail);
						}
					}
					ProjectCall(key, encodedArgs);
				}
			case _:
				Unsupported("unsupported --macro expression `" + trimmed + "`; expected a static call `<pack.>Type.method(...)`");
		};
	}

	/** Return the canonical `<pack.>Type` owner path for a validated declaration key `<pack.>Type.method`. */
	public static function ownerTypePath(declarationKey:String):String {
		final dot = declarationKey.lastIndexOf(".");
		return dot <= 0 ? "" : declarationKey.substr(0, dot);
	}

	/**
		Check whether a project init macro owner's `.hx` source file exists on any of `macroClassPaths`.

		This avoids invoking the plugin compiler when a legacy test passes a fixture call without
		adding its source classpath (removed once all fixtures pass explicit classpaths in PR 5c).
	**/
	public static function ownerExistsOnClassPaths(declarationKey:String, macroClassPaths:Array<String>):Bool {
		final owner = ownerTypePath(declarationKey);
		if (owner.length == 0 || macroClassPaths == null)
			return false;
		final relativeHx = owner.split(".").join("/") + ".hx";
		for (cp in macroClassPaths) {
			if (cp == null || cp.length == 0)
				continue;
			final candidate = haxe.io.Path.join([cp, relativeHx]);
			if (sys.FileSystem.exists(candidate) && !sys.FileSystem.isDirectory(candidate))
				return true;
		}
		return false;
	}

	static function isBuiltinCliForm(trimmed:String):Bool {
		return Stage3MacroHostSupport.isBuiltinMacroExpr(trimmed);
	}

	static function unwrapParens(expr:HxExpr):HxExpr {
		var cur = expr;
		while (cur != null) {
			switch (cur) {
				case EParenthesized(inner, _):
					cur = inner;
				case _:
					return cur;
			}
		}
		return cur;
	}

	static function isBareConstant(expr:HxExpr):Bool {
		return switch (expr) {
			case EInt(_) | EFloat(_) | EBool(_) | EString(_) | ENull:
				true;
			case EUnop(Negate, Prefix, EInt(_) | EFloat(_)):
				true;
			case _:
				false;
		};
	}

	static function flattenCalleePath(expr:HxExpr):Null<String> {
		final parts = new Array<String>();
		var cur:Null<HxExpr> = expr;
		while (cur != null) {
			switch (cur) {
				case EIdent(name):
					parts.push(name);
					cur = null;
				case EField(owner, field):
					parts.push(field);
					cur = owner;
				case _:
					return null;
			}
		}
		if (parts.length < 2)
			return null;
		parts.reverse();
		return parts.join(".");
	}

	static function encodeConstantArgument(expr:HxExpr):InitConstantResult {
		return switch (unwrapParens(expr)) {
			case EString(value):
				ConstantValue(EConst(CString(value, DoubleQuotes)));
			case EInt(value):
				ConstantValue(EConst(CInt(Std.string(value), null)));
			case EFloat(value):
				ConstantValue(EConst(CFloat(Std.string(value), null)));
			case EBool(value):
				ConstantValue(EConst(CIdent(value ? "true" : "false")));
			case EUnop(Negate, Prefix, EInt(value)):
				ConstantValue(EConst(CInt(Std.string(-value), null)));
			case EUnop(Negate, Prefix, EFloat(value)):
				ConstantValue(EConst(CFloat(Std.string(-value), null)));
			case ENull:
				ConstantUnsupported("receives null; only String, Int, Float, and Bool constant arguments are supported yet");
			case EArrayDecl(_):
				ConstantUnsupported("receives an array literal; only String, Int, Float, and Bool constant arguments are supported yet");
			case EAnon(_, _):
				ConstantUnsupported("receives an object literal; only String, Int, Float, and Bool constant arguments are supported yet");
			case _:
				ConstantUnsupported("is not a supported constant value (String, Int, Float, or Bool)");
		};
	}
}

private enum InitConstantResult {
	ConstantValue(def:ExprDef);
	ConstantUnsupported(detail:String);
}

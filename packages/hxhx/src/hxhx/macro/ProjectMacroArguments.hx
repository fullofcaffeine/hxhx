package hxhx.macro;

import backend.ocaml.Stage3OcamlMacroPluginEntry;
import backend.ocaml.Stage3OcamlMacroPluginEntry.MacroPluginParameter;
import haxe.macro.Expr;
import haxe.macro.Expr.ExprDef;
import haxe.macro.Expr.ObjectField;
import hxhxmacrohost.MacroDeclarationPlugin;

/** One call argument as the plugin receives it. */
enum ProjectMacroArgument {
	/** The authored syntax of an `Expr` parameter; the session exports it with its position. */
	Syntax(expression:HxExpr);

	/**
		Trailing variadic syntax arguments (`Array<Expr>` or `...e:Expr` / `Rest<Expr>`), packed by
		the session into a single `EArrayDecl([...])` wire expression so `MacroSyntaxWire` stays
		100% backwards-compatible.
	**/
	SyntaxArray(expressions:Array<HxExpr>);

	/** The checked constant of a constant-value parameter (or an omitted optional sentinel). */
	Constant(value:ExprDef);
}

/**
	Match the arguments of one selected project macro call to the macro's parameters.

	Why
	- Upstream Haxe 4.3.7 passes an argument as syntax when its parameter unifies with
	  `haxe.macro.Expr` (or trailing `Array<Expr>` / `Rest<Expr>`). For any other parameter the
	  argument must be a constant, which the macro receives as a value
	  (`src/typing/macroContext.ml`, `type_macro`, lines 723-797).
	- A wrong argument is a compile error at the call, never an ordinary call, so the compiler checks
	  it before it records or sends the call.

	What (the upstream rule, for the parameter shapes hxhx supports)
	- A constant is a `String`, `Int`, `Float`, `Bool`, `null`, homogeneous `Array<...>` constant,
	  or anonymous object constant, optionally in parentheses (`Texpr.type_constant_value`). `-1` is
	  a constant because the upstream parser folds the sign into the literal; `-(1)` is not.
	- The constant's type must unify with the parameter type; an `Int` constant may fill a `Float`
	  parameter (including inside `Array<Float>`), an empty `[]` fills any `Array<T>`, and `Dynamic`
	  / `Any` accept any recursive constant value. Otherwise upstream reports
	  `<Constant type> should be <Parameter type>`.
	- An argument that is not a constant is typed as `haxe.macro.Expr` for unification
	  (`macroContext.ml` line 766). For concrete constant parameter types (`Int`, `String`, `Array<T>`,
	  `{}`), `haxe.macro.Expr` does not unify with the parameter type so upstream reports
	  `haxe.macro.Expr should be <Parameter type>`. For `Any` (and `Null<Any>`), `haxe.macro.Expr`
	  unifies via `Any.__promote`, so upstream accepts the call and passes `null` at runtime (for
	  example `mm(obj)` where `obj:Dynamic` and `static macro function mm(any:Any)` in upstream
	  `Issue10960`). Constant literals passed to `Any` (such as `42` or `[1, "two"]`) still arrive
	  as their constant values.
	- Type errors add `... For function argument '<name>'` (`src/typing/callUnification.ml` line 14).
	- Trailing `Array<Expr>` and `...args:Expr` / `Rest<Expr>` collect all remaining call arguments
	  without unpacking an array literal (`testRest(1, [2, 3])` receives `[[2, 3]]`, and
	  `testRest(1)` receives `[]`).
	- Omitted optional `Expr` parameters pass `EConst(CIdent("null"))` (matching upstream `?e:Expr`
	  / `e:Expr = null`), or `OMITTED_DEFAULT_SENTINEL` when the declaration has a non-null default
	  expression so the plugin adapter forwards `null` into Stage3's default prelude.
	- Omitted optional constant parameters pass `EConst(CIdent("null"))`.
	- A missing required argument reports `Not enough arguments, expected <name>:<Type>, ...` (an
	  `Expr` parameter prints as `Dynamic`) and an extra one `Too many arguments`.
**/
class ProjectMacroArguments {
	/** The arguments for declaration `key` in call order, or throws the upstream-worded error. */
	public static function bind(key:String, declaration:HxFunctionDecl, authored:Array<HxExpr>, filePath:String):Array<ProjectMacroArgument> {
		return bindParameters(key, declaration, Stage3OcamlMacroPluginEntry.parameters(key, declaration), authored, filePath, "expression macro ");
	}

	/** The arguments for `@:build` / `@:autoBuild` declaration `key`, allowing `Null<...>` and optional constant arguments. */
	public static function bindBuild(key:String, declaration:HxFunctionDecl, authored:Array<HxExpr>, filePath:String):Array<ProjectMacroArgument> {
		return bindParameters(key, declaration, Stage3OcamlMacroPluginEntry.buildParameters(key, declaration), authored, filePath, "build macro ");
	}

	/** The arguments for `@:genericBuild` declaration `key`, allowing `Null<...>` constant arguments. */
	public static function bindGenericBuild(key:String, declaration:HxFunctionDecl, authored:Array<HxExpr>, filePath:String):Array<ProjectMacroArgument> {
		return bindParameters(key, declaration, Stage3OcamlMacroPluginEntry.genericBuildParameters(key, declaration), authored, filePath,
			"genericBuild macro ");
	}

	static function bindParameters(key:String, declaration:HxFunctionDecl, parameters:Array<MacroPluginParameter>, authored:Array<HxExpr>, filePath:String,
			kindPrefix:String):Array<ProjectMacroArgument> {
		final names = [
			for (argument in HxFunctionDecl.getArgs(declaration))
				HxFunctionArg.getName(argument)
		];
		// Upstream unifies an `Expr` parameter as `Dynamic` (`macroContext.ml` line 732), so its messages print it so.
		final types = [
			for (parameter in parameters)
				switch parameter {
					case SyntaxParameter(_, _):
						"Dynamic";
					case SyntaxArrayRestParameter:
						"Array<haxe.macro.Expr>";
					case SyntaxRestParameter:
						"haxe.Rest<haxe.macro.Expr>";
					case ConstantParameter(type, _):
						type;
				}
		];
		final hasTrailingRest = parameters.length > 0 && switch parameters[parameters.length - 1] {
			case SyntaxArrayRestParameter | SyntaxRestParameter: true;
			case _: false;
		};
		final fixedCount = hasTrailingRest ? parameters.length - 1 : parameters.length;
		var requiredCount = 0;
		for (index in 0...fixedCount)
			if (!isOptionalParameter(parameters[index]))
				requiredCount = index + 1;
		final prefix = filePath + ": " + kindPrefix + key + ": ";
		if (authored.length < requiredCount) {
			final missing = [
				for (index in authored.length...requiredCount)
					names[index] + ":" + types[index]
			];
			throw prefix + "Not enough arguments, expected " + missing.join(", ");
		}
		if (!hasTrailingRest && authored.length > parameters.length)
			throw prefix + "Too many arguments";
		final constantPos:Position = {file: filePath, min: 0, max: 0};
		final out = new Array<ProjectMacroArgument>();
		for (index in 0...parameters.length) {
			switch parameters[index] {
				case SyntaxArrayRestParameter | SyntaxRestParameter:
					final tail = index < authored.length ? authored.slice(index) : [];
					out.push(SyntaxArray(tail));
				case SyntaxParameter(_, hasNonNullDefault):
					if (index >= authored.length) {
						final sentinel = hasNonNullDefault ? MacroDeclarationPlugin.OMITTED_DEFAULT_SENTINEL : "null";
						out.push(Constant(EConst(CIdent(sentinel))));
					} else {
						out.push(Syntax(authored[index]));
					}
				case ConstantParameter(type, _):
					if (index >= authored.length)
						out.push(Constant(EConst(CIdent("null"))));
					else
						out.push(Constant(bindConstant(authored[index], type, filePath, prefix, names[index], constantPos)));
			}
		}
		return out;
	}

	static function isOptionalParameter(parameter:MacroPluginParameter):Bool {
		return switch parameter {
			case SyntaxParameter(optional, _): optional;
			case SyntaxArrayRestParameter | SyntaxRestParameter: true;
			case ConstantParameter(_, optional): optional;
		};
	}

	static function bindConstant(expression:HxExpr, type:String, filePath:String, prefix:String, name:String, constantPos:Position):ExprDef {
		final isNullable = StringTools.startsWith(type, "Null<") && StringTools.endsWith(type, ">");
		final baseType = isNullable ? type.substr(5, type.length - 6) : type;
		final mismatch = (found:String) -> prefix + found + " should be " + type + "\n" + filePath + ": ... For function argument '" + name + "'";
		final unwrapped = unwrapParens(expression);
		if (baseType == "Dynamic" || baseType == "Any") {
			final dynamicDef = dynamicConstantDef(unwrapped, constantPos);
			if (dynamicDef == null) {
				// Upstream Haxe 4.3.7 types non-constant arguments as `haxe.macro.Expr` and checks
				// unification against the parameter type. Because `haxe.macro.Expr` unifies with
				// `Any` via `Any.__promote`, non-constant expressions (such as a local variable
				// `obj`, an array containing a variable, or a call) are accepted and passed as `null`.
				if (baseType == "Any")
					return EConst(CIdent("null"));
				throw mismatch("haxe.macro.Expr");
			}
			return dynamicDef;
		}
		if (baseType == "{}") {
			if (unwrapped.match(ENull)) {
				if (isNullable)
					return EConst(CIdent("null"));
				throw prefix + "function argument '" + name + "' receives null; expected " + type;
			}
			switch unwrapped {
				case EAnon(fields, values):
					final objDef = objectConstantDef(fields, values, constantPos);
					if (objDef == null)
						throw mismatch("haxe.macro.Expr");
					return objDef;
				case ESourceGroup(children, _) if (children.length == 0):
					return EObjectDecl([]);
				case _:
					final other = describeNonMatchingConstant(unwrapped);
					throw mismatch(other == null ? "haxe.macro.Expr" : other);
			}
		}
		if (StringTools.startsWith(baseType, "Array<") && StringTools.endsWith(baseType, ">")) {
			final elementType = baseType.substr(6, baseType.length - 7);
			if (unwrapped.match(ENull)) {
				if (isNullable)
					return EConst(CIdent("null"));
				throw prefix + "function argument '" + name + "' receives null; expected " + type;
			}
			switch unwrapped {
				case EArrayDecl(values):
					final outElements = new Array<Expr>();
					for (entry in values) {
						switch scalarConstant(entry) {
							case null:
								final entryKind = describeNonMatchingConstant(unwrapParens(entry));
								throw mismatch(entryKind == null ? "haxe.macro.Expr" : "Array<" + entryKind + ">");
							case Value(found, def):
								if (found != elementType && !(found == "Int" && elementType == "Float"))
									throw mismatch("Array<" + found + ">");
								outElements.push({expr: def, pos: constantPos});
						}
					}
					return EArrayDecl(outElements);
				case _:
					final other = describeNonMatchingConstant(unwrapped);
					throw mismatch(other == null ? "haxe.macro.Expr" : other);
			}
		}
		return switch scalarConstant(unwrapped) {
			case null:
				if (unwrapped.match(ENull)) {
					if (isNullable)
						EConst(CIdent("null"));
					else
						throw prefix + "function argument '" + name + "' receives null; null is only accepted for Null<" + baseType + ">";
				} else {
					final other = describeNonMatchingConstant(unwrapped);
					throw mismatch(other == null ? "haxe.macro.Expr" : other);
				}
			case Value(found, _) if (found != baseType && !(found == "Int" && baseType == "Float")):
				throw mismatch(found);
			case Value(_, value):
				value;
		};
	}

	static function unwrapParens(expression:HxExpr):HxExpr {
		var current = expression;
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

	/** Convert a scalar constant (`String`, `Int`, `Float`, `Bool`, unary `-Int`/`-Float`), or `null`. */
	static function scalarConstant(expression:HxExpr):Null<ScalarConstant> {
		return switch unwrapParens(expression) {
			case EString(value): Value("String", EConst(CString(value, DoubleQuotes)));
			case EInt(value): Value("Int", EConst(CInt(Std.string(value), null)));
			case EFloat(value): Value("Float", EConst(CFloat(Std.string(value), null)));
			case EBool(value): Value("Bool", EConst(CIdent(value ? "true" : "false")));
			case EUnop(Negate, Prefix, EInt(value)): Value("Int", EConst(CInt(Std.string(-value), null)));
			case EUnop(Negate, Prefix, EFloat(value)): Value("Float", EConst(CFloat(Std.string(-value), null)));
			case _: null;
		};
	}

	/** Recursively convert any constant literal (`null`, scalars, arrays, anonymous objects) for `Dynamic`/`Any`. */
	static function dynamicConstantDef(expression:HxExpr, constantPos:Position):Null<ExprDef> {
		final unwrapped = unwrapParens(expression);
		if (unwrapped == null)
			return null;
		final scalar = scalarConstant(unwrapped);
		if (scalar != null)
			return switch scalar {
				case Value(_, def): def;
			};
		return switch unwrapped {
			case ENull:
				EConst(CIdent("null"));
			case EArrayDecl(values):
				final out = new Array<Expr>();
				for (entry in values) {
					final def = dynamicConstantDef(entry, constantPos);
					if (def == null)
						return null;
					out.push({expr: def, pos: constantPos});
				}
				EArrayDecl(out);
			case EAnon(fields, values):
				objectConstantDef(fields, values, constantPos);
			case ESourceGroup(children, _) if (children.length == 0):
				EObjectDecl([]);
			case _:
				null;
		};
	}

	static function objectConstantDef(fields:Array<String>, values:Array<HxExpr>, constantPos:Position):Null<ExprDef> {
		if (fields == null || values == null || fields.length != values.length)
			return null;
		final out = new Array<ObjectField>();
		for (index in 0...fields.length) {
			final def = dynamicConstantDef(values[index], constantPos);
			if (def == null)
				return null;
			out.push({field: fields[index], expr: {expr: def, pos: constantPos}, quotes: Unquoted});
		}
		return EObjectDecl(out);
	}

	/** Best-effort type label for a constant expression that does not match the target parameter type. */
	static function describeNonMatchingConstant(expression:HxExpr):Null<String> {
		final scalar = scalarConstant(expression);
		if (scalar != null)
			return switch scalar {
				case Value(found, _): found;
			};
		return switch expression {
			case ENull: "Null<Unknown>";
			case EArrayDecl(values):
				for (entry in values)
					if (dynamicConstantDef(entry, {file: "", min: 0, max: 0}) == null)
						return null;
				"Array<Dynamic>";
			case EAnon(fields, values):
				objectConstantDef(fields, values, {file: "", min: 0, max: 0}) == null ? null : "{}";
			case ESourceGroup(children, _) if (children.length == 0):
				"{}";
			case _:
				null;
		};
	}
}

/** A checked scalar constant call argument: its Haxe type and wire `ExprDef`. */
private enum ScalarConstant {
	Value(type:String, value:ExprDef);
}

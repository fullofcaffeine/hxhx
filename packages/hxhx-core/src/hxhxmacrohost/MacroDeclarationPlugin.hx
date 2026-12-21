package hxhxmacrohost;

import haxe.macro.Expr;

/**
	Plugin-side entry for project expression macros.

	A project macro plugin is an OCaml library that hxhx's Stage3 emitter builds from the
	project's macro classes. Compile it with this class as `-main` and name the macro
	declarations to expose:

	```
	hxhx --hxhx-stage3 --hxhx-no-run -cp <hxhx-core>/src -cp src \
	  -main hxhxmacrohost.MacroDeclarationPlugin \
	  -D ocaml_dune_layout=plugin \
	  -D ocaml_plugin_register_macro=<plugin id> \
	  -D ocaml_plugin_macro_declarations=Identity.preserve
	```

	For each declaration the emitter generates a typed adapter `Array<Expr> -> Expr` that calls
	the real macro method (decoding constant, optional/default, and variadic syntax parameters
	through `stringArgument`, `intArgument`, `nullable*Argument`, `exprArrayArgument`,
	`exprRestArgument`, `objectArgument`, `dynamicArgument`, etc.), and registers it under the
	declaration key with
	`HxHxMacroModuleHost.register_macro_declaration`. When the compiler calls the registration, the
	adapter runs through `invoke`: decode the arguments, check their count, run the macro, and
	encode its result. Any exception thrown by the macro becomes a failure payload, which the
	compiler reports at the macro call instead of crashing the compiler process. A
	`MacroContextAbort` (`haxe.macro.Context.error`) also carries its position, and the compiler
	reports the message there.
**/
class MacroDeclarationPlugin {
	/** Reserved declaration key registered by `-D ocaml_plugin_hook_runner=1` to run registered compiler hooks. */
	public static inline final HOOK_DISPATCH_KEY:String = "hxhxmacrohost.MacroDeclarationPlugin.dispatchHook";

	/**
		Wire sentinel sent for an omitted optional syntax parameter with a non-null default
		(`e:Expr = macro 42`). Decoded to `null` by `optionalSyntaxDefaultArgument` so Stage3's
		default-parameter entry evaluates the macro's authored default expression.
	**/
	public static inline final OMITTED_DEFAULT_SENTINEL:String = "__hxhx_macro_omitted_default";

	/** The plugin's load-time entry; registration happens in the generated entry module. */
	public static function main():Void {}

	/**
		A target method may share a module with the macro it calls. In the plugin that call
		can never produce a value. Fail only if macro execution actually reaches it, as in
		Haxe 4.3.7. The result type lets the surrounding method keep its own contract.
	**/
	public static function rejectNestedMacro<T>(declaration:String):T {
		throw "macro-in-macro: macro code cannot call " + declaration;
	}

	/** Run one generated adapter on an encoded argument payload and encode its outcome. */
	public static function invoke(payload:String, arity:Int, adapter:Array<Expr>->Expr):String {
		try {
			final arguments:Array<Expr> = MacroSyntaxWire.decodeArguments(payload);
			if (arguments.length != arity)
				return MacroSyntaxWire.encodeFailure("expected " + arity + " macro arguments, received " + arguments.length);
			final result:Expr = adapter(arguments);
			if (result == null)
				return MacroSyntaxWire.encodeFailure("the macro returned null instead of an expression");
			return MacroSyntaxWire.encodeResult(result);
		} catch (abort:MacroContextAbort) {
			// `Context.error` (or a Context request the compiler rejected): report at its position.
			return MacroSyntaxWire.encodeFailure(abort.message, abort.position);
		} catch (error:haxe.macro.Expr.Error) {
			// A typing error the macro did not catch (`Context.typeof`): upstream reports it at its position.
			return MacroSyntaxWire.encodeFailure(error.message, error.pos);
		} catch (error:String) {
			return MacroSyntaxWire.encodeFailure(error);
		} catch (error:haxe.Exception) {
			return MacroSyntaxWire.encodeFailure(error.message);
		}
	}

	/** Run one generated `--macro` init adapter whose result is `Void` (encodes `"ok"` on success). */
	public static function invokeInit(payload:String, arity:Int, adapter:Array<Expr>->Void):String {
		try {
			final arguments:Array<Expr> = MacroSyntaxWire.decodeArguments(payload);
			if (arguments.length != arity)
				return MacroSyntaxWire.encodeFailure("expected " + arity + " init macro arguments, received " + arguments.length);
			adapter(arguments);
			return MacroSyntaxWire.encodeInitResult("ok");
		} catch (abort:MacroContextAbort) {
			return MacroSyntaxWire.encodeFailure(abort.message, abort.position);
		} catch (error:haxe.macro.Expr.Error) {
			return MacroSyntaxWire.encodeFailure(error.message, error.pos);
		} catch (error:String) {
			return MacroSyntaxWire.encodeFailure(error);
		} catch (error:haxe.Exception) {
			return MacroSyntaxWire.encodeFailure(error.message);
		}
	}

	/** Run one generated `--macro` init adapter whose result is `String`. */
	public static function invokeInitString(payload:String, arity:Int, adapter:Array<Expr>->String):String {
		try {
			final arguments:Array<Expr> = MacroSyntaxWire.decodeArguments(payload);
			if (arguments.length != arity)
				return MacroSyntaxWire.encodeFailure("expected " + arity + " init macro arguments, received " + arguments.length);
			final result = adapter(arguments);
			return MacroSyntaxWire.encodeInitResult(result == null ? "" : result);
		} catch (abort:MacroContextAbort) {
			return MacroSyntaxWire.encodeFailure(abort.message, abort.position);
		} catch (error:haxe.macro.Expr.Error) {
			return MacroSyntaxWire.encodeFailure(error.message, error.pos);
		} catch (error:String) {
			return MacroSyntaxWire.encodeFailure(error);
		} catch (error:haxe.Exception) {
			return MacroSyntaxWire.encodeFailure(error.message);
		}
	}

	/**
		Run one generated `@:build` / `@:autoBuild` adapter on an encoded argument payload and
		encode its `Null<Array<Field>>` outcome (`null` means keep fields unchanged).
	**/
	public static function invokeBuild(payload:String, arity:Int, adapter:Array<Expr>->Null<Array<Field>>):String {
		try {
			final arguments:Array<Expr> = MacroSyntaxWire.decodeArguments(payload);
			if (arguments.length != arity)
				return MacroSyntaxWire.encodeFailure("expected " + arity + " build macro arguments, received " + arguments.length);
			final result:Null<Array<Field>> = adapter(arguments);
			return MacroSyntaxWire.encodeBuildResult(result);
		} catch (abort:MacroContextAbort) {
			return MacroSyntaxWire.encodeFailure(abort.message, abort.position);
		} catch (error:haxe.macro.Expr.Error) {
			return MacroSyntaxWire.encodeFailure(error.message, error.pos);
		} catch (error:String) {
			return MacroSyntaxWire.encodeFailure(error);
		} catch (error:haxe.Exception) {
			return MacroSyntaxWire.encodeFailure(error.message);
		}
	}

	/**
		Run one generated `@:genericBuild` adapter on an encoded argument payload and encode its
		`Null<ComplexType>` outcome (`null` produces a fresh monomorph at type-use sites).
	**/
	public static function invokeGenericBuild(payload:String, arity:Int, adapter:Array<Expr>->Null<ComplexType>):String {
		try {
			final arguments:Array<Expr> = MacroSyntaxWire.decodeArguments(payload);
			if (arguments.length != arity)
				return MacroSyntaxWire.encodeFailure("expected " + arity + " genericBuild macro arguments, received " + arguments.length);
			final result:Null<ComplexType> = adapter(arguments);
			return MacroSyntaxWire.encodeGenericBuildResult(result);
		} catch (abort:MacroContextAbort) {
			return MacroSyntaxWire.encodeFailure(abort.message, abort.position);
		} catch (error:haxe.macro.Expr.Error) {
			return MacroSyntaxWire.encodeFailure(error.message, error.pos);
		} catch (error:String) {
			return MacroSyntaxWire.encodeFailure(error);
		} catch (error:haxe.Exception) {
			return MacroSyntaxWire.encodeFailure(error.message);
		}
	}

	/** Run one registered compiler hook (`kind`, `id`) via the plugin's `haxe.macro.Context.__runHook`. */
	public static function dispatchHook(payload:String, runner:(kind:String, id:Int) -> Void):String {
		try {
			final call = MacroSyntaxWire.decodeHookCall(payload);
			runner(call.kind, call.id);
			return MacroSyntaxWire.encodeInitResult("ok");
		} catch (abort:MacroContextAbort) {
			return MacroSyntaxWire.encodeFailure(abort.message, abort.position);
		} catch (error:haxe.macro.Expr.Error) {
			return MacroSyntaxWire.encodeFailure(error.message, error.pos);
		} catch (error:String) {
			return MacroSyntaxWire.encodeFailure(error);
		} catch (error:haxe.Exception) {
			return MacroSyntaxWire.encodeFailure(error.message);
		}
	}

	/*
		Constant arguments. A generated adapter passes a `String`, `Int`, `Float`, or `Bool`
		parameter through one of these functions. The compiler checked the call argument against
		the parameter type before it sent the call, and sent the constant as `EConst`; any other
		shape here means the payload does not match the declaration, so it fails the call.
		Each switch has one level, because the Stage3 emitter does not keep nested pattern
		decisions yet (haxe_ocaml-yhvzj).
	 */
	/** The value of a checked `String` constant argument. */
	public static function stringArgument(argument:Expr):String {
		switch constantOf(argument, "String") {
			case CString(value, _):
				return value;
			case _:
				throw unexpectedConstant("String");
		}
	}

	/** The value of a checked `Int` constant argument (decimal text). */
	public static function intArgument(argument:Expr):Int {
		switch constantOf(argument, "Int") {
			case CInt(value, _):
				final parsed = Std.parseInt(value);
				if (parsed == null)
					throw unexpectedConstant("Int");
				return parsed;
			case _:
				throw unexpectedConstant("Int");
		}
	}

	/** The value of a checked `Float` constant argument; an `Int` constant is accepted, as upstream unifies Int with Float. */
	public static function floatArgument(argument:Expr):Float {
		switch constantOf(argument, "Float") {
			case CFloat(value, _):
				return Std.parseFloat(value);
			case CInt(value, _):
				return Std.parseFloat(value);
			case _:
				throw unexpectedConstant("Float");
		}
	}

	/** The value of a checked `Bool` constant argument (`true` or `false`). */
	public static function boolArgument(argument:Expr):Bool {
		switch constantOf(argument, "Bool") {
			case CIdent(value):
				if (value == "true")
					return true;
				if (value == "false")
					return false;
				throw unexpectedConstant("Bool");
			case _:
				throw unexpectedConstant("Bool");
		}
	}

	/** The value of a checked `Null<String>` constant argument (`null` or string literal). */
	public static function nullableStringArgument(argument:Expr):Null<String> {
		switch constantOf(argument, "Null<String>") {
			case CIdent(value):
				if (value == "null")
					return null;
				throw unexpectedConstant("Null<String>");
			case CString(value, _):
				return value;
			case _:
				throw unexpectedConstant("Null<String>");
		}
	}

	/** The value of a checked `Null<Int>` constant argument (`null` or integer literal). */
	public static function nullableIntArgument(argument:Expr):Null<Int> {
		switch constantOf(argument, "Null<Int>") {
			case CIdent(value):
				if (value == "null")
					return null;
				throw unexpectedConstant("Null<Int>");
			case CInt(value, _):
				final parsed = Std.parseInt(value);
				if (parsed == null)
					throw unexpectedConstant("Null<Int>");
				return parsed;
			case _:
				throw unexpectedConstant("Null<Int>");
		}
	}

	/** The value of a checked `Null<Float>` constant argument (`null`, `Float`, or `Int` literal). */
	public static function nullableFloatArgument(argument:Expr):Null<Float> {
		switch constantOf(argument, "Null<Float>") {
			case CIdent(value):
				if (value == "null")
					return null;
				throw unexpectedConstant("Null<Float>");
			case CFloat(value, _):
				return Std.parseFloat(value);
			case CInt(value, _):
				return Std.parseFloat(value);
			case _:
				throw unexpectedConstant("Null<Float>");
		}
	}

	/** The value of a checked `Null<Bool>` constant argument (`null`, `true`, or `false`). */
	public static function nullableBoolArgument(argument:Expr):Null<Bool> {
		switch constantOf(argument, "Null<Bool>") {
			case CIdent(value):
				if (value == "null")
					return null;
				if (value == "true")
					return true;
				if (value == "false")
					return false;
				throw unexpectedConstant("Null<Bool>");
			case _:
				throw unexpectedConstant("Null<Bool>");
		}
	}

	/**
		Decode an optional syntax parameter whose declaration has a non-null default expression.
		Returns `null` when the wire carried `OMITTED_DEFAULT_SENTINEL` so Stage3's default-entry
		prelude evaluates the macro's default; otherwise preserves the passed expression verbatim.
	**/
	public static function optionalSyntaxDefaultArgument(argument:Expr):Null<Expr> {
		if (argument == null)
			return null;
		switch argument.expr {
			case EConst(constant):
				switch constant {
					case CIdent(name):
						if (name == OMITTED_DEFAULT_SENTINEL) return null;
					case _:
				}
			case _:
		}
		return argument;
	}

	/** Unpack a trailing `Array<Expr>` syntax argument packed into one wire `EArrayDecl`. */
	public static function exprArrayArgument(argument:Expr):Array<Expr> {
		if (argument == null)
			throw unexpectedConstant("Array<Expr>");
		switch argument.expr {
			case EArrayDecl(values):
				return values == null ? [] : values.copy();
			case _:
				throw unexpectedConstant("Array<Expr>");
		}
	}

	/** Unpack a trailing `haxe.Rest<Expr>` syntax argument packed into one wire `EArrayDecl`. */
	public static function exprRestArgument(argument:Expr):haxe.Rest<Expr>
		return haxe.Rest.of(exprArrayArgument(argument));

	/** Decode a checked `Array<String>` constant argument. */
	public static function stringArrayArgument(argument:Expr):Array<String> {
		final values = arrayElements(argument, "Array<String>");
		final out = new Array<String>();
		for (entry in values)
			out.push(stringArgument(entry));
		return out;
	}

	/** Decode a checked `Null<Array<String>>` constant argument. */
	public static function nullableStringArrayArgument(argument:Expr):Null<Array<String>> {
		if (isNullLiteralExpr(argument))
			return null;
		return stringArrayArgument(argument);
	}

	/** Decode a checked `Array<Int>` constant argument. */
	public static function intArrayArgument(argument:Expr):Array<Int> {
		final values = arrayElements(argument, "Array<Int>");
		final out = new Array<Int>();
		for (entry in values)
			out.push(intArgument(entry));
		return out;
	}

	/** Decode a checked `Null<Array<Int>>` constant argument. */
	public static function nullableIntArrayArgument(argument:Expr):Null<Array<Int>> {
		if (isNullLiteralExpr(argument))
			return null;
		return intArrayArgument(argument);
	}

	/** Decode a checked `Array<Float>` constant argument (accepting `Int` elements). */
	public static function floatArrayArgument(argument:Expr):Array<Float> {
		final values = arrayElements(argument, "Array<Float>");
		final out = new Array<Float>();
		for (entry in values)
			out.push(floatArgument(entry));
		return out;
	}

	/** Decode a checked `Null<Array<Float>>` constant argument. */
	public static function nullableFloatArrayArgument(argument:Expr):Null<Array<Float>> {
		if (isNullLiteralExpr(argument))
			return null;
		return floatArrayArgument(argument);
	}

	/** Decode a checked `Array<Bool>` constant argument. */
	public static function boolArrayArgument(argument:Expr):Array<Bool> {
		final values = arrayElements(argument, "Array<Bool>");
		final out = new Array<Bool>();
		for (entry in values)
			out.push(boolArgument(entry));
		return out;
	}

	/** Decode a checked `Null<Array<Bool>>` constant argument. */
	public static function nullableBoolArrayArgument(argument:Expr):Null<Array<Bool>> {
		if (isNullLiteralExpr(argument))
			return null;
		return boolArrayArgument(argument);
	}

	/** Decode a checked `{}` anonymous-object constant argument. */
	public static function objectArgument(argument:Expr):{} {
		if (argument == null)
			throw unexpectedConstant("{}");
		switch argument.expr {
			case EObjectDecl(fields):
				final out:{} = {};
				if (fields != null) {
					for (entry in fields)
						Reflect.setField(out, entry.field, dynamicArgument(entry.expr));
				}
				return out;
			case _:
				throw unexpectedConstant("{}");
		}
	}

	/** Decode a checked `Null<{}>` anonymous-object constant argument. */
	public static function nullableObjectArgument(argument:Expr):Null<{}> {
		if (isNullLiteralExpr(argument))
			return null;
		return objectArgument(argument);
	}

	/**
		Decode a checked `Dynamic` constant argument recursively across `null`, scalars, arrays,
		and anonymous object literals.
	**/
	public static function dynamicArgument(argument:Expr):Dynamic {
		if (argument == null)
			throw unexpectedConstant("Dynamic");
		switch argument.expr {
			case EConst(constant):
				return decodeDynamicConstant(constant);
			case EUnop(op, postFix, inner):
				if (postFix || op != OpNeg || inner == null)
					throw unexpectedConstant("Dynamic");
				return decodeDynamicConstant(constantOf(argument, "Dynamic"));
			case EArrayDecl(values):
				final out:Array<Dynamic> = [];
				if (values != null) {
					for (entry in values)
						out.push(dynamicArgument(entry));
				}
				return out;
			case EObjectDecl(_):
				return objectArgument(argument);
			case _:
				throw unexpectedConstant("Dynamic");
		}
	}

	/** Decode a checked `Any` constant argument. */
	public static function anyArgument(argument:Expr):Any
		return dynamicArgument(argument);

	static function decodeDynamicConstant(constant:Constant):Dynamic {
		switch constant {
			case CString(value, _):
				return value;
			case CInt(value, _):
				final parsed = Std.parseInt(value);
				if (parsed == null)
					throw unexpectedConstant("Dynamic");
				return parsed;
			case CFloat(value, _):
				return Std.parseFloat(value);
			case CIdent(value):
				if (value == "null")
					return null;
				if (value == "true")
					return true;
				if (value == "false")
					return false;
				throw unexpectedConstant("Dynamic");
			case _:
				throw unexpectedConstant("Dynamic");
		}
	}

	static function isNullLiteralExpr(argument:Expr):Bool {
		if (argument == null)
			return false;
		switch argument.expr {
			case EConst(constant):
				switch constant {
					case CIdent(value):
						return value == "null";
					case _:
						return false;
				}
			case _:
				return false;
		}
	}

	static function arrayElements(argument:Expr, type:String):Array<Expr> {
		if (argument == null)
			throw unexpectedConstant(type);
		switch argument.expr {
			case EArrayDecl(values):
				return values == null ? [] : values;
			case _:
				throw unexpectedConstant(type);
		}
	}

	static function constantOf(argument:Expr, type:String):Constant {
		if (argument == null)
			throw unexpectedConstant(type);
		switch argument.expr {
			case EConst(constant):
				return constant;
			case EUnop(op, postFix, inner):
				if (postFix || op != OpNeg || inner == null)
					throw unexpectedConstant(type);
				switch inner.expr {
					case EConst(innerConst):
						switch innerConst {
							case CInt(value, suffix):
								return CInt("-" + value, suffix);
							case CFloat(value, suffix):
								return CFloat("-" + value, suffix);
							case _:
								throw unexpectedConstant(type);
						}
					case _:
						throw unexpectedConstant(type);
				}
			case _:
				throw unexpectedConstant(type);
		}
	}

	static function unexpectedConstant(type:String):String
		return "the call sent a " + type + " parameter something other than a " + type + " constant";
}

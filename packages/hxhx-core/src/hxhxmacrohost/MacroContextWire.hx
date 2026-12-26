package hxhxmacrohost;

import haxe.macro.Expr;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter;

/**
	Versioned requests from a plugin's `haxe.macro.Context` to the compiler, and their responses.

	Why
	- A project-macro plugin cannot type or parse source itself: the compiler owns defines,
	  positions, and the parser. hxhx's plugin `haxe.macro.Context` therefore sends one request
	  per service call through the native host (`HxHxMacroModuleHost.call_host`), and the
	  compiler answers it (`hxhx.macro.MacroContextHostServices`). Native code passes both
	  strings through unread.
	- Both sides compile this module, so the format has one owner. Expressions and positions
	  use the `MacroSyntaxWire` encoders.

	What
	- Request: the header line `hxhx-macro-context.v2`, the letter `C`, the message name, and its
	  arguments. Names in this version include `context.currentPos`, `context.getLocalImports`,
	  `context.getCallArguments`, `context.getLocalType`, `context.getExpectedType`,
	  `context.getBuildFields`, `context.defined` (name), `context.definedValue` (name),
	  `context.parse` (code, position), `context.parseInlineString` (code, position),
	  `context.defineModule` (module path, type definitions, optional imports, optional usings),
	  `context.defineType` (type definition, optional module dependency), `context.typeof` (expr),
	  `context.typeExpr` (expr), `context.resolveType` (complex type, position),
	  `context.getType` (name), `type.follow` (type, once), `type.followWithAbstracts` (type, once),
	  `type.unify` (t1, t2), `type.toString` (type), `type.toComplexType` (type), `type.refGet`
	  (handle), `type.metaAdd` (handle, name, params, pos), and `type.metaRemove` (handle, name).
	- Response: `R` and the value (nothing, a position, a Bool, an optional String, an expression,
	  an optional expression list, an import list, an optional build field list, or a type), or
	  `E`, an error kind, a message, and an optional position. The kinds are `error` (a compile
	  error at that position, as `Context.error`), `unsupported` (the compiler does not provide
	  this service yet), and `invalid` (a malformed request).
	- Decoders on the plugin side turn an `error` into `MacroContextAbort` and any other failure
	  into a String thrown from the macro.

	Plain functions instead of an enum: plugin code is compiled by the Stage3 emitter, which has
	no enum payload representation for the opaque macro `Position` (haxe_ocaml-fmiag).
**/
/** One compiler diagnostic message (`warning` or `info`) carried across `hxhx-macro-context.v2`. */
typedef MacroWireMessage = {
	final kind:String;
	final msg:String;
	final pos:Position;
}

class MacroContextWire {
	public static inline final VERSION:String = "hxhx-macro-context.v2";

	public static inline final CURRENT_POS:String = "context.currentPos";
	public static inline final GET_LOCAL_IMPORTS:String = "context.getLocalImports";
	public static inline final GET_CALL_ARGUMENTS:String = "context.getCallArguments";
	public static inline final GET_LOCAL_TYPE:String = "context.getLocalType";
	public static inline final GET_EXPECTED_TYPE:String = "context.getExpectedType";
	public static inline final GET_BUILD_FIELDS:String = "context.getBuildFields";
	public static inline final DEFINED:String = "context.defined";
	public static inline final DEFINED_VALUE:String = "context.definedValue";
	public static inline final WARNING:String = "context.warning";
	public static inline final INFO:String = "context.info";
	public static inline final GET_MESSAGES:String = "context.getMessages";
	public static inline final REPLACE_MESSAGES:String = "context.replaceMessages";
	public static inline final HOOK_TYPES:String = "context.hookTypes";
	public static inline final REGISTER_HOOK:String = "context.registerHook";
	public static inline final REGISTER_MODULE_DEPENDENCY:String = "context.registerModuleDependency";
	public static inline final PARSE:String = "context.parse";
	public static inline final PARSE_INLINE_STRING:String = "context.parseInlineString";
	public static inline final DEFINE_MODULE:String = "context.defineModule";
	public static inline final DEFINE_TYPE:String = "context.defineType";
	public static inline final TYPEOF:String = "context.typeof";
	public static inline final TYPE_EXPR:String = "context.typeExpr";
	public static inline final RESOLVE_TYPE:String = "context.resolveType";
	public static inline final GET_TYPE:String = "context.getType";
	public static inline final FOLLOW:String = "type.follow";
	public static inline final FOLLOW_WITH_ABSTRACTS:String = "type.followWithAbstracts";
	public static inline final MAKE_MONOMORPH:String = "context.makeMonomorph";
	public static inline final UNIFY:String = "type.unify";
	public static inline final TYPE_TO_STRING:String = "type.toString";
	public static inline final TO_COMPLEX_TYPE:String = "type.toComplexType";
	public static inline final COMPILER_DEFINE:String = "compiler.define";
	public static inline final COMPILER_ADD_CLASS_PATH:String = "compiler.addClassPath";
	public static inline final COMPILER_INCLUDE:String = "compiler.include";
	public static inline final COMPILER_ADD_GLOBAL_METADATA:String = "compiler.addGlobalMetadata";
	public static inline final COMPILER_EMIT_OCAML_MODULE:String = "compiler.emitOcamlModule";

	/** Legacy host wire names; native plugins convert `TypedExpr -> Expr` locally via `MacroTypedExprToExpr`. */
	public static inline final GET_TYPED_EXPR:String = "context.getTypedExpr";

	public static inline final STORE_TYPED_EXPR:String = "context.storeTypedExpr";
	public static inline final REF_GET:String = "type.refGet";
	public static inline final TYPE_META_ADD:String = "type.metaAdd";
	public static inline final TYPE_META_REMOVE:String = "type.metaRemove";
	public static inline final PUSH_IMPORTS:String = "context.pushImports";
	public static inline final POP_IMPORTS:String = "context.popImports";

	public static inline final ERROR:String = "error";
	public static inline final UNSUPPORTED:String = "unsupported";
	public static inline final INVALID:String = "invalid";

	// Requests (plugin side).

	public static function requestCurrentPos():String
		return request(CURRENT_POS).toString();

	public static function requestGetLocalImports():String
		return request(GET_LOCAL_IMPORTS).toString();

	public static function requestGetCallArguments():String
		return request(GET_CALL_ARGUMENTS).toString();

	public static function requestGetBuildFields():String
		return request(GET_BUILD_FIELDS).toString();

	/** Push additional `imports` and `usings` onto the compiler's active macro typing scope (`Context.withImports`). */
	public static function requestPushImports(imports:Array<String>, usings:Array<String>):String {
		final writer = request(PUSH_IMPORTS);
		writeStrings(writer, imports);
		writeStrings(writer, usings);
		return writer.toString();
	}

	/** Pop the most recent `Context.withImports` scope on the compiler host. */
	public static function requestPopImports():String
		return request(POP_IMPORTS).toString();

	public static function writeStrings(writer:MacroSyntaxWireWriter, values:Null<Array<String>>):Void {
		if (values == null) {
			writer.count(0);
			return;
		}
		writer.count(values.length);
		for (entry in values)
			writer.string(entry == null ? "" : entry);
	}

	public static function readStringsFrom(reader:MacroSyntaxWireReader):Array<String> {
		final total = reader.count();
		final out = new Array<String>();
		for (_ in 0...total)
			out.push(reader.string());
		return out;
	}

	public static function requestDefined(name:String):String {
		final writer = request(DEFINED);
		writer.string(name == null ? "" : name);
		return writer.toString();
	}

	public static function requestDefinedValue(name:String):String {
		final writer = request(DEFINED_VALUE);
		writer.string(name == null ? "" : name);
		return writer.toString();
	}

	public static function requestWarning(message:String, position:Position):String {
		final writer = request(WARNING);
		writer.string(message == null ? "" : message);
		writer.position(position);
		return writer.toString();
	}

	public static function requestInfo(message:String, position:Position):String {
		final writer = request(INFO);
		writer.string(message == null ? "" : message);
		writer.position(position);
		return writer.toString();
	}

	public static function requestRegisterModuleDependency(modulePath:String, externFile:String):String {
		final writer = request(REGISTER_MODULE_DEPENDENCY);
		writer.string(modulePath == null ? "" : modulePath);
		writer.string(externFile == null ? "" : externFile);
		return writer.toString();
	}

	public static function requestRegisterHook(kind:String, persistent:Bool = true):String {
		final writer = request(REGISTER_HOOK);
		writer.string(kind == null ? "" : kind);
		if (kind == "onGenerate")
			writer.bool(persistent);
		return writer.toString();
	}

	public static function requestGetMessages():String
		return request(GET_MESSAGES).toString();

	public static function requestReplaceMessages(messages:Array<MacroWireMessage>):String {
		final writer = request(REPLACE_MESSAGES);
		writeMessages(writer, messages);
		return writer.toString();
	}

	public static function requestCompilerDefine(flag:String, value:Null<String>):String {
		final writer = request(COMPILER_DEFINE);
		writer.string(flag == null ? "" : flag);
		writer.optionalString(value);
		return writer.toString();
	}

	public static function requestCompilerAddClassPath(path:String):String {
		final writer = request(COMPILER_ADD_CLASS_PATH);
		writer.string(path == null ? "" : path);
		return writer.toString();
	}

	public static function requestCompilerInclude(pack:String, rec:Bool = true, ?ignored:Array<String>, ?classPaths:Array<String>, strict:Bool = false):String {
		final writer = request(COMPILER_INCLUDE);
		writer.string(pack == null ? "" : pack);
		writer.bool(rec);
		writeOptionalStrings(writer, ignored);
		writeOptionalStrings(writer, classPaths);
		writer.bool(strict);
		return writer.toString();
	}

	public static function writeOptionalStrings(writer:MacroSyntaxWireWriter, values:Null<Array<String>>):Void {
		if (values == null) {
			writer.bool(false);
			return;
		}
		writer.bool(true);
		writer.count(values.length);
		for (entry in values)
			writer.string(entry == null ? "" : entry);
	}

	public static function readOptionalStringsFrom(reader:MacroSyntaxWireReader):Null<Array<String>> {
		if (!reader.bool())
			return null;
		final total = reader.count();
		final out = new Array<String>();
		for (_ in 0...total)
			out.push(reader.string());
		return out;
	}

	public static function requestCompilerAddGlobalMetadata(pathFilter:String, metadata:String, recursive:Bool, toTypes:Bool, toFields:Bool):String {
		final writer = request(COMPILER_ADD_GLOBAL_METADATA);
		writer.string(pathFilter == null ? "" : pathFilter);
		writer.string(metadata == null ? "" : metadata);
		writer.bool(recursive);
		writer.bool(toTypes);
		writer.bool(toFields);
		return writer.toString();
	}

	public static function requestCompilerEmitOcamlModule(name:String, source:String):String {
		final writer = request(COMPILER_EMIT_OCAML_MODULE);
		writer.string(name == null ? "" : name);
		writer.string(source == null ? "" : source);
		return writer.toString();
	}

	/** `inlined` selects `parseInlineString`; otherwise `parse`. */
	public static function requestParse(code:String, position:Position, inlined:Bool):String {
		final writer = request(inlined ? PARSE_INLINE_STRING : PARSE);
		writer.string(code == null ? "" : code);
		writer.position(position);
		return writer.toString();
	}

	public static function requestDefineModule(modulePath:String, types:Array<TypeDefinition>, imports:Null<Array<ImportExpr>>,
			usings:Null<Array<TypePath>>):String {
		final writer = request(DEFINE_MODULE);
		writer.string(modulePath == null ? "" : modulePath);
		writer.typeDefinitions(types);
		writer.optionalImportExprs(imports);
		writer.optionalTypePaths(usings);
		return writer.toString();
	}

	public static function requestDefineType(definition:TypeDefinition, moduleDependency:Null<String>):String {
		final writer = request(DEFINE_TYPE);
		writer.typeDefinition(definition);
		writer.optionalString(moduleDependency);
		return writer.toString();
	}

	/** Add metadata entry `name` with expression `params` at `pos` onto compiler type `handle`. */
	public static function requestTypeMetaAdd(handle:Int, name:String, params:Null<Array<Expr>>, pos:Position):String {
		final writer = request(TYPE_META_ADD);
		writer.int(handle);
		writer.string(name == null ? "" : name);
		writer.exprs(params == null ? [] : params);
		writer.position(pos);
		return writer.toString();
	}

	/** Remove all metadata entries named `name` from compiler type `handle`. */
	public static function requestTypeMetaRemove(handle:Int, name:String):String {
		final writer = request(TYPE_META_REMOVE);
		writer.int(handle);
		writer.string(name == null ? "" : name);
		return writer.toString();
	}

	/** A request writer positioned after its message name; `MacroTypeWire` writes its arguments. */
	public static function request(name:String):MacroSyntaxWireWriter {
		final writer = new MacroSyntaxWireWriter(VERSION, "C");
		writer.string(name);
		return writer;
	}

	// Request decoding (compiler side).

	/** The reader of a request, positioned after its message name, which `name` returns. */
	public static function openRequest(payload:String):{name:String, reader:MacroSyntaxWireReader} {
		final reader = new MacroSyntaxWireReader(VERSION, payload, "C");
		final name = reader.string();
		return {name: name, reader: reader};
	}

	// Responses (compiler side).

	/** The answer of a service that returns nothing. */
	public static function respondUnit():String
		return new MacroSyntaxWireWriter(VERSION, "R").toString();

	/** The answer of a service returning an absent optional value (`null`), such as `getLocalType`. */
	public static function respondAbsent():String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writer.absent();
		return writer.toString();
	}

	public static function respondImportExprs(imports:Array<ImportExpr>):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writer.importExprs(imports == null ? [] : imports);
		return writer.toString();
	}

	public static function respondOptionalExprs(values:Null<Array<Expr>>):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writer.optionalExprs(values);
		return writer.toString();
	}

	public static function respondOptionalFields(values:Null<Array<Field>>):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writer.optionalFields(values);
		return writer.toString();
	}

	public static function respondPosition(position:Position):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writer.position(position);
		return writer.toString();
	}

	public static function respondBool(value:Bool):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writer.bool(value);
		return writer.toString();
	}

	public static function respondInt(value:Int):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writer.int(value);
		return writer.toString();
	}

	public static function respondMessages(messages:Array<MacroWireMessage>):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writeMessages(writer, messages);
		return writer.toString();
	}

	public static function writeMessages(writer:MacroSyntaxWireWriter, messages:Array<MacroWireMessage>):Void {
		final list = messages == null ? [] : messages;
		writer.count(list.length);
		for (entry in list) {
			writer.string(entry.kind == null ? "" : entry.kind);
			writer.string(entry.msg == null ? "" : entry.msg);
			writer.position(entry.pos);
		}
	}

	public static function readMessagesFrom(reader:MacroSyntaxWireReader):Array<MacroWireMessage> {
		final total = reader.count();
		final out = new Array<MacroWireMessage>();
		for (_ in 0...total) {
			final kind = reader.string();
			final msg = reader.string();
			final pos = reader.position();
			out.push({kind: kind, msg: msg, pos: pos});
		}
		return out;
	}

	public static function respondOptionalString(value:Null<String>):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		writer.optionalString(value);
		return writer.toString();
	}

	/** An expression; with `everyPosition`, each of its positions is written as that one. */
	public static function respondExpr(value:Expr, ?everyPosition:Position):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "R");
		if (everyPosition != null)
			writer.useEveryPosition(everyPosition);
		writer.expr(value);
		return writer.toString();
	}

	/** A response writer for a value; `MacroTypeExport` writes types and their records. */
	public static function response():MacroSyntaxWireWriter
		return new MacroSyntaxWireWriter(VERSION, "R");

	public static function respondError(kind:String, message:String, ?position:Position):String {
		final writer = new MacroSyntaxWireWriter(VERSION, "E");
		writer.string(kind);
		writer.string(message == null ? "" : message);
		writer.optionalPosition(position);
		return writer.toString();
	}

	// Response decoding (plugin side).

	public static function readUnit(payload:String):Void
		value(payload).finish();

	public static function readPosition(payload:String):Position {
		final reader = value(payload);
		final result = reader.position();
		reader.finish();
		return result;
	}

	public static function readBool(payload:String):Bool {
		final reader = value(payload);
		final result = reader.bool();
		reader.finish();
		return result;
	}

	public static function readInt(payload:String):Int {
		final reader = value(payload);
		final result = reader.int();
		reader.finish();
		return result;
	}

	public static function readMessages(payload:String):Array<MacroWireMessage> {
		final reader = value(payload);
		final result = readMessagesFrom(reader);
		reader.finish();
		return result;
	}

	public static function readOptionalString(payload:String):Null<String> {
		final reader = value(payload);
		final result = reader.optionalString();
		reader.finish();
		return result;
	}

	public static function readExpr(payload:String):Expr {
		final reader = value(payload);
		final result = reader.expr();
		reader.finish();
		return result;
	}

	public static function readImportExprs(payload:String):Array<ImportExpr> {
		final reader = value(payload);
		final result = reader.importExprs();
		reader.finish();
		return result;
	}

	public static function readOptionalExprs(payload:String):Null<Array<Expr>> {
		final reader = value(payload);
		final result = reader.optionalExprs();
		reader.finish();
		return result;
	}

	public static function readOptionalFields(payload:String):Null<Array<Field>> {
		final reader = value(payload);
		final result = reader.optionalFields();
		reader.finish();
		return result;
	}

	/** The reader of an `R` response; an `E` response is thrown (see the class comment). */
	public static function value(payload:String):MacroSyntaxWireReader {
		final failure = failureOf(payload);
		if (failure.failed) {
			if (failure.kind == ERROR && failure.position != null)
				throw new MacroContextAbort(failure.message, failure.position);
			throw "macro context: " + failure.kind + ": " + failure.message;
		}
		return new MacroSyntaxWireReader(VERSION, payload, "R");
	}

	/**
		The kind, message, and position of an `E` response; `failed` is false for an `R` response.
		Always a value, never null: plugin code returns exactly its declared type (the Stage3
		emitter has no conversion from a record to its nullable form).
	**/
	public static function failureOf(payload:String):MacroContextFailure {
		if (payload == null || payload.length == 0)
			throw "macro context: the compiler installed no macro context service for this call";
		if (!StringTools.startsWith(payload, VERSION + "\nE"))
			return new MacroContextFailure(false, "", "", null);
		final reader = new MacroSyntaxWireReader(VERSION, payload, "E");
		final kind = reader.string();
		final message = reader.string();
		final position = reader.optionalPosition();
		reader.finish();
		return new MacroContextFailure(true, kind, message, position);
	}
}

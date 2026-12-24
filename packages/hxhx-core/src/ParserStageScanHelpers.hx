/**
	Recover module-local type facts that are not yet parsed directly by `HxParser`.

	Why
	- `HxParser` is the compiler's sole language parser, but its current module pass
	  delegates selected helper-class, enum, typedef, and abstract details here.
	- Keeping this transitional source scanning in one Haxe-authored module prevents
	  target runtimes and backend emitters from reconstructing source meaning.

	How
	- `ParserStage` parses the module with `HxParser`, then merges these scanner facts
	  into the immutable parsed declaration.
	- Each scanner must remain deterministic and must eventually shrink as the main
	  parser learns the corresponding declarations directly.
	- Method declarations retain their captured bodies. Target support must not
	  determine which source statements survive this parsing boundary.
**/
class ParserStageScanHelpers {
	/**
		Best-effort scanner for module-local helper classes.

		Why
		- The current `HxParser.parseModule` pass does not yet retain every helper type
		  declared in the same `.hx` file.
		- Upstream Haxe code (especially `tests/unit` and `tests/runci`) frequently uses:
		  `private class Helper { static var x = ...; static function f(...) ... }`
		- Without providers for these helpers, Stage3 OCaml emission fails with errors like:
		  `Error: Unbound module Helper`.

		What
		- Scan the (already `#if`-filtered) source text for additional top-level `class` declarations.
		- For each helper class, discover:
		  - static `var` / `final` field names (initializer ignored in bring-up)
		  - static `function` names and a best-effort parameter list (arity matters for OCaml)

		How
		- This is not a real parser. It is a small lexer-like token scanner that skips:
		  - whitespace
		  - comments (`//`, `/* ... * /` i.e. "slash-star ... star-slash")
		  - string literals (`"..."`, `'...'`)
		  - regex literals (`~/.../`)
		- It only models enough structure to:
		  - find top-level `class` blocks,
		  - then find class-level `static var/final/function` declarations at brace depth 1.

		Limitations
		- This scanner only discovers module-local `class` / `interface` declarations.
		- `typedef` / `abstract` declarations are handled by dedicated scanners.
		- Ignores field initializers (emitter stubs use `Obj.magic` placeholders).
	**/
	public static function scanModuleLocalHelperClasses(source:String, mainClassName:Null<String>):Array<HxClassDecl> {
		final out = new Array<HxClassDecl>();
		if (source == null || source.length == 0)
			return out;

		final seen:Map<String, Bool> = new Map();
		if (mainClassName != null && mainClassName.length > 0)
			seen.set(mainClassName, true);

		var braceDepth = 0;
		var i = 0;
		var pendingTypeMetadata = new Array<String>();
		var pendingTypeVisibility = HxVisibility.Public;
		var pendingTypeExtern = false;
		function scanTopLevelMetadataText(startPos:Int):{text:String, nextPos:Int} {
			var j = startPos;
			final colon = scanNextToken(source, j);
			final hasColon = colon.text == ":";
			if (hasColon)
				j = colon.nextPos;
			final head = scanNextToken(source, j);
			if (!head.isIdent || head.text.length == 0)
				return {text: "", nextPos: startPos};
			final parts = (head.text == "build" || head.text == "autoBuild") ? [hasColon ? "@:" : "@", head.text] : [head.text];
			j = head.nextPos;
			while (true) {
				final dot = scanNextToken(source, j);
				if (dot.text != ".")
					break;
				final segment = scanNextToken(source, dot.nextPos);
				if (!segment.isIdent || segment.text.length == 0)
					break;
				parts.push(".");
				parts.push(segment.text);
				j = segment.nextPos;
			}
			final next = scanNextToken(source, j);
			if (next.text != "(")
				return {text: parts.join(""), nextPos: j};
			parts.push("(");
			j = next.nextPos;
			var depth = 1;
			var prevIsIdent = false;
			while (depth > 0) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return {text: parts.join(""), nextPos: j};
				j = tok.nextPos;
				// Preserve separation between adjacent word tokens (for example `@:op(a in b)`).
				if (prevIsIdent && tok.isIdent)
					parts.push(" ");
				parts.push(tok.text);
				prevIsIdent = tok.isIdent;
				if (tok.text == "(") {
					depth += 1;
				} else if (tok.text == ")") {
					depth -= 1;
				}
			}
			return {text: parts.join(""), nextPos: j};
		}
		while (true) {
			final t = scanNextToken(source, i);
			i = t.nextPos;
			if (t.text.length == 0)
				break;

			if (!t.isIdent) {
				if (braceDepth == 0 && t.text == "@") {
					final meta = scanTopLevelMetadataText(i);
					if (meta.text.length > 0)
						pendingTypeMetadata.push(meta.text);
					i = meta.nextPos;
				} else if (t.text == "{")
					braceDepth += 1;
				else if (t.text == "}")
					braceDepth = braceDepth > 0 ? (braceDepth - 1) : 0;
				continue;
			}

			if (braceDepth != 0)
				continue;
			if (t.text != "class" && t.text != "interface") {
				if (t.text == "private") {
					pendingTypeVisibility = HxVisibility.Private;
					continue;
				}
				if (t.text == "public") {
					pendingTypeVisibility = HxVisibility.Public;
					continue;
				}
				if (t.text == "extern") {
					pendingTypeExtern = true;
					continue;
				}
				if (t.text == "final")
					continue;
				pendingTypeMetadata = [];
				pendingTypeExtern = false;
				pendingTypeVisibility = HxVisibility.Public;
				continue;
			}
			final classMetadata = pendingTypeMetadata.copy();
			pendingTypeMetadata = [];
			final classExtern = pendingTypeExtern;
			pendingTypeExtern = false;
			final classVisibility = pendingTypeVisibility;
			pendingTypeVisibility = HxVisibility.Public;

			// class/interface <Name> ...
			var nameTok = scanNextToken(source, i);
			// Skip stray symbols/metadata between `class` and the identifier.
			while (nameTok.text.length > 0 && !nameTok.isIdent)
				nameTok = scanNextToken(source, nameTok.nextPos);
			if (!nameTok.isIdent || nameTok.text.length == 0)
				continue;

			final className = nameTok.text;
			final isInterface = t.text == "interface";
			i = nameTok.nextPos;
			final isMain = mainClassName != null && className == mainClassName;
			final alreadySeen = seen.exists(className);
			final shouldRecord = !isMain && !alreadySeen;
			if (!alreadySeen)
				seen.set(className, true);

			final header = scanClassHeader(source, i, isInterface);
			if (header.bodyStart < 0)
				continue;

			final scanned = scanClassBodyForStatics(source, header.bodyStart, false, null, null, null,
				classExtern ? HxVisibility.Public : HxVisibility.Private);
			i = scanned.nextPos;

			final metadata = classMetadata.concat(typeParamsMetadata(header.typeParams));
			if (shouldRecord)
				out.push(new HxClassDecl(className, false, scanned.functions, scanned.fields, header.extendsPath, metadata, isInterface,
					header.implementsPaths, classVisibility, header.interfaceExtendsPaths, classExtern));
		}

		return out;
	}

	public static function scanModuleStaticFields(source:String, ?filePath:String, ?originalSource:String):Array<HxFieldDecl> {
		final out = new Array<HxFieldDecl>();
		if (source == null || source.length == 0)
			return out;
		final effectiveFile = filePath == null || filePath.length == 0 ? "?" : filePath;
		final offsetSource = originalSource != null && originalSource.length == source.length ? originalSource : source;
		var offsetCursor = new HxSourceOffsetCursor(offsetSource);
		var offsetCursorHost = 0;
		function rangeForSpan(spanStart:Int, spanEnd:Int):Null<HxSourceRange> {
			if (spanStart < 0 || spanEnd < spanStart || spanEnd > offsetSource.length)
				return null;
			if (spanStart < offsetCursorHost) {
				offsetCursor = new HxSourceOffsetCursor(offsetSource);
				offsetCursorHost = 0;
			}
			final min = offsetCursor.advance(spanStart);
			final max = offsetCursor.advance(spanEnd);
			offsetCursorHost = spanEnd;
			return new HxSourceRange(effectiveFile, min, max);
		}

		var braceDepth = 0;
		var i = 0;
		while (true) {
			final t = scanNextToken(source, i);
			i = t.nextPos;
			if (t.text.length == 0)
				break;

			if (!t.isIdent) {
				if (t.text == "{")
					braceDepth += 1;
				else if (t.text == "}")
					braceDepth = braceDepth > 0 ? (braceDepth - 1) : 0;
				continue;
			}

			if (braceDepth != 0)
				continue;
			if (t.text != "final" && t.text != "var")
				continue;

			var nameTok = scanNextToken(source, i);
			while (nameTok.text.length > 0 && !nameTok.isIdent)
				nameTok = scanNextToken(source, nameTok.nextPos);
			if (!nameTok.isIdent || nameTok.text.length == 0)
				continue;

			final name = nameTok.text;
			final initSpan = scanFieldInitializerSpan(source, nameTok.nextPos);
			final initRange = rangeForSpan(initSpan.start, initSpan.end);
			out.push(new HxFieldDecl(name, HxVisibility.Public, true, "", parseModuleStaticInitExpr(initSpan.text, initRange, effectiveFile), [], null, null,
				t.text == "final", "", "", initSpan.text));
			i = scanFieldDeclarationEnd(source, nameTok.nextPos);
		}

		return out;
	}

	static function scanClassHeader(source:String, start:Int, isInterface:Bool):{
		bodyStart:Int,
		nextPos:Int,
		extendsPath:String,
		interfaceExtendsPaths:Array<String>,
		implementsPaths:Array<String>,
		typeParams:Array<String>
	} {
		var extendsPath = "";
		final interfaceExtendsPaths = new Array<String>();
		var mode = "";
		var genericDepth = 0;
		var path = "";
		final implementsPaths = new Array<String>();
		final typeParams = scanTypeParameterNames(source, start);
		function flushPath():Void {
			if (path.length == 0 || mode.length == 0)
				return;
			if (mode == "extends") {
				if (isInterface)
					interfaceExtendsPaths.push(path);
				else
					extendsPath = path;
			} else if (mode == "implements")
				implementsPaths.push(path);
			path = "";
		}

		var tok = scanNextToken(source, typeParams.nextPos);
		while (tok.text.length > 0 && tok.text != "{") {
			if (tok.isIdent) {
				if (genericDepth == 0 && (tok.text == "extends" || tok.text == "implements")) {
					flushPath();
					mode = tok.text;
				} else if (mode.length > 0) {
					path += tok.text;
				}
			} else if (mode.length > 0) {
				switch (tok.text) {
					case ".":
						path += ".";
					case "<":
						path += "<";
						genericDepth += 1;
					case ">":
						if (genericDepth > 0) {
							path += ">";
							genericDepth -= 1;
						}
					case ",":
						if (genericDepth == 0) {
							flushPath();
							if (mode == "extends")
								mode = "";
						} else {
							path += ",";
						}
					case _:
						if (genericDepth == 0) {
							flushPath();
							mode = "";
						} else {
							path += tok.text;
						}
				}
			}
			tok = scanNextToken(source, tok.nextPos);
		}

		flushPath();
		return {
			bodyStart: tok.text == "{" ? tok.nextPos : -1,
			nextPos: tok.nextPos,
			extendsPath: extendsPath,
			interfaceExtendsPaths: interfaceExtendsPaths,
			implementsPaths: implementsPaths,
			typeParams: typeParams.params
		};
	}

	static function typeParamsMetadata(params:Array<String>):Array<String> {
		return params == null || params.length == 0 ? [] : ["__hxhx_type_params=" + params.join(",")];
	}

	static function functionTypeParamsMetadata(source:String, start:Int, end:Int):Array<String> {
		return end <= start ? [] : HxFunctionTypeParamMetadata.fromGenericText(source.substring(start, end));
	}

	/**
		Best-effort scanner for top-level `enum` declarations.

		Why
		- Upstream Haxe uses real enums heavily (e.g. `unit.MyEnum` in the unit suite).
		- The current Haxe parser does not yet retain every enum detail in the
		  primary module declaration, so Stage3 supplements that result from the
		  same source text instead of using a second parser.

		What
		- Scan the source text for top-level `enum <Name> { ... }` declarations.
		- For each enum constructor:
		  - constructors with 0 args become static fields (`MyEnum.A` -> `MyEnum.a`)
		  - constructors with args become static functions (`MyEnum.C(1,"x")` -> `MyEnum.c 1 "x"`)

		How
		- This is intentionally not a real parser. It reuses the same token scanner as
		  `scanModuleLocalHelperClasses` and only models enough structure to:
		  - find `enum` blocks at brace depth 0,
		  - then count constructor arity at brace depth 1.

		Non-goals (bring-up)
		- Full enum reflection metadata beyond the enum type marker needed by runtime type checks.
		- Enum abstracts (we treat `enum abstract` values as field/function stubs).
	**/
	public static function scanModuleLocalHelperEnums(source:String, mainTypeName:Null<String>, authoredSyntax:Bool = false,
			?outQuoteSpans:Array<Int>):Array<HxClassDecl> {
		final out = new Array<HxClassDecl>();
		if (source == null || source.length == 0)
			return out;

		function enumRuntimeValue(enumName:String, ctorName:String, ctorIndex:Int, argExprs:Array<HxExpr>):HxExpr {
			return EAnon(["__hx_enum", "__hx_ctor", "__hx_index", "__hx_params"],
				[EString(enumName), EString(ctorName), EInt(ctorIndex), EArrayDecl(argExprs)]);
		}

		inline function isUpperStart(name:String):Bool {
			if (name == null || name.length == 0)
				return false;
			final c = name.charCodeAt(0);
			return c >= "A".code && c <= "Z".code;
		}

		function scanTopLevelMetadataText(startPos:Int):{text:String, nextPos:Int} {
			var j = startPos;
			final colon = scanNextToken(source, j);
			final hasColon = colon.text == ":";
			if (hasColon)
				j = colon.nextPos;
			final head = scanNextToken(source, j);
			if (!head.isIdent || head.text.length == 0)
				return {text: "", nextPos: startPos};
			final parts = (head.text == "build" || head.text == "autoBuild") ? [hasColon ? "@:" : "@", head.text] : [head.text];
			j = head.nextPos;
			while (true) {
				final dot = scanNextToken(source, j);
				if (dot.text != ".")
					break;
				final segment = scanNextToken(source, dot.nextPos);
				if (!segment.isIdent || segment.text.length == 0)
					break;
				parts.push(".");
				parts.push(segment.text);
				j = segment.nextPos;
			}
			final next = scanNextToken(source, j);
			if (next.text != "(")
				return {text: parts.join(""), nextPos: j};
			parts.push("(");
			j = next.nextPos;
			var depth = 1;
			var prevIsIdent = false;
			while (depth > 0) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return {text: parts.join(""), nextPos: j};
				j = tok.nextPos;
				// Preserve separation between adjacent word tokens (for example `@:op(a in b)`).
				if (prevIsIdent && tok.isIdent)
					parts.push(" ");
				parts.push(tok.text);
				prevIsIdent = tok.isIdent;
				if (tok.text == "(") {
					depth += 1;
				} else if (tok.text == ")") {
					depth -= 1;
				}
			}
			return {text: parts.join(""), nextPos: j};
		}

		final seen:Map<String, Bool> = new Map();
		if (mainTypeName != null && mainTypeName.length > 0)
			seen.set(mainTypeName, true);

		var braceDepth = 0;
		var i = 0;
		var pendingTypeMetadata = new Array<String>();
		var pendingTypeVisibility = HxVisibility.Public;

		while (true) {
			final t = scanNextToken(source, i);
			i = t.nextPos;
			if (t.text.length == 0)
				break;

			if (!t.isIdent) {
				if (braceDepth == 0 && t.text == "@") {
					final meta = scanTopLevelMetadataText(i);
					if (meta.text.length > 0)
						pendingTypeMetadata.push(meta.text);
					i = meta.nextPos;
				} else if (t.text == "{")
					braceDepth += 1;
				else if (t.text == "}")
					braceDepth = braceDepth > 0 ? (braceDepth - 1) : 0;
				continue;
			}

			if (braceDepth != 0)
				continue;
			if (t.text != "enum") {
				if (t.text == "private") {
					pendingTypeVisibility = HxVisibility.Private;
					continue;
				}
				if (t.text == "public") {
					pendingTypeVisibility = HxVisibility.Public;
					continue;
				}
				if (t.text == "extern")
					continue;
				pendingTypeMetadata = [];
				pendingTypeVisibility = HxVisibility.Public;
				continue;
			}
			final enumMetadata = pendingTypeMetadata.copy();
			pendingTypeMetadata = [];
			final enumVisibility = pendingTypeVisibility;
			pendingTypeVisibility = HxVisibility.Public;

			// enum [abstract] <Name> ...
			var isEnumAbstract = false;
			var nameTok = scanNextToken(source, i);
			while (nameTok.text.length > 0 && !nameTok.isIdent)
				nameTok = scanNextToken(source, nameTok.nextPos);
			if (!nameTok.isIdent || nameTok.text.length == 0)
				continue;

			if (nameTok.text == "abstract") {
				isEnumAbstract = true;
				nameTok = scanNextToken(source, nameTok.nextPos);
				while (nameTok.text.length > 0 && !nameTok.isIdent)
					nameTok = scanNextToken(source, nameTok.nextPos);
				if (!nameTok.isIdent || nameTok.text.length == 0)
					continue;
			}

			final enumName = nameTok.text;
			i = nameTok.nextPos;
			final enumTypeParams = scanTypeParameterNames(source, i);
			// Keep constraints in the shared type grammar. Names alone cannot tell
			// constructor inference which payload types the enum permits.
			final enumParameters = enumTypeParams.nextPos == i ? [] : HxTypedefParser.parseParametersAt(source, i, enumTypeParams.nextPos);
			final enumParameterNames = [for (parameter in enumParameters) parameter.name];
			final enumValueType = enumName + (enumParameterNames.length == 0 ? "" : "<" + enumParameterNames.join(",") + ">");
			final abstractUnderlying = isEnumAbstract ? scanAbstractUnderlyingType(source, i) : "";
			final abstractConversions = isEnumAbstract ? scanAbstractHeaderConversions(source, i) : {
				fromTypes: [],
				toTypes: [],
				bodyToken: "",
				bodyNextPos: i
			};
			i = enumTypeParams.nextPos;

			if (enumName == null || enumName.length == 0)
				continue;
			if (seen.exists(enumName)) {
				// Still need to consume the body so the outer loop doesn't get confused.
				var headerToken = "";
				var headerNextPos = i;
				if (isEnumAbstract) {
					headerToken = abstractConversions.bodyToken;
					headerNextPos = abstractConversions.bodyNextPos;
				} else {
					var headerTok = scanNextToken(source, i);
					while (headerTok.text.length > 0 && headerTok.text != "{")
						headerTok = scanNextToken(source, headerTok.nextPos);
					headerToken = headerTok.text;
					headerNextPos = headerTok.nextPos;
				}
				if (headerToken != "{")
					continue;
				if (isEnumAbstract) {
					final scanned = scanEnumAbstractBodyForValues(source, headerNextPos, authoredSyntax);
					i = scanned.nextPos;
				} else {
					final scanned = scanEnumBodyForCtors(source, headerNextPos);
					i = scanned.nextPos;
				}
				continue;
			}
			seen.set(enumName, true);

			// Seek opening `{`.
			var headerToken = "";
			var headerNextPos = i;
			if (isEnumAbstract) {
				headerToken = abstractConversions.bodyToken;
				headerNextPos = abstractConversions.bodyNextPos;
			} else {
				var headerTok = scanNextToken(source, i);
				while (headerTok.text.length > 0 && headerTok.text != "{")
					headerTok = scanNextToken(source, headerTok.nextPos);
				headerToken = headerTok.text;
				headerNextPos = headerTok.nextPos;
			}
			if (headerToken != "{")
				continue;

			final fields = isEnumAbstract ? [] : [new HxFieldDecl("__hx_is_enum", HxVisibility.Public, true, "Bool", EBool(true))];
			final functions = new Array<HxFunctionDecl>();
			var enumDeclaration:Null<HxEnumDeclaration> = null;
			if (isEnumAbstract) {
				final scanned = scanEnumAbstractBodyForValues(source, headerNextPos, authoredSyntax, outQuoteSpans);
				i = scanned.nextPos;
				for (field in scanned.fields)
					fields.push(field);
				// Enum values have implicit public/static semantics supplied above.
				// Methods use the same declaration scanner as ordinary abstracts so
				// their signatures, operator metadata, and source bodies reach typing.
				for (fn in scanned.functions)
					functions.push(fn);
			} else {
				final scanned = scanEnumBodyForCtors(source, headerNextPos);
				enumDeclaration = new HxEnumDeclaration([
					for (ctor in scanned.ctors)
						{name: ctor.name, arity: ctor.args == null ? 0 : ctor.args.length}
				]);
				i = scanned.nextPos;
				fields.push(new HxFieldDecl("__hx_enum_ctors", HxVisibility.Public, true, "Dynamic",
					EArrayDecl([for (ctor in scanned.ctors) EString(ctor.name)])));
				for (ctorIndex in 0...scanned.ctors.length) {
					final ctor = scanned.ctors[ctorIndex];
					if (ctor == null)
						continue;
					final ctorName = ctor.name;
					if (ctorName == null || ctorName.length == 0)
						continue;
					final ctorArgs = ctor.args == null ? [] : ctor.args;
					if (ctorArgs.length == 0) {
						fields.push(new HxFieldDecl(ctorName, HxVisibility.Public, true, ctor.returnHint.length > 0 ? ctor.returnHint : enumValueType,
							enumRuntimeValue(enumName, ctorName, ctorIndex, []), ctor.metadata));
					} else {
						final args = new Array<HxFunctionArg>();
						final values = new Array<HxExpr>();
						for (a in ctorArgs)
							args.push(new HxFunctionArg(a.name, a.typeHint, HxDefaultValue.NoDefault, a.isOptional, false));
						for (a in ctorArgs)
							values.push(EIdent(a.name));
						// Target storage may differ, but constructor results retain the source
						// enum and its binders before any backend chooses a representation.
						functions.push(new HxFunctionDecl(ctorName, HxVisibility.Public, true, args,
							ctor.returnHint.length > 0 ? ctor.returnHint : enumValueType, [
								SReturn(enumRuntimeValue(enumName, ctorName, ctorIndex, values), HxPos.unknown())
							], "", ctor.metadata));
					}
				}
			}

			final classMetadata = if (isEnumAbstract) {
				final metadata = enumMetadata.concat(["__hxhx_abstract", "__hxhx_enum_abstract"]).concat(typeParamsMetadata(enumParameterNames));
				if (abstractUnderlying.length > 0)
					metadata.push("__hxhx_abstract_underlying=" + abstractUnderlying);
				for (fromType in abstractConversions.fromTypes)
					metadata.push("__hxhx_abstract_from=" + fromType);
				for (toType in abstractConversions.toTypes)
					metadata.push("__hxhx_abstract_to=" + toType);
				metadata;
			} else {
				enumMetadata.concat(typeParamsMetadata(enumParameterNames));
			};
			out.push(new HxClassDecl(enumName, false, functions, fields, "", classMetadata, false, [], enumVisibility, [], false, enumDeclaration,
				enumParameters));
		}

		return out;
	}

	/**
			Best-effort scanner for top-level `typedef` declarations.

			Why
			- Upstream code often references module-local typedefs via `Module.TypeAlias`.
			- The current parsed-module shape does not yet retain every module-local typedef,
			  so these aliases would otherwise be invisible to Stage3 emission and type indexing.

		What
		- Scans for top-level `typedef <Name> = ...;` declarations.
		- Emits a type provider (`HxClassDecl`) for the alias name.
		- For simple anonymous-object typedefs, preserves field names and type hints so
		  target backends can emit the structural surface instead of an empty nominal
		  placeholder.

			How
			- Uses the same lightweight token scanner as other module-local helpers.
			- Tracks brace depth and only records declarations at depth 0.

		Limitations
		- Models only top-level anonymous-object typedef fields.
		- Does not model typedef expressions, generics, method fields, or complex
		  structural constraints.
	**/
	public static function scanModuleLocalHelperTypedefs(source:String, mainTypeName:Null<String>):Array<HxClassDecl> {
		final out = new Array<HxClassDecl>();
		if (source == null || source.length == 0)
			return out;

		final seen:Map<String, Bool> = new Map();
		if (mainTypeName != null && mainTypeName.length > 0)
			seen.set(mainTypeName, true);

		var braceDepth = 0;
		var i = 0;
		var pendingTypeVisibility = HxVisibility.Public;
		while (true) {
			final t = scanNextToken(source, i);
			i = t.nextPos;
			if (t.text.length == 0)
				break;

			if (!t.isIdent) {
				if (t.text == "{")
					braceDepth += 1;
				else if (t.text == "}")
					braceDepth = braceDepth > 0 ? (braceDepth - 1) : 0;
				continue;
			}

			if (braceDepth != 0)
				continue;
			if (t.text == "private") {
				pendingTypeVisibility = HxVisibility.Private;
				continue;
			}
			if (t.text == "public") {
				pendingTypeVisibility = HxVisibility.Public;
				continue;
			}
			if (t.text != "typedef") {
				if (t.text != "extern")
					pendingTypeVisibility = HxVisibility.Public;
				continue;
			}
			final typeVisibility = pendingTypeVisibility;
			pendingTypeVisibility = HxVisibility.Public;

			var nameTok = scanNextToken(source, i);
			while (nameTok.text.length > 0 && !nameTok.isIdent)
				nameTok = scanNextToken(source, nameTok.nextPos);
			if (!nameTok.isIdent || nameTok.text.length == 0)
				continue;

			final typeName = nameTok.text;
			i = nameTok.nextPos;
			if (typeName == null || typeName.length == 0)
				continue;
			if (seen.exists(typeName))
				continue;
			seen.set(typeName, true);
			final typeParams = scanTypeParameterNames(source, i);
			i = typeParams.nextPos;

			final scanned = scanTypedefShape(source, i);
			i = scanned.nextPos;
			final metadata = typeParams.params.length == 0 ? ["__hxhx_typedef"] : ["__hxhx_typedef", "__hxhx_type_params=" + typeParams.params.join(",")];
			out.push(new HxClassDecl(typeName, false, [], scanned.fields, "", metadata, false, [], typeVisibility));
		}

		return out;
	}

	static function scanTypeParameterNames(source:String, start:Int):{nextPos:Int, params:Array<String>} {
		final params = new Array<String>();
		final first = scanNextToken(source, start);
		if (first.text != "<")
			return {nextPos: start, params: params};
		var i = first.nextPos;
		var depth = 1;
		var expectingName = true;
		while (true) {
			final tok = scanNextToken(source, i);
			i = tok.nextPos;
			if (tok.text.length == 0)
				return {nextPos: i, params: params};
			switch (tok.text) {
				case "<":
					depth += 1;
				case "-":
					final next = scanNextToken(source, i);
					if (next.text == ">")
						i = next.nextPos;
				case ">":
					depth -= 1;
					if (depth <= 0)
						return {nextPos: i, params: params};
				case "," if (depth == 1):
					expectingName = true;
				case ":" if (depth == 1):
					expectingName = false;
				case _:
					if (depth == 1 && expectingName && tok.isIdent) {
						params.push(tok.text);
						expectingName = false;
					}
			}
		}
	}

	static function scanTypedefShape(source:String, start:Int):{nextPos:Int, fields:Array<HxFieldDecl>} {
		var i = start;
		while (true) {
			final tok = scanNextToken(source, i);
			i = tok.nextPos;
			if (tok.text.length == 0)
				return {nextPos: i, fields: []};
			if (tok.text == ";")
				return {nextPos: i, fields: []};
			if (tok.text != "=")
				continue;

			return scanTypedefRhsShape(source, i);
		}
	}

	static function scanTypedefRhsShape(source:String, start:Int):{nextPos:Int, fields:Array<HxFieldDecl>} {
		var i = start;
		var parenDepth = 0;
		var angleDepth = 0;
		while (true) {
			final tok = scanNextToken(source, i);
			i = tok.nextPos;
			if (tok.text.length == 0 || (tok.text == ";" && parenDepth == 0 && angleDepth == 0))
				return {nextPos: i, fields: []};
			switch (tok.text) {
				case "{" if (parenDepth == 0 && angleDepth == 0):
					return scanAnonymousTypedefFields(source, tok.nextPos);
				case "(" | "[":
					parenDepth += 1;
				case ")" | "]":
					if (parenDepth > 0)
						parenDepth -= 1;
				case "<":
					angleDepth += 1;
				case ">":
					if (angleDepth > 0)
						angleDepth -= 1;
				case _:
			}
		}
	}

	static function skipTypedefDeclaration(source:String, start:Int):{nextPos:Int, fields:Array<HxFieldDecl>} {
		var i = start;
		var depth = 0;
		while (true) {
			final tok = scanNextToken(source, i);
			i = tok.nextPos;
			if (tok.text.length == 0 || (tok.text == ";" && depth == 0))
				return {nextPos: i, fields: []};
			switch (tok.text) {
				case "(" | "[" | "{":
					depth += 1;
				case ")" | "]" | "}":
					if (depth > 0)
						depth -= 1;
				case "<":
					depth += 1;
				case ">":
					if (depth > 0)
						depth -= 1;
				case _:
			}
		}
	}

	static function scanAnonymousTypedefFields(source:String, start:Int):{nextPos:Int, fields:Array<HxFieldDecl>} {
		final fields = new Array<HxFieldDecl>();
		var i = start;
		var depth = 1;
		while (true) {
			var tok = scanNextToken(source, i);
			i = tok.nextPos;
			if (tok.text.length == 0)
				return {nextPos: i, fields: fields};
			if (!tok.isIdent) {
				switch (tok.text) {
					case "@" if (depth == 1):
						i = skipMetadataPayload(source, i);
					case "{":
						depth += 1;
					case "}":
						depth -= 1;
						if (depth <= 0)
							return {nextPos: i, fields: fields};
					case _:
				}
				continue;
			}
			if (depth != 1)
				continue;
			while (isTypedefFieldModifier(tok.text)) {
				tok = scanNextToken(source, i);
				i = tok.nextPos;
			}
			if (tok.text == "var" || tok.text == "final") {
				tok = scanNextFieldNameToken(source, i);
				i = tok.nextPos;
			}
			if (tok.text == "function") {
				final end = skipTypedefField(source, i);
				i = end.nextPos;
				if (end.closed)
					return {nextPos: i, fields: fields};
				continue;
			}
			if (!tok.isIdent || tok.text.length == 0)
				continue;
			final typeHint = scanFieldTypeHint(source, tok.nextPos);
			fields.push(new HxFieldDecl(tok.text, HxVisibility.Public, false, typeHint, null));
			final end = skipTypedefField(source, tok.nextPos);
			i = end.nextPos;
			if (end.closed)
				return {nextPos: i, fields: fields};
		}
	}

	static function skipMetadataPayload(source:String, start:Int):Int {
		var i = start;
		final colon = scanNextToken(source, i);
		if (colon.text == ":")
			i = colon.nextPos;
		var tok = scanNextToken(source, i);
		if (!tok.isIdent || tok.text.length == 0)
			return start;
		i = tok.nextPos;
		while (true) {
			final dot = scanNextToken(source, i);
			if (dot.text != ".")
				break;
			final segment = scanNextToken(source, dot.nextPos);
			if (!segment.isIdent || segment.text.length == 0)
				break;
			i = segment.nextPos;
		}
		tok = scanNextToken(source, i);
		if (tok.text != "(")
			return i;
		i = tok.nextPos;
		var depth = 1;
		while (depth > 0) {
			tok = scanNextToken(source, i);
			if (tok.text.length == 0)
				return i;
			i = tok.nextPos;
			switch (tok.text) {
				case "(":
					depth += 1;
				case ")":
					depth -= 1;
				case _:
			}
		}
		return i;
	}

	static function scanNextFieldNameToken(source:String, start:Int):{
		text:String,
		startPos:Int,
		nextPos:Int,
		isIdent:Bool
	} {
		var i = start;
		while (true) {
			final tok = scanNextToken(source, i);
			i = tok.nextPos;
			if (tok.text == "?")
				continue;
			return tok;
		}
	}

	static function isTypedefFieldModifier(text:String):Bool {
		return text == "public" || text == "private" || text == "static" || text == "inline" || text == "dynamic" || text == "overload" || text == "extern";
	}

	static function skipTypedefField(source:String, start:Int):{nextPos:Int, closed:Bool} {
		var i = start;
		var depth = 0;
		while (true) {
			final tok = scanNextToken(source, i);
			i = tok.nextPos;
			if (tok.text.length == 0)
				return {nextPos: i, closed: false};
			switch (tok.text) {
				case "(" | "[" | "{":
					depth += 1;
				case ")" | "]":
					if (depth > 0)
						depth -= 1;
				case "}":
					if (depth == 0)
						return {nextPos: i, closed: true};
					depth -= 1;
				case "<":
					depth += 1;
				case ">":
					if (depth > 0)
						depth -= 1;
				case "," | ";":
					if (depth == 0)
						return {nextPos: i, closed: false};
				case _:
			}
		}
	}

	/**
		Best-effort scanner for top-level non-enum `abstract` declarations.

		Why
		- Module-local abstracts are common in upstream-shaped code and can expose static
		  helper functions that must exist as OCaml providers during Stage3 linking.
		- The current parsed-module shape does not yet surface every such declaration.

		What
		- Scans for top-level `abstract <Name>(...) { ... }` declarations.
		- Captures fields/functions from the abstract body using the same
		  class-body scanner used for helper classes.

		How
		- Token-scans the source at brace depth 0.
		- Explicitly skips top-level `enum` / `enum abstract` blocks so `enum abstract`
		  declarations are not double-counted as regular abstracts.

		Limitations
		- Parses only the member signature/body subset needed by current semantic
		  indexing and bring-up emission.
		- Leaves operator binding and other advanced abstract semantics to the typer.
	**/
	public static function scanModuleLocalHelperAbstracts(source:String, mainTypeName:Null<String>, authoredSyntax:Bool = false, ?filePath:String,
			?originalSource:String, ?outQuoteSpans:Array<Int>):Array<HxClassDecl> {
		final out = new Array<HxClassDecl>();
		if (source == null || source.length == 0)
			return out;

		final seen:Map<String, Bool> = new Map();
		if (mainTypeName != null && mainTypeName.length > 0)
			seen.set(mainTypeName, true);

		var braceDepth = 0;
		var i = 0;
		var pendingTypeVisibility = HxVisibility.Public;
		// The two tokens before the current one, to recognize a metadata name.
		var previous = "";
		var beforePrevious = "";
		while (true) {
			final t = scanNextToken(source, i);
			i = t.nextPos;
			if (t.text.length == 0)
				break;
			final metadataName = t.isIdent && (previous == "@" || (previous == ":" && beforePrevious == "@"));
			beforePrevious = previous;
			previous = t.text;

			if (!t.isIdent) {
				if (t.text == "{")
					braceDepth += 1;
				else if (t.text == "}")
					braceDepth = braceDepth > 0 ? (braceDepth - 1) : 0;
				continue;
			}

			if (braceDepth != 0)
				continue;
			// A metadata name such as `@:abstract` or `@:final` is not a keyword:
			// `@:abstract class Function {}` declares a class, not an abstract
			// (haxe_ocaml-ey6o2). Legacy `@:enum abstract X(T)` keeps its enum
			// abstract reading, because upstream treats it as one.
			if (metadataName && t.text != "enum")
				continue;
			if (t.text == "private") {
				pendingTypeVisibility = HxVisibility.Private;
				continue;
			}
			if (t.text == "public") {
				pendingTypeVisibility = HxVisibility.Public;
				continue;
			}
			if (t.text == "extern" || t.text == "final")
				continue;
			if (t.text == "enum") {
				pendingTypeVisibility = HxVisibility.Public;
				// Skip full top-level enum blocks so `enum abstract` isn't treated as a regular abstract.
				var enumNameTok = scanNextToken(source, i);
				while (enumNameTok.text.length > 0 && !enumNameTok.isIdent)
					enumNameTok = scanNextToken(source, enumNameTok.nextPos);
				if (!enumNameTok.isIdent || enumNameTok.text.length == 0)
					continue;

				var isEnumAbstract = false;
				if (enumNameTok.text == "abstract") {
					isEnumAbstract = true;
					enumNameTok = scanNextToken(source, enumNameTok.nextPos);
					while (enumNameTok.text.length > 0 && !enumNameTok.isIdent)
						enumNameTok = scanNextToken(source, enumNameTok.nextPos);
					if (!enumNameTok.isIdent || enumNameTok.text.length == 0)
						continue;
				}
				i = enumNameTok.nextPos;

				if (isEnumAbstract) {
					final enumHeader = scanAbstractHeaderConversions(source, i);
					if (enumHeader.bodyToken == "{") {
						final scanned = scanEnumAbstractBodyForValues(source, enumHeader.bodyNextPos, authoredSyntax);
						i = scanned.nextPos;
					} else if (enumHeader.bodyToken.length > 0) {
						i = enumHeader.bodyNextPos;
					}
				} else {
					var enumHeaderTok = scanNextToken(source, i);
					while (enumHeaderTok.text.length > 0 && enumHeaderTok.text != "{" && enumHeaderTok.text != ";") {
						enumHeaderTok = scanNextToken(source, enumHeaderTok.nextPos);
					}
					if (enumHeaderTok.text == "{") {
						final scanned = scanEnumBodyForCtors(source, enumHeaderTok.nextPos);
						i = scanned.nextPos;
					} else if (enumHeaderTok.text.length > 0) {
						i = enumHeaderTok.nextPos;
					}
				}
				continue;
			}
			if (t.text != "abstract") {
				pendingTypeVisibility = HxVisibility.Public;
				continue;
			}
			final abstractVisibility = pendingTypeVisibility;
			pendingTypeVisibility = HxVisibility.Public;

			var nameTok = scanNextToken(source, i);
			while (nameTok.text.length > 0 && !nameTok.isIdent)
				nameTok = scanNextToken(source, nameTok.nextPos);
			if (!nameTok.isIdent || nameTok.text.length == 0)
				continue;
			// `abstract class` and `abstract private class` declare an abstract class, which the
			// parser reads. Only `abstract Name(...)` declares an abstract type.
			if (nameTok.text == "class" || nameTok.text == "private" || nameTok.text == "public" || nameTok.text == "final" || nameTok.text == "extern")
				continue;

			final abstractName = nameTok.text;
			i = nameTok.nextPos;
			final typeParams = scanTypeParameterNames(source, i);
			final abstractUnderlying = scanAbstractUnderlyingType(source, i);
			final abstractConversions = scanAbstractHeaderConversions(source, i);

			final isMain = mainTypeName != null && abstractName == mainTypeName;
			final alreadySeen = seen.exists(abstractName);
			final shouldRecord = !isMain && !alreadySeen;
			if (!alreadySeen)
				seen.set(abstractName, true);

			var fields = new Array<HxFieldDecl>();
			var functions = new Array<HxFunctionDecl>();

			// The body starts after type parameters, underlying type parentheses, and any
			// `from`/`to` conversion clauses (which may themselves contain anonymous structures
			// such as `abstract MyReflect({}) from {}`).
			if (abstractConversions.bodyToken == "{") {
				final scanned = scanClassBodyForStatics(source, abstractConversions.bodyNextPos, authoredSyntax, filePath, originalSource, outQuoteSpans);
				i = scanned.nextPos;
				fields = scanned.fields;
				functions = scanned.functions;
			} else if (abstractConversions.bodyToken.length > 0) {
				i = abstractConversions.bodyNextPos;
			}

			if (shouldRecord) {
				final metadata = ["__hxhx_abstract"].concat(typeParamsMetadata(typeParams.params));
				if (abstractUnderlying.length > 0)
					metadata.push("__hxhx_abstract_underlying=" + abstractUnderlying);
				for (fromType in abstractConversions.fromTypes)
					metadata.push("__hxhx_abstract_from=" + fromType);
				for (toType in abstractConversions.toTypes)
					metadata.push("__hxhx_abstract_to=" + toType);
				out.push(new HxClassDecl(abstractName, false, functions, fields, "", metadata, false, [], abstractVisibility));
			}
		}

		return out;
	}

	static function skipBalancedTypeParams(source:String, openNextPos:Int):Int {
		var depth = 1;
		var braceDepth = 0;
		var parenDepth = 0;
		var bracketDepth = 0;
		var prevWasMinus = false;
		var i = openNextPos;
		while (depth > 0) {
			final tok = scanNextToken(source, i);
			if (tok.text.length == 0)
				return i;
			i = tok.nextPos;
			if (tok.text == "-") {
				prevWasMinus = true;
				continue;
			}
			if (tok.text == ">") {
				if (prevWasMinus) {
					prevWasMinus = false;
					continue;
				}
				if (braceDepth == 0 && parenDepth == 0 && bracketDepth == 0)
					depth -= 1;
				continue;
			}
			prevWasMinus = false;
			switch (tok.text) {
				case "<" if (braceDepth == 0 && parenDepth == 0 && bracketDepth == 0):
					depth += 1;
				case "{":
					braceDepth += 1;
				case "}":
					if (braceDepth > 0)
						braceDepth -= 1;
				case "(":
					parenDepth += 1;
				case ")":
					if (parenDepth > 0)
						parenDepth -= 1;
				case "[":
					bracketDepth += 1;
				case "]":
					if (bracketDepth > 0)
						bracketDepth -= 1;
				case _:
			}
		}
		return i;
	}

	static function scanAbstractUnderlyingType(source:String, start:Int):String {
		var open = scanNextToken(source, start);
		if (open.text == "<") {
			open = scanNextToken(source, skipBalancedTypeParams(source, open.nextPos));
		}
		if (open.text != "(")
			return "";
		final startPos = open.nextPos;
		var endPos = startPos;
		var depth = 1;
		var i = open.nextPos;
		while (depth > 0) {
			final tok = scanNextToken(source, i);
			if (tok.text.length == 0)
				return "";
			i = tok.nextPos;
			if (tok.text == "(") {
				depth += 1;
			} else if (tok.text == ")") {
				depth -= 1;
				if (depth <= 0)
					break;
			}
			endPos = tok.nextPos;
		}
		return StringTools.trim(source.substring(startPos, endPos));
	}

	/**
		Retain the explicit `from` and `to` types written in an abstract header, and locate the
		body's opening `{` or terminating `;` after them. Anonymous structures inside `from`/`to`
		clauses (`from {}`, `to { x:Int }`, `from Base & { y:String }`, `from Int -> { z:Bool }`)
		are consumed as part of their conversion type instead of opening the abstract body early.
	**/
	static function scanAbstractHeaderConversions(source:String, start:Int):{
		fromTypes:Array<String>,
		toTypes:Array<String>,
		bodyToken:String,
		bodyNextPos:Int
	} {
		final fromTypes = new Array<String>();
		final toTypes = new Array<String>();
		var i = start;

		// Skip optional `<TypeParams>` and `(UnderlyingType)` before scanning `from`/`to`.
		var first = scanNextToken(source, i);
		if (first.text == "<") {
			i = skipBalancedTypeParams(source, first.nextPos);
			first = scanNextToken(source, i);
		}
		if (first.text == "(") {
			var pDepth = 1;
			i = first.nextPos;
			while (pDepth > 0) {
				final tok = scanNextToken(source, i);
				if (tok.text.length == 0)
					return {
						fromTypes: fromTypes,
						toTypes: toTypes,
						bodyToken: "",
						bodyNextPos: i
					};
				i = tok.nextPos;
				if (tok.text == "(")
					pDepth += 1;
				else if (tok.text == ")")
					pDepth -= 1;
			}
		}

		var active = "";
		var typeStart = -1;
		var typeEnd = -1;
		var parenDepth = 0;
		var angleDepth = 0;
		var bracketDepth = 0;
		var braceDepth = 0;
		var expectingTypeStart = false;
		var prevWasMinus = false;
		var prevWasDot = false;

		function flush():Void {
			if (active.length == 0)
				return;
			final type = typeStart >= 0 && typeEnd > typeStart ? StringTools.trim(source.substring(typeStart, typeEnd)) : "";
			if (type.length > 0) {
				if (active == "from")
					fromTypes.push(type);
				else
					toTypes.push(type);
			}
			active = "";
			typeStart = -1;
			typeEnd = -1;
		}

		while (true) {
			final tok = scanNextToken(source, i);
			if (tok.text.length == 0) {
				flush();
				return {
					fromTypes: fromTypes,
					toTypes: toTypes,
					bodyToken: "",
					bodyNextPos: i
				};
			}
			final atTop = parenDepth == 0 && angleDepth == 0 && bracketDepth == 0 && braceDepth == 0;
			if (atTop && tok.text == ";") {
				flush();
				return {
					fromTypes: fromTypes,
					toTypes: toTypes,
					bodyToken: ";",
					bodyNextPos: tok.nextPos
				};
			}
			if (atTop && tok.text == "{" && !expectingTypeStart) {
				flush();
				return {
					fromTypes: fromTypes,
					toTypes: toTypes,
					bodyToken: "{",
					bodyNextPos: tok.nextPos
				};
			}
			if (atTop && !expectingTypeStart && !prevWasDot && (tok.text == "from" || tok.text == "to")) {
				flush();
				active = tok.text;
				expectingTypeStart = true;
				prevWasMinus = false;
				prevWasDot = false;
				i = tok.nextPos;
				continue;
			}
			if (active.length > 0) {
				if (typeStart < 0)
					typeStart = tok.startPos;
				typeEnd = tok.nextPos;
			}
			if (tok.text == "-") {
				prevWasMinus = true;
				prevWasDot = false;
			} else if (tok.text == ">") {
				prevWasDot = false;
				if (prevWasMinus) {
					prevWasMinus = false;
					if (atTop)
						expectingTypeStart = true;
				} else {
					if (angleDepth > 0)
						angleDepth--;
					if (parenDepth == 0 && angleDepth == 0 && bracketDepth == 0 && braceDepth == 0)
						expectingTypeStart = false;
				}
			} else {
				prevWasMinus = false;
				prevWasDot = tok.text == ".";
				switch (tok.text) {
					case "{":
						braceDepth++;
						expectingTypeStart = false;
					case "}":
						if (braceDepth > 0)
							braceDepth--;
						if (parenDepth == 0 && angleDepth == 0 && bracketDepth == 0 && braceDepth == 0)
							expectingTypeStart = false;
					case "(":
						parenDepth++;
						expectingTypeStart = false;
					case ")":
						if (parenDepth > 0)
							parenDepth--;
						if (parenDepth == 0 && angleDepth == 0 && bracketDepth == 0 && braceDepth == 0)
							expectingTypeStart = false;
					case "<":
						angleDepth++;
						expectingTypeStart = false;
					case "[":
						bracketDepth++;
						expectingTypeStart = false;
					case "]":
						if (bracketDepth > 0)
							bracketDepth--;
					case "&" | "?" | ":":
						if (atTop)
							expectingTypeStart = true;
					case ".":
					case _:
						if (atTop)
							expectingTypeStart = false;
				}
			}
			i = tok.nextPos;
		}
	}

	public static function scanEnumBodyForCtors(source:String, start:Int):{
		nextPos:Int,
		ctors:Array<{
			name:String,
			args:Array<{name:String, typeHint:String, isOptional:Bool}>,
			metadata:Array<String>,
			returnHint:String
		}>
	} {
		final ctors = new Array<{
			name:String,
			args:Array<{name:String, typeHint:String, isOptional:Bool}>,
			metadata:Array<String>,
			returnHint:String
		}>();

		var depth = 1; // we start just after `{`
		var i = start;
		var pendingMetadata = new Array<String>();

		function scanMetadataText(startPos:Int):{text:String, nextPos:Int} {
			var j = startPos;
			final colon = scanNextToken(source, j);
			if (colon.text == ":")
				j = colon.nextPos;
			final head = scanNextToken(source, j);
			if (!head.isIdent || head.text.length == 0)
				return {text: "", nextPos: startPos};
			final parts = [head.text];
			j = head.nextPos;
			final next = scanNextToken(source, j);
			if (next.text != "(")
				return {text: parts.join(""), nextPos: j};
			parts.push("(");
			j = next.nextPos;
			var parenDepth = 1;
			var prevIsIdent = false;
			while (parenDepth > 0) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return {text: parts.join(""), nextPos: j};
				j = tok.nextPos;
				// Preserve separation between adjacent word tokens (for example `@:op(a in b)`).
				if (prevIsIdent && tok.isIdent)
					parts.push(" ");
				parts.push(tok.text);
				prevIsIdent = tok.isIdent;
				if (tok.text == "(") {
					parenDepth += 1;
				} else if (tok.text == ")") {
					parenDepth -= 1;
				}
			}
			return {text: parts.join(""), nextPos: j};
		}

		function scanFunctionParamListOpen(startPos:Int):{text:String, nextPos:Int, tokenPos:Int} {
			var j = startPos;
			var parenDepth = 0;
			var bracketDepth = 0;
			var braceDepth = 0;
			var angleDepth = 0;
			while (true) {
				final tokenPos = j;
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return {text: tok.text, nextPos: tok.nextPos, tokenPos: tokenPos};
				final atTop = parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 && angleDepth == 0;
				if (atTop && tok.text == "(")
					return {text: tok.text, nextPos: tok.nextPos, tokenPos: tokenPos};
				if (atTop && (tok.text == "{" || tok.text == ";" || tok.text == "="))
					return {text: tok.text, nextPos: tok.nextPos, tokenPos: tokenPos};
				j = tok.nextPos;
				switch (tok.text) {
					case "(":
						parenDepth += 1;
					case ")":
						if (parenDepth > 0)
							parenDepth -= 1;
					case "[":
						bracketDepth += 1;
					case "]":
						if (bracketDepth > 0)
							bracketDepth -= 1;
					case "{":
						braceDepth += 1;
					case "}":
						if (braceDepth > 0)
							braceDepth -= 1;
					case "<":
						angleDepth += 1;
					case ">":
						if (angleDepth > 0)
							angleDepth -= 1;
					case _:
				}
			}
		}

		/** `:Type` after a constructor, up to its terminating `;` or the enum's `}`; empty when absent. */
		function scanCtorReturnHint(startPos:Int):{hint:String, nextPos:Int} {
			final colon = scanNextToken(source, startPos);
			if (colon.text != ":")
				return {hint: "", nextPos: startPos};
			final parts = new Array<String>();
			var j = colon.nextPos;
			var nesting = 0;
			while (true) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0 || (nesting == 0 && (tok.text == ";" || tok.text == "}")))
					return {hint: parts.join(""), nextPos: j};
				parts.push(tok.text);
				j = tok.nextPos;
				switch (tok.text) {
					case "(" | "[" | "{" | "<":
						nesting += 1;
					case ")" | "]" | "}" | ">":
						if (nesting > 0)
							nesting -= 1;
					case _:
				}
			}
		}

		function scanParamTypeHint(startPos:Int):{hint:String, nextPos:Int} {
			final colon = scanNextToken(source, startPos);
			if (colon.text != ":")
				return {hint: "", nextPos: startPos};
			final parts = new Array<String>();
			var j = colon.nextPos;
			var parenDepth = 0;
			var bracketDepth = 0;
			var braceDepth = 0;
			var angleDepth = 0;
			while (true) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return {hint: parts.join(""), nextPos: j};
				final atTop = parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 && angleDepth == 0;
				if (atTop && (tok.text == "," || tok.text == ")" || tok.text == "="))
					return {hint: parts.join(""), nextPos: j};
				parts.push(tok.text);
				j = tok.nextPos;
				switch (tok.text) {
					case "(":
						parenDepth += 1;
					case ")":
						if (parenDepth > 0)
							parenDepth -= 1;
					case "[":
						bracketDepth += 1;
					case "]":
						if (bracketDepth > 0)
							bracketDepth -= 1;
					case "{":
						braceDepth += 1;
					case "}":
						if (braceDepth > 0)
							braceDepth -= 1;
					case "<":
						angleDepth += 1;
					case ">":
						if (angleDepth > 0)
							angleDepth -= 1;
					case _:
				}
			}
		}

		while (true) {
			final t = scanNextToken(source, i);
			i = t.nextPos;
			if (t.text.length == 0)
				break;

			if (!t.isIdent) {
				switch (t.text) {
					case "@":
						if (depth == 1) {
							final meta = scanMetadataText(i);
							if (meta.text.length > 0)
								pendingMetadata.push(meta.text);
							i = meta.nextPos;
						}
					case "{":
						depth += 1;
					case "}":
						depth -= 1;
						if (depth <= 0)
							break;
					case _:
				}
				continue;
			}

			if (depth != 1)
				continue;
			final ctorName = t.text;
			final ctorArgs = new Array<{name:String, typeHint:String, isOptional:Bool}>();
			final ctorMetadata = pendingMetadata.copy();
			pendingMetadata = [];
			// A constructor may declare its own type parameters (`E1<T:String>(v:T)`, `EBinop<C>(...)`),
			// recorded as function type parameters (haxe_ocaml-lfpdo).
			final ctorTypeParams = scanTypeParameterNames(source, i);
			if (ctorTypeParams.nextPos != i) {
				for (entry in functionTypeParamsMetadata(source, i, ctorTypeParams.nextPos))
					ctorMetadata.push(entry);
				i = ctorTypeParams.nextPos;
			}

			// Optional `(a:T, b:U)` parameter list.
			final nt = scanFunctionParamListOpen(i);
			if (nt.text == "(") {
				i = nt.nextPos;
				var parenDepth = 1;
				var bracketDepth = 0;
				var braceDepthInArgs = 0;
				var angleDepth = 0;

				var expectArg = true;
				var pendingOptional = false;
				var pendingRest = false;
				var argIndex = 0;

				while (true) {
					final at = scanNextToken(source, i);
					i = at.nextPos;
					if (at.text.length == 0)
						break;

					if (!at.isIdent) {
						switch (at.text) {
							case "(":
								parenDepth += 1;
							case ")":
								parenDepth -= 1;
								if (parenDepth <= 0)
									break;
							case "[":
								bracketDepth += 1;
							case "]":
								if (bracketDepth > 0)
									bracketDepth -= 1;
							case "{":
								braceDepthInArgs += 1;
								depth += 1;
							case "}":
								if (braceDepthInArgs > 0)
									braceDepthInArgs -= 1;
								depth -= 1;
								if (depth <= 0)
									break;
							case "<":
								angleDepth += 1;
							case ">":
								if (angleDepth > 0)
									angleDepth -= 1;
							case ",":
								if (parenDepth == 1 && bracketDepth == 0 && braceDepthInArgs == 0 && angleDepth == 0) {
									expectArg = true;
									pendingOptional = false;
									pendingRest = false;
								}
							case "?":
								if (expectArg && parenDepth == 1 && bracketDepth == 0 && braceDepthInArgs == 0 && angleDepth == 0)
									pendingOptional = true;
							case "...":
								if (expectArg && parenDepth == 1 && bracketDepth == 0 && braceDepthInArgs == 0 && angleDepth == 0)
									pendingRest = true;
							case _:
						}
						continue;
					}

					if (!expectArg)
						continue;
					if (parenDepth != 1 || bracketDepth != 0 || braceDepthInArgs != 0 || angleDepth != 0)
						continue;

					final nm = at.text;
					final argName = (nm == null || nm.length == 0) ? ("arg" + argIndex) : nm;
					final typeHint = scanParamTypeHint(i);
					i = typeHint.nextPos;
					ctorArgs.push({name: argName, typeHint: typeHint.hint, isOptional: pendingOptional});
					argIndex += 1;
					expectArg = false;
					pendingOptional = false;
					pendingRest = false;
				}
			}

			// A GADT-style constructor declares its result: `EBinop<C>(...):Ex<T>`, `Nil:Stack<TNil>`.
			final ctorReturn = scanCtorReturnHint(i);
			i = ctorReturn.nextPos;
			ctors.push({
				name: ctorName,
				args: ctorArgs,
				metadata: ctorMetadata,
				returnHint: ctorReturn.hint
			});

			// Consume tokens until the terminating `;` so we don't interpret type names
			// as additional constructors.
			var tailParenDepth = 0;
			var tailBracketDepth = 0;
			var tailAngleDepth = 0;
			while (true) {
				final tt = scanNextToken(source, i);
				i = tt.nextPos;
				if (tt.text.length == 0)
					break;
				if (!tt.isIdent) {
					switch (tt.text) {
						case "(":
							tailParenDepth += 1;
						case ")":
							if (tailParenDepth > 0)
								tailParenDepth -= 1;
						case "[":
							tailBracketDepth += 1;
						case "]":
							if (tailBracketDepth > 0)
								tailBracketDepth -= 1;
						case "<":
							tailAngleDepth += 1;
						case ">":
							if (tailAngleDepth > 0)
								tailAngleDepth -= 1;
						case "{":
							depth += 1;
						case "}":
							depth -= 1;
							if (depth <= 0)
								break;
						case ";" | ",":
							if (depth == 1 && tailParenDepth == 0 && tailBracketDepth == 0 && tailAngleDepth == 0)
								break;
						case _:
					}
				}
			}
		}

		return {nextPos: i, ctors: ctors};
	}

	/** Keep enum values and methods from one declaration scan; typing assigns omitted values. */
	public static function scanEnumAbstractBodyForValues(source:String, start:Int, authoredSyntax:Bool = false,
			?outQuoteSpans:Array<Int>):{nextPos:Int, fields:Array<HxFieldDecl>, functions:Array<HxFunctionDecl>} {
		final scanned = scanClassBodyForStatics(source, start, authoredSyntax, null, null, outQuoteSpans);
		final fields = new Array<HxFieldDecl>();
		for (field in scanned.fields) {
			if (HxFieldDecl.getIsStatic(field)) {
				fields.push(field);
				continue;
			}
			// Preserve omitted initializers for shared typing: String and Int
			// abstracts assign different implicit values. An explicit static field
			// is an ordinary field, not an enum value.
			fields.push(new HxFieldDecl(HxFieldDecl.getName(field), HxVisibility.Public, true, HxFieldDecl.getTypeHint(field), HxFieldDecl.getInit(field),
				HxFieldDecl.getMetadata(field).concat(["__hxhx_enum_abstract_value", "inline"]), HxFieldDecl.getPos(field), HxFieldDecl.getEndPos(field),
				false, "inline", "never", HxFieldDecl.getInitText(field)));
		}
		return {nextPos: scanned.nextPos, fields: fields, functions: scanned.functions};
	}

	/**
		Read fields and methods after a type's opening brace, stopping at its close.
		Despite the historical name, this retains instance and static methods for
		classes and abstracts. Bodies and source ranges belong to the declaration;
		later compiler phases decide whether their behavior is supported.
	**/
	public static function scanClassBodyForStatics(source:String, start:Int, authoredSyntax:Bool = false, ?filePath:String, ?originalSource:String,
			?outQuoteSpans:Array<Int>, ?defaultVisibility:HxVisibility):{
		nextPos:Int,
		fields:Array<HxFieldDecl>,
		functions:Array<HxFunctionDecl>
	} {
		final defaultVis = defaultVisibility == null ? HxVisibility.Private : defaultVisibility;
		final fields = new Array<HxFieldDecl>();
		final functions = new Array<HxFunctionDecl>();
		final effectiveFile = filePath == null || filePath.length == 0 ? "?" : filePath;
		final offsetSource = originalSource != null && originalSource.length == source.length ? originalSource : source;
		var offsetCursor = new HxSourceOffsetCursor(offsetSource);
		var offsetCursorHost = 0;
		function rangeForSpan(spanStart:Int, spanEnd:Int):Null<HxSourceRange> {
			if (spanStart < 0 || spanEnd < spanStart || spanEnd > offsetSource.length)
				return null;
			if (spanStart < offsetCursorHost) {
				offsetCursor = new HxSourceOffsetCursor(offsetSource);
				offsetCursorHost = 0;
			}
			final min = offsetCursor.advance(spanStart);
			final max = offsetCursor.advance(spanEnd);
			offsetCursorHost = spanEnd;
			return new HxSourceRange(effectiveFile, min, max);
		}

		var depth = 1; // we start just after `{`
		var i = start;

		var sawStatic = false;
		var sawInline = false;
		var sawMacro = false;
		var sawOverload = false;
		var sawDynamic = false;
		var pendingMetadata = new Array<String>();
		var vis:HxVisibility = defaultVis;
		var declarationStart = -1;

		function noteDeclarationStart(index:Int):Void {
			if (declarationStart < 0)
				declarationStart = index;
		}

		function scanMetadataText(startPos:Int):{text:String, nextPos:Int} {
			var j = startPos;
			final colon = scanNextToken(source, j);
			if (colon.text == ":")
				j = colon.nextPos;
			final head = scanNextToken(source, j);
			if (!head.isIdent || head.text.length == 0)
				return {text: "", nextPos: startPos};
			final parts = [head.text];
			j = head.nextPos;
			final next = scanNextToken(source, j);
			if (next.text != "(")
				return {text: parts.join(""), nextPos: j};
			parts.push("(");
			j = next.nextPos;
			var depth = 1;
			var prevIsIdent = false;
			while (depth > 0) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return {text: parts.join(""), nextPos: j};
				j = tok.nextPos;
				// Preserve separation between adjacent word tokens (for example `@:op(a in b)`).
				if (prevIsIdent && tok.isIdent)
					parts.push(" ");
				parts.push(tok.text);
				prevIsIdent = tok.isIdent;
				if (tok.text == "(") {
					depth += 1;
				} else if (tok.text == ")") {
					depth -= 1;
				}
			}
			return {text: parts.join(""), nextPos: j};
		}

		function scanTypeHintUntil(startPos:Int, stopAtComma:Bool, stopAtUntypedBodyModifier:Bool = false):{hint:String, nextPos:Int} {
			final parts = new Array<String>();
			var j = startPos;
			var parenDepth = 0;
			var bracketDepth = 0;
			var braceDepth = 0;
			var angleDepth = 0;
			var previousCanEndType = false;
			while (true) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return {hint: parts.join(""), nextPos: j};
				final atTop = parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 && angleDepth == 0;
				// Metadata after a return type belongs to the body. Leave it for the
				// statement parser so scoped permissions survive declaration recovery.
				if (atTop && stopAtUntypedBodyModifier && tok.text == "@")
					return {hint: parts.join(""), nextPos: j};
				if (atTop && tok.isIdent && tok.text == "return")
					return {hint: parts.join(""), nextPos: j};
				if (atTop && tok.isIdent && expressionBodyKeywordStartsWithoutReturn(tok.text))
					return {hint: parts.join(""), nextPos: j};
				// Source-native helper scans keep type hints as token text. A return
				// signature may put `untyped` on the line before the body; that token
				// belongs to the body modifier, not to the return type.
				if (atTop && stopAtUntypedBodyModifier && tok.isIdent && tok.text == "untyped")
					return {hint: parts.join(""), nextPos: tok.nextPos};
				// A completed return type needs punctuation before another type name.
				// A bare identifier here starts an expression body, such as `Void log()`.
				// Nested types and the result after `->` remain inside the type hint.
				if (stopAtUntypedBodyModifier && atTop && tok.isIdent && previousCanEndType)
					return {hint: parts.join(""), nextPos: j};
				final startsStructuralType = atTop && tok.text == "{" && parts.length == 0;
				if (atTop
					&& (tok.text == ")"
						|| tok.text == "="
						|| (tok.text == "{" && !startsStructuralType)
						|| tok.text == ";"
						|| (stopAtComma && tok.text == ",")))
					return {hint: parts.join(""), nextPos: j};
				previousCanEndType = tok.isIdent
					|| tok.text == ")"
					|| tok.text == "}"
					|| (tok.text == ">" && (parts.length == 0 || parts[parts.length - 1] != "-"));
				parts.push(tok.text);
				j = tok.nextPos;
				switch (tok.text) {
					case "(":
						parenDepth += 1;
					case ")":
						if (parenDepth > 0)
							parenDepth -= 1;
					case "[":
						bracketDepth += 1;
					case "]":
						if (bracketDepth > 0)
							bracketDepth -= 1;
					case "{":
						braceDepth += 1;
					case "}":
						if (braceDepth > 0)
							braceDepth -= 1;
					case "<":
						angleDepth += 1;
					case ">":
						if (angleDepth > 0)
							angleDepth -= 1;
					case _:
				}
			}
			return {hint: parts.join(""), nextPos: j};
		}

		function scanDefaultValueUntil(startPos:Int):{
			text:String,
			nextPos:Int,
			start:Int,
			end:Int
		} {
			final parts = new Array<String>();
			var j = startPos;
			var spanStart = -1;
			var spanEnd = -1;
			var parenDepth = 0;
			var bracketDepth = 0;
			var braceDepth = 0;
			while (true) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return {
						text: StringTools.trim(parts.join("")),
						nextPos: j,
						start: spanStart,
						end: spanEnd
					};
				final atTop = parenDepth == 0 && bracketDepth == 0 && braceDepth == 0;
				if (atTop && (tok.text == "," || tok.text == ")" || tok.text == "{" || tok.text == ";"))
					return {
						text: StringTools.trim(parts.join("")),
						nextPos: j,
						start: spanStart,
						end: spanEnd
					};
				if (spanStart < 0)
					spanStart = tok.startPos;
				spanEnd = tok.nextPos;
				parts.push(tok.text);
				j = tok.nextPos;
				switch (tok.text) {
					case "(":
						parenDepth += 1;
					case ")":
						if (parenDepth > 0)
							parenDepth -= 1;
					case "[":
						bracketDepth += 1;
					case "]":
						if (bracketDepth > 0)
							bracketDepth -= 1;
					case "{":
						braceDepth += 1;
					case "}":
						if (braceDepth > 0)
							braceDepth -= 1;
					case _:
				}
			}
		}

		function scanFunctionParamListOpen(startPos:Int):{
			isIdent:Bool,
			text:String,
			nextPos:Int,
			startPos:Int
		} {
			var j = startPos;
			var parenDepth = 0;
			var bracketDepth = 0;
			var braceDepth = 0;
			var angleDepth = 0;
			while (true) {
				final tok = scanNextToken(source, j);
				if (tok.text.length == 0)
					return tok;
				final atTop = parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 && angleDepth == 0;
				if (atTop && tok.text == "(")
					return tok;
				if (atTop && (tok.text == "{" || tok.text == ";" || tok.text == "="))
					return tok;
				j = tok.nextPos;
				switch (tok.text) {
					case "(":
						parenDepth += 1;
					case ")":
						if (parenDepth > 0)
							parenDepth -= 1;
					case "[":
						bracketDepth += 1;
					case "]":
						if (bracketDepth > 0)
							bracketDepth -= 1;
					case "{":
						braceDepth += 1;
					case "}":
						if (braceDepth > 0)
							braceDepth -= 1;
					case "<":
						angleDepth += 1;
					case ">":
						if (angleDepth > 0)
							angleDepth -= 1;
					case _:
				}
			}
		}

		function scannedDefaultValueFromText(text:String, ?range:HxSourceRange):HxDefaultValue {
			final trimmed = StringTools.trim(text == null ? "" : text);
			if (trimmed.length == 0)
				return HxDefaultValue.NoDefault;
			if (trimmed == "null")
				return HxDefaultValue.Default(HxExpr.ENull);
			if (trimmed == "true")
				return HxDefaultValue.Default(HxExpr.EBool(true, range));
			if (trimmed == "false")
				return HxDefaultValue.Default(HxExpr.EBool(false, range));
			if ((StringTools.startsWith(trimmed, "\"") && StringTools.endsWith(trimmed, "\""))
				|| (StringTools.startsWith(trimmed, "'") && StringTools.endsWith(trimmed, "'")))
				return HxDefaultValue.Default(HxExpr.EString(trimmed.substr(1, trimmed.length - 2), null, range));
			final intValue = Std.parseInt(trimmed);
			if (intValue != null && Std.string(intValue) == trimmed)
				return HxDefaultValue.Default(HxExpr.EInt(intValue, range));
			return HxDefaultValue.Default(HxExpr.ENull);
		}

		while (true) {
			final t = scanNextToken(source, i);
			i = t.nextPos;
			if (t.text.length == 0)
				break;

			if (!t.isIdent) {
				switch (t.text) {
					case "@":
						if (depth == 1) {
							final meta = scanMetadataText(i);
							if (meta.text.length > 0)
								pendingMetadata.push(meta.text);
							i = meta.nextPos;
						}
					case "{":
						depth += 1;
					case "}":
						depth -= 1;
						if (depth <= 0)
							break;
					case ";":
						if (depth == 1) {
							// Declarations are terminated; reset modifiers.
							sawStatic = false;
							sawInline = false;
							sawMacro = false;
							sawOverload = false;
							sawDynamic = false;
							pendingMetadata = [];
							declarationStart = -1;
							vis = HxVisibility.Private;
						}
					case _:
				}
				continue;
			}

			if (depth != 1)
				continue;

			switch (t.text) {
				case "public":
					noteDeclarationStart(t.startPos);
					vis = HxVisibility.Public;
				case "private":
					noteDeclarationStart(t.startPos);
					vis = HxVisibility.Private;
				case "static":
					noteDeclarationStart(t.startPos);
					sawStatic = true;
				case "inline":
					noteDeclarationStart(t.startPos);
					sawInline = true;
				case "macro":
					noteDeclarationStart(t.startPos);
					sawMacro = true;
				case "overload":
					noteDeclarationStart(t.startPos);
					sawOverload = true;
				case "dynamic":
					noteDeclarationStart(t.startPos);
					sawDynamic = true;
				case "extern":
					noteDeclarationStart(t.startPos);
					pendingMetadata.push("extern");
				case "override":
					// Keep scanning; these can appear between `static` and the declaration keyword.
					noteDeclarationStart(t.startPos);
				case "var" | "final":
					noteDeclarationStart(t.startPos);
					// `final` can introduce either:
					// - a field declaration (`final X = ...;` / `static final X = ...;`), or
					// - a function modifier (`final function f() ...` / `final static function f() ...`).
					//
					// Disambiguate with a small lookahead so we don't accidentally treat
					// `final static function` as a field named `static`.
					if (t.text == "final") {
						var isFieldDecl = false;
						var j = i;
						while (true) {
							final nt = scanNextToken(source, j);
							if (nt.text.length == 0) {
								isFieldDecl = false;
								break;
							}
							j = nt.nextPos;
							if (!nt.isIdent)
								continue;
							switch (nt.text) {
								case "public" | "private" | "static" | "inline" | "macro" | "extern" | "override" | "final":
									continue;
								case "function" | "var":
									isFieldDecl = false;
								case _:
									isFieldDecl = true;
							}
							break;
						}
						if (!isFieldDecl)
							continue;
					}
					// Best-effort: collect static vars/constants by name, ignore initializer and type hint.
					//
					// We still need to consume tokens until the terminating `;` so the outer loop doesn't
					// interpret type/initializer identifiers as class-level declarations.
					final wantStatic = sawStatic;
					final fieldVis = vis;
					var wantName = true;
					var parenDepth = 0;
					var bracketDepth = 0;
					var angleDepth = 0;
					// Before `=`, angle brackets belong to the field type. In the
					// initializer they are comparison/shift operators and must not
					// suppress the declaration's terminating semicolon.
					var inInitializer = false;
					var fieldDone = false;

					while (!fieldDone) {
						final ft = scanNextToken(source, i);
						i = ft.nextPos;
						if (ft.text.length == 0)
							break;

						if (!ft.isIdent) {
							switch (ft.text) {
								case "{":
									depth += 1;
								case "}":
									depth -= 1;
									if (depth <= 0) fieldDone = true;
								case "(":
									if (depth == 1) parenDepth += 1;
								case ")":
									if (depth == 1 && parenDepth > 0) parenDepth -= 1;
								case "[":
									if (depth == 1) bracketDepth += 1;
								case "]":
									if (depth == 1 && bracketDepth > 0) bracketDepth -= 1;
								case "<":
									if (depth == 1 && !inInitializer) angleDepth += 1;
								case ">":
									if (depth == 1 && !inInitializer && angleDepth > 0) angleDepth -= 1;
								case "=":
									if (depth == 1 && parenDepth == 0 && bracketDepth == 0 && angleDepth == 0) inInitializer = true;
								case ",":
									if (depth == 1 && parenDepth == 0 && bracketDepth == 0 && angleDepth == 0) {
										wantName = true;
										inInitializer = false;
									}
								case ";":
									if (depth == 1 && parenDepth == 0 && bracketDepth == 0 && angleDepth == 0) fieldDone = true;
								case _:
							}
							continue;
						}

						if (depth != 1)
							continue;
						if (!wantName)
							continue;

						final name = ft.text;
						wantName = false;
						if (name == null || name.length == 0)
							continue;
						final accessors = scanFieldPropertyAccessors(source, ft.nextPos);
						final typeHint = scanFieldTypeHint(source, ft.nextPos);
						final initSpan = scanFieldInitializerSpan(source, ft.nextPos);
						final initRange = rangeForSpan(initSpan.start, initSpan.end);
						final fieldMetadata = pendingMetadata.copy();
						if (sawInline)
							fieldMetadata.push("inline");
						fields.push(new HxFieldDecl(name, fieldVis, wantStatic, typeHint,
							parseModuleStaticInitExpr(initSpan.text, initRange, effectiveFile, initSpan.start, outQuoteSpans), fieldMetadata,
							posFromIndex(source, declarationStart), posFromIndex(source, scanFieldDeclarationEnd(source, ft.nextPos)), t.text == "final",
							accessors.getter, accessors.setter, initSpan.text));
					}

					sawStatic = false;
					sawInline = false;
					sawMacro = false;
					sawOverload = false;
					sawDynamic = false;
					pendingMetadata = [];
					declarationStart = -1;
					vis = defaultVis;
					if (depth <= 0)
						break;
				case "function":
					noteDeclarationStart(t.startPos);
					// Best-effort: collect function name + arity + static flag from the scanned class body.
					//
					// Why include non-static functions:
					// - The focused declaration scanner can recover a more complete method surface
					//   than the current structured parser for some std modules.
					// - `ParserStage.enrichPureParserDecl` uses this scanned surface to reconcile
					//   static metadata without introducing another language parser.
					// - Capturing only static functions hides useful "this is non-static" evidence and
					//   can leave call-site receiver injection broken (partial applications at OCaml link-time).
					final wantStaticFn = sawStatic;
					final fnVis = vis;

					var nameTok = scanNextToken(source, i);
					while (nameTok.text.length > 0 && !nameTok.isIdent)
						nameTok = scanNextToken(source, nameTok.nextPos);
					final fnName = (nameTok.isIdent && nameTok.text.length > 0) ? nameTok.text : "";
					i = nameTok.nextPos;
					final functionTypeParamsStart = i;
					final functionTypeParams = scanTypeParameterNames(source, i);
					i = functionTypeParams.nextPos;

					// Seek `(` for the parameter list while skipping generic type-parameter
					// constraints such as `<A:{x:Int} & {y:Float}>`.
					final sigTok = scanFunctionParamListOpen(i);

					var args = new Array<HxFunctionArg>();
					if (sigTok.text == "(") {
						i = sigTok.nextPos;
						var parenDepth = 1;
						var bracketDepth = 0;
						var braceDepthInArgs = 0;
						var angleDepth = 0;

						var expectArg = true;
						var pendingOptional = false;
						var pendingRest = false;
						var pendingArgumentMetadata = new Array<String>();
						var argIndex = 0;

						while (true) {
							final at = scanNextToken(source, i);
							i = at.nextPos;
							if (at.text.length == 0)
								break;

							if (!at.isIdent) {
								switch (at.text) {
									case "@":
										if (expectArg && parenDepth == 1 && bracketDepth == 0 && braceDepthInArgs == 0 && angleDepth == 0) {
											final meta = scanMetadataText(i);
											if (meta.text.length > 0) {
												pendingArgumentMetadata.push(StringTools.trim(source.substring(at.startPos, meta.nextPos)));
												i = meta.nextPos;
											}
										}
									case "(":
										parenDepth += 1;
									case ")":
										parenDepth -= 1;
										if (parenDepth <= 0) break;
									case "[":
										bracketDepth += 1;
									case "]":
										if (bracketDepth > 0) bracketDepth -= 1;
									case "{":
										braceDepthInArgs += 1;
										depth += 1;
									case "}":
										if (braceDepthInArgs > 0)
											braceDepthInArgs -= 1;
										depth -= 1;
										if (depth <= 0) break;
									case "<":
										angleDepth += 1;
									case ">":
										if (angleDepth > 0) angleDepth -= 1;
									case ",":
										if (parenDepth == 1 && bracketDepth == 0 && braceDepthInArgs == 0 && angleDepth == 0) {
											expectArg = true;
											pendingOptional = false;
											pendingRest = false;
											pendingArgumentMetadata = [];
										}
									case "?":
										if (expectArg && parenDepth == 1 && bracketDepth == 0 && braceDepthInArgs == 0 && angleDepth == 0)
											pendingOptional = true;
									case "...":
										if (expectArg && parenDepth == 1 && bracketDepth == 0 && braceDepthInArgs == 0 && angleDepth == 0) pendingRest = true;
									case _:
								}
								continue;
							}

							if (!expectArg)
								continue;
							if (parenDepth != 1 || bracketDepth != 0 || braceDepthInArgs != 0 || angleDepth != 0)
								continue;

							final nm = at.text;
							final argName = (nm == null || nm.length == 0) ? ("arg" + argIndex) : nm;
							var argType = "";
							var defaultValue:HxDefaultValue = HxDefaultValue.NoDefault;
							var defaultValueText = "";
							final argumentMetadata = pendingArgumentMetadata.copy();
							final colonTok = scanNextToken(source, i);
							if (colonTok.text == ":") {
								final scannedType = scanTypeHintUntil(colonTok.nextPos, true);
								argType = scannedType.hint;
								i = scannedType.nextPos;
							}
							final defaultTok = scanNextToken(source, i);
							if (defaultTok.text == "=") {
								final scannedDefault = scanDefaultValueUntil(defaultTok.nextPos);
								defaultValueText = scannedDefault.text;
								defaultValue = scannedDefaultValueFromText(defaultValueText, rangeForSpan(scannedDefault.start, scannedDefault.end));
								i = scannedDefault.nextPos;
							}
							// Scanned helper declarations share the method parser's rest
							// container contract; the written element is not a body value.
							args.push(HxFunctionSyntaxParser.methodArgument(new HxFunctionArg(argName, argType, defaultValue, pendingOptional, pendingRest,
								defaultValueText, argumentMetadata)));
							argIndex += 1;
							expectArg = false;
							pendingOptional = false;
							pendingRest = false;
							pendingArgumentMetadata = [];
						}
					} else {
						i = sigTok.startPos;
					}

					var returnType = "";
					final returnTok = scanNextToken(source, i);
					if (returnTok.text == ":") {
						final scannedReturn = scanTypeHintUntil(returnTok.nextPos, false, true);
						returnType = scannedReturn.hint;
						i = scannedReturn.nextPos;
					}

					final bodyBraced = scanNextToken(source, i).text == "{";
					final bodyCapture = scanFunctionBody(source, i, true, authoredSyntax, outQuoteSpans);
					// Parsing owns the authored body, including branches and unsupported
					// syntax nodes. Typing and target checks must see those nodes rather
					// than an empty method that silently loses its behavior.
					final body = bodyCapture.body;
					final bodyText = bodyCapture.bodyText;
					if (bodyCapture.nextPos > i)
						i = bodyCapture.nextPos;

					if (fnName.length > 0) {
						final metadata = pendingMetadata.copy()
							.concat(functionTypeParamsMetadata(source, functionTypeParamsStart, functionTypeParams.nextPos));
						if (sawInline)
							metadata.push("inline");
						if (sawMacro)
							metadata.push("macro");
						if (sawOverload)
							metadata.push("overload");
						if (sawDynamic)
							metadata.push("dynamic");
						functions.push(new HxFunctionDecl(fnName, fnVis, wantStaticFn, args, returnType, body, "", metadata,
							posFromIndex(source, declarationStart), posFromIndex(source, i), bodyText, bodyCapture.hasBody, false, bodyBraced));
					}

					sawStatic = false;
					sawInline = false;
					sawMacro = false;
					sawOverload = false;
					sawDynamic = false;
					pendingMetadata = [];
					declarationStart = -1;
					vis = defaultVis;
				case _:
			}
		}

		return {nextPos: i, fields: fields, functions: functions};
	}

	/**
		Convert a lightweight scanner offset into the same 1-based source position
		shape produced by `HxParser`, so later declaration enrichment can report
		diagnostics against scanned helper declarations instead of line 0.
	**/
	static function posFromIndex(source:String, index:Int):HxPos {
		if (source == null || index < 0 || index > source.length)
			return HxPos.unknown();
		var line = 1;
		var lineStart = 0;
		var i = 0;
		while (i < index) {
			final c = source.charCodeAt(i);
			i += 1;
			if (c == "\n".code) {
				line += 1;
				lineStart = i;
			}
		}
		return new HxPos(index, line, index - lineStart + 1);
	}

	static function scanFieldTypeHint(source:String, start:Int):String {
		var i = start;
		var colonAt = -1;
		var parenDepth = 0;
		var bracketDepth = 0;
		var angleDepth = 0;
		while (i < source.length) {
			final c = source.charCodeAt(i);
			if (c == "\"".code || c == "'".code) {
				i = skipQuotedSource(source, i);
				continue;
			}
			switch (c) {
				case ":".code:
					if (parenDepth == 0 && bracketDepth == 0 && angleDepth == 0 && colonAt < 0)
						colonAt = i;
				case "(".code:
					parenDepth += 1;
				case ")".code:
					if (parenDepth > 0)
						parenDepth -= 1;
				case "[".code:
					bracketDepth += 1;
				case "]".code:
					if (bracketDepth > 0)
						bracketDepth -= 1;
				case "<".code:
					angleDepth += 1;
				case ">".code:
					if (angleDepth > 0)
						angleDepth -= 1;
				case "=".code | ",".code | ";".code | "}".code:
					if (parenDepth == 0 && bracketDepth == 0 && angleDepth == 0)
						return colonAt < 0 ? "" : StringTools.trim(source.substring(colonAt + 1, i));
				case _:
			}
			i += 1;
		}
		return "";
	}

	static function scanFieldPropertyAccessors(source:String, start:Int):{getter:String, setter:String} {
		final open = scanNextToken(source, start);
		if (open.text != "(")
			return {getter: "", setter: ""};
		final getter = scanNextToken(source, open.nextPos);
		if (getter.text.length == 0 || !getter.isIdent)
			return {getter: "", setter: ""};
		final comma = scanNextToken(source, getter.nextPos);
		if (comma.text != ",")
			return {getter: "", setter: ""};
		final setter = scanNextToken(source, comma.nextPos);
		if (setter.text.length == 0 || !setter.isIdent)
			return {getter: "", setter: ""};
		final close = scanNextToken(source, setter.nextPos);
		if (close.text != ")")
			return {getter: "", setter: ""};
		return {getter: getter.text, setter: setter.text};
	}

	static function scanFieldInitializerSpan(source:String, start:Int):{text:String, start:Int, end:Int} {
		var i = start;
		var parenDepth = 0;
		var bracketDepth = 0;
		var braceDepth = 0;
		var equalsAt = -1;
		while (i < source.length) {
			final c = source.charCodeAt(i);
			if (c == "\"".code || c == "'".code) {
				i = skipQuotedSource(source, i);
				continue;
			}
			switch (c) {
				case "(".code:
					parenDepth += 1;
				case ")".code:
					if (parenDepth > 0)
						parenDepth -= 1;
				case "[".code:
					bracketDepth += 1;
				case "]".code:
					if (bracketDepth > 0)
						bracketDepth -= 1;
				case "{".code:
					braceDepth += 1;
				case "}".code:
					if (braceDepth == 0)
						return {text: "", start: -1, end: -1};
					braceDepth -= 1;
				case "=".code:
					if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 && equalsAt < 0)
						equalsAt = i;
				case ",".code | ";".code:
					if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0) {
						if (equalsAt < 0)
							return {text: "", start: -1, end: -1};
						var s = equalsAt + 1;
						var e = i;
						while (s < e && isSpaceChar(source.charCodeAt(s)))
							s += 1;
						while (e > s && isSpaceChar(source.charCodeAt(e - 1)))
							e -= 1;
						return {text: source.substring(s, e), start: s, end: e};
					}
				case _:
			}
			i += 1;
		}
		return {text: "", start: -1, end: -1};
	}

	static function isSpaceChar(c:Int):Bool
		return c == 32 || c == 9 || c == 10 || c == 13;

	static function scanFieldDeclarationEnd(source:String, start:Int):Int {
		var i = start;
		var parenDepth = 0;
		var bracketDepth = 0;
		var braceDepth = 0;
		while (i < source.length) {
			final c = source.charCodeAt(i);
			if (c == "\"".code || c == "'".code) {
				i = skipQuotedSource(source, i);
				continue;
			}
			switch (c) {
				case "(".code:
					parenDepth += 1;
				case ")".code:
					if (parenDepth > 0)
						parenDepth -= 1;
				case "[".code:
					bracketDepth += 1;
				case "]".code:
					if (bracketDepth > 0)
						bracketDepth -= 1;
				case "{".code:
					braceDepth += 1;
				case "}".code:
					if (braceDepth == 0)
						return i;
					braceDepth -= 1;
				case ";".code:
					if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0)
						return i + 1;
				case _:
			}
			i += 1;
		}
		return i;
	}

	static function skipQuotedSource(source:String, start:Int):Int {
		final quote = source.charCodeAt(start);
		var i = start + 1;
		while (i < source.length) {
			final c = source.charCodeAt(i);
			i += 1;
			if (c == "\\".code) {
				if (i < source.length)
					i += 1;
				continue;
			}
			if (c == quote)
				break;
		}
		return i;
	}

	static function parseSimpleInitExpr(raw:String, ?range:HxSourceRange):Null<HxExpr> {
		final text = raw == null ? "" : StringTools.trim(raw);
		if (text.length == 0)
			return null;
		if (StringTools.startsWith(text, "untyped ") || StringTools.startsWith(text, "if "))
			return null;
		if (text == "null")
			return ENull;
		if (text == "true")
			return EBool(true, range);
		if (text == "false")
			return EBool(false, range);
		if (text.length >= 2 && StringTools.startsWith(text, "\"") && StringTools.endsWith(text, "\""))
			return EString(text.substr(1, text.length - 2), null, range);
		final intRe = ~/^-?[0-9]+$/;
		if (intRe.match(text))
			return EInt(Std.parseInt(text), range);
		return null;
	}

	static function parseModuleStaticInitExpr(raw:String, ?range:HxSourceRange, ?filePath:String, ?initStartHost:Int, ?outQuoteSpans:Array<Int>):Null<HxExpr> {
		final simple = parseSimpleInitExpr(raw, range);
		if (simple != null)
			return simple;
		final text = raw == null ? "" : StringTools.trim(raw);
		if (text.length == 0)
			return null;
		final skipUnsupportedPrefix = StringTools.startsWith(text, "untyped ") || StringTools.startsWith(text, "if ");
		final canCollectSpans = outQuoteSpans != null && initStartHost != null && initStartHost >= 0 && text == raw;
		if (skipUnsupportedPrefix && (!canCollectSpans || text.indexOf("macro") < 0))
			return null;
		try {
			final expr = HxMacroQuotationMask.parseExprCollectingQuoteSpans(text, filePath, canCollectSpans ? initStartHost : -1,
				canCollectSpans ? outQuoteSpans : null);
			return skipUnsupportedPrefix || hasUnsupportedExpr(expr) ? null : expr;
		} catch (_:HxParseError) {
			return null;
		} catch (_:String) {
			return null;
		}
	}

	/** Declaration recovery delegates unbraced body boundaries to the statement parser. */
	static function scanFunctionBody(source:String, start:Int, capture:Bool = true, authoredSyntax:Bool = false, ?outQuoteSpans:Array<Int>):{
		body:Array<HxStmt>,
		bodyText:String,
		nextPos:Int,
		hasBody:Bool
	} {
		final token = scanNextToken(source, start);
		if (token.text == ";" || token.text.length == 0)
			return {
				body: [],
				bodyText: "",
				nextPos: token.nextPos,
				hasBody: false
			};
		if (token.text != "{") {
			final parsed = HxParser.parseUnbracedFunctionBodyAt(source, start, authoredSyntax, capture ? outQuoteSpans : null);
			return capture ? parsed : {
				body: [],
				bodyText: "",
				nextPos: parsed.nextPos,
				hasBody: true
			};
		}
		final block = scanBalancedBlock(source, token.nextPos);
		if (!capture)
			return {
				body: [],
				bodyText: "",
				nextPos: block.nextPos,
				hasBody: true
			};
		var body = new Array<HxStmt>();
		if (block.bodyText.length > 0) {
			try {
				body = HxParser.parseFunctionBodyTextAt(block.bodyText, source, token.nextPos, authoredSyntax, outQuoteSpans);
				if (hasUnsupportedStmtList(body))
					body = [];
			} catch (_:HxParseError) {
				body = [];
			} catch (_:String) {
				body = [];
			}
		}
		return {
			body: body,
			bodyText: block.bodyText,
			nextPos: block.nextPos,
			hasBody: true
		};
	}

	static function expressionBodyKeywordStartsWithoutReturn(text:String):Bool {
		return switch (text) {
			case "for" | "this" | "switch" | "if" | "while" | "do" | "try":
				true;
			case _:
				false;
		}
	}

	static function leadingWhitespaceLength(text:String):Int {
		if (text == null || text.length == 0)
			return 0;
		var i = 0;
		while (i < text.length) {
			final c = text.charCodeAt(i);
			if (c != " ".code && c != "\t".code && c != "\n".code && c != "\r".code)
				break;
			i += 1;
		}
		return i;
	}

	public static function hasUnsupportedStmtList(stmts:Array<HxStmt>):Bool {
		for (stmt in stmts)
			if (hasUnsupportedStmt(stmt))
				return true;
		return false;
	}

	static function hasUnsupportedStmt(stmt:HxStmt):Bool {
		return switch (stmt) {
			case SGuardedSwitch(_, _, _, _, _): throw "backend guarded switch cannot reach source statement analysis";
			case STargetScope(_, _, _): throw "native target scope is not valid in this source or target phase";
			case SBlock(stmts, _):
				hasUnsupportedStmtList(stmts);
			case SVar(_, _, init, _):
				hasUnsupportedExpr(init);
			case SIf(cond, thenBranch, elseBranch, _): hasUnsupportedExpr(cond) || hasUnsupportedStmt(thenBranch) || (elseBranch != null
					&& hasUnsupportedStmt(elseBranch));
			case SWhile(cond, body, _) | SDoWhile(body, cond, _): hasUnsupportedExpr(cond) || hasUnsupportedStmt(body);
			case SForIn(_, iterable, body, _) | SForKeyValue(_, _, iterable, body, _): hasUnsupportedExpr(iterable) || hasUnsupportedStmt(body);
			case STry(tryBody, catches, _):
				if (hasUnsupportedStmt(tryBody)) true; else {
					var found = false;
					for (c in catches)
						if (hasUnsupportedStmt(c.body))
							found = true;
					found;
				}
			case SSwitch(scrutinee, _, bodies, _):
				if (hasUnsupportedExpr(scrutinee)) true; else {
					var found = false;
					for (body in bodies)
						if (hasUnsupportedStmt(body))
							found = true;
					found;
				}
			case SReturn(expr, _) | SThrow(expr, _) | SExpr(expr, _):
				hasUnsupportedExpr(expr);
			case SReturnVoid(_) | SBreak(_) | SContinue(_):
				false;
		}
	}

	static function hasUnsupportedExpr(expr:Null<HxExpr>):Bool {
		if (expr == null)
			return false;
		return switch (expr) {
			case EUnsupported(_):
				true;
			case EPrivateAccess(obj, _), EParenthesized(obj, _), EField(obj, _), ENullSafeField(obj, _), EUnop(_, _, obj), ECast(obj, _), ECheckType(obj, _),
				EUntyped(obj), EReturn(obj), EThrow(obj, _):
				hasUnsupportedExpr(obj);
			case ECall(obj, args):
				if (hasUnsupportedExpr(obj)) true; else {
					var found = false;
					for (arg in args)
						if (hasUnsupportedExpr(arg))
							found = true;
					found;
				}
			case EVars(declarations):
				for (declaration in declarations)
					if (hasUnsupportedExpr(HxExprVarDecl.getInitializer(declaration)))
						return true;
				false;
			case EVariableDeclaration(_, _, initializer, _, _, _): hasUnsupportedExpr(initializer);
			case EWhile(condition, body, _, _, loopKind):
				if (hasUnsupportedExpr(condition)) true; else {
					var found = false;
					for (entry in body)
						if (hasUnsupportedExpr(entry))
							found = true;
					found;
				}
			case EBreak(_) | EContinue(_): false;
			case ESourceTry(_, bodies, _):
				var unsupported = false;
				for (body in bodies)
					unsupported = unsupported || hasUnsupportedExpr(body);
				unsupported;
			case ESourceFor(_, iterable, body, _): hasUnsupportedExpr(iterable) || hasUnsupportedExpr(body);
			case EBinop(_, left, right), EArrayAccess(left, right), ERange(left, right),
				EDiscardThen(left, right): hasUnsupportedExpr(left) || hasUnsupportedExpr(right);
			case ETernary(cond, thenExpr, elseExpr),
				ESourceIf(cond, thenExpr, elseExpr, _): hasUnsupportedExpr(cond) || hasUnsupportedExpr(thenExpr) || hasUnsupportedExpr(elseExpr);
			case EAnon(_, values) | EArrayDecl(values):
				for (value in values)
					if (hasUnsupportedExpr(value))
						return true;
				false;
			case ELambda(_, body):
				hasUnsupportedExpr(body);
			case EMacroExpr(inner, _):
				hasUnsupportedExpr(inner);
			case ESwitch(scrutinee, _, exprs):
				if (hasUnsupportedExpr(scrutinee)) true; else {
					var found = false;
					for (value in exprs)
						if (hasUnsupportedExpr(value))
							found = true;
					found;
				}
			case ENew(_, args):
				for (arg in args)
					if (hasUnsupportedExpr(arg))
						return true;
				false;
			case EArrayComprehension(_, iterable, guardExpr, yieldExpr): hasUnsupportedExpr(iterable) || (guardExpr != null && hasUnsupportedExpr(guardExpr)) || hasUnsupportedExpr(yieldExpr);
			case ESwitchRaw(_) | ETryCatchRaw(_):
				true;
			case _:
				false;
		}
	}

	static function scanBalancedBlock(source:String, start:Int):{bodyText:String, nextPos:Int} {
		final bodyStart = start;
		var depth = 1;
		var i = start;
		while (true) {
			final tok = scanNextToken(source, i);
			if (tok.text.length == 0)
				return {bodyText: "", nextPos: i};
			i = tok.nextPos;
			if (tok.text == "{") {
				depth += 1;
			} else if (tok.text == "}") {
				depth -= 1;
				if (depth <= 0)
					return {bodyText: source.substring(bodyStart, tok.nextPos - 1), nextPos: tok.nextPos};
			}
		}
		return {bodyText: "", nextPos: i};
	}

	public static function scanNextToken(source:String, start:Int):{
		isIdent:Bool,
		text:String,
		nextPos:Int,
		startPos:Int
	} {
		final len = source.length;
		var i = start;

		inline function isWs(c:Int):Bool
			return c == 9 || c == 10 || c == 13 || c == 32;
		inline function isIdentStart(c:Int):Bool
			return (c >= "A".code && c <= "Z".code) || (c >= "a".code && c <= "z".code) || c == "_".code;
		inline function isIdentPart(c:Int):Bool
			return isIdentStart(c) || (c >= "0".code && c <= "9".code);

		while (i < len) {
			final c = source.charCodeAt(i);
			if (isWs(c)) {
				i += 1;
				continue;
			}

			// Line comment
			if (c == "/".code && i + 1 < len && source.charCodeAt(i + 1) == "/".code) {
				i += 2;
				while (i < len) {
					final cc = source.charCodeAt(i);
					i += 1;
					if (cc == "\n".code)
						break;
				}
				continue;
			}

			// Block comment
			if (c == "/".code && i + 1 < len && source.charCodeAt(i + 1) == "*".code) {
				i += 2;
				while (i + 1 < len) {
					if (source.charCodeAt(i) == "*".code && source.charCodeAt(i + 1) == "/".code) {
						i += 2;
						break;
					}
					i += 1;
				}
				continue;
			}

			// String literal ("..." or '...')
			if (c == "\"".code || c == "'".code) {
				final startString = i;
				final quote = c;
				i += 1;
				while (i < len) {
					final cc = source.charCodeAt(i);
					i += 1;
					if (cc == "\\".code) {
						// skip escaped char
						if (i < len)
							i += 1;
						continue;
					}
					if (cc == quote)
						break;
				}
				return {
					isIdent: false,
					text: source.substr(startString, i - startString),
					nextPos: i,
					startPos: startString
				};
			}

			// Regex literal: ~/.../
			if (c == "~".code && i + 1 < len && source.charCodeAt(i + 1) == "/".code) {
				final startRegex = i;
				i += 2;
				while (i < len) {
					final cc = source.charCodeAt(i);
					i += 1;
					if (cc == "\\".code) {
						if (i < len)
							i += 1;
						continue;
					}
					if (cc == "/".code)
						break;
				}
				// flags
				while (i < len && isIdentPart(source.charCodeAt(i)))
					i += 1;
				return {
					isIdent: false,
					text: source.substr(startRegex, i - startRegex),
					nextPos: i,
					startPos: startRegex
				};
			}

			if (isIdentStart(c)) {
				final startIdent = i;
				i += 1;
				while (i < len && isIdentPart(source.charCodeAt(i)))
					i += 1;
				return {
					isIdent: true,
					text: source.substr(startIdent, i - startIdent),
					nextPos: i,
					startPos: startIdent
				};
			}

			// Ellipsis
			if (c == ".".code && i + 2 < len && source.charCodeAt(i + 1) == ".".code && source.charCodeAt(i + 2) == ".".code) {
				return {
					isIdent: false,
					text: "...",
					nextPos: i + 3,
					startPos: i
				};
			}

			// Single-char symbol
			return {
				isIdent: false,
				text: String.fromCharCode(c),
				nextPos: i + 1,
				startPos: i
			};
		}

		return {
			isIdent: false,
			text: "",
			nextPos: len,
			startPos: len
		};
	}
}

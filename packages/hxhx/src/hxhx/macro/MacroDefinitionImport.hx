package hxhx.macro;

import HxTypeSyntax.HxTypeSyntaxArgument;
import HxTypeSyntax.HxTypeSyntaxField;
import HxTypeSyntax.HxTypeSyntaxFieldKind;
import HxTypeSyntax.HxTypeSyntaxParameter;
import haxe.ds.StringMap;
import haxe.macro.Expr;
import hxhxmacrohost.MacroContextWire;

/**
	A type definition that hxhx cannot turn into parser declarations yet, or an invalid one.
	`MacroContextHostServices` reports it to the plugin as `unsupported` or `invalid`.
**/
class MacroDefinitionError {
	public final kind:String;
	public final message:String;

	public function new(kind:String, message:String) {
		this.kind = kind;
		this.message = message;
	}
}

/**
	Turn the type definitions of `Context.defineModule` and `Context.defineType` into one parsed
	module, built directly as parser declarations (no source text is rendered or parsed).

	Why
	- Upstream Haxe 4.3.7 types macro-defined types into a new module registered with the calling
	  compilation. hxhx queues the imported `ResolvedModule` in `MacroState.defineModule`, so the
	  typer indexes and checks it using the same `HxModuleDecl` / `HxClassDecl` declarations that
	  `HxParser` builds for authored `.hx` files.

	What callers can define
	- `TDClass`: nominal classes and interfaces, including `extends`, `implements`, `isExtern`,
	  type parameters (with constraints and defaults), metadata, and members (`FVar`, `FProp`,
	  `FFun` including generic methods and `haxe.Rest<T>` rest parameters).
	- `TDAbstract`: ordinary abstracts, `enum abstract`s (`AbEnum` flag or legacy `@:enum`
	  metadata), `@:coreType` abstracts without an underlying type, implicit header conversions from
	  both `AbstractFlag` (`AbFrom`, `AbTo`) and the `from`/`to` arrays, type parameters (with
	  constraints and defaults), `isExtern`, metadata, constructors, cast methods (`@:from`/`@:to`),
	  properties, static fields, and enum-abstract value fields.
	- `TDField`: module-level functions, variables, finals, and properties (`FFun`, `FVar`,
	  `FProp`). Module fields are always static and default to `Public` unless `APrivate` is
	  present. Module functions carry `isModuleLevel = true` so plain `import pkg.Mod;` exposes them
	  without exposing ordinary class statics. `TypeDefinition.fields` and `TypeDefinition.params`
	  are ignored on `TDField`, matching Haxe 4.3.7 (generic module functions put their type
	  parameters on `FFun(f).params`).
	- Imports and usings become module directives (`INormal`, `IAsName`, `IAll`, `using`).

	Invariants and current limits
	- Every type definition's `pack` must match the package portion of `modulePath` (`invalid`
	  otherwise). Duplicate module declaration names, colliding `TDField`/primary-member names, and
	  duplicate non-overload members within a class or abstract are rejected as `invalid`.
	- Non-`@:coreType` abstracts must declare an underlying `tthis`; `@:coreType` abstracts must
	  omit `tthis` (both violations fail as `invalid`).
	- Not yet implemented (reported as `unsupported`): `TDEnum`, `TDStructure`, `TDAlias`,
	  abstract classes (`TDClass(..., isAbstract = true)`), nested type-parameter type-parameters,
	  default types on function type parameters, and metadata parameters outside constants, paths,
	  calls, arrays, object literals, unary `-`/`!`, and parentheses.
	- Positions: syntax the macro built keeps no source position yet (`haxe_ocaml-9sj5p.2`).
**/
class MacroDefinitionImport {
	/**
		Import the `Array<Field>` returned by a `@:build` or `@:autoBuild` macro into parser
		`HxFunctionDecl` and `HxFieldDecl` declarations for class/abstract `ownerName`.

		Reuses the same `memberOf` rules as `Context.defineModule` (`FVar`, `FProp`, `FFun`, all
		`Access` flags including `AOverride`, metadata with arguments, generic method type
		parameters, `haxe.Rest<T>` parameters, duplicate member detection, and member spans).
	**/
	public static function importBuildFields(fields:Array<Field>, ownerName:String, callFile:String, isEnumAbstract:Bool = false,
			?defaultVisibility:HxVisibility, ?singleQuotedOut:haxe.ds.StringMap<String>):{
		functions:Array<HxFunctionDecl>,
		fields:Array<HxFieldDecl>
	} {
		if (fields == null)
			throw invalid("build fields for `" + ownerName + "` are missing");
		final effectiveOwner = ownerName == null || StringTools.trim(ownerName).length == 0 ? "<build>" : ownerName;
		final effectiveFile = callFile == null || callFile.length == 0 ? "<build>" : callFile;
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(effectiveFile), singleQuotedOut);
		final functions = new Array<HxFunctionDecl>();
		final vars = new Array<HxFieldDecl>();
		final seenMembers = new StringMap<String>();
		final fallbackVisibility = defaultVisibility == null ? HxVisibility.Private : defaultVisibility;
		for (field in fields)
			memberOf(field, effectiveOwner, importer, functions, vars, isEnumAbstract, seenMembers, fallbackVisibility);
		return {functions: functions, fields: vars};
	}

	/**
		Build one `ResolvedModule` for `modulePath` from macro-supplied `types`, `imports`, and
		`usings`.

		When a module defines `TDField` entries alongside a nominal type named `moduleName`, those
		module fields attach to that primary `HxClassDecl` (matching `HxParser.parseModule`) after
		verifying no member name collides. When a module defines `TDField` entries with no nominal
		type named `moduleName` (including modules consisting solely of `TDField`s or `defineType`
		on a `TDField`), a dedicated holder `HxClassDecl` named `moduleName` owns them so
		`pkg.Mod.field` and `import pkg.Mod;` resolve without leaking module fields onto unrelated
		helper types in the same module.
	**/
	public static function module(modulePath:String, types:Array<TypeDefinition>, imports:Null<Array<ImportExpr>>, usings:Null<Array<TypePath>>,
			callFile:String):ResolvedModule {
		final segments = modulePath == null ? [] : modulePath.split(".");
		if (segments.length == 0 || segments.filter(segment -> segment.length == 0).length > 0)
			throw invalid("`" + modulePath + "` is not a module path");
		if (types == null || types.length == 0)
			throw invalid("module `" + modulePath + "` defines no types");
		final packagePath = segments.slice(0, segments.length - 1).join(".");
		final moduleName = segments[segments.length - 1];
		final singleQuotedStrings = new StringMap<String>();
		final importer = new MacroSyntaxImport(new MacroSyntaxPositions(callFile), singleQuotedStrings);
		final classes = new Array<HxClassDecl>();
		final moduleFunctions = new Array<HxFunctionDecl>();
		final moduleFields = new Array<HxFieldDecl>();
		final seenModuleDecls = new StringMap<Bool>();
		var hasToplevelMain = false;

		for (definition in types) {
			if (definition == null)
				throw invalid("module `" + modulePath + "` contains a missing type definition");
			if (definition.name == null || StringTools.trim(definition.name).length == 0)
				throw invalid("a type definition in module `" + modulePath + "` has no name");
			if (definition.kind == null)
				throw invalid("defined type `" + definition.name + "` has no kind");
			final pack = definition.pack == null ? "" : definition.pack.join(".");
			if (pack != packagePath)
				throw invalid("type `" + definition.name + "` has package `" + pack + "`, but module `" + modulePath + "` is in package `" + packagePath + "`");
			if (seenModuleDecls.exists(definition.name))
				throw invalid("name `" + definition.name + "` is already defined in module `" + modulePath + "`");
			seenModuleDecls.set(definition.name, true);
			final writtenKind:TypeDefKind = definition.kind;
			switch writtenKind {
				case TDField(kind, access):
					if (moduleFieldOf(definition, kind, access, importer, moduleFunctions, moduleFields))
						hasToplevelMain = true;
				case TDClass(_, _, _, _, _) | TDAbstract(_, _, _, _):
					classes.push(typeOf(definition, importer));
				case TDEnum | TDStructure | TDAlias(_):
					throw unsupported("defined type `"
						+ definition.name
						+ "` of kind "
						+ kindName(writtenKind)
						+ "; only classes (`TDClass`), abstracts (`TDAbstract`), and module fields (`TDField`) are defined yet");
			}
		}

		final directives = new Array<HxModuleDirective>();
		if (imports != null)
			for (entry in imports)
				directives.push(directiveOf(entry));
		if (usings != null)
			for (path in usings)
				directives.push(HxModuleDirective.usingDirective(typePathTextOf(path)));

		var primaryIndex = -1;
		for (index in 0...classes.length) {
			if (HxClassDecl.getName(classes[index]) == moduleName) {
				primaryIndex = index;
				break;
			}
		}

		var main:HxClassDecl;
		if (moduleFunctions.length > 0 || moduleFields.length > 0) {
			if (primaryIndex >= 0) {
				final base = classes[primaryIndex];
				final baseMembers = new StringMap<Bool>();
				for (fn in HxClassDecl.getFunctions(base))
					baseMembers.set(HxFunctionDecl.getName(fn), true);
				for (field in HxClassDecl.getFields(base))
					baseMembers.set(HxFieldDecl.getName(field), true);
				for (fn in moduleFunctions) {
					final fnName = HxFunctionDecl.getName(fn);
					if (baseMembers.exists(fnName))
						throw invalid("module field `" + fnName + "` collides with an existing member of `" + HxClassDecl.getName(base) + "`");
				}
				for (field in moduleFields) {
					final fieldName = HxFieldDecl.getName(field);
					if (baseMembers.exists(fieldName))
						throw invalid("module field `" + fieldName + "` collides with an existing member of `" + HxClassDecl.getName(base) + "`");
				}
				final merged = new HxClassDecl(HxClassDecl.getName(base), HxClassDecl.getHasStaticMain(base) || hasToplevelMain,
					moduleFunctions.concat(HxClassDecl.getFunctions(base)), moduleFields.concat(HxClassDecl.getFields(base)),
					HxClassDecl.getExtendsPath(base), HxClassDecl.getMetadata(base), HxClassDecl.getIsInterface(base), HxClassDecl.getImplementsPaths(base),
					HxClassDecl.getVisibility(base), HxClassDecl.getInterfaceExtendsPaths(base), HxClassDecl.getIsExtern(base),
					HxClassDecl.getEnumDeclaration(base), HxClassDecl.getTypeParameters(base), HxClassDecl.getSourceRange(base));
				classes[primaryIndex] = merged;
				main = merged;
			} else {
				final holder = new HxClassDecl(moduleName, hasToplevelMain, moduleFunctions, moduleFields);
				classes.push(holder);
				main = holder;
			}
		} else {
			main = primaryIndex >= 0 ? classes[primaryIndex] : classes[0];
		}

		var hasSingleQuoted = false;
		for (_ in singleQuotedStrings.keys()) {
			hasSingleQuoted = true;
			break;
		}
		final declaration = new HxModuleDecl(packagePath, directives, main, classes, false, hasToplevelMain);
		final filePath = "<defined>/" + segments.join("/") + ".hx";
		return new ResolvedModule(modulePath, filePath, new ParsedModule("", declaration, filePath, null, hasSingleQuoted ? singleQuotedStrings : null));
	}

	/**
		Import one nominal class, interface, or abstract `TypeDefinition` into an `HxClassDecl`.

		For `TDAbstract`, the parser encodes abstract header facts as internal metadata markers
		(`__hxhx_abstract`, `__hxhx_enum_abstract`, `__hxhx_abstract_underlying=...`,
		`__hxhx_abstract_from=...`, `__hxhx_abstract_to=...`) so `TyperIndex` constructs a
		`TyAbstractInfo`. Conversions from both `AbstractFlag` (`AbFrom`/`AbTo`) and the optional
		`from`/`to` arrays are preserved in declaration order.
	**/
	static function typeOf(definition:TypeDefinition, importer:MacroSyntaxImport):HxClassDecl {
		final name = definition.name;
		final label = "type `" + name + "`";
		final metadata = metadataOf(definition.meta, label);
		final typeParameters = typeParametersOf(definition.params, label);
		if (typeParameters.length > 0)
			metadata.push("__hxhx_type_params=" + [for (parameter in typeParameters) parameter.name].join(","));
		final writtenKind:TypeDefKind = definition.kind;
		return switch writtenKind {
			case TDClass(superClass, interfaces, isInterface, _, isAbstract):
				if (isAbstract == true)
					throw unsupported("abstract defined class `" + name + "`");
				final interfacePaths = interfaces == null ? [] : [for (path in interfaces) typePathTextOf(path)];
				final functions = new Array<HxFunctionDecl>();
				final fields = new Array<HxFieldDecl>();
				final seenMembers = new StringMap<String>();
				if (definition.fields != null)
					for (field in definition.fields)
						memberOf(field, name, importer, functions, fields, false, seenMembers);
				var hasStaticMain = false;
				for (fn in functions) {
					if (HxFunctionDecl.getIsStatic(fn) && HxFunctionDecl.getName(fn) == "main") {
						hasStaticMain = true;
						break;
					}
				}
				new HxClassDecl(name, hasStaticMain, functions, fields, superClass == null ? null : typePathTextOf(superClass), metadata, isInterface == true,
					isInterface == true ? [] : interfacePaths, HxVisibility.Public, isInterface == true ? interfacePaths : [], definition.isExtern == true,
					null, typeParameters);
			case TDAbstract(tthis, flags, from, to):
				metadata.push("__hxhx_abstract");
				var isEnumAbstract = hasCompilerMeta(definition.meta, ":enum");
				final isCoreType = hasCompilerMeta(definition.meta, ":coreType");
				final fromTypes = new Array<String>();
				final toTypes = new Array<String>();
				if (flags != null) {
					for (flag in flags) {
						if (flag == null)
							throw invalid("abstract `" + name + "` has a missing abstract flag");
						final writtenFlag:AbstractFlag = flag;
						switch writtenFlag {
							case AbEnum:
								isEnumAbstract = true;
							case AbFrom(type):
								if (type == null)
									throw invalid("abstract `" + name + "` has a missing `AbFrom` type");
								fromTypes.push(typeTextOf(type));
							case AbTo(type):
								if (type == null)
									throw invalid("abstract `" + name + "` has a missing `AbTo` type");
								toTypes.push(typeTextOf(type));
						}
					}
				}
				if (from != null) {
					for (type in from) {
						if (type == null)
							throw invalid("abstract `" + name + "` has a missing `from` type");
						fromTypes.push(typeTextOf(type));
					}
				}
				if (to != null) {
					for (type in to) {
						if (type == null)
							throw invalid("abstract `" + name + "` has a missing `to` type");
						toTypes.push(typeTextOf(type));
					}
				}
				if (tthis == null && !isCoreType)
					throw invalid("abstract `" + name + "` is missing its underlying type (only `@:coreType` abstracts may omit it)");
				if (tthis != null && isCoreType)
					throw invalid("`@:coreType` abstract `" + name + "` cannot have an underlying type");
				if (isEnumAbstract)
					metadata.push("__hxhx_enum_abstract");
				if (tthis != null)
					metadata.push("__hxhx_abstract_underlying=" + typeTextOf(tthis));
				for (fromType in fromTypes)
					metadata.push("__hxhx_abstract_from=" + fromType);
				for (toType in toTypes)
					metadata.push("__hxhx_abstract_to=" + toType);
				final functions = new Array<HxFunctionDecl>();
				final fields = new Array<HxFieldDecl>();
				final seenMembers = new StringMap<String>();
				if (definition.fields != null)
					for (field in definition.fields)
						memberOf(field, name, importer, functions, fields, isEnumAbstract, seenMembers);
				new HxClassDecl(name, false, functions, fields, "", metadata, false, [], HxVisibility.Public, [], definition.isExtern == true, null,
					typeParameters);
			case TDEnum | TDStructure | TDAlias(_) | TDField(_, _):
				throw unsupported("defined type `" + name + "` of kind " + kindName(writtenKind));
		};
	}

	/**
		Import one `TDField` module-level function, variable, final, or property.

		Unlike class/abstract members (which default to `Private`), module-level declarations
		default to `Public` unless `APrivate` is present, and always use static holder storage.
		Returns `true` when the declaration is a module-level `function main`.
	**/
	static function moduleFieldOf(definition:TypeDefinition, kind:Null<FieldType>, access:Null<Array<Access>>, importer:MacroSyntaxImport,
			functions:Array<HxFunctionDecl>, fields:Array<HxFieldDecl>):Bool {
		final name = definition.name;
		final label = "module field `" + name + "`";
		if (kind == null)
			throw invalid(label + " has no field kind");
		final metadata = metadataOf(definition.meta, label);
		final parsedAccess = parseAccess(access, HxVisibility.Public, metadata, label);
		if (definition.isExtern == true && metadata.indexOf("extern") < 0)
			metadata.push("extern");
		// Bind to a non-null enum before switching: the bootstrap OCaml backend mislowers
		// switches whose scrutinee has a `Null<Enum>` static type.
		final writtenKind:FieldType = kind;
		final span = spanPositionsOf(definition.pos);
		switch writtenKind {
			case FFun(fn):
				functions.push(functionDeclOf(name, label, parsedAccess.visibility, true, true, fn, metadata, importer, span.start, span.end));
				return name == "main";
			case FVar(type, value):
				fields.push(new HxFieldDecl(name, parsedAccess.visibility, true, type == null ? "" : typeTextOf(type),
					value == null ? null : exprOf(importer, value), metadata, span.start, span.end, parsedAccess.isFinal, "", "", "", true));
				return false;
			case FProp(get, set, type, value):
				if (get == null || set == null)
					throw invalid(label + " is missing a property accessor");
				fields.push(new HxFieldDecl(name, parsedAccess.visibility, true, type == null ? "" : typeTextOf(type),
					value == null ? null : exprOf(importer, value), metadata, span.start, span.end, parsedAccess.isFinal, get, set, "", true));
				return false;
		}
	}

	/**
		Import one class or abstract member (`FVar`, `FProp`, or `FFun`).

		Inside an `enum abstract`, non-static `FVar` declarations are enum-abstract constant values
		rather than instance fields: they default to `Public` (unless `APrivate` is written), use
		static inline storage (`propertyGet = "inline"`, `propertySet = "never"`), and carry
		`__hxhx_enum_abstract_value` so `TyEnumAbstractConstants` resolves omitted or explicit
		backing values. Explicit `AStatic` fields remain ordinary static fields. Duplicate member
		names within the same type are rejected as `invalid` (except matching `AOverload` `FFun`
		declarations).
	**/
	static function memberOf(field:Field, owner:String, importer:MacroSyntaxImport, functions:Array<HxFunctionDecl>, fields:Array<HxFieldDecl>,
			isEnumAbstract:Bool, seenMembers:StringMap<String>, ?defaultVisibility:HxVisibility):Void {
		if (field == null)
			throw invalid("type `" + owner + "` contains a missing field");
		if (field.name == null || StringTools.trim(field.name).length == 0)
			throw invalid("type `" + owner + "` contains a field with no name");
		final label = "field `" + owner + "." + field.name + "`";
		if (field.kind == null)
			throw invalid(label + " has no field kind");
		final metadata = metadataOf(field.meta, label);
		final fallbackVisibility = defaultVisibility == null ? HxVisibility.Private : defaultVisibility;
		final parsedAccess = parseAccess(field.access, fallbackVisibility, metadata, label);
		final writtenKind:FieldType = field.kind;
		final memberKey = switch writtenKind {
			case FFun(_) if (metadata.indexOf("overload") >= 0):
				parsedAccess.isStatic ? "overload-static" : "overload-instance";
			case _:
				"unique";
		};
		if (seenMembers.exists(field.name)) {
			if (memberKey == "unique" || seenMembers.get(field.name) != memberKey)
				throw invalid("duplicate member `" + field.name + "` in type `" + owner + "`");
		} else {
			seenMembers.set(field.name, memberKey);
		}
		final span = spanPositionsOf(field.pos);
		switch writtenKind {
			case FFun(fn):
				functions.push(functionDeclOf(field.name, label, parsedAccess.visibility, parsedAccess.isStatic, false, fn, metadata, importer, span.start,
					span.end));
			case FVar(type, value):
				if (isEnumAbstract && !parsedAccess.isStatic) {
					final enumVisibility = parsedAccess.hasExplicitVisibility ? parsedAccess.visibility : HxVisibility.Public;
					metadata.push("__hxhx_enum_abstract_value");
					if (metadata.indexOf("inline") < 0)
						metadata.push("inline");
					fields.push(new HxFieldDecl(field.name, enumVisibility, true, type == null ? "" : typeTextOf(type),
						value == null ? null : exprOf(importer, value), metadata, span.start, span.end, parsedAccess.isFinal, "inline", "never", ""));
				} else {
					fields.push(new HxFieldDecl(field.name, parsedAccess.visibility, parsedAccess.isStatic, type == null ? "" : typeTextOf(type),
						value == null ? null : exprOf(importer, value), metadata, span.start, span.end, parsedAccess.isFinal, "", "", ""));
				}
			case FProp(get, set, type, value):
				if (get == null || set == null)
					throw invalid(label + " is missing a property accessor");
				fields.push(new HxFieldDecl(field.name, parsedAccess.visibility, parsedAccess.isStatic, type == null ? "" : typeTextOf(type),
					value == null ? null : exprOf(importer, value), metadata, span.start, span.end, parsedAccess.isFinal, get, set, ""));
		}
	}

	/**
		Import one `FFun` declaration (for class/abstract methods or module-level functions).

		Function-level type parameters and constraints are encoded with `HxFunctionTypeParamMetadata`
		prefixes (`__hxhx_fn_type_params=` and `__hxhx_fn_type_constraint=`), matching `HxParser`.
		Non-optional `haxe.Rest<T>` parameters receive `isRest = true` and `isOptional = true` with
		`haxe.Rest<T>` as the body type hint, matching `HxFunctionSyntaxParser.methodArgument`.
	**/
	static function functionDeclOf(name:String, label:String, visibility:HxVisibility, isStatic:Bool, isModuleLevel:Bool, fn:Null<Function>,
			metadata:Array<String>, importer:MacroSyntaxImport, startPos:HxPos, endPos:HxPos):HxFunctionDecl {
		if (fn == null)
			throw invalid(label + " has no function definition");
		if (fn.params != null && fn.params.length > 0)
			appendFunctionTypeParamMetadata(fn.params, label, metadata);
		final rawArgs = fn.args == null ? [] : fn.args;
		final args = new Array<HxFunctionArg>();
		for (argument in rawArgs) {
			if (argument == null || argument.name == null || StringTools.trim(argument.name).length == 0)
				throw invalid("an argument of " + label + " has no name");
			final rest = restElement(argument.type);
			final isRest = rest != null && argument.opt != true;
			final isOptional = argument.opt == true || isRest;
			final typeHint = if (isRest) {
				final writtenRest:ComplexType = rest;
				final elementHint = MacroTypeSyntaxImport.isMonoPlaceholder(writtenRest) ? "Dynamic" : typeTextOf(writtenRest);
				"haxe.Rest<" + elementHint + ">";
			} else {
				argument.type == null ? "" : typeTextOf(argument.type);
			};
			args.push(new HxFunctionArg(argument.name, typeHint,
				argument.value == null ? HxDefaultValue.NoDefault : HxDefaultValue.Default(exprOf(importer, argument.value)), isOptional, isRest, "",
				metadataOf(argument.meta, "argument `" + argument.name + "` of " + label)));
		}
		final body = importFunctionBody(importer, fn.expr, startPos, label);
		final bodyBraced = fn.expr != null && fn.expr.expr != null && fn.expr.expr.match(EBlock(_));
		return new HxFunctionDecl(name, visibility, isStatic, args, fn.ret == null ? "" : typeTextOf(fn.ret), body, "", metadata, startPos, endPos, "",
			fn.expr != null, isModuleLevel, bodyBraced);
	}

	/**
		Import a function body expression into parser `HxStmt` nodes matching `HxParser`.

		Why statement-level lowering instead of one `SExpr(ESourceGroup(...))`
		- Wrapping a braced function body as `SExpr(ESourceGroup(...))` turns statement-level
		  `static var` declarations into expression-level `EVars(isStatic=true)`, which crashes
		  downstream `TypedControlLowering` (`"lowered local declaration requires one ordinary
		  binding"`).
		- Lowering top-level blocks, local `var`/`final`/`static var`, `return`, `throw`, `break`,
		  `continue`, `if`, `while`/`do-while`, standard `for`, and `try`/`catch` into `HxStmt`
		  produces the exact AST shape `HxParser`, `TyperStage`, and `MacroBuildFieldsExport`
		  expect, while keeping nested value-position expressions intact via `MacroSyntaxImport`.
	**/
	static function importFunctionBody(importer:MacroSyntaxImport, fnExpr:Null<Expr>, startPos:HxPos, label:String):Array<HxStmt> {
		if (fnExpr == null)
			return [];
		if (fnExpr.expr == null)
			throw invalid("the body of " + label + " has no expression definition");
		final rootDef:ExprDef = fnExpr.expr;
		return switch rootDef {
			case EBlock(entries):
				importBlockEntries(importer, entries, stmtPosOf(fnExpr.pos, startPos), label);
			case _:
				importStmtEntries(importer, fnExpr, startPos, label);
		};
	}

	static function importBlockEntries(importer:MacroSyntaxImport, entries:Null<Array<Expr>>, blockPos:HxPos, label:String):Array<HxStmt> {
		if (entries == null)
			throw invalid("a block in " + label + " has no expression list");
		final out = new Array<HxStmt>();
		for (entry in entries)
			for (stmt in importStmtEntries(importer, entry, blockPos, label))
				out.push(stmt);
		return out;
	}

	static function importSingleStmt(importer:MacroSyntaxImport, expr:Null<Expr>, fallbackPos:HxPos, label:String):HxStmt {
		final stmts = importStmtEntries(importer, expr, fallbackPos, label);
		if (stmts.length == 1)
			return stmts[0];
		return HxStmt.SBlock(stmts, expr == null ? fallbackPos : stmtPosOf(expr.pos, fallbackPos));
	}

	static function importStmtEntries(importer:MacroSyntaxImport, expr:Null<Expr>, fallbackPos:HxPos, label:String):Array<HxStmt> {
		if (expr == null)
			throw invalid("a statement in " + label + " is missing");
		if (expr.expr == null)
			throw invalid("a statement in " + label + " has no expression definition");
		final pos = stmtPosOf(expr.pos, fallbackPos);
		final exprDef:ExprDef = expr.expr;
		return switch exprDef {
			case EBlock(entries):
				[HxStmt.SBlock(importBlockEntries(importer, entries, pos, label), pos)];
			case EVars(variables):
				if (variables == null)
					throw invalid("a variable declaration in " + label + " has no variable list");
				final out = new Array<HxStmt>();
				for (variable in variables) {
					if (variable == null || variable.name == null || StringTools.trim(variable.name).length == 0)
						throw invalid("a local variable in " + label + " has no name");
					if (HxRootedPath.isRooted(variable.name))
						throw invalid("`" + variable.name + "` is not a valid local variable name in " + label);
					final varMeta = new Array<String>();
					if (variable.isStatic == true)
						varMeta.push("__hxhx_local_static");
					if (variable.isFinal == true)
						varMeta.push("__hxhx_local_final");
					for (metaEntry in metadataOf(variable.meta, "local variable `" + variable.name + "` in " + label))
						varMeta.push(metaEntry);
					final varPos = variable.namePos == null ? pos : stmtPosOf(variable.namePos, pos);
					out.push(HxStmt.SVar(variable.name, variable.type == null ? "" : typeTextOf(variable.type),
						variable.expr == null ? null : exprOf(importer, variable.expr), varPos, varMeta));
				}
				out;
			case EReturn(value):
				[
					value == null ? HxStmt.SReturnVoid(pos) : HxStmt.SReturn(exprOf(importer, value), pos)
				];
			case EThrow(value):
				[HxStmt.SThrow(exprOf(importer, value), pos)];
			case EBreak:
				[HxStmt.SBreak(pos)];
			case EContinue:
				[HxStmt.SContinue(pos)];
			case EIf(cond, whenTrue, whenFalse):
				[
					HxStmt.SIf(exprOf(importer, cond), importSingleStmt(importer, whenTrue, pos, label),
						whenFalse == null ? null : importSingleStmt(importer, whenFalse, pos, label), pos)
				];
			case EWhile(cond, body, normalWhile):
				if (body == null)
					throw invalid("a while loop in " + label + " has no body");
				final loopBody = importSingleStmt(importer, body, pos, label);
				[
					normalWhile ? HxStmt.SWhile(exprOf(importer, cond), loopBody, pos) : HxStmt.SDoWhile(loopBody, exprOf(importer, cond), pos)
				];
			case EFor(iterator, body):
				importForStmt(importer, expr, iterator, body, pos, label);
			case ETry(tryBody, catches) if (catches != null && catches.length > 0):
				final hxCatches = new Array<{name:String, typeHint:String, body:HxStmt}>();
				for (entry in catches) {
					if (entry == null || entry.name == null || StringTools.trim(entry.name).length == 0)
						throw invalid("a catch clause in " + label + " has no variable name");
					if (HxRootedPath.isRooted(entry.name))
						throw invalid("`" + entry.name + "` is not a valid catch variable name in " + label);
					final catchPos = entry.expr == null ? pos : stmtPosOf(entry.expr.pos, pos);
					hxCatches.push({
						name: entry.name,
						typeHint: entry.type == null ? "" : typeTextOf(entry.type),
						body: importSingleStmt(importer, entry.expr, catchPos, label)
					});
				}
				[HxStmt.STry(importSingleStmt(importer, tryBody, pos, label), hxCatches, pos)];
			case _:
				[HxStmt.SExpr(statementExprOf(importer, expr), pos)];
		};
	}

	static function importForStmt(importer:MacroSyntaxImport, wholeExpr:Expr, iterator:Null<Expr>, body:Null<Expr>, pos:HxPos, label:String):Array<HxStmt> {
		if (iterator == null || iterator.expr == null || body == null)
			return [HxStmt.SExpr(statementExprOf(importer, wholeExpr), pos)];
		final iterDef:ExprDef = iterator.expr;
		switch iterDef {
			case EBinop(OpIn, left, iterable) if (left != null && left.expr != null):
				final leftDef:ExprDef = left.expr;
				switch leftDef {
					case EConst(CIdent(varName)) if (varName != null && varName.length > 0 && !HxRootedPath.isRooted(varName)):
						return [
							HxStmt.SForIn(varName, exprOf(importer, iterable), importSingleStmt(importer, body, pos, label), pos)
						];
					case _:
				}
			case EBinop(OpArrow, keyExpr, valueInExpr) if (keyExpr != null && keyExpr.expr != null && valueInExpr != null && valueInExpr.expr != null):
				final keyDef:ExprDef = keyExpr.expr;
				final valueInDef:ExprDef = valueInExpr.expr;
				switch [keyDef, valueInDef] {
					case [EConst(CIdent(keyName)), EBinop(OpIn, valExpr, iterable)]
						if (keyName != null && keyName.length > 0 && !HxRootedPath.isRooted(keyName) && valExpr != null && valExpr.expr != null):
						final valDef:ExprDef = valExpr.expr;
						switch valDef {
							case EConst(CIdent(valName)) if (valName != null && valName.length > 0 && !HxRootedPath.isRooted(valName)):
								return [
									HxStmt.SForKeyValue(keyName, valName, exprOf(importer, iterable), importSingleStmt(importer, body, pos, label), pos)
								];
							case _:
						}
					case _:
				}
			case _:
		}
		return [HxStmt.SExpr(statementExprOf(importer, wholeExpr), pos)];
	}

	static function stmtPosOf(pos:Null<Position>, fallback:HxPos):HxPos {
		if (pos == null || pos.min < 0 || (pos.min == 0 && pos.max <= 0))
			return fallback;
		return new HxPos(pos.min, 1, 1);
	}

	/** Convert a macro `Position` span into parser start/end `HxPos` values (preserving byte offsets). */
	static function spanPositionsOf(pos:Null<Position>):{start:HxPos, end:HxPos} {
		if (pos == null || pos.min < 0 || (pos.min == 0 && pos.max <= 0))
			return {start: HxPos.unknown(), end: HxPos.unknown()};
		final startOffset = pos.min;
		final endOffset = pos.max >= startOffset ? pos.max : startOffset;
		return {start: new HxPos(startOffset, 1, 1), end: new HxPos(endOffset, 1, 1)};
	}

	/** Extract `T` when `type` is `haxe.Rest<T>` (the macro AST form of `...name:T`), else `null`. */
	static function restElement(type:Null<ComplexType>):Null<ComplexType> {
		if (type == null)
			return null;
		final writtenType:ComplexType = type;
		return restElementOf(writtenType);
	}

	static function restElementOf(type:ComplexType):Null<ComplexType> {
		final path = switch type {
			case TPath(value): value;
			case _: return null;
		};
		if (path == null)
			return null;
		final pack = path.pack;
		final params = path.params;
		if (path.name != "Rest" || path.sub != null || pack == null || pack.length != 1 || pack[0] != "haxe" || params == null || params.length != 1
			|| params[0] == null)
			return null;
		final firstParam:TypeParam = params[0];
		return switch firstParam {
			case TPType(element): element;
			case TPExpr(_): null;
		};
	}

	/**
		Translate `Access` flags into `HxVisibility`, `isStatic`/`isFinal` flags, and parser modifier
		metadata entries (`inline`, `dynamic`, `macro`, `extern`, `abstract`, `overload`).
	**/
	static function parseAccess(access:Null<Array<Access>>, defaultVisibility:HxVisibility, metadata:Array<String>, label:String):{
		visibility:HxVisibility,
		isStatic:Bool,
		isFinal:Bool,
		hasExplicitVisibility:Bool
	} {
		var visibility = defaultVisibility;
		var isStatic = false;
		var isFinal = false;
		var hasExplicitVisibility = false;
		if (access != null) {
			for (entry in access) {
				if (entry == null)
					throw invalid(label + " has a missing access modifier");
				final writtenAccess:Access = entry;
				switch writtenAccess {
					case APublic:
						visibility = HxVisibility.Public;
						hasExplicitVisibility = true;
					case APrivate:
						visibility = HxVisibility.Private;
						hasExplicitVisibility = true;
					case AStatic:
						isStatic = true;
					case AFinal:
						isFinal = true;
					case AOverride:
						metadata.push("override");
					case AInline:
						metadata.push("inline");
					case ADynamic:
						metadata.push("dynamic");
					case AMacro:
						metadata.push("macro");
					case AExtern:
						metadata.push("extern");
					case AAbstract:
						metadata.push("abstract");
					case AOverload:
						metadata.push("overload");
				}
			}
		}
		return {
			visibility: visibility,
			isStatic: isStatic,
			isFinal: isFinal,
			hasExplicitVisibility: hasExplicitVisibility
		};
	}

	/**
		Convert type-level `TypeParamDecl` entries directly into `HxTypeSyntaxParameter` nodes so
		`TyperIndex` resolves type-parameter bounds and default-type arity without re-parsing text.
	**/
	static function typeParametersOf(params:Null<Array<TypeParamDecl>>, label:String):Array<HxTypeSyntaxParameter> {
		final out = new Array<HxTypeSyntaxParameter>();
		if (params == null || params.length == 0)
			return out;
		final unknownPos = HxPos.unknown();
		for (param in params) {
			if (param == null || param.name == null || StringTools.trim(param.name).length == 0)
				throw invalid("a type parameter of " + label + " has no name");
			final paramLabel = "type parameter `" + param.name + "` of " + label;
			if (param.params != null && param.params.length > 0)
				throw unsupported("nested type parameters on " + paramLabel);
			final constraints = new Array<HxTypeSyntax>();
			if (param.constraints != null) {
				for (constraint in param.constraints) {
					if (constraint == null)
						throw invalid("a constraint on " + paramLabel + " is missing");
					constraints.push(typeSyntaxOf(constraint, "a constraint on " + paramLabel));
				}
			}
			final defaultType = param.defaultType == null ? null : typeSyntaxOf(param.defaultType, "the default type of " + paramLabel);
			out.push({
				name: param.name,
				constraints: constraints,
				defaultType: defaultType,
				metadata: metadataOf(param.meta, paramLabel),
				pos: unknownPos,
				endPos: unknownPos
			});
		}
		return out;
	}

	/**
		Encode method/function `TypeParamDecl` entries into the metadata bridge consumed by
		`TyperIndex` (`HxFunctionTypeParamMetadata`).
	**/
	static function appendFunctionTypeParamMetadata(params:Array<TypeParamDecl>, label:String, metadata:Array<String>):Void {
		final names = new Array<String>();
		for (param in params) {
			if (param == null || param.name == null || StringTools.trim(param.name).length == 0)
				throw invalid("a type parameter of " + label + " has no name");
			final paramLabel = "type parameter `" + param.name + "` of " + label;
			if (param.params != null && param.params.length > 0)
				throw unsupported("nested type parameters on " + paramLabel);
			if (param.defaultType != null)
				throw unsupported("default type on " + paramLabel);
			names.push(param.name);
		}
		metadata.push(HxFunctionTypeParamMetadata.TYPE_PARAMS_PREFIX + names.join(","));
		for (param in params) {
			if (param.constraints == null || param.constraints.length == 0)
				continue;
			final what = "a constraint on type parameter `" + param.name + "` of " + label;
			final hints = new Array<String>();
			for (constraint in param.constraints)
				collectConstraintHintTexts(constraint, what, hints);
			if (hints.length > 0)
				metadata.push(HxFunctionTypeParamMetadata.CONSTRAINT_PREFIX + param.name + ":" + hints.join("&"));
		}
	}

	/**
		Split one function type-parameter constraint into compact hint strings, matching
		`HxTypeSyntax.constraintMembers`: grouping parentheses are stripped only around the whole
		constraint (`((A & B))` splits into `A` and `B`), while an inner grouped intersection
		(`A & (B & C)`) stays one grouped member `(B&C)`.
	**/
	static function collectConstraintHintTexts(constraint:Null<ComplexType>, what:String, out:Array<String>):Void {
		if (constraint == null)
			throw invalid(what + " is missing");
		final writtenConstraint:ComplexType = constraint;
		final unwrapped = ungroupComplexType(writtenConstraint, what);
		collectIntersectionHints(unwrapped, what, out);
	}

	/** Remove grouping parentheses around a whole constraint without unwrapping nested members. */
	static function ungroupComplexType(type:ComplexType, what:String):ComplexType {
		var current:ComplexType = type;
		var unwrapping = true;
		while (unwrapping) {
			switch current {
				case TParent(inner):
					if (inner == null)
						throw invalid(what + " is missing");
					current = inner;
				case _:
					unwrapping = false;
			}
		}
		return current;
	}

	/** Split direct (ungrouped) `TIntersection` trees while leaving inner `TParent` nodes intact. */
	static function collectIntersectionHints(type:ComplexType, what:String, out:Array<String>):Void {
		switch type {
			case TIntersection(members):
				if (members == null || members.length == 0)
					throw invalid(what + " has an empty intersection type");
				for (member in members) {
					if (member == null)
						throw invalid(what + " is missing");
					final writtenMember:ComplexType = member;
					collectIntersectionHints(writtenMember, what, out);
				}
			case _:
				out.push(typeTextOf(type));
		}
	}

	/**
		Convert a macro `ComplexType` directly into an `HxTypeSyntax` node for type-parameter
		constraints and defaults (without rendering and re-parsing source text).
	**/
	static function typeSyntaxOf(type:Null<ComplexType>, what:String):HxTypeSyntax {
		if (type == null)
			throw invalid(what + " is missing");
		final writtenType:ComplexType = type;
		final unknownPos = HxPos.unknown();
		return switch writtenType {
			case TPath(path):
				typePathSyntaxOf(path, what);
			case TParent(inner):
				new HxTypeSyntax(GroupedType(typeSyntaxOf(inner, what)), unknownPos, unknownPos);
			case TIntersection(members):
				if (members == null || members.length == 0)
					throw invalid(what + " has an empty intersection type");
				new HxTypeSyntax(IntersectionType([for (member in members) typeSyntaxOf(member, what)]), unknownPos, unknownPos);
			case TFunction(args, ret):
				final rawArgs = args == null ? [] : args;
				final syntaxArgs = [for (arg in rawArgs) typeSyntaxArgOf(arg, what)];
				new HxTypeSyntax(FunctionType(syntaxArgs, typeSyntaxOf(ret, what)), unknownPos, unknownPos);
			case TAnonymous(anonFields):
				final rawFields = anonFields == null ? [] : anonFields;
				new HxTypeSyntax(AnonymousType([for (field in rawFields) typeSyntaxFieldOf(field, what)], []), unknownPos, unknownPos);
			case TExtend(paths, anonFields):
				final rawPaths = paths == null ? [] : paths;
				final rawFields = anonFields == null ? [] : anonFields;
				new HxTypeSyntax(AnonymousType([for (field in rawFields) typeSyntaxFieldOf(field, what)],
					[for (path in rawPaths) typePathSyntaxOf(path, what)]),
					unknownPos, unknownPos);
			case TOptional(_) | TNamed(_, _):
				throw unsupported("standalone optional or named type in " + what);
		};
	}

	static function typePathSyntaxOf(path:Null<TypePath>, what:String):HxTypeSyntax {
		if (path == null || path.name == null || path.name.length == 0)
			throw invalid(what + " has a type path with no name");
		final segments = new Array<String>();
		if (path.pack != null)
			for (segment in path.pack) {
				if (HxRootedPath.isRooted(segment))
					throw invalid("`" + segment + "` is not a valid type path segment in " + what);
				segments.push(segment);
			}
		if (HxRootedPath.isRooted(path.name))
			throw invalid("`" + path.name + "` is not a valid type name in " + what);
		segments.push(path.name);
		if (path.sub != null) {
			if (HxRootedPath.isRooted(path.sub))
				throw invalid("`" + path.sub + "` is not a valid sub-type name in " + what);
			segments.push(path.sub);
		}
		final args = new Array<HxTypeSyntax>();
		if (path.params != null) {
			for (param in path.params) {
				if (param == null)
					throw invalid("a type argument in " + what + " is missing");
				final writtenParam:TypeParam = param;
				switch writtenParam {
					case TPType(inner):
						args.push(typeSyntaxOf(inner, what));
					case TPExpr(expr):
						final literal = HxConstTypeParam.fromMacroExpr(expr);
						if (literal == null)
							throw unsupported("non-constant expression type parameters in " + what);
						final constPos = HxPos.unknown();
						args.push(new HxTypeSyntax(ConstExprType(literal), constPos, constPos));
				}
			}
		}
		final unknownPos = HxPos.unknown();
		return new HxTypeSyntax(TypePath(segments, args), unknownPos, unknownPos);
	}

	static function typeSyntaxArgOf(arg:Null<ComplexType>, what:String):HxTypeSyntaxArgument {
		if (arg == null)
			throw invalid("a function argument type in " + what + " is missing");
		var current:ComplexType = arg;
		var isOptional = false;
		var argName:Null<String> = null;
		var unwrapping = true;
		while (unwrapping) {
			switch current {
				case TOptional(inner):
					if (inner == null)
						throw invalid("an optional function argument type in " + what + " is missing");
					isOptional = true;
					current = inner;
				case TNamed(name, inner):
					if (inner == null)
						throw invalid("a named function argument type in " + what + " is missing");
					argName = name;
					current = inner;
				case _:
					unwrapping = false;
			}
		}
		final unknownPos = HxPos.unknown();
		return {
			name: argName,
			type: typeSyntaxOf(current, what),
			isOptional: isOptional,
			isRest: false,
			metadata: [],
			pos: unknownPos,
			endPos: unknownPos
		};
	}

	/**
		Convert one anonymous-structure `Field` inside a type-parameter constraint or default into
		an `HxTypeSyntaxField`.

		Accepts typed variables (`FVar(t, null)`), properties (`FProp(get, set, t, null)`), and
		bodyless method signatures (`FFun` with `expr == null` and non-null `ret`, including
		`haxe.Rest<T>` rest arguments). Rejects field initializers, method bodies, default argument
		values, or unsupported access modifiers.
	**/
	static function typeSyntaxFieldOf(field:Null<Field>, what:String):HxTypeSyntaxField {
		if (field == null || field.name == null || field.name.length == 0 || field.kind == null)
			throw invalid("an anonymous structure field in " + what + " is incomplete");
		final fieldLabel = "structure field `" + field.name + "` in " + what;
		final meta = metadataOf(field.meta, fieldLabel);
		final isOptional = hasCompilerMeta(field.meta, ":optional");
		var visibility = HxVisibility.Public;
		var isVisibilityExplicit = false;
		var isFinal = false;
		if (field.access != null) {
			for (entry in field.access) {
				if (entry == null)
					throw invalid(fieldLabel + " has a missing access modifier");
				final writtenAccess:Access = entry;
				switch writtenAccess {
					case APublic:
						visibility = HxVisibility.Public;
						isVisibilityExplicit = true;
					case APrivate:
						visibility = HxVisibility.Private;
						isVisibilityExplicit = true;
					case AFinal:
						isFinal = true;
					case _:
						throw unsupported("access modifier on " + fieldLabel);
				}
			}
		}
		final unknownPos = HxPos.unknown();
		final writtenKind:FieldType = field.kind;
		final kind:HxTypeSyntaxFieldKind = switch writtenKind {
			case FVar(type, null) if (type != null):
				Variable(typeSyntaxOf(type, fieldLabel), isFinal, "", "");
			case FProp(get, set, type, null) if (type != null && !isFinal && get != null && set != null):
				Variable(typeSyntaxOf(type, fieldLabel), false, get, set);
			case FFun(fn) if (fn != null && fn.expr == null && fn.ret != null && !isFinal):
				final binders = typeParametersOf(fn.params, fieldLabel);
				final rawArgs = fn.args == null ? [] : fn.args;
				final args = new Array<HxTypeSyntaxArgument>();
				for (argument in rawArgs) {
					if (argument == null || argument.name == null || StringTools.trim(argument.name).length == 0)
						throw invalid("an argument of " + fieldLabel + " has no name");
					if (argument.value != null)
						throw unsupported("a default argument value on " + fieldLabel);
					if (argument.type == null)
						throw invalid("argument `" + argument.name + "` of " + fieldLabel + " has no type");
					final rest = restElement(argument.type);
					final isRest = rest != null && argument.opt != true;
					final argType = if (isRest) {
						final writtenRest:ComplexType = rest;
						MacroTypeSyntaxImport.isMonoPlaceholder(writtenRest) ? typeSyntaxOf(TPath({pack: [], name: "Dynamic", params: []}),
							fieldLabel) : typeSyntaxOf(writtenRest, fieldLabel);
					} else {
						typeSyntaxOf(argument.type, fieldLabel);
					};
					args.push({
						name: argument.name,
						type: argType,
						isOptional: !isRest && argument.opt == true,
						isRest: isRest,
						metadata: metadataOf(argument.meta, "argument `" + argument.name + "` of " + fieldLabel),
						pos: unknownPos,
						endPos: unknownPos
					});
				}
				Method(binders, args, typeSyntaxOf(fn.ret, fieldLabel));
			case _:
				throw unsupported(fieldLabel + " is not a typed variable, property, or method signature");
		};
		return {
			name: field.name,
			kind: kind,
			isOptional: isOptional,
			visibility: visibility,
			isVisibilityExplicit: isVisibilityExplicit,
			metadata: meta,
			pos: unknownPos,
			endPos: unknownPos
		};
	}

	/** Whether `meta` contains a compiler metadata entry named `name` (matching `Meta.has`, ignoring params). */
	static function hasCompilerMeta(meta:Null<Metadata>, name:String):Bool {
		if (meta == null)
			return false;
		for (entry in meta) {
			if (entry != null && entry.name == name)
				return true;
		}
		return false;
	}

	/**
		Format one `MetadataEntry` into the parser's raw metadata text form: `@name`, or
		`@name(a, b)` with each parameter printed as Haxe source.

		Shared by `MacroDefinitionImport` and `MacroTypeMetadataOverlay` when flushing
		`BaseType.meta.add(...)` mutations back onto an `HxClassDecl`.
	**/
	public static function formatMetadataEntry(entry:Null<MetadataEntry>, label:String):String {
		if (entry == null || entry.name == null || StringTools.trim(entry.name).length == 0)
			throw invalid("metadata on " + label + " contains a missing entry");
		if (entry.params == null || entry.params.length == 0)
			return "@" + entry.name;
		final what = "a parameter of metadata `@" + entry.name + "` on " + label;
		return "@" + entry.name + "(" + [for (param in entry.params) metadataParameter(param, what)].join(", ") + ")";
	}

	/**
		Metadata entries in the parser's text form: `@name`, or `@name(a, b)` with each parameter
		written as source. The parser keeps a metadata entry as its source text
		(`HxParser.parseMetadataText`); upstream decodes each parameter as an expression
		(`decode_meta_entry`, `src/macro/macroApi.ml` lines 792-795).
	**/
	static function metadataOf(meta:Null<Metadata>, label:String):Array<String> {
		final out = new Array<String>();
		if (meta != null)
			for (entry in meta)
				out.push(formatMetadataEntry(entry, label));
		return out;
	}

	/**
		A metadata parameter as source text, for the expressions metadata uses: constants,
		identifiers and field paths, calls (`@:build(Macro.build())`), arrays, objects, negation, and
		parentheses. Any other expression is `unsupported`.
	**/
	static function metadataParameter(param:Null<Expr>, what:String):String {
		if (param == null || param.expr == null)
			throw unsupported(what + " is empty");
		final text = (value:Expr) -> metadataParameter(value, what);
		final writtenExpr:ExprDef = param.expr;
		return switch writtenExpr {
			case EConst(CInt(value, suffix)) if (suffix == null): value;
			case EConst(CFloat(value, suffix)) if (suffix == null): value;
			case EConst(CString(value, SingleQuotes)) if (value.indexOf("$") >= 0):
				throw unsupported(what + " is a single-quoted string with interpolation");
			case EConst(CString(value, SingleQuotes)): "'" + escapeString(value, "'") + "'";
			case EConst(CString(value, _)): "\"" + escapeString(value, "\"") + "\"";
			case EConst(CIdent(name)): name;
			case EConst(CRegexp(pattern, options)): "~/" + pattern + "/" + options;
			case EField(owner, field, kind): text(owner) + (kind == Safe ? "?." : ".") + field;
			case ECall(callee, arguments): text(callee) + "(" + [for (argument in arguments) text(argument)].join(", ") + ")";
			case EArrayDecl(values): "[" + [for (value in values) text(value)].join(", ") + "]";
			case EObjectDecl(fields):
				"{" + [
					for (field in fields)
						(field.quotes == Quoted ? "\"" + escapeString(field.field, "\"") + "\"" : field.field) + ": " + text(field.expr)
				].join(", ") + "}";
			case EUnop(OpNeg, false, value): "-" + text(value);
			case EUnop(OpNot, false, value): "!" + text(value);
			case EParenthesis(value): "(" + text(value) + ")";
			case EFunction(_, _):
				try {
					MacroSyntaxImport.metadataArgumentText(param);
				} catch (error:String) {
					throw new MacroDefinitionError(MacroContextWire.UNSUPPORTED, error);
				}
			case _: throw unsupported(what + " is not a constant, path, call, array, or object literal");
		};
	}

	/** `value` as the text between `quote` characters, with Haxe's string escapes. */
	static function escapeString(value:String, quote:String):String {
		final out = new StringBuf();
		for (index in 0...value.length) {
			final c = value.charAt(index);
			out.add(switch c {
				case "\\": "\\\\";
				case "\n": "\\n";
				case "\r": "\\r";
				case "\t": "\\t";
				case _ if (c == quote): "\\" + c;
				case _: c;
			});
		}
		return out.toString();
	}

	static function directiveOf(entry:Null<ImportExpr>):HxModuleDirective {
		if (entry == null || entry.path == null || entry.mode == null)
			throw invalid("module import directive is incomplete");
		final path = [for (part in entry.path) part.name].join(".");
		final writtenMode:ImportMode = entry.mode;
		return switch writtenMode {
			case INormal: HxModuleDirective.normalImport(path);
			case IAsName(alias): HxModuleDirective.aliasImport(path, alias);
			case IAll: HxModuleDirective.wildcardImport(path);
		};
	}

	/** Wrap `MacroSyntaxImport.typeText` so unsupported type shapes throw `MacroDefinitionError`, never a raw `String`. */
	static function typeTextOf(type:ComplexType):String {
		return try {
			MacroSyntaxImport.typeText(type);
		} catch (error:String) {
			throw new MacroDefinitionError(MacroContextWire.UNSUPPORTED, error);
		};
	}

	/** Wrap `MacroSyntaxImport.typePathText` so unsupported type-path shapes throw `MacroDefinitionError`. */
	static function typePathTextOf(path:TypePath):String {
		return try {
			MacroSyntaxImport.typePathText(path);
		} catch (error:String) {
			throw new MacroDefinitionError(MacroContextWire.UNSUPPORTED, error);
		};
	}

	/** Wrap `MacroSyntaxImport.result` so unsupported expression shapes throw `MacroDefinitionError`. */
	static function exprOf(importer:MacroSyntaxImport, expr:Expr):HxExpr {
		return try {
			importer.result(expr);
		} catch (error:String) {
			throw new MacroDefinitionError(MacroContextWire.UNSUPPORTED, error);
		};
	}

	/** Wrap `MacroSyntaxImport.statementExpr` so direct statement expressions preserve local-function declarations. */
	static function statementExprOf(importer:MacroSyntaxImport, expr:Expr):HxExpr {
		return try {
			importer.statementExpr(expr);
		} catch (error:String) {
			throw new MacroDefinitionError(MacroContextWire.UNSUPPORTED, error);
		};
	}

	static function kindName(kind:TypeDefKind):String {
		return switch kind {
			case TDEnum: "TDEnum";
			case TDStructure: "TDStructure";
			case TDClass(_, _, _, _, _): "TDClass";
			case TDAlias(_): "TDAlias";
			case TDAbstract(_, _, _, _): "TDAbstract";
			case TDField(_, _): "TDField";
		};
	}

	static function invalid(message:String):MacroDefinitionError
		return new MacroDefinitionError(MacroContextWire.INVALID, message);

	static function unsupported(what:String):MacroDefinitionError
		return new MacroDefinitionError(MacroContextWire.UNSUPPORTED, what + " is not supported in hxhx yet");
}

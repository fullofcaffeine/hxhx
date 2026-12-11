package hxhx;

import TyTypeDeclaration.TyTypeResolutionContext;
import haxe.ds.StringMap;
import haxe.io.Path;
import hxhx.macro.InitMacroCallParser;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeMetadataOverlay;
import hxhx.macro.ProjectMacroPluginCache;
import hxhxmacrohost.NativeMacroModuleHostAbi;

/**
	One parsed `@:build(...)` or inherited `@:autoBuild(...)` invocation to execute on a class
	or interface.
**/
typedef PlannedBuildMacroCall = {
	/** Trimmed call expression, with inherited `@:autoBuild` callees qualified to their declaring module. */
	final rawExpr:String;

	/** Canonical `<pack.>Type.method` declaration key for project build macros, or empty for builtins. */
	final declarationKey:String;

	/** Authored call arguments parsed as `HxExpr` nodes (empty for builtins and zero-argument calls). */
	final arguments:Array<HxExpr>;

	/** True when this expression targets a legacy bring-up builtin (`BuiltinMacros.*`, etc.). */
	final isBuiltin:Bool;

	/** True when this call was inherited from a parent's `@:autoBuild(...)`, false for direct `@:build(...)`. */
	final fromAutoBuild:Bool;
}

/**
	Complete build-macro plan for one `HxClassDecl` (class or interface) inside a `ResolvedModule`.
**/
typedef ClassBuildPlan = {
	final classDecl:HxClassDecl;
	final fullName:String;
	final buildCalls:Array<PlannedBuildMacroCall>;

	/**
		Raw `@:autoBuild(...)` entries that must be persisted onto `classDecl`'s metadata (from
		inherited parent `@:autoBuild` propagation and/or matching `Compiler.addGlobalMetadata`
		rules) and are not already declared on `classDecl`.
	**/
	final addedAutoBuildMetadata:Array<String>;
}

private typedef ResolvedParentClass = {
	final module:ResolvedModule;
	final classDecl:HxClassDecl;
	final fullName:String;
}

private typedef ExtractedMetadataBuildEntries = {
	final buildExprs:Array<String>;
	final autoBuildExprs:Array<String>;
}

/**
	Plans `@:build(...)` and inherited `@:autoBuild(...)` execution for classes and interfaces.

	Why
	- Upstream Haxe 4.3.7 propagates `@:autoBuild(e)` down class and interface hierarchies:
	  declaring `@:autoBuild(e)` on `ITest` or `Base` does not run `e` on `ITest`/`Base` itself;
	  instead, every direct subtype or implementer inherits both `@:build(e)` (so `e` executes on
	  the child) and `@:autoBuild(e)` (so grandchildren inherit it transitively, including through
	  sub-interfaces such as `ISubTest extends ITest`).
	- Modules can declare multiple classes (such as a public test class plus private helper classes
	  with their own `@:build` metadata, like `Issue12030.Foo` and `Issue6873.C`), and
	  `Compiler.addGlobalMetadata(..., toTypes=true)` can attach `@:build` or `@:autoBuild` rules
	  to matching type paths.

	What
	- Orders classes inside a module parent-before-child so intra-module inheritance works the same
	  way as cross-module inheritance.
	- Collects inherited `@:autoBuild` metadata across `extends`, `implements`, and
	  `interfaceExtends` from already-published parent modules (deduplicating diamond inheritance),
	  then appends direct `@:build` metadata and matching global metadata rules.
	- Parses each build call expression with `HxParser.parseCompleteExprText` (no regex parsing) and
	  resolves unqualified macro owner paths against the declaring module's imports and package.
	- Skips macro-context modules (`macroContext.isMacroModule(...)`) so macro plugins do not run
	  target build macros on macro code.
**/
class BuildMacroPlanner {
	/** Compute the canonical full type name of `classDecl` inside `module` (matching `TyperIndex`). */
	public static function classFullName(module:ResolvedModule, classDecl:HxClassDecl):String {
		final decl = ResolvedModule.getParsed(module).getDecl();
		final packagePath = HxModuleDecl.getPackagePath(decl);
		final moduleName = moduleNameFor(module);
		final shortName = HxClassDecl.getName(classDecl);
		var prefix = packagePath == null ? "" : StringTools.trim(packagePath);
		final cleanModule = moduleName == null ? "" : StringTools.trim(moduleName);
		final cleanShort = shortName == null ? "" : StringTools.trim(shortName);
		if (cleanModule.length > 0 && cleanShort.length > 0 && cleanShort != cleanModule)
			prefix = prefix.length == 0 ? cleanModule : prefix + "." + cleanModule;
		return prefix.length == 0 ? cleanShort : prefix + "." + cleanShort;
	}

	/**
		Order all `HxClassDecl` entries in `module` parent-before-child over intra-module `extends`,
		`implements`, and `interfaceExtends` edges, breaking ties and cycles deterministically in
		source declaration order.
	**/
	public static function orderClassesInModule(module:ResolvedModule, index:TyperIndex):Array<HxClassDecl> {
		final decl = ResolvedModule.getParsed(module).getDecl();
		final classes = HxModuleDecl.getClasses(decl);
		final count = classes.length;
		if (count <= 1)
			return classes.copy();

		final indexByFullName = new StringMap<Int>();
		final indexByShortName = new StringMap<Int>();
		for (i in 0...count) {
			final cls = classes[i];
			indexByFullName.set(classFullName(module, cls), i);
			indexByShortName.set(HxClassDecl.getName(cls), i);
		}

		final context = resolutionContextFor(module);
		final children = new Array<Array<Int>>();
		final inDegree = new Array<Int>();
		for (_ in 0...count) {
			children.push([]);
			inDegree.push(0);
		}

		for (i in 0...count) {
			for (hint in directParentHints(classes[i])) {
				final parentIdx = resolveIntraModuleParentIndex(hint, context, index, indexByFullName, indexByShortName);
				if (parentIdx < 0 || parentIdx == i)
					continue;
				if (children[parentIdx].indexOf(i) < 0) {
					children[parentIdx].push(i);
					inDegree[i] += 1;
				}
			}
		}

		final emitted = new Array<Bool>();
		for (_ in 0...count)
			emitted.push(false);
		final ordered = new Array<HxClassDecl>();
		for (_ in 0...count) {
			var chosen = -1;
			for (i in 0...count) {
				if (!emitted[i] && inDegree[i] == 0) {
					chosen = i;
					break;
				}
			}
			if (chosen < 0) {
				for (i in 0...count) {
					if (!emitted[i]) {
						chosen = i;
						break;
					}
				}
			}
			emitted[chosen] = true;
			ordered.push(classes[chosen]);
			for (child in children[chosen])
				inDegree[child] -= 1;
		}
		return ordered;
	}

	/**
		Compute the build-macro execution and `@:autoBuild` propagation plan for one class or
		interface `classDecl` inside `module`.
	**/
	public static function planClass(module:ResolvedModule, classDecl:HxClassDecl, index:TyperIndex, macroContext:Null<MacroCompilationContext>,
			metadataOverlay:Null<MacroTypeMetadataOverlay>, macroClassPaths:Array<String>):ClassBuildPlan {
		final modulePath = ResolvedModule.getModulePath(module);
		final filePath = ResolvedModule.getFilePath(module);
		final fullName = classFullName(module, classDecl);
		if (macroContext != null && macroContext.isMacroModule(modulePath, filePath)) {
			return {
				classDecl: classDecl,
				fullName: fullName,
				buildCalls: [],
				addedAutoBuildMetadata: []
			};
		}

		final effectiveOwnMeta = effectiveClassMetadata(fullName, HxClassDecl.getMetadata(classDecl), metadataOverlay);
		final ownEntries = extractFromRawMetadata(effectiveOwnMeta);

		// Track existing `@:autoBuild(...)` expressions already declared on `classDecl` so
		// propagation and global rules do not emit duplicate `@:autoBuild` metadata entries.
		final existingAutoBuildKeys = new StringMap<Bool>();
		for (expr in ownEntries.autoBuildExprs) {
			final parsed = parseBuildCallExpr(expr, module, fullName, index, macroClassPaths, true);
			existingAutoBuildKeys.set(dedupKeyFor(parsed), true);
		}

		final buildCalls = new Array<PlannedBuildMacroCall>();
		final addedAutoBuildMetadata = new Array<String>();
		final addedAutoBuildKeys = new StringMap<Bool>();

		// 1. Inherited `@:autoBuild(e)` from direct parents (`extends`, `implements`,
		//    `interfaceExtends`).
		//    Diamond deduplication via `seenInheritedKeys` is intentional: when `C implements I1, I2`
		//    and both extend `@:autoBuild(...) ITest`, deduplicating avoids running identical
		//    inherited builders (such as `utest.utils.TestBuilder.build()`) twice on `C`.
		final seenInheritedKeys = new StringMap<Bool>();
		final context = resolutionContextFor(module);
		for (parentHint in directParentHints(classDecl)) {
			final parent = resolveParentClass(parentHint, context, module, index);
			if (parent == null || parent.fullName == fullName)
				continue;
			final parentMeta = effectiveClassMetadata(parent.fullName, HxClassDecl.getMetadata(parent.classDecl), metadataOverlay);
			final parentEntries = extractFromRawMetadata(parentMeta);
			for (rawParentAutoBuild in parentEntries.autoBuildExprs) {
				final parsed = parseBuildCallExpr(rawParentAutoBuild, parent.module, parent.fullName, index, macroClassPaths, true);
				final dedupKey = dedupKeyFor(parsed);
				if (seenInheritedKeys.exists(dedupKey))
					continue;
				seenInheritedKeys.set(dedupKey, true);
				buildCalls.push(parsed);
				if (!existingAutoBuildKeys.exists(dedupKey) && !addedAutoBuildKeys.exists(dedupKey)) {
					addedAutoBuildKeys.set(dedupKey, true);
					addedAutoBuildMetadata.push("@:autoBuild(" + parsed.rawExpr + ")");
				}
			}
		}

		// 2. Matching `Compiler.addGlobalMetadata(..., toTypes = true)` rules.
		//    Upstream Haxe 4.3.7 prepends matching global metadata ahead of authored class metadata,
		//    so execution order is: inherited `@:autoBuild` -> global `@:build` -> direct `@:build`.
		//    - `@:build(e)` executes on matching types (deduplicated against exact duplicate rules).
		//    - `@:autoBuild(e)` attaches `@:autoBuild(e)` onto this type without executing on it,
		//      matching Haxe 4.3.7 so its subtypes/implementers inherit and run `e`.
		final seenGlobalBuildKeys = new StringMap<Bool>();
		for (rule in MacroState.listGlobalMetadataRules()) {
			if (!rule.toTypes)
				continue;
			if (!BuildMetadataCollector.matchesMetadataPathFilter(fullName, rule.pathFilter, rule.recursive))
				continue;
			final fromRule = extractFromMetadataText(rule.metadata);
			for (rawBuild in fromRule.buildExprs) {
				final parsed = parseBuildCallExpr(rawBuild, module, fullName, index, macroClassPaths, false);
				final key = dedupKeyFor(parsed);
				if (seenGlobalBuildKeys.exists(key))
					continue;
				seenGlobalBuildKeys.set(key, true);
				buildCalls.push(parsed);
			}
			for (rawAutoBuild in fromRule.autoBuildExprs) {
				final parsed = parseBuildCallExpr(rawAutoBuild, module, fullName, index, macroClassPaths, true);
				final key = dedupKeyFor(parsed);
				if (!existingAutoBuildKeys.exists(key) && !addedAutoBuildKeys.exists(key)) {
					addedAutoBuildKeys.set(key, true);
					addedAutoBuildMetadata.push("@:autoBuild(" + parsed.rawExpr + ")");
				}
			}
		}

		// 3. Direct `@:build(e)` entries declared on `classDecl` in source order (skipping an exact
		//    duplicate already queued by a global `@:build` rule).
		for (rawBuild in ownEntries.buildExprs) {
			final parsed = parseBuildCallExpr(rawBuild, module, fullName, index, macroClassPaths, false);
			final key = dedupKeyFor(parsed);
			if (seenGlobalBuildKeys.exists(key))
				continue;
			buildCalls.push(parsed);
		}

		return {
			classDecl: classDecl,
			fullName: fullName,
			buildCalls: buildCalls,
			addedAutoBuildMetadata: addedAutoBuildMetadata
		};
	}

	/**
		Parse one `@:build(...)` / `@:autoBuild(...)` call expression using `HxParser` and resolve
		its static callee to a canonical `<pack.>Type.method` declaration key.
	**/
	public static function parseBuildCallExpr(rawExpr:String, declaringModule:ResolvedModule, currentClassFullName:String, index:TyperIndex,
			macroClassPaths:Array<String>, fromAutoBuild:Bool):PlannedBuildMacroCall {
		final trimmed = stripBalancedOuterParens(rawExpr == null ? "" : StringTools.trim(rawExpr));
		if (trimmed.length == 0)
			throw "empty @:build expression on " + currentClassFullName;
		if (Stage3MacroHostSupport.isBuiltinMacroExpr(trimmed)) {
			return {
				rawExpr: trimmed,
				declarationKey: "",
				arguments: [],
				isBuiltin: true,
				fromAutoBuild: fromAutoBuild
			};
		}

		final parsed = try {
			HxParser.parseCompleteExprText(trimmed, false);
		} catch (error:HxParseError) {
			throw "invalid @:build expression `" + trimmed + "` on " + currentClassFullName + ": " + error.message;
		} catch (error:String) {
			throw "invalid @:build expression `" + trimmed + "` on " + currentClassFullName + ": " + error;
		} catch (error:haxe.Exception) {
			throw "invalid @:build expression `" + trimmed + "` on " + currentClassFullName + ": " + error.message;
		};

		return switch (unwrapParens(parsed)) {
			case ECall(callee, args):
				final parts = flattenCalleePath(unwrapParens(callee));
				if (parts == null || parts.length == 0)
					throw "unsupported @:build callee in `" + trimmed + "` on " + currentClassFullName + "; expected `<pack.>Type.method(...)`";
				var ownerPath:String;
				var methodName:String;
				if (parts.length == 1) {
					ownerPath = currentClassFullName;
					methodName = parts[0];
				} else {
					methodName = parts[parts.length - 1];
					final rawOwner = parts.slice(0, parts.length - 1).join(".");
					ownerPath = resolveMacroOwnerPath(rawOwner, methodName, declaringModule, index, macroClassPaths);
				}
				final declarationKey = ownerPath + "." + methodName;
				try {
					NativeMacroModuleHostAbi.requireDeclarationKey(declarationKey, "build macro");
				} catch (error:String) {
					throw "unsupported @:build target `" + declarationKey + "` on " + currentClassFullName + ": " + error;
				}
				final argsSuffix = callArgumentsSuffix(trimmed);
				final qualifiedRaw = argsSuffix.length > 0 ? declarationKey + argsSuffix : trimmed;
				{
					rawExpr: qualifiedRaw,
					declarationKey: declarationKey,
					arguments: args == null ? [] : args,
					isBuiltin: false,
					fromAutoBuild: fromAutoBuild
				};
			case _:
				throw "unsupported @:build expression `"
					+ trimmed
					+ "` on "
					+ currentClassFullName
					+ "; expected a static call `<pack.>Type.method(...)`";
		};
	}

	/**
		Extract `@:build(...)` and `@:autoBuild(...)` inner expression strings from raw class
		metadata entries (such as those stored by `HxParser` on `HxClassDecl`).
	**/
	public static function extractFromRawMetadata(rawMeta:Null<Array<String>>):ExtractedMetadataBuildEntries {
		final buildExprs = new Array<String>();
		final autoBuildExprs = new Array<String>();
		if (rawMeta == null)
			return {buildExprs: buildExprs, autoBuildExprs: autoBuildExprs};
		for (entry in rawMeta) {
			if (entry == null)
				continue;
			final trimmed = StringTools.trim(entry);
			final open = trimmed.indexOf("(");
			if (open < 0 || !StringTools.endsWith(trimmed, ")"))
				continue;
			// Compiler build metadata always carries a leading `:` (`@:build(...)` or `:build(...)`),
			// never bare `build(...)` or user metadata `@build(...)`.
			final prefix = StringTools.trim(trimmed.substring(0, open));
			final name = if (StringTools.startsWith(prefix, "@:")) {
				StringTools.trim(prefix.substr(2));
			} else if (StringTools.startsWith(prefix, ":")) {
				StringTools.trim(prefix.substr(1));
			} else {
				"";
			};
			if (name != "build" && name != "autoBuild")
				continue;
			final inner = StringTools.trim(trimmed.substring(open + 1, trimmed.length - 1));
			if (inner.length == 0)
				continue;
			if (name == "build")
				buildExprs.push(inner)
			else
				autoBuildExprs.push(inner);
		}
		return {buildExprs: buildExprs, autoBuildExprs: autoBuildExprs};
	}

	/**
		Scan a global metadata snippet (from `Compiler.addGlobalMetadata`) with `HxLexer`, keeping
		`@:build(...)` and `@:autoBuild(...)` expressions separate.
	**/
	public static function extractFromMetadataText(text:Null<String>):ExtractedMetadataBuildEntries {
		final buildExprs = new Array<String>();
		final autoBuildExprs = new Array<String>();
		if (text == null || StringTools.trim(text).length == 0)
			return {buildExprs: buildExprs, autoBuildExprs: autoBuildExprs};

		final lex = new HxLexer(text);
		var token = lex.next();
		while (true) {
			switch (token.getKind()) {
				case TEof:
					return {buildExprs: buildExprs, autoBuildExprs: autoBuildExprs};
				case TOther(code) if (code == "@".code):
					final colon = lex.next();
					switch (colon.getKind()) {
						case TColon:
						case _:
							token = colon;
							continue;
					}
					final ident = lex.next();
					final kind = switch (ident.getKind()) {
						case TIdent("build"): "build";
						case TIdent("autoBuild"): "autoBuild";
						case _: "";
					};
					if (kind.length == 0) {
						token = ident;
						continue;
					}
					final lparen = lex.next();
					switch (lparen.getKind()) {
						case TLParen:
						case _:
							token = lparen;
							continue;
					}
					var depth = 1;
					final startIndex = lparen.getPos().getIndex() + 1;
					var endIndex = startIndex;
					var inner = lex.next();
					while (true) {
						switch (inner.getKind()) {
							case TEof:
								endIndex = text.length;
								break;
							case TLParen:
								depth += 1;
							case TRParen:
								depth -= 1;
								if (depth == 0) {
									endIndex = inner.getPos().getIndex();
									break;
								}
							case _:
						}
						inner = lex.next();
					}
					final expr = StringTools.trim(text.substring(startIndex, endIndex));
					if (expr.length > 0) {
						if (kind == "build")
							buildExprs.push(expr)
						else
							autoBuildExprs.push(expr);
					}
					token = lex.next();
					continue;
				case _:
			}
			token = lex.next();
		}
		return {buildExprs: buildExprs, autoBuildExprs: autoBuildExprs};
	}

	static function dedupKeyFor(call:PlannedBuildMacroCall):String {
		return call.isBuiltin ? "builtin:" + call.rawExpr : call.rawExpr;
	}

	static function effectiveClassMetadata(fullName:String, rawMeta:Array<String>, metadataOverlay:Null<MacroTypeMetadataOverlay>):Array<String> {
		if (metadataOverlay == null || !metadataOverlay.hasMutations(fullName))
			return rawMeta;
		return metadataOverlay.applyToRawMetadata(fullName, rawMeta, "type `" + fullName + "`");
	}

	static function directParentHints(classDecl:HxClassDecl):Array<String> {
		final out = new Array<String>();
		final extendsPath = HxClassDecl.getExtendsPath(classDecl);
		if (extendsPath != null && StringTools.trim(extendsPath).length > 0)
			out.push(extendsPath);
		for (path in HxClassDecl.getImplementsPaths(classDecl))
			if (path != null && StringTools.trim(path).length > 0)
				out.push(path);
		for (path in HxClassDecl.getInterfaceExtendsPaths(classDecl))
			if (path != null && StringTools.trim(path).length > 0)
				out.push(path);
		return out;
	}

	static function resolutionContextFor(module:ResolvedModule):TyTypeResolutionContext {
		final decl = ResolvedModule.getParsed(module).getDecl();
		return {
			packagePath: HxModuleDecl.getPackagePath(decl),
			modulePath: ResolvedModule.getModulePath(module),
			directives: HxModuleDecl.getDirectives(decl),
			filePath: ResolvedModule.getFilePath(module),
			position: HxPos.unknown(),
			parameters: []
		};
	}

	static function resolveIntraModuleParentIndex(hint:String, context:TyTypeResolutionContext, index:TyperIndex, indexByFullName:StringMap<Int>,
			indexByShortName:StringMap<Int>):Int {
		final parsedType = TyType.fromHintText(hint);
		if (parsedType == null || !parsedType.isUnresolved())
			return -1;
		final path = parsedType.getUnresolvedPath();
		if (indexByShortName.exists(path))
			return indexByShortName.get(path);
		if (indexByFullName.exists(path))
			return indexByFullName.get(path);
		if (index == null)
			return -1;
		final declaration = index.resolveTypeDeclaration(path, context);
		if (declaration == null)
			return -1;
		final canonical = switch (declaration.getKind()) {
			case Nominal(identity):
				identity.getCanonicalName();
			case Alias(_):
				resolveAliasNominalName(parsedType, context, index);
		};
		return canonical != null && indexByFullName.exists(canonical) ? indexByFullName.get(canonical) : -1;
	}

	static function resolveParentClass(hint:String, context:TyTypeResolutionContext, currentModule:ResolvedModule, index:TyperIndex):Null<ResolvedParentClass> {
		if (index == null || hint == null || StringTools.trim(hint).length == 0)
			return null;
		final parsedType = TyType.fromHintText(hint);
		if (parsedType == null || !parsedType.isUnresolved())
			return null;
		final declaration = index.resolveTypeDeclaration(parsedType.getUnresolvedPath(), context);
		if (declaration == null)
			return null;
		final canonical = switch (declaration.getKind()) {
			case Nominal(identity):
				identity.getCanonicalName();
			case Alias(_):
				resolveAliasNominalName(parsedType, context, index);
		};
		if (canonical == null || canonical.length == 0)
			return null;

		var targetModulePath:Null<String> = null;
		var targetShortName:Null<String> = null;
		final nominalInfo = index.getByFullName(canonical);
		if (nominalInfo != null) {
			targetModulePath = nominalInfo.getModulePath();
			targetShortName = nominalInfo.getShortName();
		} else {
			final targetDecl = index.getTypeDeclaration(canonical);
			if (targetDecl != null) {
				targetModulePath = targetDecl.getModulePath();
				targetShortName = targetDecl.getShortName();
			}
		}
		if (targetModulePath == null || targetShortName == null)
			return null;

		final parentModule = targetModulePath == ResolvedModule.getModulePath(currentModule) ? currentModule : index.getRegisteredModule(targetModulePath);
		if (parentModule == null)
			return null;
		for (candidate in HxModuleDecl.getClasses(ResolvedModule.getParsed(parentModule).getDecl())) {
			if (HxClassDecl.getName(candidate) == targetShortName) {
				return {
					module: parentModule,
					classDecl: candidate,
					fullName: canonical
				};
			}
		}
		return null;
	}

	static function resolveAliasNominalName(parsedType:TyType, context:TyTypeResolutionContext, index:TyperIndex):Null<String> {
		return try {
			final resolved = index.resolveTypeUse(parsedType, context).getType();
			final identity = TyAliasExpansion.revealNonNullable(resolved).getNominalIdentity();
			identity == null ? null : identity.getCanonicalName();
		} catch (_:TyperError) {
			null;
		} catch (_:String) {
			null;
		};
	}

	static function resolveMacroOwnerPath(rawOwner:String, methodName:String, declaringModule:ResolvedModule, index:TyperIndex,
			macroClassPaths:Array<String>):String {
		final decl = ResolvedModule.getParsed(declaringModule).getDecl();
		final directives = HxModuleDecl.getDirectives(decl);
		final segments = rawOwner.split(".");
		final head = segments[0];
		final tail = segments.length > 1 ? segments.slice(1).join(".") : "";

		// 1. Same-module declarations take precedence over explicit imports (matching Haxe 4.3.7).
		if (rawOwner.indexOf(".") < 0) {
			for (candidate in HxModuleDecl.getClasses(decl))
				if (HxClassDecl.getName(candidate) == rawOwner)
					return classFullName(declaringModule, candidate);
		} else if (segments.length == 2 && segments[0] == moduleNameFor(declaringModule)) {
			for (candidate in HxModuleDecl.getClasses(decl))
				if (HxClassDecl.getName(candidate) == segments[1])
					return classFullName(declaringModule, candidate);
		}

		// 2. Search explicit imports in reverse source order (last import wins, matching Haxe).
		var offset = directives.length - 1;
		while (offset >= 0) {
			final directive = directives[offset];
			offset--;
			switch (HxModuleDirective.getKind(directive)) {
				case ImportNormal:
					final importedPath = HxModuleDirective.getPath(directive);
					if (HxModuleDirective.getImportedLocalName(directive) == head) {
						final resolved = tail.length == 0 ? importedPath : importedPath + "." + tail;
						return normalizeRedundantOwnerPath(resolved, methodName, index, macroClassPaths);
					}
					// `import pkg.Mod;` also brings secondary types inside `pkg/Mod.hx` into scope.
					if (rawOwner.indexOf(".") < 0
						&& lastSegmentIsTypeName(importedPath)
						&& moduleDeclaresType(importedPath, head, index, macroClassPaths))
						return normalizeRedundantOwnerPath(importedPath + "." + rawOwner, methodName, index, macroClassPaths);
				case ImportAlias(_):
					if (HxModuleDirective.getImportedLocalName(directive) == head) {
						final importedPath = HxModuleDirective.getPath(directive);
						final resolved = tail.length == 0 ? importedPath : importedPath + "." + tail;
						return normalizeRedundantOwnerPath(resolved, methodName, index, macroClassPaths);
					}
				case ImportAll:
					final candidate = normalizeRedundantOwnerPath(HxModuleDirective.getPath(directive) + "." + rawOwner, methodName, index, macroClassPaths);
					if (ownerKnown(candidate, methodName, index, macroClassPaths))
						return candidate;
				case Using:
			}
		}

		// 3. Already-qualified path (normalizing redundant `pkg.Mod.Mod` -> `pkg.Mod`).
		if (rawOwner.indexOf(".") >= 0) {
			final normalizedRaw = normalizeRedundantOwnerPath(rawOwner, methodName, index, macroClassPaths);
			if (ownerKnown(normalizedRaw, methodName, index, macroClassPaths))
				return normalizedRaw;
		}

		// 4. Same package and enclosing parent packages (including relative secondary types such as
		//    `HelperMod.SubMacro` inside `package pkg;`).
		final packagePath = HxModuleDecl.getPackagePath(decl);
		if (packagePath != null && StringTools.trim(packagePath).length > 0) {
			var current = StringTools.trim(packagePath);
			while (current.length > 0) {
				final candidate = normalizeRedundantOwnerPath(current + "." + rawOwner, methodName, index, macroClassPaths);
				if (ownerKnown(candidate, methodName, index, macroClassPaths))
					return candidate;
				final dot = current.lastIndexOf(".");
				current = dot < 0 ? "" : current.substr(0, dot);
			}
		}

		// 5. Fall back to the declaration catalog if already registered.
		if (index != null) {
			final found = index.resolveTypeDeclaration(rawOwner, resolutionContextFor(declaringModule));
			if (found != null) {
				switch (found.getKind()) {
					case Nominal(identity):
						return normalizeRedundantOwnerPath(identity.getCanonicalName(), methodName, index, macroClassPaths);
					case Alias(_):
				}
			}
		}

		return normalizeRedundantOwnerPath(rawOwner, methodName, index, macroClassPaths);
	}

	/**
		Normalize redundant `<pack.>Mod.Mod` paths (upstream `Issue9271` shape) to `<pack.>Mod`
		when `<pack.>Mod` is a known module/type, matching `MacroTypeServices.ensureDeclarationLoaded`.
	**/
	static function normalizeRedundantOwnerPath(ownerPath:String, methodName:String, index:TyperIndex, macroClassPaths:Array<String>):String {
		if (ownerPath == null || ownerPath.indexOf(".") < 0)
			return ownerPath;
		final segments = ownerPath.split(".");
		if (segments.length >= 2 && segments[segments.length - 1] == segments[segments.length - 2]) {
			final shortened = segments.slice(0, segments.length - 1).join(".");
			if (ownerKnown(shortened, methodName, index, macroClassPaths))
				return shortened;
		}
		return ownerPath;
	}

	static function ownerKnown(ownerPath:String, methodName:String, index:TyperIndex, macroClassPaths:Array<String>):Bool {
		if (ownerPath == null || ownerPath.length == 0)
			return false;
		if (index != null && index.getTypeDeclaration(ownerPath) != null)
			return true;
		if (macroClassPaths == null || macroClassPaths.length == 0)
			return false;
		if (InitMacroCallParser.ownerExistsOnClassPaths(ownerPath + "." + methodName, macroClassPaths))
			return true;
		// Check secondary type inside a module (`pkg.Mod.SubMacro` -> `pkg/Mod.hx`).
		final dot = ownerPath.lastIndexOf(".");
		if (dot > 0) {
			final modulePath = ownerPath.substr(0, dot);
			final shortName = ownerPath.substr(dot + 1);
			if (isUppercaseStart(shortName) && moduleDeclaresType(modulePath, shortName, index, macroClassPaths))
				return true;
		}
		return false;
	}

	static function moduleDeclaresType(modulePath:String, shortName:String, index:TyperIndex, macroClassPaths:Array<String>):Bool {
		if (modulePath == null || modulePath.length == 0 || shortName == null || shortName.length == 0)
			return false;
		if (index != null) {
			if (index.getTypeDeclaration(modulePath + "." + shortName) != null)
				return true;
			final registered = index.getRegisteredModule(modulePath);
			if (registered != null) {
				for (cls in HxModuleDecl.getClasses(ResolvedModule.getParsed(registered).getDecl()))
					if (HxClassDecl.getName(cls) == shortName)
						return true;
			}
		}
		if (macroClassPaths == null || macroClassPaths.length == 0)
			return false;
		final relativeHx = modulePath.split(".").join("/") + ".hx";
		for (cp in macroClassPaths) {
			if (cp == null || cp.length == 0)
				continue;
			final candidate = Path.join([cp, relativeHx]);
			if (!sys.FileSystem.exists(candidate) || sys.FileSystem.isDirectory(candidate))
				continue;
			final parsed = try {
				final source = sys.io.File.getContent(candidate);
				final filtered = HxConditionalCompilation.filterSource(source, filteredMacroDefines());
				ParserStage.parse(filtered, candidate);
			} catch (_:HxParseError) {
				null;
			} catch (_:String) {
				null;
			};
			if (parsed == null)
				continue;
			for (cls in HxModuleDecl.getClasses(parsed.getDecl()))
				if (HxClassDecl.getName(cls) == shortName)
					return true;
		}
		return false;
	}

	static function filteredMacroDefines():StringMap<String> {
		final rawDefines = new Array<String>();
		final ctxDefines = MacroState.contextDefines();
		for (key in ctxDefines.keys()) {
			final value = ctxDefines.get(key);
			rawDefines.push(value == null || value == "1" ? key : key + "=" + value);
		}
		final macroDefines = new StringMap<String>();
		for (entry in ProjectMacroPluginCache.pluginDefines(rawDefines)) {
			final eq = entry.indexOf("=");
			if (eq < 0)
				macroDefines.set(entry, "1");
			else
				macroDefines.set(StringTools.trim(entry.substr(0, eq)), entry.substr(eq + 1));
		}
		macroDefines.set("macro", "1");
		macroDefines.set("eval", "1");
		return macroDefines;
	}

	static function isUppercaseStart(segment:String):Bool {
		if (segment == null || segment.length == 0)
			return false;
		final code = segment.charCodeAt(0);
		return code >= "A".code && code <= "Z".code;
	}

	static function lastSegmentIsTypeName(path:String):Bool {
		if (path == null || path.length == 0)
			return false;
		final dot = path.lastIndexOf(".");
		final last = dot < 0 ? path : path.substr(dot + 1);
		return isUppercaseStart(last);
	}

	/**
		Locate the outer call argument list suffix `(...)` using `HxLexer` so parenthesized callees
		(`(MyMacro.build)()`) and leading comments before the callee qualify cleanly.
	**/
	static function callArgumentsSuffix(trimmed:String):String {
		final lex = new HxLexer(trimmed);
		var depth = 0;
		var lastTopLParen = -1;
		while (true) {
			final tok = lex.next();
			switch (tok.getKind()) {
				case TEof:
					break;
				case TLParen:
					if (depth == 0)
						lastTopLParen = tok.getPos().getIndex();
					depth += 1;
				case TRParen:
					if (depth > 0)
						depth -= 1;
				case _:
			}
		}
		return lastTopLParen >= 0 ? trimmed.substr(lastTopLParen) : "";
	}

	static function moduleNameFor(module:ResolvedModule):String {
		final filePath = ResolvedModule.getFilePath(module);
		if (filePath != null && filePath.length > 0) {
			final name = Path.withoutDirectory(filePath);
			final dot = name.lastIndexOf(".");
			return dot <= 0 ? name : name.substr(0, dot);
		}
		final modulePath = ResolvedModule.getModulePath(module);
		final lastDot = modulePath.lastIndexOf(".");
		return lastDot < 0 ? modulePath : modulePath.substr(lastDot + 1);
	}

	static function stripBalancedOuterParens(text:String):String {
		var cur = StringTools.trim(text);
		while (cur.length >= 2 && StringTools.startsWith(cur, "(") && StringTools.endsWith(cur, ")")) {
			var depth = 0;
			var wrapsWhole = true;
			for (i in 0...cur.length - 1) {
				final code = StringTools.fastCodeAt(cur, i);
				if (code == "(".code)
					depth++;
				else if (code == ")".code) {
					depth--;
					if (depth == 0) {
						wrapsWhole = false;
						break;
					}
				}
			}
			if (!wrapsWhole)
				break;
			cur = StringTools.trim(cur.substring(1, cur.length - 1));
		}
		return cur;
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

	static function flattenCalleePath(expr:HxExpr):Null<Array<String>> {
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
		if (parts.length == 0)
			return null;
		parts.reverse();
		return parts;
	}
}

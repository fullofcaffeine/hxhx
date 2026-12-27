package hxhx;

import haxe.ds.ObjectMap;
import hxhx.macro.BuildFieldSnapshotPayload;
import hxhx.macro.MacroRuntimeSession;

/**
	Replacement members and/or metadata produced by `@:build` / `@:autoBuild` macros for one
	class or interface inside a module.

	When a build macro returns `null` (meaning "keep fields unchanged"), `functions` and `fields`
	remain `null` so existing declarations stay untouched while `metadata` still persists flushed
	`BaseType.meta.add`/`remove` mutations and propagated `@:autoBuild` annotations.
**/
typedef BuiltClassReplacement = {
	final functions:Null<Array<HxFunctionDecl>>;
	final fields:Null<Array<HxFieldDecl>>;
	final metadata:Null<Array<String>>;
}

/**
	Stage3 build-macro metadata and hook support helpers.

	Why
	- `Stage3Compiler` still owned build-macro snippet parsing, build-field payload
	  encoding, metadata collection, and `onTypeNotFound` hook dispatch.
	- Those pieces are macro-support glue around the Stage3 driver, not the driver
	  control flow itself.

	What
	- Parses generated member snippets into `HxFunctionDecl`/`HxFieldDecl`.
	- Applies add-or-replace member behavior and attaches a privacy-safe result
	  revision to the rebuilt module.
	- Encodes build-field payloads from parsed modules.
	- Collects build-macro expressions from source text.
	- Dispatches `Context.onTypeNotFound` hooks through the active macro session.

	How
	- Preserve the existing parsing behavior and logging contract.
	- Keep the helper surface narrow and Stage3-specific.
**/
class Stage3BuildMacroSupport {
	public static function parseGeneratedMembers(members:Array<String>):{functions:Array<HxFunctionDecl>, fields:Array<HxFieldDecl>} {
		if (members == null || members.length == 0)
			return {functions: [], fields: []};
		final combined = members.join("\n");
		final fake = "class __HxHxBuildFields {\n" + combined + "\n}\n";
		final parser = new HxParser(fake);
		final decl = parser.parseModule();
		final cls = HxModuleDecl.getMainClass(decl);
		return {
			functions: HxClassDecl.getFunctions(cls),
			fields: HxClassDecl.getFields(cls)
		};
	}

	/**
		Apply all generated member snippets to one resolved module.

		Build macros currently use add-or-replace behavior: a generated member with
		the same name replaces the source member, while other source members remain.
		The rebuilt module carries a SHA-256 identity of the generated snippets so a
		future server cannot reuse stale typed declarations when macro output changes.
	**/
	public static function applyGeneratedMembers(module:ResolvedModule, members:Array<String>):ResolvedModule {
		if (module == null)
			throw "build-macro generated members require a resolved module";
		if (members == null || members.length == 0)
			return module;
		final generated = parseGeneratedMembers(members);
		final parsed = ResolvedModule.getParsed(module);
		final oldDeclaration = parsed.getDecl();
		final oldClass = HxModuleDecl.getMainClass(oldDeclaration);
		final generatedFunctionNames = new Map<String, Bool>();
		for (fn in generated.functions)
			generatedFunctionNames.set(HxFunctionDecl.getName(fn), true);
		final generatedFieldNames = new Map<String, Bool>();
		for (field in generated.fields)
			generatedFieldNames.set(HxFieldDecl.getName(field), true);

		final mergedFunctions = new Array<HxFunctionDecl>();
		for (fn in HxClassDecl.getFunctions(oldClass))
			if (!generatedFunctionNames.exists(HxFunctionDecl.getName(fn)))
				mergedFunctions.push(fn);
		for (fn in generated.functions)
			mergedFunctions.push(fn);

		final mergedFields = new Array<HxFieldDecl>();
		for (field in HxClassDecl.getFields(oldClass))
			if (!generatedFieldNames.exists(HxFieldDecl.getName(field)))
				mergedFields.push(field);
		for (field in generated.fields)
			mergedFields.push(field);

		final newClass = new HxClassDecl(HxClassDecl.getName(oldClass), HxClassDecl.getHasStaticMain(oldClass)
			|| hasStaticMainMethod(mergedFunctions),
			mergedFunctions, mergedFields, HxClassDecl.getExtendsPath(oldClass), HxClassDecl.getMetadata(oldClass), HxClassDecl.getIsInterface(oldClass),
			HxClassDecl.getImplementsPaths(oldClass), HxClassDecl.getVisibility(oldClass), HxClassDecl.getInterfaceExtendsPaths(oldClass),
			HxClassDecl.getIsExtern(oldClass), HxClassDecl.getEnumDeclaration(oldClass), HxClassDecl.getTypeParameters(oldClass),
			HxClassDecl.getSourceRange(oldClass));
		final newClasses = new Array<HxClassDecl>();
		for (candidate in HxModuleDecl.getClasses(oldDeclaration))
			newClasses.push(HxClassDecl.getName(candidate) == HxClassDecl.getName(oldClass) ? newClass : candidate);
		final newDeclaration = new HxModuleDecl(HxModuleDecl.getPackagePath(oldDeclaration), HxModuleDecl.getDirectives(oldDeclaration), newClass, newClasses,
			HxModuleDecl.getHeaderOnly(oldDeclaration), HxModuleDecl.getHasToplevelMain(oldDeclaration), HxModuleDecl.getTypedefs(oldDeclaration));
		final newParsed = new ParsedModule(parsed.getSource(), newDeclaration, parsed.getFilePath(), parsed.getMacroQuoteSpans(),
			parsed.getSingleQuotedStrings());
		return new ResolvedModule(ResolvedModule.getModulePath(module), ResolvedModule.getFilePath(module), newParsed, ResolvedModule.getSourceOrigin(module),
			ResolvedModule.getConditionalCompilation(module), CompilerGeneratedDeclarationObservation.fromGeneratedMemberSnippets(members));
	}

	/**
		Apply structured build-macro replacements to any subset of classes and interfaces in
		`module` (primary and secondary/private declarations alike).

		For each class present in `builtByClass`:
		- When `replacement.functions` / `replacement.fields` are non-null, they completely replace
		  the class's functions and fields (supporting additions, mutations, and removals) and
		  recompute `hasStaticMain`.
		- When `replacement.functions` / `replacement.fields` are null (all build macros returned
		  `null`), existing functions and fields stay untouched while `replacement.metadata` still
		  persists flushed `BaseType.meta` mutations and propagated `@:autoBuild` annotations.
		- Preserves `typeParameters`, `sourceRange`, `typedefs`, `visibility`, `isInterface`,
		  `implementsPaths`, `interfaceExtendsPaths`, `isExtern`, and `enumDeclaration`, and
		  attaches a deterministic SHA-256 `CompilerGeneratedDeclarationObservation` derived from
		  `digestPayload`.
	**/
	public static function applyBuiltClasses(module:ResolvedModule, builtByClass:ObjectMap<HxClassDecl, BuiltClassReplacement>, digestPayload:String,
			?extraSingleQuotedStrings:haxe.ds.StringMap<String>):ResolvedModule {
		if (module == null)
			throw "build-macro class replacement requires a resolved module";
		if (builtByClass == null)
			return module;

		final parsed = ResolvedModule.getParsed(module);
		final oldDeclaration = parsed.getDecl();
		final oldMain = HxModuleDecl.getMainClass(oldDeclaration);
		final oldClasses = HxModuleDecl.getClasses(oldDeclaration);
		final newClasses = new Array<HxClassDecl>();
		var newMain = oldMain;
		var changed = false;
		var generatedCount = 0;

		function rebuild(cls:HxClassDecl, replacement:BuiltClassReplacement):HxClassDecl {
			final replacementFunctions:Null<Array<HxFunctionDecl>> = replacement.functions;
			final nextFunctions = if (replacementFunctions != null) {
				final merged = new Array<HxFunctionDecl>();
				for (fn in HxClassDecl.getFunctions(cls))
					if (HxFunctionDecl.getIsModuleLevel(fn))
						merged.push(fn);
				final added:Array<HxFunctionDecl> = replacementFunctions;
				for (fn in added)
					merged.push(fn);
				merged;
			} else {
				HxClassDecl.getFunctions(cls);
			};
			final replacementFields:Null<Array<HxFieldDecl>> = replacement.fields;
			final nextFields = if (replacementFields != null) {
				final merged = new Array<HxFieldDecl>();
				for (field in HxClassDecl.getFields(cls))
					if (HxFieldDecl.getIsModuleLevel(field))
						merged.push(field);
				final added:Array<HxFieldDecl> = replacementFields;
				for (field in added)
					merged.push(field);
				merged;
			} else {
				HxClassDecl.getFields(cls);
			};
			final nextMetadata = replacement.metadata != null ? replacement.metadata : HxClassDecl.getMetadata(cls);
			final nextHasStaticMain = replacement.functions != null ? hasStaticMainMethod(nextFunctions) : HxClassDecl.getHasStaticMain(cls);
			if (replacement.functions != null || replacement.fields != null)
				generatedCount += nextFunctions.length + nextFields.length
			else if (replacement.metadata != null)
				generatedCount += 1;
			return new HxClassDecl(HxClassDecl.getName(cls), nextHasStaticMain, nextFunctions, nextFields, HxClassDecl.getExtendsPath(cls), nextMetadata,
				HxClassDecl.getIsInterface(cls), HxClassDecl.getImplementsPaths(cls), HxClassDecl.getVisibility(cls),
				HxClassDecl.getInterfaceExtendsPaths(cls), HxClassDecl.getIsExtern(cls), HxClassDecl.getEnumDeclaration(cls),
				HxClassDecl.getTypeParameters(cls), HxClassDecl.getSourceRange(cls));
		}

		for (candidate in oldClasses) {
			final replacement = builtByClass.get(candidate);
			if (replacement != null) {
				final rebuilt = rebuild(candidate, replacement);
				newClasses.push(rebuilt);
				if (candidate == oldMain)
					newMain = rebuilt;
				changed = true;
			} else {
				newClasses.push(candidate);
			}
		}

		if (oldMain != null && newMain == oldMain) {
			final mainReplacement = builtByClass.get(oldMain);
			if (mainReplacement != null) {
				newMain = rebuild(oldMain, mainReplacement);
				changed = true;
			}
		}

		if (!changed)
			return module;

		final newDeclaration = new HxModuleDecl(HxModuleDecl.getPackagePath(oldDeclaration), HxModuleDecl.getDirectives(oldDeclaration), newMain, newClasses,
			HxModuleDecl.getHeaderOnly(oldDeclaration), HxModuleDecl.getHasToplevelMain(oldDeclaration), HxModuleDecl.getTypedefs(oldDeclaration));
		final mergedSingleQuoted = mergeSingleQuotedStrings(parsed.getSingleQuotedStrings(), extraSingleQuotedStrings);
		final newParsed = new ParsedModule(parsed.getSource(), newDeclaration, parsed.getFilePath(), parsed.getMacroQuoteSpans(), mergedSingleQuoted);
		final payload = digestPayload == null
			|| digestPayload.length == 0 ? ResolvedModule.getModulePath(module) + ":built:" + generatedCount : digestPayload;
		final observation = new CompilerGeneratedDeclarationObservation(generatedCount, haxe.crypto.Sha256.encode(payload));
		return new ResolvedModule(ResolvedModule.getModulePath(module), ResolvedModule.getFilePath(module), newParsed, ResolvedModule.getSourceOrigin(module),
			ResolvedModule.getConditionalCompilation(module), observation);
	}

	static function mergeSingleQuotedStrings(base:Null<haxe.ds.StringMap<String>>, extra:Null<haxe.ds.StringMap<String>>):Null<haxe.ds.StringMap<String>> {
		if (extra == null)
			return base;
		var hasExtra = false;
		for (_ in extra.keys()) {
			hasExtra = true;
			break;
		}
		if (!hasExtra)
			return base;
		final merged = new haxe.ds.StringMap<String>();
		if (base != null)
			for (key in base.keys())
				merged.set(key, base.get(key));
		for (key in extra.keys())
			merged.set(key, extra.get(key));
		return merged;
	}

	static function hasStaticMainMethod(functions:Array<HxFunctionDecl>):Bool {
		if (functions == null)
			return false;
		for (fn in functions)
			if (HxFunctionDecl.getIsStatic(fn) && HxFunctionDecl.getName(fn) == "main")
				return true;
		return false;
	}

	public static function buildFieldsPayloadForParsed(pm:ParsedModule):String {
		return BuildFieldSnapshotPayload.encodeParsedModule(pm);
	}

	public static function collectBuildMacroExprs(source:String, modulePath:String):Array<String> {
		return BuildMetadataCollector.collectBuildMacroExprs(source, modulePath);
	}

	public static function dispatchOnTypeNotFoundHooks(macroSession:Null<MacroRuntimeSession>, typePath:String, ?output:CompilationRequestOutput):Bool {
		if (macroSession == null || typePath == null || typePath.length == 0)
			return false;
		final hooks = hxhx.macro.MacroState.listOnTypeNotFoundHookIds();
		if (hooks.length == 0)
			return false;
		for (i in 0...hooks.length) {
			if (macroSession.runTypeNotFoundHook(hooks[i], typePath)) {
				CompilationRequestOutput.writeStdoutLine(output, "hook_onTypeNotFound[" + i + "]=" + typePath);
				return true;
			}
		}
		return false;
	}
}

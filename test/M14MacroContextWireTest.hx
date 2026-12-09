import backend.ocaml.Stage3OcamlEnumPlan;
import backend.ocaml.Stage3OcamlEnums;
import backend.ocaml.Stage3OcamlMacroPluginEntry;
import haxe.macro.Expr;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroContextAbort;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrohost.MacroSyntaxWire;

/**
	The macro Context host service (Context PR 1) without a native plugin.

	A plugin's `haxe.macro.Context` encodes a request (`MacroContextWire`), the compiler answers it
	(`MacroContextHostServices`), and the plugin decodes the answer. This test drives both halves
	directly. The native round trip, with upstream Haxe 4.3.7's output, is
	`npm run test:macro-runtime:project-module` (fixture `test/fixtures/project-macro-context`).
**/
class M14MacroContextWireTest {
	static final fixture = "test/fixtures/project-macro-context";

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function position(file:String, min:Int, max:Int):Position
		return {file: file, min: min, max: max};

	static function samePosition(actual:Position, expected:Position):Bool
		return actual.file == expected.file && actual.min == expected.min && actual.max == expected.max;

	/** A String failure thrown by a plugin-side decoder, or null when none was thrown. */
	static function failureOf(run:() -> Void):Null<String> {
		try {
			run();
		} catch (error:String) {
			return error;
		}
		return null;
	}

	static function parsedInt(payload:String):String {
		return switch MacroContextWire.readExpr(payload).expr {
			case EConst(CInt(value, _)): value;
			case other: throw "expected an Int constant, found " + other;
		};
	}

	static function main():Void {
		// The compilation's defines, as `Stage3Compiler` seeds them from `-D`.
		MacroState.reset();
		MacroState.seedFromCliDefines([
			"probe_flag",
			"probe-dashed",
			"probe-value=forty-two",
			"dot-a.dot-b=dotted-val",
			"dash-only",
			"empty-cli="
		]);
		final call = position("src/Main.hx", 41, 41);
		final services = MacroContextHostServices.forCall("src/Main.hx", new HxPos(41, 3, 15));
		final answer = (request:String) -> MacroContextHostServices.handle(services, request);

		// Positions and defines: the values upstream Haxe 4.3.7 gives in expected.stdout.
		require(samePosition(MacroContextWire.readPosition(answer(MacroContextWire.requestCurrentPos())), call), "currentPos");
		require(MacroContextWire.readBool(answer(MacroContextWire.requestDefined("probe_flag"))), "defined(probe_flag)");
		require(MacroContextWire.readBool(answer(MacroContextWire.requestDefined("probe-dashed"))), "defined(probe-dashed) converts `-` to `_`");
		require(MacroContextWire.readBool(answer(MacroContextWire.requestDefined("probe_dashed"))), "CLI `-D probe-dashed` populates `probe_dashed`");
		require(!MacroContextWire.readBool(answer(MacroContextWire.requestDefined("probe_missing"))), "defined(probe_missing)");
		require(MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("probe_value"))) == "forty-two",
			"definedValue from dashed CLI `-D probe-value`");
		require(MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("probe-value"))) == "forty-two", "definedValue dashed query");
		require(MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("dot_a.dot_b"))) == "dotted-val"
			&& MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("dot-a.dot-b"))) == "dotted-val",
			"dotted CLI define preserves dots while normalizing `-` to `_`");
		require(MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("dash_only"))) == "1"
			&& MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("dash-only"))) == "1",
			"bare dashed CLI define");
		require(MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("empty_cli"))) == "",
			"empty dashed CLI define preserves empty string");
		require(MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("probe_flag"))) == "1", "definedValue of a flag");
		require(MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("probe_missing"))) == null, "an undefined value is null");

		// HxDefineMap dual-key insertion & override ordering: `-` -> `_` while preserving dots.
		final rawMap = HxDefineMap.fromRawDefines(["my-flag=old", "my_flag=new", "bare-dash", "empty-dash=", "dot-x.y-z=ok"]);
		require(rawMap.get("my_flag") == "new" && rawMap.get("my-flag") == "new", "HxDefineMap override synchronizes dashed and underscored keys");
		require(rawMap.get("bare-dash") == "1" && rawMap.get("bare_dash") == "1", "HxDefineMap bare dashed define");
		require(rawMap.get("empty-dash") == "" && rawMap.get("empty_dash") == "", "HxDefineMap empty dashed define");
		require(rawMap.get("dot-x.y-z") == "ok" && rawMap.get("dot_x.y_z") == "ok", "HxDefineMap preserves dots");

		// warning, info, and registerModuleDependency record into MacroState cleanly.
		final msgPos = position("src/Warn.hx", 12, 18);
		MacroContextWire.readUnit(answer(MacroContextWire.requestWarning("deprecated macro form", msgPos)));
		MacroContextWire.readUnit(answer(MacroContextWire.requestInfo("macro progress note", msgPos)));
		final messages = MacroState.listMessages();
		require(messages.length == 2
			&& messages[0].kind == "warning"
			&& messages[0].msg == "deprecated macro form"
			&& messages[0].pos.file == "src/Warn.hx"
			&& messages[0].pos.min == 12
			&& messages[0].pos.max == 18
			&& messages[1].kind == "info"
			&& messages[1].msg == "macro progress note",
			"warning/info messages recorded");
		MacroContextWire.readUnit(answer(MacroContextWire.requestRegisterModuleDependency("spec.Mod", "assets/schema.json")));
		final deps = MacroState.listModuleDependencies();
		require(deps.length == 1
			&& deps[0].modulePath == "spec.Mod"
			&& deps[0].externFile == "assets/schema.json", "registerModuleDependency recorded");

		// getMessages, replaceMessages, registerHook, and Compiler.* services (9sj5p.7 PR 5a).
		final wireMessages = MacroContextWire.readMessages(answer(MacroContextWire.requestGetMessages()));
		require(wireMessages.length == 2
			&& wireMessages[0].kind == "warning"
			&& wireMessages[0].msg == "deprecated macro form"
			&& samePosition(wireMessages[0].pos, msgPos)
			&& wireMessages[1].kind == "info",
			"getMessages roundtrip");
		MacroContextWire.readUnit(answer(MacroContextWire.requestReplaceMessages([wireMessages[1]])));
		final filteredMessages = MacroContextWire.readMessages(answer(MacroContextWire.requestGetMessages()));
		require(filteredMessages.length == 1 && filteredMessages[0].msg == "macro progress note", "replaceMessages filtered list");
		final onGen0 = MacroContextWire.readInt(answer(MacroContextWire.requestRegisterHook("onGenerate")));
		final onGen1 = MacroContextWire.readInt(answer(MacroContextWire.requestRegisterHook("onGenerate")));
		final afterTyp0 = MacroContextWire.readInt(answer(MacroContextWire.requestRegisterHook("afterTyping")));
		final afterGen0 = MacroContextWire.readInt(answer(MacroContextWire.requestRegisterHook("afterGenerate")));
		require(onGen0 == 0 && onGen1 == 1 && afterTyp0 == 0 && afterGen0 == 0, "hook ID allocation");
		require(MacroState.listOnGenerateHookIds().join(",") == "0,1"
			&& MacroState.listAfterTypingHookIds().join(",") == "0"
			&& MacroState.listAfterGenerateHookIds().join(",") == "0",
			"hook IDs registered in MacroState");
		final badHook = failureOf(() -> MacroContextWire.readInt(answer(MacroContextWire.requestRegisterHook("unknownPhase"))));
		require(badHook != null && badHook.indexOf("unsupported macro hook kind") >= 0, "unknown hook kind rejected: " + badHook);

		MacroContextWire.readUnit(answer(MacroContextWire.requestCompilerDefine("HXHX-INIT-FLAG", null)));
		MacroContextWire.readUnit(answer(MacroContextWire.requestCompilerDefine("HXHX_INIT_VAL", "hello")));
		require(MacroContextWire.readBool(answer(MacroContextWire.requestDefined("HXHX_INIT_FLAG")))
			&& MacroContextWire.readBool(answer(MacroContextWire.requestDefined("HXHX-INIT-FLAG")))
			&& MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("HXHX_INIT_VAL"))) == "hello",
			"Compiler.define visible immediately to Context.defined/definedValue");
		MacroContextWire.readUnit(answer(MacroContextWire.requestCompilerDefine("cli-override", "old")));
		MacroContextWire.readUnit(answer(MacroContextWire.requestCompilerDefine("cli_override", "new")));
		require(MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("cli-override"))) == "new"
			&& MacroContextWire.readOptionalString(answer(MacroContextWire.requestDefinedValue("cli_override"))) == "new",
			"Compiler.define override synchronizes dashed and underscored keys");
		MacroContextWire.readUnit(answer(MacroContextWire.requestCompilerAddClassPath("extra/src")));
		require(MacroState.listClassPaths().indexOf("extra/src") >= 0, "Compiler.addClassPath");
		verifyCompilerInclude(call);
		MacroContextWire.readUnit(answer(MacroContextWire.requestCompilerAddGlobalMetadata("spec", "@:keep", true, true, false)));
		require(MacroState.listGlobalMetadataRules().length == 1, "Compiler.addGlobalMetadata");
		MacroContextWire.readUnit(answer(MacroContextWire.requestCompilerEmitOcamlModule("HxHxInitGen", "let v = 1")));
		require(MacroState.getOcamlModuleSource("HxHxInitGen") == "let v = 1", "Compiler.emitOcamlModule");

		// Init/hook envelopes and MacroDeclarationPlugin adapters.
		final initVoidPayload = MacroDeclarationPlugin.invokeInit(MacroSyntaxWire.encodeArguments([macro "arg"]), 1, args -> {
			require(MacroDeclarationPlugin.stringArgument(args[0]) == "arg", "init string arg");
		});
		require(MacroSyntaxWire.decodeInitResult(initVoidPayload) == "ok", "invokeInit result");
		final initStrPayload = MacroDeclarationPlugin.invokeInitString(MacroSyntaxWire.encodeArguments([]), 0, _ -> "external=ok");
		require(MacroSyntaxWire.decodeInitResult(initStrPayload) == "external=ok", "invokeInitString result");
		var dispatched = "";
		final hookPayload = MacroDeclarationPlugin.dispatchHook(MacroSyntaxWire.encodeHookCall("onGenerate", 1), (k, id) -> {
			dispatched = k + ":" + id;
		});
		require(MacroSyntaxWire.decodeInitResult(hookPayload) == "ok" && dispatched == "onGenerate:1", "dispatchHook roundtrip");
		final hookAbort = MacroDeclarationPlugin.dispatchHook(MacroSyntaxWire.encodeHookCall("onGenerate", 2), (_, _) -> {
			throw new MacroContextAbort("hook stopped", msgPos);
		});
		require(MacroSyntaxWire.isFailure(hookAbort)
			&& MacroSyntaxWire.decodeFailureDetails(hookAbort).message == "hook stopped"
			&& samePosition(MacroSyntaxWire.decodeFailureDetails(hookAbort).position, msgPos),
			"dispatchHook abort carries position");

		// Stage3OcamlMacroPluginEntry init declarations + hook runner rendering.
		final initModuleSource = "package demo;\nclass Init {\n"
			+ "\tpublic static function setup() {}\n"
			+ "\tpublic static function greet(name:String):String return name;\n"
			+ "\tpublic function instanceMethod() {}\n"
			+ "\tpublic static function badReturn():Int return 1;\n"
			+ "}\n";
		final initParsed = ParserStage.parse(initModuleSource, "demo/Init.hx");
		final initResolved = new ResolvedModule("demo.Init", "demo/Init.hx", initParsed);
		final initIndex = TyperIndex.buildHeaders([initResolved]);
		final initTyped = TyperStage.typeModule(initParsed);
		final initClass = HxModuleDecl.getMainClass(initParsed.getDecl());
		final initFns = new haxe.ds.StringMap<HxFunctionDecl>();
		for (fn in HxClassDecl.getFunctions(initClass))
			initFns.set(HxFunctionDecl.getName(fn), fn);
		require(Stage3OcamlMacroPluginEntry.unsupportedInitDeclarationShape("demo.Init.setup", initFns.get("setup")) == null, "Void init shape admitted");
		require(Stage3OcamlMacroPluginEntry.unsupportedInitDeclarationShape("demo.Init.greet", initFns.get("greet")) == null, "String init shape admitted");
		require(Stage3OcamlMacroPluginEntry.unsupportedInitDeclarationShape("demo.Init.instanceMethod", initFns.get("instanceMethod")) != null,
			"instance init rejected");
		require(Stage3OcamlMacroPluginEntry.unsupportedInitDeclarationShape("demo.Init.badReturn", initFns.get("badReturn")) != null,
			"Int return init rejected");
		final ownerPaths = Stage3OcamlMacroPluginEntry.ownerTypePathsFor(null, "demo.Init.setup,demo.Init.greet", true);
		require(ownerPaths.join(",") == "demo.Init,haxe.macro.Context", "ownerTypePathsFor includes init owners and Context: " + ownerPaths.join(","));
		final rendered = Stage3OcamlMacroPluginEntry.render("demo.plugin", [], [initTyped], p -> StringTools.replace(p, ".", "_"), n -> n, s -> s,
			["demo.Init.setup", "demo.Init.greet"], true)
			.join("\n");
		require(rendered.indexOf("invokeInit payload 0") >= 0
			&& rendered.indexOf("invokeInitString payload 1") >= 0
			&& rendered.indexOf(MacroDeclarationPlugin.HOOK_DISPATCH_KEY) >= 0
			&& rendered.indexOf("dispatchHook payload haxe_macro_Context.__runHook") >= 0,
			"rendered init + hook plugin entry: "
			+ rendered);

		// Stage3OcamlEnumPlan + Stage3OcamlEnums admit haxe.macro.Expr.Position payload (enum Context.Message).
		final msgEnumSource = "package haxe.macro;\nimport haxe.macro.Expr.Position;\nenum Message {\n\tInfo(msg:String, pos:Position);\n\tWarning(msg:String, pos:Position);\n}\n";
		final posStubSource = "package haxe.macro;\n@:coreType abstract Position {}\n";
		final msgParsed = ParserStage.parse(msgEnumSource, "haxe/macro/Message.hx");
		final posParsed = ParserStage.parse(posStubSource, "haxe/macro/Expr.hx");
		final msgResolved = new ResolvedModule("haxe.macro.Message", "haxe/macro/Message.hx", msgParsed);
		final posResolved = new ResolvedModule("haxe.macro.Expr", "haxe/macro/Expr.hx", posParsed);
		final msgIndex = TyperIndex.build([posResolved, msgResolved]);
		final msgTyped = TyperStage.typeResolvedModule(msgResolved, msgIndex);
		final msgProjection = msgTyped.getBackendProjection().getClasses()[0];
		final msgPlan = Stage3OcamlEnumPlan.fromProjection(msgProjection, "Haxe_macro_Message", "haxe.macro", n -> n);
		require(msgPlan != null && msgPlan.constructors.length == 2, "Message enum planned with Position payloads");
		final msgEnums = new Stage3OcamlEnums(n -> n, s -> s);
		msgEnums.add(msgProjection, "Haxe_macro_Message", "haxe.macro");
		msgEnums.validate();

		// parse and parseInlineString: one expression, every position the one the macro passed.
		final at = position("src/Main.hx", 10, 20);
		for (inlined in [false, true]) {
			final parsed = MacroContextWire.readExpr(answer(MacroContextWire.requestParse("[1, 2, 3].length + 40", at, inlined)));
			require(samePosition(parsed.pos, at), "parsed root position");
			switch parsed.expr {
				case EBinop(OpAdd, left, right):
					require(samePosition(left.pos, at) && samePosition(right.pos, at), "parsed child positions");
				case other:
					throw "unexpected parsed shape " + other;
			}
		}

		// Conditional compilation in parsed text uses the compilation's defines, the ones `defined`
		// reports, including the target's (`target.unicode`), as upstream's lexer does
		// (`src/typing/macroContext.ml`: `ctx.com.defines`; haxe_ocaml-w1zmu). `macro` is not one.
		final compilation = new haxe.ds.StringMap<String>();
		compilation.set("target.unicode", "1");
		MacroState.setCompilationDefines(compilation);
		require(MacroContextWire.readBool(answer(MacroContextWire.requestDefined("target.unicode"))), "defined(target.unicode)");
		for (inlined in [false, true]) {
			require(parsedInt(answer(MacroContextWire.requestParse("#if probe_flag 1 #else 2 #end", at, inlined))) == "1", "#if of a defined flag");
			require(parsedInt(answer(MacroContextWire.requestParse("#if probe_missing 1 #else 2 #end", at, inlined))) == "2", "#if of an undefined flag");
			require(parsedInt(answer(MacroContextWire.requestParse("#if target.unicode 1 #else 2 #end", at, inlined))) == "1", "#if target.unicode");
			require(parsedInt(answer(MacroContextWire.requestParse("#if macro 1 #else 2 #end", at, inlined))) == "2", "#if macro in a target compile");
			require(parsedInt(answer(MacroContextWire.requestParse("#if probe_missing\n1\n#elseif (probe_value == \"forty-two\")\n3\n#end", at,
				inlined))) == "3",
				"#elseif with a value test");
			// Upstream's test builder parses `"{" + file + "\n}"`: an opener right after `{`.
			switch MacroContextWire.readExpr(answer(MacroContextWire.requestParse("{#if probe_flag\n1;\n#else\n2;\n#end\n}", at, inlined))).expr {
				case EBlock([{expr: EConst(CInt("1", _))}]):
				case other:
					throw "a block opener after `{` selected the wrong branch: " + other;
			}
		}

		// Invalid code is a Context error at the given position; the plugin stops the macro there.
		var aborted:Null<MacroContextAbort> = null;
		try {
			MacroContextWire.readExpr(answer(MacroContextWire.requestParse("1 +", at, false)));
		} catch (abort:MacroContextAbort) {
			aborted = abort;
		}
		require(aborted != null && samePosition(aborted.position, at), "a parse error did not stop the macro at its position");

		// A service this version does not provide, and a malformed request.
		final unsupported = failureOf(() -> MacroContextWire.readBool(answer(MacroContextWire.VERSION + "\nCS12:context.nope")));
		require(unsupported != null
			&& unsupported.indexOf("macro context: unsupported: Context service `context.nope`") == 0, "unsupported: " + unsupported);
		final invalid = failureOf(() -> MacroContextWire.readBool(answer("not a request")));
		require(invalid != null && invalid.indexOf("macro context: invalid:") == 0, "invalid: " + invalid);
		final missing = failureOf(() -> MacroContextWire.readBool(""));
		require(missing != null && missing.indexOf("no macro context service") >= 0, "no service: " + missing);

		// The failure envelope carries the position of `Context.error`, or none.
		final reported = MacroSyntaxWire.decodeFailureDetails(MacroSyntaxWire.encodeFailure("context error here", position("src/ErrorMain.hx", 143, 147)));
		require(reported.message == "context error here"
			&& samePosition(reported.position, position("src/ErrorMain.hx", 143, 147)), "failure position");
		require(MacroSyntaxWire.decodeFailureDetails(MacroSyntaxWire.encodeFailure("plain")).position == null, "failure without a position");

		// The compiler prints it as upstream does (expected-error.stderr, from haxe 4.3.7 in the fixture).
		final file = fixture + "/src/ErrorMain.hx";
		final printed = TyperStage.extractRawDiagnostic(InProcMacroSession.reportedAt("context error here", position(file, 143, 147), file).message);
		final upstream = StringTools.trim(sys.io.File.getContent(fixture + "/expected-error.stderr"));
		require(printed == StringTools.replace(upstream, "src/ErrorMain.hx", file), "printed `"
			+ printed
			+ "`, upstream `"
			+ upstream
			+ "`");

		// defineModule (Context PR 2): the definitions cross the wire and become parser declarations,
		// queued for the request's macro pass. Upstream output for this shape is
		// test/fixtures/project-macro-define/expected.stdout.
		MacroState.clearDefinedModules();
		final p = position("src/SpecBuilder.hx", 0, 0);
		final func:Function = {
			args: [],
			ret: null,
			params: [],
			expr: macro Sys.println("spec")
		};
		final test:Field = {
			name: "test",
			kind: FFun(func),
			pos: p,
			access: [APublic, AOverride]
		};
		final count:Field = {
			name: "count",
			kind: FVar(TPath({pack: [], name: "Int"}), macro 2),
			pos: p,
			access: [APublic, AStatic]
		};
		final alpha:TypeDefinition = {
			pack: ["spec"],
			name: "TestAlpha",
			pos: p,
			kind: TDClass({pack: [], name: "SpecBase"}),
			fields: [test, count]
		};
		final imports:Array<ImportExpr> = [
			{path: [{pos: p, name: "tools"}, {pos: p, name: "SpecTools"}], mode: INormal},
			{path: [{pos: p, name: "tools"}, {pos: p, name: "SpecTools"}], mode: IAll}
		];
		MacroContextWire.readUnit(answer(MacroContextWire.requestDefineModule("spec.TestAlpha", [alpha], imports, null)));
		final defined = MacroState.drainDefinedModules();
		require(defined.length == 1
			&& ResolvedModule.getModulePath(defined[0]) == "spec.TestAlpha", "defineModule did not queue spec.TestAlpha");
		final declaration = ResolvedModule.getParsed(defined[0]).getDecl();
		final main = HxModuleDecl.getMainClass(declaration);
		require(HxModuleDecl.getPackagePath(declaration) == "spec"
			&& HxClassDecl.getName(main) == "TestAlpha"
			&& HxClassDecl.getExtendsPath(main) == "SpecBase",
			"defined class header");
		final methods = HxClassDecl.getFunctions(main);
		require(methods.length == 1
			&& HxFunctionDecl.getName(methods[0]) == "test"
			&& HxFunctionDecl.getVisibility(methods[0]) == HxVisibility.Public
			&& !HxFunctionDecl.getIsStatic(methods[0])
			&& HxFunctionDecl.getBody(methods[0]).length == 1,
			"defined method");
		final fields = HxClassDecl.getFields(main);
		require(fields.length == 1
			&& HxFieldDecl.getName(fields[0]) == "count"
			&& HxFieldDecl.getIsStatic(fields[0])
			&& HxFieldDecl.getTypeHint(fields[0]) == "Int",
			"defined field");
		final directives = [
			for (directive in HxModuleDecl.getDirectives(declaration))
				HxModuleDirective.canonicalIdentity(directive)
		];
		require(directives.length == 2, "defined imports: " + directives);

		// Metadata with parameters on a defined field (haxe_ocaml-xie5f), as upstream's UnitBuilder
		// gives `*Utf8.unit.hx` specs `@:haxe.warning("-WDeprecated")`. Upstream decodes each
		// parameter as an expression (`decode_meta_entry`, src/macro/macroApi.ml lines 792-795); the
		// import writes the text the parser stores for the same source.
		final source = "package spec;\nclass TestMeta extends SpecBase {\n\t@:haxe.warning(\"-WDeprecated\")\n"
			+ "\t@:probe(1, \"two\", [3, 4], {x: -5}, a.b.C, 'single', \"q\\\"uote\\n\", Macro.build(), -1.5, !true, (\"p\"))\n"
			+ "\t@:keep\n\tpublic function test() {}\n}\n";
		final parsedClass = HxModuleDecl.getMainClass(ParserStage.parse(source, "src/spec/TestMeta.hx").getDecl());
		final parserMetadata = HxFunctionDecl.getMetadata(HxClassDecl.getFunctions(parsedClass)[0]);
		final metaField:Field = {
			name: "test",
			kind: FFun({
				args: [],
				ret: null,
				params: [],
				expr: macro {}
			}),
			pos: p,
			access: [APublic],
			meta: [
				{name: ":haxe.warning", params: [macro "-WDeprecated"], pos: p},
				{
					name: ":probe",
					params: [
						macro 1,
						macro "two",
						macro [3, 4],
						macro {
							x: -5
						},
						macro a.b.C,
						macro 'single',
						macro "q\"uote\n",
						macro Macro.build(),
						macro - 1.5,
						macro !true,
						macro("p")
					],
					pos: p
				},
				{name: ":keep", params: [], pos: p}
			]
		};
		final metaType:TypeDefinition = {
			pack: ["spec"],
			name: "TestMeta",
			pos: p,
			kind: TDClass({pack: [], name: "SpecBase"}),
			fields: [metaField]
		};
		MacroContextWire.readUnit(answer(MacroContextWire.requestDefineModule("spec.TestMeta", [metaType], null, null)));
		final importedMetadata = HxFunctionDecl.getMetadata(HxClassDecl.getFunctions(HxModuleDecl.getMainClass(ResolvedModule.getParsed(MacroState.drainDefinedModules()[0])
			.getDecl()))[0]);
		require(importedMetadata.join("|") == parserMetadata.join("|"),
			"defined field metadata: hxhx `"
			+ importedMetadata.join("|")
			+ "`, parser `"
			+ parserMetadata.join("|")
			+ "`");
		final binop:Field = {
			name: "test",
			kind: FFun({
				args: [],
				ret: null,
				params: [],
				expr: macro {}
			}),
			pos: p,
			access: [APublic],
			meta: [{name: ":probe", params: [macro 1 + 2], pos: p}]
		};
		final binopType:TypeDefinition = {
			pack: ["spec"],
			name: "TestBinop",
			pos: p,
			kind: TDClass(),
			fields: [binop]
		};
		final unsupportedParameter = failureOf(() -> MacroContextWire.readUnit(answer(MacroContextWire.requestDefineModule("spec.TestBinop", [binopType],
			null, null))));
		require(unsupportedParameter != null
			&& unsupportedParameter.indexOf("macro context: unsupported: a parameter of metadata `@:probe` on field `TestBinop.test`") == 0,
			"unsupported parameter: "
			+ unsupportedParameter);

		// defineType defines module `pack.name`; a second definition of one module is rejected.
		final registry:TypeDefinition = {
			pack: ["spec"],
			name: "Registry",
			pos: p,
			kind: TDClass(),
			fields: [count]
		};
		MacroContextWire.readUnit(answer(MacroContextWire.requestDefineType(registry, null)));
		require(ResolvedModule.getModulePath(MacroState.drainDefinedModules()[0]) == "spec.Registry", "defineType module path");
		final again = failureOf(() -> MacroContextWire.readUnit(answer(MacroContextWire.requestDefineType(registry, null))));
		require(again != null
			&& again.indexOf("macro context: invalid: module `spec.Registry` is already defined") == 0, "duplicate: " + again);

		// Kinds hxhx does not build yet, and a package that differs from the module path.
		final enumType:TypeDefinition = {
			pack: ["spec"],
			name: "Color",
			pos: p,
			kind: TDEnum,
			fields: []
		};
		final unsupportedKind = failureOf(() -> MacroContextWire.readUnit(answer(MacroContextWire.requestDefineType(enumType, null))));
		require(unsupportedKind != null && unsupportedKind.indexOf("macro context: unsupported: defined type `Color` of kind TDEnum") == 0,
			"unsupported kind: " + unsupportedKind);
		final misplaced = failureOf(() -> MacroContextWire.readUnit(answer(MacroContextWire.requestDefineModule("other.TestAlpha", [alpha], null, null))));
		require(misplaced != null
			&& misplaced.indexOf("macro context: invalid: type `TestAlpha` has package `spec`") == 0, "package: " + misplaced);
		MacroState.clearDefinedModules();

		Sys.println("M14_MACRO_CONTEXT_WIRE:PASS");
	}

	static function removeDirRecursive(dir:String):Void {
		if (!sys.FileSystem.exists(dir))
			return;
		for (entry in sys.FileSystem.readDirectory(dir)) {
			final full = haxe.io.Path.join([dir, entry]);
			if (sys.FileSystem.isDirectory(full))
				removeDirRecursive(full)
			else
				sys.FileSystem.deleteFile(full);
		}
		sys.FileSystem.deleteDirectory(dir);
	}

	static function verifyCompilerInclude(callPos:Position):Void {
		final baseDir = haxe.io.Path.join([Sys.getEnv("TMPDIR") != null && Sys.getEnv("TMPDIR").length > 0 ? Sys.getEnv("TMPDIR") : "/tmp",
			"hxhx_compiler_include_test_"
			+ Std.string(Std.int(Date.now().getTime()))
			+ "_"
			+ Std.random(100000)]);
		final primaryCp = haxe.io.Path.join([baseDir, "primary"]);
		final altCp = haxe.io.Path.join([baseDir, "alt"]);
		try {
			sys.FileSystem.createDirectory(haxe.io.Path.join([primaryCp, "my", "pkg", "sub"]));
			sys.FileSystem.createDirectory(haxe.io.Path.join([primaryCp, "my", "pkg", "skip"]));
			sys.FileSystem.createDirectory(haxe.io.Path.join([altCp, "altpkg"]));
			sys.io.File.saveContent(haxe.io.Path.join([primaryCp, "my", "pkg", "Alpha.hx"]), "package my.pkg; class Alpha {}");
			sys.io.File.saveContent(haxe.io.Path.join([primaryCp, "my", "pkg", "import.hx"]), "import haxe.ds.StringMap;");
			sys.io.File.saveContent(haxe.io.Path.join([primaryCp, "my", "pkg", "Noise.unit.hx"]), "package my.pkg; class Noise {}");
			sys.io.File.saveContent(haxe.io.Path.join([primaryCp, "my", "pkg", "sub", "Beta.hx"]), "package my.pkg.sub; class Beta {}");
			sys.io.File.saveContent(haxe.io.Path.join([primaryCp, "my", "pkg", "skip", "Ignored.hx"]), "package my.pkg.skip; class Ignored {}");
			sys.io.File.saveContent(haxe.io.Path.join([altCp, "altpkg", "OnlyAlt.hx"]), "package altpkg; class OnlyAlt {}");

			function runInclude(request:String, ?baseClassPaths:Array<String>):Void {
				final svc = MacroContextHostServices.forCall(callPos.file, new HxPos(callPos.min, 3, 15), null, baseClassPaths);
				MacroContextWire.readUnit(MacroContextHostServices.handle(svc, request));
			}

			// 1. Recursive package include enumerates .hx modules, skips import.hx & dotted files, and never adds raw package name.
			MacroState.reset();
			runInclude(MacroContextWire.requestCompilerInclude("my.pkg", true, null, null, false), [primaryCp]);
			final recModules = MacroState.listIncludedModules();
			require(recModules.join(",") == "my.pkg.Alpha,my.pkg.skip.Ignored,my.pkg.sub.Beta",
				"recursive Compiler.include enumerated unexpected modules: " + recModules.join(","));

			// 2. Non-recursive package include skips subpackages.
			MacroState.reset();
			runInclude(MacroContextWire.requestCompilerInclude("my.pkg", false, null, null, false), [primaryCp]);
			require(MacroState.listIncludedModules().join(",") == "my.pkg.Alpha",
				"non-recursive Compiler.include: " + MacroState.listIncludedModules().join(","));

			// 3. Exact and wildcard ignore filters skip matching modules and subpackages.
			MacroState.reset();
			runInclude(MacroContextWire.requestCompilerInclude("my.pkg", true, ["my.pkg.Alpha", "my.pkg.skip*"], null, false), [primaryCp]);
			require(MacroState.listIncludedModules().join(",") == "my.pkg.sub.Beta",
				"ignore filter Compiler.include: " + MacroState.listIncludedModules().join(","));

			// 4. Explicit classPaths searches only the specified classpaths (resolving relative paths against --cwd).
			MacroState.reset();
			MacroState.seedCompilerConfiguration(["--cwd", baseDir], [], "ocaml");
			runInclude(MacroContextWire.requestCompilerInclude("altpkg", true, null, ["alt"], true), [primaryCp]);
			require(MacroState.listIncludedModules().join(",") == "altpkg.OnlyAlt",
				"explicit relative classPaths Compiler.include: " + MacroState.listIncludedModules().join(","));

			// 5. Single .hx module path include works directly.
			MacroState.reset();
			runInclude(MacroContextWire.requestCompilerInclude("my.pkg.Alpha", true, null, null, true), [primaryCp]);
			require(MacroState.listIncludedModules().join(",") == "my.pkg.Alpha",
				"single-module Compiler.include: " + MacroState.listIncludedModules().join(","));

			// 6. Missing package with strict=false succeeds without adding invalid root; strict=true aborts at call position.
			MacroState.reset();
			runInclude(MacroContextWire.requestCompilerInclude("missing.pkg", true, null, null, false), [primaryCp]);
			require(MacroState.listIncludedModules().length == 0, "missing non-strict Compiler.include should not register invalid roots");
			var strictAbort:Null<MacroContextAbort> = null;
			try {
				runInclude(MacroContextWire.requestCompilerInclude("missing.pkg", true, null, null, true), [primaryCp]);
			} catch (abort:MacroContextAbort) {
				strictAbort = abort;
			}
			require(strictAbort != null
				&& strictAbort.message.indexOf('Package "missing.pkg" was not found') >= 0
				&& samePosition(strictAbort.position, callPos),
				"strict Compiler.include must abort at currentPos");
		} catch (error:haxe.Exception) {
			removeDirRecursive(baseDir);
			throw error;
		} catch (error:String) {
			removeDirRecursive(baseDir);
			throw error;
		}
		removeDirRecursive(baseDir);
		// Re-seed expected test defines for subsequent assertions in main().
		MacroState.reset();
		MacroState.seedFromCliDefines(["probe_flag", "probe_dashed", "probe_value=forty-two"]);
	}
}

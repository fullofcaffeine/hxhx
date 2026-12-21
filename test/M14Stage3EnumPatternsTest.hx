import haxe.io.Path;
import sys.io.File;

/** Compare real enum construction and payload matching with independent expected output. */
class M14Stage3EnumPatternsTest {
	static final root = "test/fixtures/stage3_enum_patterns";

	static function program(source:String, path:String):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: Path.directory(path)});
	}

	/** Negative sources own their classpath so lookup cannot reload the positive Main. */
	static function negativeProgram(source:String, name:String):TypedModule {
		final sourceRoot = ".tmp/stage3-enum-negative-" + name;
		sys.FileSystem.createDirectory(sourceRoot);
		final path = Path.join([sourceRoot, "Main.hx"]);
		File.saveContent(path, source);
		return program(source, path);
	}

	static function rejects(action:Void->Void, expected:String):Void {
		var diagnostic = "";
		try {
			action();
		} catch (error:String) {
			diagnostic = error;
		}
		if (diagnostic.indexOf(expected) < 0)
			throw "missing enum rejection " + expected + ": " + diagnostic;
	}

	/** Invalid transport cannot silently choose another declaration with the same name. */
	static function checkSelection(typed:TypedModule):Void {
		final catalog = new backend.ocaml.Stage3OcamlEnums(name -> name.toLowerCase(), value -> '"' + value + '"');
		for (owner in typed.getBackendProjection().getClasses())
			catalog.add(owner, "Main_" + HxClassDecl.getName(owner.getDeclaration()), "");
		catalog.validate();
		final names = new backend.ocaml.Stage3OcamlLocalNames(new TypedBackendLocalCatalog([]), false, name -> name);
		var checked = 0;
		var checkedDynamic = 0;
		for (owner in typed.getBackendProjection().getClasses()) {
			final facts = owner.requireSemanticFacts();
			for (constructor in facts.copyEnumConstructors())
				switch (constructor.member) {
					case Callable(method) if (constructor.name == "Pair" || constructor.name == "NullableNumber"):
						function selected(ownerName:String, moduleName:String, declaration:String,
								arguments:Array<HxExpr>):TypedExactEnumConstructorSource.TypedExactEnumConstructorCall {
							return {
								owner: ownerName,
								modulePath: moduleName,
								declaration: declaration,
								constructor: constructor.name,
								callee: EIdent("ignored"),
								arguments: arguments
							};
						}
						final args:Array<HxExpr> = constructor.name == "Pair" ? [EInt(7), EBool(true)] : [ENull];
						final identity = facts.getClassIdentity();
						final moduleName = facts.getModuleIdentity();
						final exact = method.canonicalIdentity;
						rejects(() -> catalog.call(selected("Missing", moduleName, exact, args), _ -> "0", names, _ -> null), "exact program owner");
						rejects(() -> catalog.call(selected(identity, "Missing", exact, args), _ -> "0", names, _ -> null), "exact program owner");
						rejects(() -> catalog.call(selected(identity, moduleName, "Missing", args), _ -> "0", names, _ -> null),
							"exact constructor declaration");
						rejects(() -> catalog.call(selected(identity, moduleName, exact, []), _ -> "0", names, _ -> null), "exact constructor declaration");
						checked++;
					case Callable(method) if (constructor.name == "AnyValue"):
						final selected:TypedExactEnumConstructorSource.TypedExactEnumConstructorCall = {
							owner: facts.getClassIdentity(),
							modulePath: facts.getModuleIdentity(),
							declaration: method.canonicalIdentity,
							constructor: constructor.name,
							callee: EIdent("ignored"),
							arguments: [EBool(true)]
						};
						rejects(() -> catalog.call(selected, _ -> "true", names, _ -> null), "exact typed operand");
						checkedDynamic++;
					case _:
				}
		}
		if (checked != 3)
			throw "enum selection controls did not exercise both Pair owners and the required nullable payload";
		if (checkedDynamic != 1)
			throw "Dynamic enum selection did not reject a missing operand type";
	}

	static function observe(command:String, arguments:Array<String>, label:String):Void {
		final timeout = Sys.systemName() == "Mac" ? "gtimeout" : "timeout";
		final process = new sys.io.Process(timeout, ["60", command].concat(arguments));
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0 || stdout != File.getContent(Path.join([root, "expected.stdout"])))
			throw label + " enum observer failed with exit " + code + ": " + stdout + stderr;
	}

	/** Verify Float, Null<Float>, optional Float, and typedef-aliased float enum payloads end-to-end. */
	static function checkFloatPayloads():Void {
		final sourceRoot = ".tmp/stage3-enum-float-payloads";
		sys.FileSystem.createDirectory(sourceRoot);
		final source = [
			"typedef Stamp = Float;",
			"typedef MaybeStamp = Null<Float>;",
			"enum NextTime {",
			"\tNow;",
			"\tNever;",
			"\tAnyTime(time:Null<Float>);",
			"\tAt(time:Float);",
			"\tOptionalTime(?time:Float);",
			"\tAliasAny(time:MaybeStamp);",
			"\tAliasAt(time:Stamp);",
			"}",
			"class Main {",
			"\tstatic function describe(next:NextTime):String {",
			"\t\treturn switch next {",
			"\t\t\tcase Now: \"now\";",
			"\t\t\tcase Never: \"never\";",
			"\t\t\tcase AnyTime(null): \"any:null\";",
			"\t\t\tcase AnyTime(t): \"any:\" + (t + 0.25);",
			"\t\t\tcase At(2.5): \"at:exact\";",
			"\t\t\tcase At(t): \"at:\" + (t + 0.5);",
			"\t\t\tcase OptionalTime(null): \"opt:null\";",
			"\t\t\tcase OptionalTime(t): \"opt:\" + (t + 0.5);",
			"\t\t\tcase AliasAny(null): \"aliasAny:null\";",
			"\t\t\tcase AliasAny(t): \"aliasAny:\" + (t + 0.25);",
			"\t\t\tcase AliasAt(t): \"aliasAt:\" + (t + 0.5);",
			"\t\t};",
			"\t}",
			"\tstatic function hasDeadline(next:NextTime):Bool {",
			"\t\treturn switch next {",
			"\t\t\tcase AnyTime(_) | At(_): true;",
			"\t\t\tcase _: false;",
			"\t\t};",
			"\t}",
			"\tstatic function guarded(next:NextTime):String {",
			"\t\treturn switch next {",
			"\t\t\tcase At(t) if (t > 2.0): \"gt2:\" + (t - 1.0);",
			"\t\t\tcase AnyTime(t) if (t != null && t > 1.0): \"anygt1:\" + (t + 0.5);",
			"\t\t\tcase _: \"other\";",
			"\t\t};",
			"\t}",
			"\tstatic function main():Void {",
			"\t\tvar nextAt:Null<Float> = 2.25;",
			"\t\tvar emptyFloat:Null<Float> = null;",
			"\t\tvar nullInt:Null<Int> = null;",
			"\t\tvar someInt:Null<Int> = 3;",
			"\t\tvar dynInt:Dynamic = 4;",
			"\t\tvar dynFloat:Dynamic = 4.5;",
			"\t\tvar dynNull:Dynamic = null;",
			"\t\tfinal values = [",
			"\t\t\tNextTime.Now,",
			"\t\t\tNextTime.Never,",
			"\t\t\tNextTime.At(1.5),",
			"\t\t\tNextTime.At(0),",
			"\t\t\tNextTime.At(2.5),",
			"\t\t\tNextTime.At(nextAt),",
			"\t\t\tNextTime.At(someInt),",
			"\t\t\tNextTime.At(dynInt),",
			"\t\t\tNextTime.At(dynFloat),",
			"\t\t\tNextTime.AnyTime(null),",
			"\t\t\tNextTime.AnyTime(1.5),",
			"\t\t\tNextTime.AnyTime(0),",
			"\t\t\tNextTime.AnyTime(emptyFloat),",
			"\t\t\tNextTime.AnyTime(nextAt),",
			"\t\t\tNextTime.AnyTime(nullInt),",
			"\t\t\tNextTime.AnyTime(someInt),",
			"\t\t\tNextTime.AnyTime(dynInt),",
			"\t\t\tNextTime.AnyTime(dynFloat),",
			"\t\t\tNextTime.AnyTime(dynNull),",
			"\t\t\tNextTime.OptionalTime(),",
			"\t\t\tNextTime.OptionalTime(null),",
			"\t\t\tNextTime.OptionalTime(0),",
			"\t\t\tNextTime.OptionalTime(2.5),",
			"\t\t\tNextTime.AliasAny(null),",
			"\t\t\tNextTime.AliasAny(0),",
			"\t\t\tNextTime.AliasAny(3.5),",
			"\t\t\tNextTime.AliasAt(0),",
			"\t\t\tNextTime.AliasAt(3.5)",
			"\t\t];",
			"\t\tfor (value in values) {",
			"\t\t\tSys.println(describe(value) + \"|\" + hasDeadline(value) + \"|\" + guarded(value) + \"|\" + Std.string(value));",
			"\t\t}",
			"\t\tfinal atParams = Type.enumParameters(NextTime.At(1.5));",
			"\t\tSys.println(\"atParams=\" + atParams.length + \":\" + atParams[0]);",
			"\t\tfinal anyNullParams = Type.enumParameters(NextTime.AnyTime(null));",
			"\t\tSys.println(\"anyNullParams=\" + anyNullParams.length + \":\" + anyNullParams[0]);",
			"\t\tfinal anyZeroParams = Type.enumParameters(NextTime.AnyTime(0));",
			"\t\tSys.println(\"anyZeroParams=\" + anyZeroParams.length + \":\" + anyZeroParams[0]);",
			"\t\tSys.println(\"eq1=\" + Type.enumEq(NextTime.At(1.5), NextTime.At(1.5)));",
			"\t\tSys.println(\"eq2=\" + Type.enumEq(NextTime.At(0), NextTime.At(0.0)));",
			"\t\tSys.println(\"eq3=\" + Type.enumEq(NextTime.At(1.5), NextTime.At(2.5)));",
			"\t\tSys.println(\"eq4=\" + Type.enumEq(NextTime.AnyTime(null), NextTime.AnyTime(null)));",
			"\t\tSys.println(\"eq5=\" + Type.enumEq(NextTime.AnyTime(null), NextTime.AnyTime(0)));",
			"\t\tSys.println(\"eq6=\" + Type.enumEq(NextTime.AnyTime(0), NextTime.AnyTime(0.0)));",
			"\t\tSys.println(\"eq7=\" + Type.enumEq(NextTime.AnyTime(dynInt), NextTime.AnyTime(4.0)));",
			"\t\tSys.println(\"eq8=\" + Type.enumEq(NextTime.OptionalTime(), NextTime.OptionalTime(null)));",
			"\t}",
			"}"
		].join("\n") + "\n";
		final path = Path.join([sourceRoot, "Main.hx"]);
		File.saveContent(path, source);

		// Capture upstream Haxe 4.3.7 output as the independent oracle.
		final timeout = Sys.systemName() == "Mac" ? "gtimeout" : "timeout";
		final upstream = new sys.io.Process(timeout, ["60", "node_modules/.bin/haxe", "-cp", sourceRoot, "--run", "Main"]);
		final expected = upstream.stdout.readAll().toString();
		final upstreamErr = upstream.stderr.readAll().toString();
		final upstreamCode = upstream.exitCode();
		upstream.close();
		if (upstreamCode != 0 || upstreamErr != "")
			throw "upstream float enum observer failed with exit " + upstreamCode + ": " + expected + upstreamErr;

		final typed = program(source, path);
		// Fail-closed unit checks: missing operand facts must be rejected for Float and Null<Float>.
		final catalog = new backend.ocaml.Stage3OcamlEnums(name -> name.toLowerCase(), value -> '"' + value + '"');
		for (owner in typed.getBackendProjection().getClasses())
			catalog.add(owner, "Main_" + HxClassDecl.getName(owner.getDeclaration()), "");
		catalog.validate();
		final names = new backend.ocaml.Stage3OcamlLocalNames(new TypedBackendLocalCatalog([]), false, name -> name);
		var checkedFloat = 0;
		var checkedNullableFloat = 0;
		for (owner in typed.getBackendProjection().getClasses()) {
			final facts = owner.requireSemanticFacts();
			for (constructor in facts.copyEnumConstructors())
				switch (constructor.member) {
					case Callable(method) if (constructor.name == "At"):
						final selected:TypedExactEnumConstructorSource.TypedExactEnumConstructorCall = {
							owner: facts.getClassIdentity(),
							modulePath: facts.getModuleIdentity(),
							declaration: method.canonicalIdentity,
							constructor: constructor.name,
							callee: EIdent("ignored"),
							arguments: [EFloat(1.5)]
						};
						rejects(() -> catalog.call(selected, _ -> "1.5", names, _ -> null), "exact typed operand");
						checkedFloat++;
					case Callable(method) if (constructor.name == "AnyTime"):
						final selected:TypedExactEnumConstructorSource.TypedExactEnumConstructorCall = {
							owner: facts.getClassIdentity(),
							modulePath: facts.getModuleIdentity(),
							declaration: method.canonicalIdentity,
							constructor: constructor.name,
							callee: EIdent("ignored"),
							arguments: [EFloat(1.5)]
						};
						rejects(() -> catalog.call(selected, _ -> "1.5", names, _ -> null), "exact typed operand");
						checkedNullableFloat++;
					case _:
				}
		}
		if (checkedFloat != 1 || checkedNullableFloat != 1)
			throw "float enum selection controls did not verify both Float and Null<Float> constructors";

		final executable = EmitterStage.emitToDir(new MacroExpandedProgram([typed], false), ".tmp/stage3-enum-float-out");
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: expected});

		// Native-only fail-closed runtime checks: null into required Float raises catchable Null Access,
		// and a non-numeric Dynamic into Null<Float> raises catchable Invalid Dynamic Float conversion.
		final nullGuardSource = [
			"enum NextTime { At(time:Float); AnyTime(time:Null<Float>); }",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal log:Array<String> = [];",
			"\t\ttry { NextTime.At(null); Sys.println(\"missed-null\"); } catch (e:String) { Sys.println(e); }",
			"\t\ttry { NextTime.At({ log.push(\"at-null-block\"); null; }); Sys.println(\"missed-null-block\"); } catch (e:String) { Sys.println(e + \":\" + log.join(\",\")); }",
			"\t\tvar empty:Null<Float> = null;",
			"\t\ttry { NextTime.At(empty); Sys.println(\"missed-empty\"); } catch (e:String) { Sys.println(e); }",
			"\t\tvar bad:Dynamic = \"oops\";",
			"\t\ttry { NextTime.AnyTime(bad); Sys.println(\"missed-bad\"); } catch (e:String) { Sys.println(e.indexOf(\"Float conversion\") >= 0); }",
			"\t}",
			"}"
		].join("\n") + "\n";
		final nullGuardTyped = negativeProgram(nullGuardSource, "float-null-guard");
		final nullGuardExe = EmitterStage.emitToDir(new MacroExpandedProgram([nullGuardTyped], false), ".tmp/stage3-enum-float-null-guard-out");
		M14Stage3RuntimeFixture.observe({command: nullGuardExe, arguments: [], expected: "Null Access\nNull Access:at-null-block\nNull Access\ntrue\n"});
	}

	static function main():Void {
		observe("node_modules/.bin/haxe", ["-cp", root, "--run", "Main"], "upstream");
		final path = Path.join([root, "Main.hx"]);
		final typed = program(File.getContent(path), path);
		checkSelection(typed);
		final unsupported = negativeProgram("class Box { public function new() {} } enum Choice { Values(value:Box); } class Main { static function main():Void {} }",
			"class");
		rejects(() -> EmitterStage.emitToDir(new MacroExpandedProgram([unsupported], false), ".tmp/stage3-enum-unsupported", false),
			"enum payload representation is not implemented");
		final optionalClass = negativeProgram("class Box { public function new() {} } enum Choice { Values(?value:Box); } class Main { static function main():Void {} }",
			"optional-class");
		rejects(() -> EmitterStage.emitToDir(new MacroExpandedProgram([optionalClass], false), ".tmp/stage3-enum-optional-unsupported", false),
			"enum payload representation is not implemented");
		// A failed request must not retain its different Choice declaration.
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram([typed], false), ".tmp/stage3-enum-patterns");
		observe(executable, [], "native");
		EmitterStage.emitToDir(new MacroExpandedProgram([typed], false), ".tmp/stage3-enum-patterns-repeat", false);
		final recursive = Path.join([root, "recursive", "Main.hx"]);
		final tree = program(File.getContent(recursive), recursive);
		final native = EmitterStage.emitToDir(new MacroExpandedProgram([tree], false), ".tmp/stage3-enum-recursive");
		M14Stage3RuntimeFixture.observe({command: native, arguments: [], expected: "true\ntrue\n"});
		final opaque = negativeProgram("extern class Handle<T> {} enum Entry { Ref(data:Handle<Entry>); } class Main { static function main() {} }", "extern");
		rejects(() -> EmitterStage.emitToDir(new MacroExpandedProgram([opaque], false), ".tmp/stage3-enum-opaque", false),
			"enum payload representation is not implemented");
		checkFloatPayloads();
		Sys.println("M14_STAGE3_ENUM_PATTERNS:PASS");
	}
}

import sys.io.File;

/** Compare declaration selection with independently executed upstream programs. */
class M14AbstractBinarySelectionOrderTest {
	/** Prove the shared selection reaches a real executable without changing evaluation order. */
	static function native(name:String):Void {
		final root = "test/oracle/abstract_binary_selection_order/" + name;
		function observe(command:String, args:Array<String>):Void {
			final process = new sys.io.Process(command, args);
			final stdout = process.stdout.readAll().toString();
			final stderr = process.stderr.readAll().toString();
			final code = process.exitCode();
			process.close();
			if (code != 0 || stdout != "" || stderr != "")
				throw "operator selection runtime differs: " + stdout + stderr;
		}
		observe("haxe", ["-cp", root, "-main", "Main", "--interp"]);
		final fixture = CppResolvedFixture.load({
			sourceRoot: root,
			mainModule: "Main",
			requiredModules: name == "method_effects" ? ["haxe.Exception", "haxe.ValueException"] : []
		});
		final revisions = [
			for (module in fixture.modules)
				CompilerTypedModuleRevision.fromTypedModule(module).getCanonicalIdentity()
		];
		final program = CppResolvedFixture.prepare(fixture);
		final result = backend.cpp.CppTargetCore.emit(program,
			new backend.BackendContext(".tmp/abstract-binary-selection-order-" + name, null, "Main", true, fixture.defines));
		if (!result.builtExecutable)
			throw "operator selection did not build a native executable";
		for (i in 0...fixture.modules.length)
			if (CompilerTypedModuleRevision.fromTypedModule(fixture.modules[i]).getCanonicalIdentity() != revisions[i])
				throw "operator selection changed its typed input";
		program.assertTypedBodyRevisionsCurrent();
		observe(result.entryPath, []);
		Sys.println("ABSTRACT_BINARY_SELECTION:" + name + ":PASS");
	}

	static function check(name:String, left:String, right:String, op:String, selected:String, expected:String, reverse:Bool = false):Void {
		final root = "test/oracle/abstract_binary_selection_order/" + name;
		final upstream = new sys.io.Process("haxe", ["-cp", root, "-main", "Main", "--interp"]);
		final stdout = upstream.stdout.readAll().toString();
		final stderr = upstream.stderr.readAll().toString();
		final code = upstream.exitCode();
		upstream.close();
		if (selected == "") {
			if (code == 0 || stderr.indexOf("String should be Number") < 0)
				throw "upstream accepted incompatible compound result: " + stdout + stderr;
		} else if (code != 0 || stdout != expected + "\n" || stderr != "") {
			throw "upstream operator selection differs for " + name + ": " + stdout + stderr;
		}
		final path = root + "/Main.hx";
		final resolved = new ResolvedModule("Main", path, ParserStage.parse(File.getContent(path), path));
		final index = TyperIndex.build([resolved]);
		function type(name:String):TyType {
			final owner = index.getAbstractByFullName("Main." + name);
			return owner == null ? TyType.fromHintText(name) : TyType.nominal(owner.getIdentity(), []);
		}
		try {
			final binding = TyAbstractBinaryBinding.select(index, type(left), type(right), op, path, HxPos.unknown());
			if (selected == ""
				|| binding == null
				|| binding.getOperatorInfo().getDeclaration().getSignature().getName() != selected
				|| binding.getReverseArguments() != reverse)
				throw "local operator selection differs for " + name;
		} catch (error:TyperError) {
			if (selected != "" || error.message.indexOf("No applicable abstract binary operator") < 0)
				throw error;
		}
		Sys.println("ABSTRACT_BINARY_SELECTION:" + name + ":PASS");
	}

	/** Only a nullable parameter on the literal's side can take over equality
		with null. A nullable variable still follows ordinary declaration order. */
	static function nullableEquality():Void {
		final source = '
			abstract Beam(String) from String {
				@:op(A == B) public static function compare(a:Beam, b:Beam):String return "lit";
				@:op(A == B) public static function dark(a:Beam, b:Null<Beam>):String return "dusk";
				@:op(A == B) public static function dawn(a:Null<Beam>, b:Beam):String return "sunrise";
				@:op(A != B) public static function flicker(a:Beam, b:Null<Beam>):String return "spark";
			}
			class Main {
				static function showText(v:String):Void Sys.println(v);
				static function showFlag(v:Bool):Void Sys.println(v);
				static function main() {
					var light:Beam = "gold";
					var shadow:Null<Beam> = null;
					showText(light == light);
					showText(light == null);
					showText(null == light);
					showText(light != null);
					showFlag(null != light);
					showText(light == shadow);
					showText(shadow == light);
					showText(shadow == null);
					showText(null == shadow);
					showText(light != light);
				}
			}';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final typed = TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
		JsRuntimeFixture.assertRuntime(typed, "Main", "lit\ndusk\nsunrise\nspark\ntrue\nlit\nlit\ndusk\nsunrise\nspark\n");
	}

	static function main():Void {
		nullableEquality();
		check("general_first", "Int", "Number", "/", "general", "general");
		check("method_conversion_first", "Int", "Number", "/", "general", "general");
		check("specific_first", "Int", "Number", "/", "specific", "specific");
		check("equal_candidates", "Int", "Number", "/", "first", "first");
		check("skip_inapplicable", "Int", "Number", "/", "specific", "specific");
		check("commutative_first", "Int", "Number", "/", "reversed", "reversed", true);
		check("direct_before_reverse", "Int", "Number", "/", "orient", "24", true);
		check("left_owner", "Left", "Right", "/", "left", "left");
		check("right_after_left_miss", "Left", "Right", "/", "right", "right");
		check("compound_result", "Number", "Int", "+=", "", "");
		check("compound_explicit", "Number", "Int", "+=", "explicit", "4:9");
		native("native");
		native("method_effects");
	}
}

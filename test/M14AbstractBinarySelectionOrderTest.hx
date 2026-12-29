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
		var nulls = 0;
		function inspect(expr:TypedExpr):Void {
			if (expr.getTag() == Temporary && expr.getExpressions()[0].getTag() == NullValue) {
				final type = expr.getLocalBindings()[0].getType();
				if (!type.isNullable() || type.unwrapNull().getNominalIdentity().getCanonicalName() != "Main.Beam")
					throw "null operand lost its nullable parameter type";
				nulls++;
			}
			for (child in expr.getExpressions())
				inspect(child);
		}
		for (owner in typed.getTypedClasses())
			for (fn in owner.getFunctions())
				for (stmt in fn.getBody().getStatements())
					for (expr in stmt.getExpressions())
						inspect(expr);
		if (nulls != 5)
			throw "unexpected number of nullable operands " + nulls;
		JsRuntimeFixture.assertRuntime(typed, "Main", "lit\ndusk\nsunrise\nspark\ntrue\nlit\nlit\ndusk\nsunrise\nspark\n");
	}

	/** Inline receivers keep the actual null value in either source position. */
	static function nullableOperands():Void {
		final source = '
			abstract Beam(String) from String {
				@:op(A == B) public inline function eq(rhs:Beam):Bool return this == null;
				@:commutative @:op(A != B) public inline function ne(rhs:Int):Bool return this == null;
			}
			abstract Tint(String) from String to String {
				@:op(A == B) public static function dark(a:Tint, b:Null<Tint>):String return "dusk";
				@:commutative @:op(A != B) public static function first(a:Tint, b:Null<String>):String return a;
			}
			abstract Note(Int) from Int { @:to public function num():Null<Int> return this + 1; }
			abstract Quill(Int) from Int { @:op(A + B) public static function add(a:Quill,b:Int):String return "v" + b; }
			class Main {
				static function flag(v:Bool):Void Sys.println(v);
				static function text(v:String):Void Sys.println(v);
				static function main() {
					var light:Beam = "gold";
					var shadow:Null<Beam> = null;
					flag(shadow == light);
					flag(5 != shadow);
					flag(light == null);
					var tint:Tint = "red";
					var pale:Null<Tint> = "pink";
					text(tint == "gold");
					text(pale != tint);
					text("pink" != tint);
					var n:Note = 2;
					var q:Quill = 4;
					text(q + n);
				}
			}';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		final index = TyperIndex.build([module]);
		final typed = TyperStage.typeResolvedModule(module, index);
		JsRuntimeFixture.assertRuntime(typed, "Main", "true\ntrue\nfalse\ndusk\npink\nred\nv3\n");
		final note = TyType.nominal(new TyNominalTypeId("Main.Note"), []);
		if (TyAbstractBinaryConversion.select(index, TyType.fromHintText("Bool"), note) != null)
			throw "nullable output admitted an unrelated destination";
		// Stock rejects commutative metadata on two forms of the same abstract.
		// Exercise the binder's tie-break separately from declaration validity.
		final tint = TyType.nominal(new TyNominalTypeId("Main.Tint"), []);
		final pale = TyType.nullable(tint);
		final dark = TyAbstractBinaryBinding.select(index, tint, pale, "==", "Main.hx", HxPos.unknown()).getOperatorInfo();
		final both = new TyAbstractBinaryOperatorInfo("==", dark.getDeclaration(), tint, pale, dark.getResultType(), true);
		final direct = @:privateAccess TyAbstractBinaryBinding.firstMatch(index, [both], pale, tint, "Main.hx", HxPos.unknown());
		if (direct == null || direct.reverseArguments)
			throw "nullable match reversed two compatible operands";
	}

	static function main():Void {
		nullableOperands();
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

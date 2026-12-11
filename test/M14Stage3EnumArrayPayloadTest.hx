import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/** Preserve an exact typed array through native enum construction and extraction. */
class M14Stage3EnumArrayPayloadTest {
	/**
		Verify ownership and structural record-array storage rules on `Stage3OcamlEnums.call`.

		Every existing exact-array control stays intact, and additional structural-record
		controls verify that compatible `HxAnon` records pass while incompatible field
		conversions (`Int` -> `Float`, `String` -> `Int`, missing required fields, optional
		field entering a required non-nullable slot, mismatched function signatures, and
		`Array<Bool>` <-> `Array<Dynamic>`) are rejected.
	**/
	static function ownership(prepared:TypedModule):Void {
		final catalog = new backend.ocaml.Stage3OcamlEnums(name -> name.toLowerCase(), value -> '"' + value + '"');
		final classes = prepared.getBackendProjection().getClasses();
		for (owner in classes)
			catalog.add(owner, "Main_" + HxClassDecl.getName(owner.getDeclaration()), "");
		catalog.validate();
		final names = new backend.ocaml.Stage3OcamlLocalNames(new TypedBackendLocalCatalog([]), false, name -> name);
		var otherArray:Null<TyType> = null;
		for (owner in classes)
			for (constructor in owner.requireSemanticFacts().copyEnumConstructors())
				switch constructor.member {
					case Callable(method) if (constructor.name == "Texts"):
						otherArray = method.arguments[0].semanticType;
					case _:
				}
		if (otherArray == null)
			throw "array payload controls found no distinct element type";
		var checked = false;
		for (owner in classes) {
			final facts = owner.requireSemanticFacts();
			for (constructor in facts.copyEnumConstructors())
				switch constructor.member {
					case Callable(method) if (constructor.name == "Values"):
						final operand:HxExpr = EIdent("values");
						final target = method.arguments[0].semanticType;
						final source = TypedExpr.localRead("values", target, null);
						final selected:TypedExactEnumConstructorSource.TypedExactEnumConstructorCall = {
							owner: facts.getClassIdentity(),
							modulePath: facts.getModuleIdentity(),
							declaration: method.canonicalIdentity,
							constructor: constructor.name,
							callee: EIdent("ignored"),
							arguments: [operand]
						};
						reject(() -> catalog.call(selected, _ -> "values", names, _ -> null));
						final absentDestination = new TypedBackendCallArgument("owner", "revision", source, operand);
						reject(() -> catalog.call(selected, _ -> "values", names, _ -> absentDestination));
						final wrongDestination = new TypedBackendCallArgument("owner", "revision", source, operand, TyType.fromHintText("Int"));
						reject(() -> catalog.call(selected, _ -> "values", names, _ -> wrongDestination));
						final copied = new TypedBackendCallArgument("owner", "revision", source, EIdent("values"), target);
						reject(() -> catalog.call(selected, _ -> "values", names, _ -> copied));
						final wrongSource = new TypedBackendCallArgument("owner", "revision", TypedExpr.intLiteral(1, TyType.fromHintText("Int"), null),
							operand, target);
						reject(() -> catalog.call(selected, _ -> "values", names, _ -> wrongSource));
						final wrongElements = new TypedBackendCallArgument("owner", "revision", TypedExpr.localRead("values", otherArray, null), operand,
							target);
						reject(() -> catalog.call(selected, _ -> "values", names, _ -> wrongElements));
						final wrongArrayDestination = new TypedBackendCallArgument("owner", "revision", source, operand, otherArray);
						reject(() -> catalog.call(selected, _ -> "values", names, _ -> wrongArrayDestination));
						final unknownSource = new TypedBackendCallArgument("owner", "revision", TypedExpr.localRead("values", TyType.unknown(), null),
							operand, target);
						reject(() -> catalog.call(selected, _ -> "values", names, _ -> unknownSource));
						var emissions = 0;
						final exact = new TypedBackendCallArgument("owner", "revision", source, operand, target);
						catalog.call(selected, _ -> {
							emissions++;
							return "values";
						}, names, _ -> exact);
						if (emissions != 1)
							throw "array payload operand was not emitted exactly once";
						checked = true;
					case _:
				}
		}
		if (!checked)
			throw "array payload ownership controls found no constructor";
		structuralOwnership();
	}

	/**
		Verify `Stage3OcamlEnums.call` rejects incompatible record-array element storage
		while admitting representation-preserving structural record arrays.
	**/
	static function structuralOwnership():Void {
		final sourceText = [
			"typedef TargetFloatFinal = {final x:Float;};",
			"typedef TargetFloat = {var x:Float;};",
			"typedef TargetInt = {var x:Int;};",
			"typedef TargetIntFinal = {final x:Int;};",
			"typedef TargetBool = {var x:Bool;};",
			"typedef TargetTwoRequired = {var x:Int; var y:String;};",
			"typedef TargetFn = {var f:Int->Float;};",
			"typedef TargetFnInt = {var f:Int->Int;};",
			"typedef TargetDynField = {var x:Dynamic;};",
			"enum ShapeBox {",
			"\tFloatFinals(items:Array<TargetFloatFinal>);",
			"\tFloats(items:Array<TargetFloat>);",
			"\tInts(items:Array<TargetInt>);",
			"\tIntFinals(items:Array<TargetIntFinal>);",
			"\tBoolRecords(items:Array<TargetBool>);",
			"\tTwoRequired(items:Array<TargetTwoRequired>);",
			"\tFns(items:Array<TargetFn>);",
			"\tFnInts(items:Array<TargetFnInt>);",
			"\tDynFields(items:Array<TargetDynField>);",
			"\tIntArrays(items:Array<Int>);",
			"\tNullInts(items:Array<Null<Int>>);",
			"\tFloatArrays(items:Array<Float>);",
			"\tNullFloats(items:Array<Null<Float>>);",
			"\tBools(items:Array<Bool>);",
			"\tNullBools(items:Array<Null<Bool>>);",
			"\tDynamics(items:Array<Dynamic>);",
			"\tNestedBools(items:Array<Array<Bool>>);",
			"\tNestedDynamics(items:Array<Array<Dynamic>>);",
			"}",
			"class Main {",
			"\tstatic function main():Void {",
			"\t\tfinal a:Array<{var x:Int;}> = [];",
			"\t\tfinal aFinal:Array<{final x:Int;}> = [];",
			"\t\tfinal aBool:Array<{var x:Bool;}> = [];",
			"\t\tfinal b:Array<{var x:String;}> = [];",
			"\t\tfinal c:Array<{var ?x:Int;}> = [];",
			"\t\tfinal d:Array<{var f:Int->Int;}> = [];",
			"\t\tfinal dArity:Array<{var f:(Int, Int)->Int;}> = [];",
			"\t\tfinal dOptParam:Array<{var f:(?Int)->Int;}> = [];",
			"\t\tfinal dNullParam:Array<{var f:(Null<Int>)->Int;}> = [];",
			"\t\tfinal dNullFn:Array<{var f:Null<Int->Int>;}> = [];",
			"\t\tfinal e:Array<{var x:Int; var extra:String;}> = [];",
			"\t\tfinal nIntRec:Array<{var x:Null<Int>;}> = [];",
			"\t\tfinal nFloatRec:Array<{var x:Null<Float>;}> = [];",
			"\t\tfinal nBoolRec:Array<{var x:Null<Bool>;}> = [];",
			"\t\tfinal dynRec:Array<{var x:Dynamic;}> = [];",
			"\t\tfinal methodRec:Array<{function f(x:Int):Int;}> = [];",
			"\t\tfinal propRec:Array<{var x(get, set):Int;}> = [];",
			"\t\tfinal roRec:Array<{var x(default, never):Int;}> = [];",
			"\t\tfinal f:Array<Bool> = [];",
			"\t\tfinal fNull:Array<Null<Bool>> = [];",
			"\t\tfinal g:Array<Dynamic> = [];",
			"\t\tfinal iArr:Array<Int> = [];",
			"\t\tfinal iNullArr:Array<Null<Int>> = [];",
			"\t\tfinal flArr:Array<Float> = [];",
			"\t\tfinal flNullArr:Array<Null<Float>> = [];",
			"\t\tfinal nestedBool:Array<Array<Bool>> = [];",
			"\t\tfinal nestedDyn:Array<Array<Dynamic>> = [];",
			"\t\tSys.println(a.length + aFinal.length + aBool.length + b.length + c.length + d.length + dArity.length + dOptParam.length + dNullParam.length + dNullFn.length + e.length + nIntRec.length + nFloatRec.length + nBoolRec.length + dynRec.length + methodRec.length + propRec.length + roRec.length + f.length + fNull.length + g.length + iArr.length + iNullArr.length + flArr.length + flNullArr.length + nestedBool.length + nestedDyn.length);",
			"\t}",
			"}"
		].join("\n");
		final shapeRoot = haxe.io.Path.normalize(".tmp/stage3-enum-arrays-shape-" + Std.string(Date.now().getTime()));
		FileSystem.createDirectory(shapeRoot);
		final shapePath = shapeRoot + "/Main.hx";
		File.saveContent(shapePath, sourceText);
		final prepared = try {
			final module = M14Stage3RuntimeFixture.prepareMain({source: sourceText, path: shapePath, root: shapeRoot});
			deleteRecursive(shapeRoot);
			module;
		} catch (error:haxe.Exception) {
			deleteRecursive(shapeRoot);
			throw error;
		};
		final catalog = new backend.ocaml.Stage3OcamlEnums(name -> name.toLowerCase(), value -> '"' + value + '"');
		final classes = prepared.getBackendProjection().getClasses();
		for (owner in classes)
			catalog.add(owner, "Shape_" + HxClassDecl.getName(owner.getDeclaration()), "");
		catalog.validate();
		final names = new backend.ocaml.Stage3OcamlLocalNames(new TypedBackendLocalCatalog([]), false, name -> name);

		final constructors = new Map<String, {
			owner:String,
			modulePath:String,
			declaration:String,
			target:TyType
		}>();
		for (owner in classes) {
			final facts = owner.requireSemanticFacts();
			for (constructor in facts.copyEnumConstructors())
				switch constructor.member {
					case Callable(method):
						constructors.set(constructor.name, {
							owner: facts.getClassIdentity(),
							modulePath: facts.getModuleIdentity(),
							declaration: method.canonicalIdentity,
							target: method.arguments[0].semanticType
						});
					case _:
				}
		}

		final locals = new Map<String, TyType>();
		for (cls in prepared.getTypedClasses())
			for (fn in cls.getFunctions())
				for (local in fn.getEnvironment().getLocals())
					locals.set(local.getName(), local.getType());

		function checkReject(ctorName:String, localName:String):Void {
			final info = constructors.get(ctorName);
			final sourceType = locals.get(localName);
			if (info == null || sourceType == null)
				throw "missing structural ownership control fixture: " + ctorName + " / " + localName;
			final operand:HxExpr = EIdent(localName);
			final selected:TypedExactEnumConstructorSource.TypedExactEnumConstructorCall = {
				owner: info.owner,
				modulePath: info.modulePath,
				declaration: info.declaration,
				constructor: ctorName,
				callee: EIdent("ignored"),
				arguments: [operand]
			};
			final fact = new TypedBackendCallArgument("owner", "revision", TypedExpr.localRead(localName, sourceType, null), operand, info.target);
			reject(() -> catalog.call(selected, _ -> localName, names, _ -> fact));
		}

		function checkAccept(ctorName:String, localName:String):Void {
			final info = constructors.get(ctorName);
			final sourceType = locals.get(localName);
			if (info == null || sourceType == null)
				throw "missing structural ownership positive fixture: " + ctorName + " / " + localName;
			final operand:HxExpr = EIdent(localName);
			final selected:TypedExactEnumConstructorSource.TypedExactEnumConstructorCall = {
				owner: info.owner,
				modulePath: info.modulePath,
				declaration: info.declaration,
				constructor: ctorName,
				callee: EIdent("ignored"),
				arguments: [operand]
			};
			final fact = new TypedBackendCallArgument("owner", "revision", TypedExpr.localRead(localName, sourceType, null), operand, info.target);
			var emissions = 0;
			catalog.call(selected, _ -> {
				emissions++;
				return localName;
			}, names, _ -> fact);
			if (emissions != 1)
				throw "structural array payload operand was not emitted exactly once: " + ctorName;
		}

		// Incompatible element storage must remain rejected.
		checkReject("FloatFinals", "a"); // Array<{var x:Int;}> -> Array<{final x:Float;}>
		checkReject("Ints", "b"); // Array<{var x:String;}> -> Array<{var x:Int;}>
		checkReject("TwoRequired", "a"); // Array<{var x:Int;}> -> Array<{var x:Int; var y:String;}>
		checkReject("Ints", "c"); // Array<{var ?x:Int;}> -> Array<{var x:Int;}>
		checkReject("DynFields", "c"); // Array<{var ?x:Int;}> -> Array<{var x:Dynamic;}>
		checkReject("Fns", "d"); // Array<{var f:Int->Int;}> -> Array<{var f:Int->Float;}>
		checkReject("Dynamics", "f"); // Array<Bool> -> Array<Dynamic>
		checkReject("Bools", "g"); // Array<Dynamic> -> Array<Bool>

		// Array<Null<T>> <-> Array<T> must remain rejected (distinct element carriers / stringifiers).
		checkReject("IntArrays", "iNullArr"); // Array<Null<Int>> -> Array<Int>
		checkReject("NullInts", "iArr"); // Array<Int> -> Array<Null<Int>>
		checkReject("FloatArrays", "flNullArr"); // Array<Null<Float>> -> Array<Float>
		checkReject("NullFloats", "flArr"); // Array<Float> -> Array<Null<Float>>
		checkReject("Bools", "fNull"); // Array<Null<Bool>> -> Array<Bool>
		checkReject("NullBools", "f"); // Array<Bool> -> Array<Null<Bool>>

		// Null<T> record fields must not enter required non-nullable T fields.
		checkReject("Ints", "nIntRec"); // Array<{var x:Null<Int>;}> -> Array<{var x:Int;}>
		checkReject("Floats", "nFloatRec"); // Array<{var x:Null<Float>;}> -> Array<{var x:Float;}>
		checkReject("BoolRecords", "nBoolRec"); // Array<{var x:Null<Bool>;}> -> Array<{var x:Bool;}>
		checkReject("FnInts", "dNullFn"); // Array<{var f:Null<Int->Int>;}> -> Array<{var f:Int->Int;}>

		// Member mutability, property accessors, and method-to-var crossings must remain rejected.
		checkReject("Ints", "aFinal"); // Array<{final x:Int;}> -> Array<{var x:Int;}>
		checkReject("Ints", "roRec"); // Array<{var x(default, never):Int;}> -> Array<{var x:Int;}>
		checkReject("FnInts", "methodRec"); // Array<{function f(x:Int):Int;}> -> Array<{var f:Int->Int;}>
		checkReject("Ints", "propRec"); // Array<{var x(get, set):Int;}> -> Array<{var x:Int;}>

		// Nested Dynamic/Bool arrays, Dynamic->concrete record fields, and function-field mismatches.
		checkReject("NestedDynamics", "nestedBool"); // Array<Array<Bool>> -> Array<Array<Dynamic>>
		checkReject("NestedBools", "nestedDyn"); // Array<Array<Dynamic>> -> Array<Array<Bool>>
		checkReject("Ints", "dynRec"); // Array<{var x:Dynamic;}> -> Array<{var x:Int;}>
		checkReject("BoolRecords", "dynRec"); // Array<{var x:Dynamic;}> -> Array<{var x:Bool;}>
		checkReject("FnInts", "dArity"); // Array<{var f:(Int, Int)->Int;}> -> Array<{var f:Int->Int;}>
		checkReject("FnInts", "dOptParam"); // Array<{var f:(?Int)->Int;}> -> Array<{var f:Int->Int;}>
		checkReject("FnInts", "dNullParam"); // Array<{var f:(Null<Int>)->Int;}> -> Array<{var f:Int->Int;}>

		// Representation-preserving width / final-field / Dynamic-field structural records are admitted.
		checkAccept("IntFinals", "e"); // Array<{var x:Int; var extra:String;}> -> Array<{final x:Int;}>
		checkAccept("Ints", "e"); // Array<{var x:Int; var extra:String;}> -> Array<{var x:Int;}>
		checkAccept("DynFields", "a"); // Array<{var x:Int;}> -> Array<{var x:Dynamic;}>
		checkAccept("DynFields", "aBool"); // Array<{var x:Bool;}> -> Array<{var x:Dynamic;}>
		checkAccept("DynFields", "nIntRec"); // Array<{var x:Null<Int>;}> -> Array<{var x:Dynamic;}>
	}

	/**
		Compile and execute one multi-module Stage3 program covering:
		1. Structural anonymous-record array enum payloads (including `Null<T>` <-> `?field:T`,
		   `Null<Bool>` <-> `?opt:Bool`, omitted optional fields, width subtyping, nested arrays,
		   `Dynamic` record slots, and recursive typedefs),
		2. Unmodified upstream `haxe.macro.ExprTools` (`map`, `iter`, `toString`) + `Printer`,
		3. `Stdlib.ref` resilience under local, `Dynamic`, parameter, pattern-capture, static,
		   and abstract-constructor `ref` shadowing.

		Assert byte-for-byte stdout parity against upstream Haxe 4.3.7.
	**/
	static function verifyExprToolsAndRefShadowingParity():Void {
		final tmpRoot = haxe.io.Path.normalize(".tmp/stage3-enum-arrays-parity-" + Std.string(Date.now().getTime()));
		final srcDir = tmpRoot + "/src";
		final stubDir = tmpRoot + "/context_stub";
		FileSystem.createDirectory(srcDir);
		FileSystem.createDirectory(stubDir + "/haxe/macro");
		try {
			File.saveContent(stubDir + "/haxe/macro/Context.hx", [
				"package haxe.macro;",
				"import haxe.macro.Expr;",
				"class Context {",
				"\tpublic static function getPosInfos(p:Position):{min:Int, max:Int, file:String} {",
				"\t\tfinal raw:{min:Int, max:Int, file:String} = cast p;",
				"\t\treturn raw;",
				"\t}",
				"}"
			].join("\n"));
			File.saveContent(srcDir + "/StructuralArrayParity.hx", structuralArrayParitySource());
			File.saveContent(srcDir + "/ExprToolsParity.hx", upstreamExprToolsParitySource());
			File.saveContent(srcDir + "/RefShadowingParity.hx", refShadowingParitySource());
			File.saveContent(srcDir + "/Main.hx", [
				"class Main {",
				"\tstatic function main():Void {",
				"\t\tStructuralArrayParity.run();",
				"\t\tExprToolsParity.run();",
				"\t\tRefShadowingParity.run();",
				"\t}",
				"}"
			].join("\n"));

			final expected = runProcess(haxeBin(), ["-cp", srcDir, "--run", "Main"]);
			final context = new CompilationRequestContext(0, true, false);
			final code = Stage3Compiler.runRequest([
				"--hxhx-no-run",
				"--hxhx-out",
				tmpRoot + "/out",
				"-cp",
				srcDir,
				"-cp",
				stubDir,
				"-main",
				"Main"
			], context);
			final output = context.output.events().map(event -> event.text).join("");
			context.close(code == 0);
			if (code != 0)
				throw "Stage3 compilation of structural-array / ExprTools / ref-shadowing parity suite failed:\n" + output;
			if (output.indexOf("Warning 20") >= 0)
				throw "Unexpected OCaml Warning 20 in Stage3 parity build:\n" + output;
			final actual = runProcess(tmpRoot + "/out/out.exe", []);
			if (actual != expected)
				throw "Stage3 parity output differs from upstream Haxe 4.3.7:\n--- actual ---\n" + actual + "\n--- expected ---\n" + expected;
		} catch (error:haxe.Exception) {
			deleteRecursive(tmpRoot);
			throw error;
		}
		deleteRecursive(tmpRoot);
	}

	static function structuralArrayParitySource():String {
		return [
			"enum QuoteKind {",
			"\tPlain;",
			"\tQuoted;",
			"}",
			"typedef FieldEntry = {var field:String; var value:Int; var ?quotes:QuoteKind;};",
			"typedef CatchEntry = {var name:String; var ?tag:String; var code:Int;};",
			"typedef CaseEntry = {var values:Array<Int>; var ?guard:Int; var ?body:String;};",
			"typedef ArgEntry = {var name:String; var ?opt:Bool; var ?val:Int; var ?meta:Array<String>;};",
			"typedef NarrowEntry = {var x:Int;};",
			"typedef NestedEntry = {var x:Int; var ?tag:String;};",
			"typedef DynSlotEntry = {final flag:Dynamic; final count:Dynamic;};",
			"typedef RecNode = {var label:String; var ?tag:String; var children:Array<RecNode>;};",
			"typedef RecSrc = {var label:String; var tag:Null<String>; var children:Array<RecSrc>;};",
			"enum StructuralPacket {",
			"\tFields(items:Array<FieldEntry>);",
			"\tCatches(items:Array<CatchEntry>);",
			"\tCases(items:Array<CaseEntry>);",
			"\tArgs(items:Array<ArgEntry>);",
			"\tNarrows(items:Array<NarrowEntry>);",
			"\tNestedNarrows(grid:Array<Array<NestedEntry>>);",
			"\tDynSlots(items:Array<DynSlotEntry>);",
			"\tTrees(items:Array<RecNode>);",
			"}",
			"class StructuralArrayParity {",
			"\tpublic static function run():Void {",
			"\t\tfinal srcFields:Array<FieldEntry> = [{field: \"a\", value: 1, quotes: Quoted}, {field: \"b\", value: 2}];",
			"\t\tvar mappedFields = [];",
			"\t\tfor (f in srcFields)",
			"\t\t\tmappedFields.push({field: f.field + \"_m\", value: f.value * 10, quotes: f.quotes});",
			"\t\tswitch Fields(mappedFields) {",
			"\t\t\tcase Fields(out):",
			"\t\t\t\tSys.println(\"S_FIELDS=\" + [for (o in out) o.field + \":\" + o.value + \":\" + Std.string(o.quotes)].join(\",\"));",
			"\t\t\tcase _: throw \"bad fields\";",
			"\t\t}",
			"",
			"\t\tfinal srcCatches:Array<CatchEntry> = [{name: \"e1\", tag: \"String\", code: 4}, {name: \"e2\", code: 5}];",
			"\t\tvar mappedCatches = [];",
			"\t\tfor (c in srcCatches)",
			"\t\t\tmappedCatches.push({name: c.name, tag: c.tag, code: c.code + 1});",
			"\t\tswitch Catches(mappedCatches) {",
			"\t\t\tcase Catches(out):",
			"\t\t\t\tSys.println(\"S_CATCHES=\" + [for (o in out) o.name + \":\" + Std.string(o.tag) + \":\" + o.code].join(\",\"));",
			"\t\t\tcase _: throw \"bad catches\";",
			"\t\t}",
			"",
			"\t\tfinal srcCases:Array<CaseEntry> = [{values: [1, 2], guard: 9, body: \"hit\"}, {values: [3]}];",
			"\t\tvar mappedCases = [];",
			"\t\tfor (c in srcCases) {",
			"\t\t\tfinal g:Int = c.guard == null ? 0 : c.guard;",
			"\t\t\tfinal b:String = c.body == null ? \"empty\" : c.body;",
			"\t\t\tmappedCases.push({values: c.values.copy(), guard: g, body: b});",
			"\t\t}",
			"\t\tswitch Cases(mappedCases) {",
			"\t\t\tcase Cases(out):",
			"\t\t\t\tSys.println(\"S_CASES=\" + [for (o in out) o.values.join(\"+\") + \"|\" + o.guard + \"|\" + o.body].join(\",\"));",
			"\t\t\tcase _: throw \"bad cases\";",
			"\t\t}",
			"",
			"\t\tfinal srcArgs:Array<ArgEntry> = [{name: \"t\", opt: true, val: 1}, {name: \"f\", opt: false, val: 2, meta: [\"m\"]}, {name: \"n\"}];",
			"\t\tvar mappedArgs = [];",
			"\t\tfor (a in srcArgs)",
			"\t\t\tmappedArgs.push({name: a.name, opt: a.opt, val: a.val == null ? 0 : a.val});",
			"\t\tswitch Args(mappedArgs) {",
			"\t\t\tcase Args(out):",
			"\t\t\t\tSys.println(\"S_ARGS=\" + [for (o in out) o.name + \":\" + Std.string(o.opt) + \":\" + (o.opt == true) + \":\" + (o.opt == null) + \":\" + o.val + \":\" + (o.meta == null)].join(\",\"));",
			"\t\t\tcase _: throw \"bad args\";",
			"\t\t}",
			"",
			"\t\tvar narrow = [];",
			"\t\tnarrow.push({x: 11});",
			"\t\tnarrow.push({x: 22});",
			"\t\tswitch Narrows(narrow) {",
			"\t\t\tcase Narrows(out):",
			"\t\t\t\tSys.println(\"S_FINAL=\" + [for (o in out) Std.string(o.x)].join(\",\"));",
			"\t\t\tcase _: throw \"bad final\";",
			"\t\t}",
			"",
			"\t\tfinal w1:{x:Int, extra:String} = {x: 33, extra: \"ignored\"};",
			"\t\tfinal w2:{x:Int, extra:String} = {x: 44, extra: \"also\"};",
			"\t\tswitch Narrows([w1, w2]) {",
			"\t\t\tcase Narrows(out):",
			"\t\t\t\tSys.println(\"S_WIDTH=\" + [for (o in out) Std.string(o.x)].join(\",\"));",
			"\t\t\tcase _: throw \"bad width\";",
			"\t\t}",
			"",
			"\t\tvar nested = [];",
			"\t\tnested.push(narrow);",
			"\t\tswitch NestedNarrows(nested) {",
			"\t\t\tcase NestedNarrows(grid):",
			"\t\t\t\tSys.println(\"S_NESTED=\" + grid[0][0].x + \":\" + Std.string(grid[0][0].tag) + \",\" + grid[0][1].x);",
			"\t\t\tcase _: throw \"bad nested\";",
			"\t\t}",
			"",
			"\t\tfinal dynSrc:Array<{final flag:Bool; final count:Int;}> = [{flag: true, count: 7}, {flag: false, count: 8}];",
			"\t\tswitch DynSlots(dynSrc) {",
			"\t\t\tcase DynSlots(out):",
			"\t\t\t\tSys.println(\"S_DYN=\" + [for (o in out) Std.string(o.flag) + \":\" + Std.string(o.count)].join(\",\"));",
			"\t\t\tcase _: throw \"bad dyn\";",
			"\t\t}",
			"",
			"\t\tfinal leaf:RecSrc = {label: \"leaf\", tag: \"t\", children: []};",
			"\t\tfinal trees:Array<RecSrc> = [{label: \"root\", tag: null, children: [leaf]}];",
			"\t\tswitch Trees(trees) {",
			"\t\t\tcase Trees(out):",
			"\t\t\t\tSys.println(\"S_TREE=\" + out[0].label + \":\" + Std.string(out[0].tag) + \"->\" + out[0].children[0].label + \":\" + Std.string(out[0].children[0].tag));",
			"\t\t\tcase _: throw \"bad tree\";",
			"\t\t}",
			"\t}",
			"}"
		].join("\n");
	}

	static function upstreamExprToolsParitySource():String {
		return [
			"import haxe.macro.Expr;",
			"import haxe.macro.ExprTools;",
			"import haxe.macro.Printer;",
			"",
			"class ExprToolsParity {",
			"\tstatic function pos(min:Int, max:Int):Position {",
			"\t\treturn {file: \"ExprToolsParity.hx\", min: min, max: max};",
			"\t}",
			"",
			"\tstatic function mk(def:ExprDef):Expr {",
			"\t\treturn {expr: def, pos: pos(0, 1)};",
			"\t}",
			"",
			"\tstatic function rewrite(e:Expr):Expr {",
			"\t\treturn switch (e.expr) {",
			"\t\t\tcase EConst(CIdent(name)) if (name == \"old\"):",
			"\t\t\t\t{expr: EConst(CIdent(\"renamed\")), pos: e.pos};",
			"\t\t\tcase EConst(CString(s, kind)):",
			"\t\t\t\t{expr: EConst(CString(s + \"!\", kind)), pos: e.pos};",
			"\t\t\tcase _:",
			"\t\t\t\tExprTools.map(e, rewrite);",
			"\t\t};",
			"\t}",
			"",
			"\tpublic static function run():Void {",
			"\t\tfinal eOld = mk(EConst(CIdent(\"old\")));",
			"\t\tfinal eOne = mk(EConst(CInt(\"1\")));",
			"\t\tfinal eStr = mk(EConst(CString(\"hi\", DoubleQuotes)));",
			"\t\tfinal tInt:ComplexType = TPath({pack: [], name: \"Int\"});",
			"\t\tfinal tStr:ComplexType = TPath({pack: [], name: \"String\"});",
			"",
			"\t\tfinal eObj = mk(EObjectDecl([",
			"\t\t\t{field: \"a\", expr: eOld, quotes: Unquoted},",
			"\t\t\t{field: \"b\", expr: eStr, quotes: Quoted},",
			"\t\t\t{field: \"c\", expr: eOne}",
			"\t\t]));",
			"\t\tfinal eVars = mk(EVars([",
			"\t\t\t{name: \"x\", type: tInt, expr: eOld, isFinal: true, isStatic: false},",
			"\t\t\t{name: \"y\", type: null, expr: eStr, isFinal: false, isStatic: false}",
			"\t\t]));",
			"\t\tfinal eTry = mk(ETry(eOld, [",
			"\t\t\t{name: \"err\", type: tStr, expr: eStr},",
			"\t\t\t{name: \"any\", type: null, expr: eOld}",
			"\t\t]));",
			"\t\tfinal eSwitch = mk(ESwitch(eOld, [",
			"\t\t\t{values: [eOne], guard: mk(EBinop(OpGt, eOld, eOne)), expr: eStr},",
			"\t\t\t{values: [eOld], guard: null, expr: eOld}",
			"\t\t], eOne));",
			"\t\tfinal eFn = mk(EFunction(FNamed(\"helper\", false), {",
			"\t\t\targs: [",
			"\t\t\t\t{name: \"p\", opt: true, type: tInt, value: eOne},",
			"\t\t\t\t{name: \"q\", opt: false, type: tStr, value: eStr},",
			"\t\t\t\t{name: \"r\", opt: false, type: null, value: null}",
			"\t\t\t],",
			"\t\t\tret: tInt,",
			"\t\t\tparams: [],",
			"\t\t\texpr: mk(EBlock([eVars, eObj, eTry, eSwitch, mk(ECall(eOld, [eStr, eOne])), mk(EReturn(eOld))]))",
			"\t\t}));",
			"",
			"\t\t// Also verify ExprTools.map preserves omitted Null<Bool> fields (`opt: null`, `isStatic: null`).",
			"\t\tfinal eFnNullOpt = mk(EFunction(FAnonymous, {",
			"\t\t\targs: [{name: \"n\", type: null, value: eOld}],",
			"\t\t\tret: null,",
			"\t\t\tparams: [],",
			"\t\t\texpr: mk(EVars([{name: \"z\", expr: eOld}]))",
			"\t\t}));",
			"\t\tswitch (rewrite(eFnNullOpt).expr) {",
			"\t\t\tcase EFunction(_, f):",
			"\t\t\t\tfinal argOptNull = f.args[0].opt == null;",
			"\t\t\t\tfinal varFlags = switch (f.expr.expr) {",
			"\t\t\t\t\tcase EVars(vl): (vl[0].isFinal == null) + \":\" + (vl[0].isStatic == null);",
			"\t\t\t\t\tcase _: \"bad\";",
			"\t\t\t\t};",
			"\t\t\t\tSys.println(\"ET_NULL_BOOL=\" + argOptNull + \":\" + varFlags);",
			"\t\t\tcase _: throw \"bad eFnNullOpt\";",
			"\t\t}",
			"",
			"\t\tfinal rewritten = rewrite(eFn);",
			"\t\tfinal printer = new Printer(\"  \");",
			"\t\tSys.println(\"ET_ORIG=\" + ExprTools.toString(eFn));",
			"\t\tSys.println(\"ET_MAPPED=\" + printer.printExpr(rewritten));",
			"",
			"\t\tfinal seen:Array<String> = [];",
			"\t\tfunction collect(node:Expr):Void {",
			"\t\t\tswitch (node.expr) {",
			"\t\t\t\tcase EConst(CIdent(id)): seen.push(\"id:\" + id);",
			"\t\t\t\tcase EConst(CString(s, _)): seen.push(\"str:\" + s);",
			"\t\t\t\tcase EConst(CInt(v, _)): seen.push(\"int:\" + v);",
			"\t\t\t\tcase _: ExprTools.iter(node, collect);",
			"\t\t\t}",
			"\t\t}",
			"\t\tcollect(rewritten);",
			"\t\tSys.println(\"ET_ITER=\" + seen.join(\",\"));",
			"\t}",
			"}"
		].join("\n");
	}

	static function refShadowingParitySource():String {
		return [
			"enum RefBox {",
			"\tBox(v:Int);",
			"\tPair(a:Int, b:Int);",
			"}",
			"abstract RefCounter(Int) to Int {",
			"\tpublic function new(ref:Int) {",
			"\t\tvar acc = 1;",
			"\t\tacc += ref;",
			"\t\tthis = acc * 2;",
			"\t}",
			"}",
			"class LocalRefShadow {",
			"\tpublic static function dynLocal():String {",
			"\t\tfinal ref:Dynamic = {v: \"dyn7\"};",
			"\t\tvar acc = 0;",
			"\t\tfinal label = Std.string(ref.v);",
			"\t\tacc += label.length;",
			"\t\treturn label + \":\" + acc;",
			"\t}",
			"\tpublic static function concreteLocal():String {",
			"\t\tfinal ref = {value: 5, label: \"local-ref\"};",
			"\t\tvar total = 0;",
			"\t\tdo {",
			"\t\t\ttotal += ref.value;",
			"\t\t} while (total < 10);",
			"\t\tfinal plainCap = switch (Pair(3, 4)) {",
			"\t\t\tcase Pair(a, b):",
			"\t\t\t\ta = a + b;",
			"\t\t\t\ta;",
			"\t\t\tcase _: 0;",
			"\t\t};",
			"\t\tfinal guardedCap = switch (Pair(6, 2)) {",
			"\t\t\tcase Pair(a, b) if (a > 5):",
			"\t\t\t\ta = a + b + ref.value;",
			"\t\t\t\ta;",
			"\t\t\tcase _: 0;",
			"\t\t};",
			"\t\tvar caught = \"\";",
			"\t\ttry {",
			"\t\t\tthrow \"boom\";",
			"\t\t} catch (e:String) {",
			"\t\t\te = e + \":\" + ref.label;",
			"\t\t\tcaught = e;",
			"\t\t}",
			"\t\tfinal m = new Map<String, Int>();",
			"\t\tm.set(\"k1\", 2);",
			"\t\tm.set(\"k2\", 3);",
			"\t\tvar mapSum = 0;",
			"\t\tfor (k in m.keys()) {",
			"\t\t\tfinal mv = m.get(k);",
			"\t\t\tif (mv != null)",
			"\t\t\t\tmapSum += mv;",
			"\t\t}",
			"\t\tfor (v in m.iterator())",
			"\t\t\tmapSum += v;",
			"\t\tfor (kv in m.keyValueIterator())",
			"\t\t\tmapSum += kv.value;",
			"\t\tfinal hasFive = Lambda.has([1, 5, 9], ref.value);",
			"\t\tfinal folded = Lambda.fold([1, 2, 3], (x, acc) -> acc + x, ref.value);",
			"\t\treturn [Std.string(total), Std.string(plainCap), Std.string(guardedCap), caught, Std.string(mapSum), Std.string(hasFive), Std.string(folded)].join(\"|\");",
			"\t}",
			"\tpublic static function patternCapture():Int {",
			"\t\treturn switch (Box(4)) {",
			"\t\t\tcase Box(ref):",
			"\t\t\t\tvar c = 0;",
			"\t\t\t\tdo {",
			"\t\t\t\t\tc += 1;",
			"\t\t\t\t} while (c < ref);",
			"\t\t\t\tc;",
			"\t\t\tcase _: 0;",
			"\t\t};",
			"\t}",
			"\tpublic static function withParam(ref:Int):Int {",
			"\t\tvar acc = 0;",
			"\t\tdo {",
			"\t\t\tacc += 1;",
			"\t\t} while (acc < ref);",
			"\t\treturn acc;",
			"\t}",
			"\tpublic static function withMutableParam(ref:Int, delta:Int):Int {",
			"\t\tref += delta;",
			"\t\tvar acc = 10;",
			"\t\tacc += ref;",
			"\t\treturn acc;",
			"\t}",
			"}",
			"class RefShadowingParity {",
			"\tstatic final ref = \"static-ref\";",
			"\tstatic var staticCount = 0;",
			"\tstatic var staticItems:Array<Int> = [];",
			"",
			"\tpublic static function run():Void {",
			"\t\tstaticCount += 3;",
			"\t\tstaticItems = [7, 8];",
			"\t\tvar localWithStaticRef = 0;",
			"\t\tlocalWithStaticRef += staticCount;",
			"\t\tfinal absVal:Int = new RefCounter(4);",
			"\t\tSys.println(\"REF_SHADOW=\" + ref + \"|\" + staticCount + \"|\" + staticItems.join(\",\") + \"|\" + localWithStaticRef + \"|\" + LocalRefShadow.dynLocal() + \"|\" + LocalRefShadow.withParam(3) + \"|\" + LocalRefShadow.withMutableParam(4, 2) + \"|\" + LocalRefShadow.patternCapture() + \"|\" + absVal + \"|\" + LocalRefShadow.concreteLocal());",
			"\t}",
			"}"
		].join("\n");
	}

	static function haxeBin():String {
		return FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
	}

	static function runProcess(command:String, arguments:Array<String>):String {
		final process = new sys.io.Process(command, arguments);
		final output = process.stdout.readAll().toString();
		final errors = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0)
			throw command + " exited " + code + ": " + errors;
		return output;
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(path + "/" + entry);
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function reject(action:Void->String):Void {
		var diagnostic = "";
		try
			action()
		catch (error:String)
			diagnostic = error;
		if (diagnostic != "OCaml array enum argument requires its exact typed array operand and destination")
			throw "array payload accepted an unowned crossing: " + diagnostic;
	}

	static function main():Void {
		final root = "test/fixtures/stage3_enum_arrays";
		final path = root + "/Main.hx";
		final expected = File.getContent(root + "/expected.stdout");
		M14Stage3RuntimeFixture.observe({command: haxeBin(), arguments: ["-cp", root, "--run", "Main"], expected: expected});
		final prepared = M14Stage3RuntimeFixture.prepareMain({source: File.getContent(path), path: path, root: root});
		ownership(prepared);
		final outDir = ".tmp/stage3-enum-arrays";
		deleteRecursive(outDir);
		final executable = EmitterStage.emitToDir(new MacroExpandedProgram([prepared], false), outDir, true);
		M14Stage3RuntimeFixture.observe({command: executable, arguments: [], expected: expected});
		deleteRecursive(outDir);
		verifyExprToolsAndRefShadowingParity();
		Sys.println("M14_STAGE3_ENUM_ARRAYS:PASS");
	}
}

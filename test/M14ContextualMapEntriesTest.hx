/** Inspect real-provider literal facts before target storage can hide a contextual typing error. */
class M14ContextualMapEntriesTest {
	/** A concrete map provider fixes the key even when values are heterogeneous. */
	static function providerEntries():Void {
		final source = 'enum Rack { North; South; }
			class Ticket { public function new() {} }
			typedef Orders = haxe.ds.IntMap<Dynamic>;
			class Main {
				static function main() {
					var ticket = new Ticket();
					var order:haxe.ds.IntMap<Dynamic> = [71 => true, 84 => "herbs"];
					var crates:haxe.ds.StringMap<Dynamic> = ["top" => false, "base" => 96];
					var tags:haxe.ds.ObjectMap<Ticket,Dynamic> = [ticket => "lime", new Ticket() => false];
					var bins:haxe.ds.EnumValueMap<Rack,Dynamic> = [North => 87, South => true];
					var alias:Orders = [7 => 99, 8 => "alias"];
					trace(order.get(84));
					trace(crates.get("base"));
					trace(tags.get(ticket));
					trace(bins.get(North));
					trace(alias.get(8));
				}
			}';
		final program = JsSourceProgramFixture.build({
			sources: [{path: "Main.hx", source: source}],
			requiredModules: [
				"haxe.ds.IntMap",
				"haxe.ds.StringMap",
				"haxe.ds.ObjectMap",
				"haxe.ds.EnumValueMap"
			],
			mode: "full"
		});
		JsRuntimeFixture.assertProgramRuntime(program, "Main", "herbs\n96\nlime\n87\nalias\n");
		for (hint in ["", ":haxe.ds.IntMap<Bool>", ":haxe.ds.StringMap<Dynamic>"]) {
			final invalid = 'class Main { static function main() { var order$hint = [71 => true, 84 => "herbs"]; } }';
			try {
				@:privateAccess M14GenericDynamicInferenceTest.typeSource(invalid, ".", "Main.hx");
			} catch (error:TyperError) {
				if (error.message.indexOf("compatible") < 0)
					throw error;
				continue;
			}
			throw 'invalid literal accepted with hint "$hint"';
		}
	}

	static function functionEntries():Void {
		for (entry in ["(n:Int) -> n - 1", "39"]) {
			final source = 'class Main {
				static function announce() {}
				static function main() {
					var jobs:Map<String,haxe.Constraints.Function> = ["pale" => announce, "bright" => $entry];
				}
			}';
			try {
				@:privateAccess M14GenericDynamicInferenceTest.typeSource(source, ".", "Main.hx");
			} catch (error:TyperError) {
				if (entry != "39" || error.message.indexOf("not compatible") < 0)
					throw error;
				continue;
			}
			if (entry == "39")
				throw "non-callable value accepted in a function map";
		}
	}

	public static function run():Void {
		providerEntries();
		functionEntries();
		final fixture = CppResolvedFixture.load({
			sourceRoot: "test/oracle/shared_map_literal_typing_seed/entries",
			mainModule: "Entries",
			requiredModules: ["haxe.ds.Map", "Array"]
		});
		final observed = new haxe.ds.StringMap<Int>();
		function expression(value:TypedExpr, expected:TyType, name:String):Void {
			if (value.getTag() == ArrayDecl) {
				observed.set(name, (observed.exists(name) ? observed.get(name) : 0) + 1);
				if (value.getType().getSemanticKey() != expected.getSemanticKey())
					throw name + " literal type " + value.getType().getSemanticKey() + " differs from " + expected.getSemanticKey();
				if (["returned", "local", "assigned", "argument"].indexOf(name) >= 0) {
					final entry = value.getExpressions()[0];
					if (entry.getExpressions()[1].getType().getSemanticKey() != "primitive:Float")
						throw name + " erased the Float operand before conversion";
				}
			}
			for (child in value.getExpressions())
				expression(child, expected, name);
		}
		function statements(values:Array<TypedStmt>, expected:TyType, name:String):Void {
			for (statement in values) {
				for (value in statement.getExpressions())
					expression(value, expected, name);
				statements(statement.getStatements(), expected, name);
			}
		}
		for (cls in fixture.main.getTypedClasses()) {
			for (initializer in cls.getFieldInitializers())
				expression(initializer.getExpression(), initializer.getField().getType(), "field");
			for (fn in cls.getFunctions()) {
				final name = HxFunctionDecl.getName(fn.getSourceDeclaration());
				if (name != "take")
					statements(fn.getBody().getStatements(), fn.getEnvironment().getReturnType(), name);
			}
		}
		for (name in [
			"field",
			"returned",
			"local",
			"assigned",
			"argument",
			"nested",
			"generic",
			"callback",
			"mixed",
			"ordinary"
		])
			if (!observed.exists(name) || observed.get(name) != 1)
				throw "missing exact literal observation for " + name;
		final program = new backend.cpp.CppTypedProgramProjection(CppResolvedFixture.prepare(fixture));
		var projected = 0;
		for (fn in program.requireClass(program.requireClassIdentity("Entries")).getFunctions()) {
			final name = fn.requireSemanticDeclaration().getSignature().getName();
			if (["returned", "local", "assigned", "argument"].indexOf(name) < 0)
				continue;
			for (statement in fn.getBody())
				TypedBackendSourceWalk.statement(statement, value -> {
					if (value.match(EArrayDecl(_))) {
						final aggregate = fn.requireAggregate(value);
						if (!aggregate.getType().getTypeArguments()[1].isDynamic()
							|| aggregate.getMapEntries().length != 1
							|| aggregate.getMapEntries()[0].valueType.getSemanticKey() != "primitive:Float")
							throw name + " projection lost distinct storage and operand types";
						projected++;
					}
				}, _ -> {});
		}
		if (projected != 4)
			throw "Map projection did not cover all four Float entry contexts";
		program.assertCurrent();
		for (name in ["InvalidValue", "InvalidKey", "InvalidNested"]) {
			final path = "test/oracle/shared_map_literal_typing_seed/entries/" + name + ".hx";
			final resolved = new ResolvedModule(name, path, ParserStage.parse(sys.io.File.getContent(path), path));
			fixture.index.addResolvedModule(resolved);
			var rejected = false;
			try {
				TyperStage.typeResolvedModule(resolved, fixture.index, null, true);
			} catch (error:TyperError) {
				if (error.message.indexOf("not compatible") < 0)
					throw error;
				rejected = true;
			}
			if (!rejected)
				throw "incompatible Map entry accepted in " + name;
		}
		verifyStructuralUnifyMin(fixture.index);
		Sys.println("CONTEXTUAL_MAP_ENTRIES:PASS");
	}

	static function verifyStructuralUnifyMin(index:TyperIndex):Void {
		final intType = TyType.fromHintText("Int");
		final floatType = TyType.fromHintText("Float");
		final stringType = TyType.fromHintText("String");
		final emptyStruct = TyType.declaredAnonymous([]);
		final deepStruct = TyType.declaredAnonymous([TyAnonymousField.inferred("deep", intType)]);
		final otherStruct = TyType.declaredAnonymous([TyAnonymousField.inferred("other", stringType)]);
		final idDeep = TyType.declaredAnonymous([TyAnonymousField.inferred("id", deepStruct)]);
		final idEmpty = TyType.declaredAnonymous([TyAnonymousField.inferred("id", emptyStruct)]);
		final idOther = TyType.declaredAnonymous([TyAnonymousField.inferred("id", otherStruct)]);

		// Exact Issue4196 structural subset join in both operand orders.
		final joinedForward = TyType.unifyMin(idDeep, idEmpty);
		if (joinedForward == null || joinedForward.getSemanticKey() != idEmpty.getSemanticKey())
			throw "expected unifyMin({id:{deep:Int}}, {id:{}}) == {id:{}}, got " + Std.string(joinedForward);
		final joinedReverse = TyType.unifyMin(idEmpty, idDeep);
		if (joinedReverse == null || joinedReverse.getSemanticKey() != idEmpty.getSemanticKey())
			throw "expected unifyMin({id:{}}, {id:{deep:Int}}) == {id:{}}, got " + Std.string(joinedReverse);
		// Strict TyType.unify preserves no-width semantics for directional checks.
		if (TyType.unify(idDeep, idEmpty) != null)
			throw "strict TyType.unify must not widen anonymous structure fields";

		// Mixed-direction nested structural join matches upstream Haxe 4.3.7.
		final mixedLeft = TyType.declaredAnonymous([
			TyAnonymousField.inferred("x", TyType.declaredAnonymous([TyAnonymousField.inferred("p", intType)])),
			TyAnonymousField.inferred("y", emptyStruct)
		]);
		final mixedRight = TyType.declaredAnonymous([
			TyAnonymousField.inferred("x", emptyStruct),
			TyAnonymousField.inferred("y", TyType.declaredAnonymous([TyAnonymousField.inferred("q", intType)]))
		]);
		final expectedMixed = TyType.declaredAnonymous([
			TyAnonymousField.inferred("x", emptyStruct),
			TyAnonymousField.inferred("y", emptyStruct)
		]);
		final mixedJoined = TyType.unifyMin(mixedLeft, mixedRight);
		if (mixedJoined == null || mixedJoined.getSemanticKey() != expectedMixed.getSemanticKey())
			throw "expected mixed nested unifyMin == {x:{}, y:{}}, got " + Std.string(mixedJoined);

		// Disjoint structures and mismatched field types must still fail to join.
		final aOnly = TyType.declaredAnonymous([TyAnonymousField.inferred("a", intType)]);
		final aFloat = TyType.declaredAnonymous([TyAnonymousField.inferred("a", floatType)]);
		final ab = TyType.declaredAnonymous([TyAnonymousField.inferred("a", intType), TyAnonymousField.inferred("b", intType)]);
		final bOnly = TyType.declaredAnonymous([TyAnonymousField.inferred("b", stringType)]);
		final abJoined = TyType.unifyMin(ab, aOnly);
		if (abJoined == null || abJoined.getSemanticKey() != aOnly.getSemanticKey())
			throw "expected unifyMin({a:Int,b:Int}, {a:Int}) == {a:Int}, got " + Std.string(abJoined);
		if (TyType.unifyMin(aOnly, bOnly) != null)
			throw "disjoint structures {a:Int} and {b:String} must not join";
		if (TyType.unifyMin(idDeep, idOther) != null)
			throw "nested disjoint structures {id:{deep:Int}} and {id:{other:String}} must not join";
		if (TyType.unifyMin(ab, aFloat) != null)
			throw "structures with incompatible field types {a:Int,b:Int} and {a:Float} must not join";

		// End-to-end typing of Issue4196 map literal, array literal, and conditional branch join.
		final source = [
			"class StructUnifyProbe {",
			"\tpublic static function mapCheck(cond:Bool):Void {",
			"\t\tvar f = ['a' => {\"id\": {\"deep\": 5}}, 'b' => {\"id\": {}}];",
			"\t\tvar expected:haxe.ds.Map<String, {id:{}}>;",
			"\t\tvar arr = [{a: 1, b: 2}, {a: 3}];",
			"\t\tvar expectedArr:Array<{a:Int}>;",
			"\t\tvar branch = if (cond) {id: {deep: 5}} else {id: {}};",
			"\t\tvar expectedBranch:{id:{}};",
			"\t}",
			"}"
		].join("\n");
		final resolved = new ResolvedModule("StructUnifyProbe", "StructUnifyProbe.hx", ParserStage.parse(source, "StructUnifyProbe.hx"));
		index.addResolvedModule(resolved);
		final typed = TyperStage.typeResolvedModule(resolved, index, null, true);
		final fn = typed.getTypedClasses()[0].getFunctions()[0];
		final localsByName = new haxe.ds.StringMap<TyType>();
		for (local in fn.getEnvironment().getLocals())
			localsByName.set(local.getName(), local.getType());
		if (localsByName.get("f").getSemanticKey() != localsByName.get("expected").getSemanticKey())
			throw "map literal type mismatch: " + localsByName.get("f") + " != " + localsByName.get("expected");
		if (localsByName.get("arr").getSemanticKey() != localsByName.get("expectedArr").getSemanticKey())
			throw "array literal type mismatch: " + localsByName.get("arr") + " != " + localsByName.get("expectedArr");
		if (localsByName.get("branch").getSemanticKey() != localsByName.get("expectedBranch").getSemanticKey())
			throw "conditional branch type mismatch: " + localsByName.get("branch") + " != " + localsByName.get("expectedBranch");

		final badSource = "class BadStructMapProbe { public static function bad():Void { var f = ['a' => {a: 1}, 'b' => {b: \"x\"}]; } }";
		final badResolved = new ResolvedModule("BadStructMapProbe", "BadStructMapProbe.hx", ParserStage.parse(badSource, "BadStructMapProbe.hx"));
		index.addResolvedModule(badResolved);
		var rejected = false;
		try {
			TyperStage.typeResolvedModule(badResolved, index, null, true);
		} catch (error:TyperError) {
			if (error.message.indexOf("compatible key and value types") < 0)
				throw error;
			rejected = true;
		}
		if (!rejected)
			throw "disjoint anonymous struct map literal must be rejected";
	}

	static function main():Void
		run();
}

/** Applied abstract arguments must authorize and preserve only their declared conversions. */
class M14GenericAbstractConversionTest {
	static function require(value:Bool, message:String):Void {
		if (!value)
			throw message;
	}

	/** A literal gets its parameter from the declared callback input. A stored function
		has already inferred a structural parameter and cannot acquire the same conversion. */
	static function callbackProperties():Void {
		function check(body:String, accepted:Bool):Void {
			final source = 'abstract Meter<A>(A) {
				public var reading(get, never):A;
				inline function get_reading():A return this;
				private var secret(get, never):A;
				inline function get_secret():A return this;
				public static var count(get, never):Int;
				static function get_count():Int return 46;
				public var limit(never, set):A;
				inline function set_limit(data:A):A return this = data;
			}
			abstract Slot<A>(A->Void) from (A->Void) {}
			typedef Callback<A> = A->Void;
			abstract Listener<A>(Callback<A>) from Callback<A> {}
			abstract OptionalListener<A>(Callback<A>) from Null<Callback<A>> {}
			class Main {
				static function report(x:Int):Void {}
				static function main() { $body }
			}';
			try {
				@:privateAccess M14GenericDynamicInferenceTest.typeSource(source, ".", "Main.hx");
			} catch (error:TyperError) {
				if (accepted || error.message.indexOf("generic value conflicts") < 0)
					throw error;
				return;
			}
			require(accepted, "unexpected callback conversion for " + body);
		}
		check("final plan:Slot<Meter<Int>> = node -> report(node.reading);", true);
		check("final plan:Listener<Meter<Int>> = node -> report(node.reading);", true);
		check("final plan:Listener<Meter<String>> = node -> report(node.reading);", false);
		check("final plan:OptionalListener<Meter<Int>> = node -> report(node.reading);", true);
		check("final plan:Slot<Meter<Int>> = node -> {trace(node.reading);};", true);
		check("final plan:Slot<Meter<String>> = node -> report(node.reading);", false);
		check("final plan:Slot<Meter<Int>> = node -> {node.reading = 42;};", false);
		for (field in ["secret", "count", "limit", "absent"])
			check('final plan:Slot<Meter<Int>> = node -> report(node.$field);', false);
		check("final inspect = node -> report(node.reading); final plan:Slot<Meter<Int>> = inspect;", false);
	}

	/** Compare the authored program with upstream and execute the shared typed result in Node. */
	static function checkRuntime():Void {
		final fixture = "test/generic_abstract_inputs";
		final expected = StringTools.trim(sys.io.File.getContent(fixture + "/expected.stdout"));
		final upstream = @:privateAccess M14NekoTypedProgramProjectionIntegrationTest.run("haxe", ["-cp", fixture, "-main", "Main", "--interp"]);
		require(StringTools.trim(upstream) == expected, "upstream generic conversion output changed");
		final path = fixture + "/Main.hx";
		final program = JsSourceProgramFixture.build({sources: [{path: "Main.hx", source: sys.io.File.getContent(path)}], requiredModules: ["Array"]});
		final output = ".tmp/generic_abstract_conversion_" + Date.now().getTime();
		final script = @:privateAccess M14PromotionPluginBuiltinEquivalenceIntegrationTest.emitWithBackend(new backend.js.JsBackend(), program, output);
		final actual = @:privateAccess M14PromotionPluginBuiltinEquivalenceIntegrationTest.runNodeScript(script);
		require(actual == expected, "native JavaScript generic conversion output changed: " + actual);
		Sys.println("GENERIC_ABSTRACT_CONVERSION_RUNTIME:PASS");
	}

	/** A write through the mutable view must be visible to the read-only view of the same object. */
	static function sharedStorage():Void {
		final source = 'abstract Pace(Int) to Int { public function new(n:Int) this = n; }
			class Lap {
				public var ticks:Pace;
				public function new() ticks = new Pace(31);
			}
			class Main {
				static function main() {
					var lap = new Lap();
					var read:{var ticks(default,never):Int;} = lap;
					var edit:{var ticks:Int;} = lap;
					Sys.println(read.ticks);
					edit.ticks = 82;
					Sys.println(read.ticks);
				}
			}';
		final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		JsRuntimeFixture.assertRuntime(TyperStage.typeResolvedModule(module, TyperIndex.build([module])), "Main", "31\n82\n");
	}

	/** Dynamic is the fixture's erased storage. Only an explicit output header
		can project it to the exact applied payload at a call site. */
	static function erasedOutput():Void {
		for (header in ["to Payload", "", "to Int"]) {
			for (call in [
				'read(strip("parcel"))',
				'send("ticket", strip("parcel"))',
				'(strip("parcel"):String)'
			]) {
				final source = 'abstract Stamp<Payload>(Dynamic) from Payload $header {}
					class Main {
						static function send<Slot>(baseline:Slot, other:Slot):Slot return other;
						static function strip(note:Stamp<String>):Stamp<String> return note;
						static function read(v:String):String return v;
						static function main() { Sys.println($call); }
					}';
				final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
				final index = TyperIndex.build([module]);
				try {
					final typed = TyperStage.typeResolvedModule(module, index);
					require(header == "to Payload", "undeclared output admitted at " + call);
					final stamp = TyType.nominal(new TyNominalTypeId("Main.Stamp"), [TyType.fromHintText("String")]);
					final plan = TyImplicitConversionPlan.select(index, TyType.fromHintText("String"), stamp);
					require(plan != null
						&& plan.canConvertAbstractValue()
						&& !plan.canConvertAbstractValue(true)
						&& !plan.isRepresentationPreservingAbstractConversion(),
						"erased output claimed identical storage");
					JsRuntimeFixture.assertRuntime(typed, "Main", "parcel\n");
				} catch (error:TyperError) {
					final message = StringTools.startsWith(call, "(") ? "should be String" : "No compatible method signature";
					if (header == "to Payload" || error.message.indexOf(message) < 0)
						throw error;
				}
			}
		}
	}

	/** A whole value can change its applied arguments only through a declared conversion.
		The method's bound must be satisfied independently by the supplied paint. */
	static function appliedConversion():Void {
		final method = "@:from public static function reverse<P,C,S:Shade<P,C>,R:Shade<P,C>>(sample:Shade<S,R>):Shade<C,P> return cast sample;";
		for (route in ["from Shade<Canvas,Paint>", "to Shade<Canvas,Paint>", "method", "call", ""]) {
			final useMethod = route == "method" || route == "call";
			final header = useMethod ? "" : route;
			final body = useMethod ? method : "";
			final rhs = route == "call" ? "Shade.reverse(input)" : "input";
			for (paint in ["Bool", "Int"]) {
				final accepted = route != "" && paint == "Bool";
				final source = 'abstract Shade<Paint,Canvas>(Dynamic) from Paint from Canvas $header { $body }
					class Main { static function main() {
						var input:Shade<Bool,Float> = true;
						var output:Shade<Float,$paint> = 0.1;
						output = $rhs;
					} }';
				try {
					@:privateAccess M14GenericDynamicInferenceTest.typeSource(source, ".", "Main.hx");
				} catch (error:TyperError) {
					if (accepted || error.message.indexOf("not compatible") < 0)
						throw error;
					continue;
				}
				require(accepted, "conversion ignored missing header or wrong argument at " + route + "/" + paint);
			}
		}
	}

	static function main():Void {
		appliedConversion();
		erasedOutput();
		M14StructuralAbstractFields.verify();
		M14AbstractRecordInputs.verify();
		sharedStorage();
		transitiveInputs();
		callbackProperties();
		final source = "abstract Box<T>(T) from T to T {} abstract Hidden<T>(T) {} abstract Wrong<T>(Bool) from T {}"
			+ "class Carrier<T> {} abstract Nested<T>(Carrier<T>) from Carrier<T> to Carrier<T> {}";
		final parsed = ParserStage.parse(source, "Boundary.hx");
		final index = TyperIndex.build([new ResolvedModule("Boundary", "Boundary.hx", parsed)]);
		final integer = TyType.fromHintText("Int");
		final text = TyType.fromHintText("String");
		final box = TyType.nominal(new TyNominalTypeId("Boundary.Box"), [integer]);
		final input = TyImplicitConversionPlan.select(index, box, integer);
		require(input != null, "generic declared input lost its substituted conversion");
		require(input.isRepresentationPreservingAbstractConversion(), "generic input lost its exact backing type");
		require(input.getViaType().getSemanticKey() == integer.getSemanticKey(), "generic input retained an unbound header type");
		final literal = TypedExpr.intLiteral(7, integer, HxPos.unknown());
		final converted = input.apply(literal);
		var rejectedForeignOperand = false;
		try {
			input.apply(TypedExpr.stringLiteral("wrong", text, HxPos.unknown()));
		} catch (message:String) {
			rejectedForeignOperand = message == "implicit conversion operand differs from its selected source type";
		}
		require(rejectedForeignOperand, "selected conversion accepted a different operand type");
		require(converted.isRepresentationPreservingCast(), "selected conversion lost its storage guarantee");
		require(!converted.withType(text).isRepresentationPreservingCast(), "changed destination kept an unrelated storage guarantee");
		require(!converted.withExpressions([TypedExpr.stringLiteral("wrong", text, HxPos.unknown())]).isRepresentationPreservingCast(),
			"changed operand type kept an unrelated storage guarantee");
		require(converted.withExpressions([TypedExpr.intLiteral(8, integer, HxPos.unknown())]).isRepresentationPreservingCast(),
			"same-type operand replacement lost its storage guarantee");
		final authored = TypedExpr.castValue(literal, box.getDisplay(), box, HxPos.unknown());
		require(!authored.isRepresentationPreservingCast(), "authored cast acquired a compiler conversion guarantee");
		require(CompilerTypedTreeRevision.expression("cast-owner", authored) != CompilerTypedTreeRevision.expression("cast-owner", converted),
			"cast provenance did not change the typed body revision");
		final output = TyImplicitConversionPlan.select(index, integer, box);
		require(output != null && output.isRepresentationPreservingAbstractConversion(), "generic declared output lost its conversion");
		require(TyImplicitConversionPlan.select(index, box, text) == null, "different applied input acquired a conversion");
		require(TyImplicitConversionPlan.select(index, text, box) == null, "different applied output acquired a conversion");
		final hidden = TyType.nominal(new TyNominalTypeId("Boundary.Hidden"), [integer]);
		require(TyImplicitConversionPlan.select(index, hidden, integer) == null, "matching storage authorized an undeclared input");
		final wrong = TyImplicitConversionPlan.select(index, TyType.nominal(new TyNominalTypeId("Boundary.Wrong"), [integer]), integer);
		require(wrong != null && !wrong.isRepresentationPreservingAbstractConversion(), "different backing type became a storage cast");
		final record = TyType.nominal(new TyNominalTypeId("Boundary.Carrier"), [integer]);
		final nested = TyType.nominal(new TyNominalTypeId("Boundary.Nested"), [integer]);
		final nestedInput = TyImplicitConversionPlan.select(index, nested, record);
		require(nestedInput != null
			&& nestedInput.isRepresentationPreservingAbstractConversion(), "nested header substitution lost its input");
		final nestedOutput = TyImplicitConversionPlan.select(index, record, nested);
		require(nestedOutput != null
			&& nestedOutput.isRepresentationPreservingAbstractConversion(), "nested header substitution lost its output");
		checkRuntime();
		Sys.println("GENERIC_ABSTRACT_CONVERSION:PASS");
	}

	/** Either adjacent header may authorize a second storage-preserving step.
		An unrelated record or two ordinary headers cannot take that route. */
	static function transitiveInputs():Void {
		function check(headers:String, destination:String, value:String, accepted:Bool):Void {
			final source = '$headers
				typedef Drum = {pitch:Int}
				typedef Chime = {bell:Drum, tone:String}
				typedef Gong = {muted:Bool}
				typedef Sound = $destination;
				class Main {
					static function play(note:Sound):Void {}
					static function main() {
						var drum:Drum = {pitch:45};
						play($value);
					}
				}';
			try {
				@:privateAccess M14GenericDynamicInferenceTest.typeSource(source, ".", "Main.hx");
			} catch (error:TyperError) {
				if (accepted || error.message.indexOf("No compatible method signature") < 0)
					throw error;
				return;
			}
			require(accepted, "invalid nested input accepted for " + destination + " from " + value);
		}
		for (tag in ["inner", "outer", "neither"]) {
			final inner = tag == "inner" ? "@:transitive" : "";
			final outer = tag == "outer" ? "@:transitive" : "";
			check('$inner abstract Panel<A>(A) from A {} $outer abstract Crate<B>(B) from B {}', "Crate<Panel<Drum>>", "drum", tag != "neither");
		}
		final choice = "haxe.extern.EitherType<Drum,haxe.extern.EitherType<Chime,Gong>>";
		check("", choice, "drum", true);
		check("", choice, '{bell:drum,tone:"bronze"}', true);
		check("", choice, "{muted:false}", true);
		check("", choice, "{muted:83}", false);
		check("", choice, "{bell:drum}", false);
	}
}

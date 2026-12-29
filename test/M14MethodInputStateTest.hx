/** Caller inference trials must preserve declarations and isolate rejected overload candidates. */
class M14MethodInputStateTest {
	static function declaration(hint:String):TyDeclarationInfo {
		final parsed = ParserStage.parse("class Main { static function accept(value" + hint + "):Void {} }", "Main.hx");
		final module = new ResolvedModule("Main", "Main.hx", parsed);
		final owner = TyperIndex.build([module]).getByFullName("Main");
		return owner.declarationForSignature(owner.staticMethod("accept"));
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function rejects(action:() -> Void, expected:String):Void {
		var message = "";
		try {
			action();
		} catch (error:haxe.Exception) {
			message = error.message;
		}
		require(message.indexOf(expected) >= 0, "missing rejection: " + expected + ": " + message);
	}

	/** New caller evidence rebuilds body facts without changing earlier immutable snapshots. */
	static function bodyPublication():Void {
		final receiver = new ResolvedModule("Receiver", "Receiver.hx",
			ParserStage.parse("class Receiver { public function new() {} public function add(listener):Void {} }", "Receiver.hx"));
		final main = new ResolvedModule("Main", "Main.hx",
			ParserStage.parse('class Main { static function main():Void { new Receiver().add(function(value:Int):Int return value + 1); Sys.println("accepted"); } }',
				"Main.hx"));
		final index = TyperIndex.build([receiver, main]);
		final owner = index.getByFullName("Receiver");
		final method = owner.declarationForSignature(owner.instanceMethod("add"));
		final before = TyperStage.typeResolvedModule(receiver, index);
		final cached = index.getMethodBodyResults().signature(method);
		require(cached.getArgs()[0].isUnknown(), "body supplied unexpected caller evidence");
		final callback = TyType.fromHintText("Int->Int");
		final typedMain = TyperStage.typeResolvedModule(main, index);
		require(index.getMethodInputs().getRevision() > 0, "actual caller did not retain declaration input evidence");
		final finished = TyMethodInputPublication.finish({modules: [before, typedMain], index: index});
		final after = finished[0];
		require(after != before, "production finalizer retained the stale receiver module");
		final repeated = TyMethodInputPublication.finish({modules: finished, index: index});
		require(repeated[0] == after && repeated[1] == finished[1], "stable publication repeated typing");
		for (module in [before, after])
			for (cls in module.getTypedClasses())
				for (fn in cls.getFunctions())
					if (HxFunctionDecl.getName(fn.getSourceDeclaration()) == "add") {
						final actual = fn.getEnvironment().getParams()[0].getType();
						require(module == before ? actual.isUnknown() : actual.getSemanticKey() == callback.getSemanticKey(),
							"method input publication changed the wrong snapshot");
					}
		require(cached.getArgs()[0].isUnknown()
			&& method.getSignature().getArgs()[0].isUnknown(), "cached signature or declaration was mutated");
		JsRuntimeFixture.assertProgramRuntime(MacroStage.expandProgram(finished, []), "Main", "accepted\n");
		Sys.println("METHOD_INPUT_BODY_PUBLICATION:PASS");
	}

	/**
		Capturing a generic method whose inferred return type is unsettled (returning a closure with an
		omitted parameter) must lift its open return leaf instead of storing `Known(Unknown)`, and
		assigning a closure whose contextual parameter contains an open leaf must register that
		parameter as an omitted inference term so sealed publication succeeds (haxe_ocaml-9sj5p.8.24).
	**/
	static function genericMethodUnsettledReturnCapture():Void {
		final hooks = new ResolvedModule("Hooks", "Hooks.hx",
			ParserStage.parse("class Hooks {\n"
				+ "\tpublic static dynamic function createEvent<T>(f:T->Void, ?timeout:Int) {\n"
				+ "\t\treturn function(e) {};\n"
				+ "\t}\n"
				+ "}\n",
				"Hooks.hx"));
		final handler = new ResolvedModule("Handler", "Handler.hx",
			ParserStage.parse("class Handler {\n"
				+ "\tpublic function new() {}\n"
				+ "\tpublic function addEvent<T>(f:T->Void, timeout = 250) {\n"
				+ "\t\treturn function(e:T) { f(e); };\n"
				+ "\t}\n"
				+ "\tpublic function bind():Void {\n"
				+ "\t\tHooks.createEvent = this.addEvent;\n"
				+ "\t}\n"
				+ "\tpublic function unbind():Void {\n"
				+ "\t\tHooks.createEvent = function(f, ?t) { return function(e) {}; };\n"
				+ "\t}\n"
				+ "}\n",
				"Handler.hx"));
		final index = TyperIndex.build([hooks, handler]);
		final typed = TyperStage.typeResolvedModule(handler, index);
		require(typed.getTypedClasses().length == 1, "expected Handler to type cleanly");
		Sys.println("METHOD_INPUT_GENERIC_UNSETTLED_CAPTURE:PASS");
	}

	/**
		Passing a method reference with an omitted parameter as a callback to a typed receiver must
		seed the method's omitted input from the expected callback signature before body inference
		runs, so width-subtyped structural dispatches inside the method body succeed.
	**/
	static function callbackExpectedMethodReferenceInput():Void {
		final bus = new ResolvedModule("Bus", "Bus.hx",
			ParserStage.parse("class Bus<T> {\n" + "\tpublic function new() {}\n" + "\tpublic function add(h:T->Void):Void {}\n"
				+ "\tpublic function dispatch(e:T):Void {}\n" + "}\n",
				"Bus.hx"));
		final agg = new ResolvedModule("Agg", "Agg.hx",
			ParserStage.parse("class Agg {\n"
				+ "\tvar source:Bus<{ label:String, done:Int, total:Int }>;\n"
				+ "\tvar sink:Bus<{ done:Int, total:Int }>;\n"
				+ "\tpublic function new(s:Bus<{ label:String, done:Int, total:Int }>) {\n"
				+ "\t\tsource = s;\n"
				+ "\t\tsink = new Bus();\n"
				+ "\t\tsource.add(onUpdate);\n"
				+ "\t}\n"
				+ "\tfunction onUpdate(e) {\n"
				+ "\t\tfinal label:String = e.label;\n"
				+ "\t\tsink.dispatch(e);\n"
				+ "\t}\n"
				+ "}\n",
				"Agg.hx"));
		final index = TyperIndex.build([bus, agg]);
		final typed = TyperStage.typeResolvedModule(agg, index);
		require(typed.getTypedClasses().length == 1, "expected Agg to type cleanly");
		Sys.println("METHOD_INPUT_CALLBACK_REFERENCE:PASS");
	}

	/** A forwarded local input can stay open. A later invocation can still determine its type. */
	static function forwardedInput(argument:String):Void {
		final root = ".tmp/forwarded-input";
		sys.FileSystem.createDirectory(root);
		final path = root + "/Main.hx";
		for (mode in ["open", "called", "conflict"]) {
			final hint = mode == "conflict" ? ":Int" : "";
			final annotation = mode == "conflict" ? ":String" : "";
			final call = mode == "called" ? "relay(12);" : "";
			final source = 'class Main {
				static function accept(item$hint) {}
				static function main() {
					function relay(parcel$annotation) { accept($argument); }
					$call
				}
			}';
			sys.io.File.saveContent(path, source);
			final stock = ObservedProcess.run("node_modules/.bin/haxe", ["-cp", root, "-main", "Main", "--interp"]);
			require(mode == "conflict" ? !stock.succeeded()
				&& stock.stderr.indexOf("String should be Int") >= 0 : stock.succeeded(), stock.stderr);
			final module = new ResolvedModule("Main", path, ParserStage.parse(source, path));
			final index = TyperIndex.build([module]);
			if (mode == "conflict") {
				rejects(() -> TyperStage.typeResolvedModule(module, index), "No compatible method signature for accept");
				continue;
			}
			final typed = TyperStage.typeResolvedModule(module, index);
			final owner = index.getByFullName("Main");
			final method = owner.declarationForSignature(owner.staticMethod("accept"));
			final input = index.getMethodInputs().signature(method, method.getSignature()).getArgs()[0];
			require(mode == "open" ? input.isUnknown() : input.getDisplay() == "Int", "unexpected forwarded input " + input.getDisplay());
			JsRuntimeFixture.assertRuntime(typed, "Main", "");
		}
	}

	static function main():Void {
		forwardedInput("(parcel)");
		forwardedInput("parcel");
		final method = declaration("");
		final original = method.getSignature();
		final state = new TyMethodInputState();
		final callback = TyType.fromHintText("Int->Int");
		final discarded = state.trial(method, original, [TyType.fromHintText("String")]);
		final selected = state.trial(method, original, [callback]);
		require(state.getRevision() == 0
			&& state.signature(method, original).getArgs()[0].isUnknown(), "trial leaked into shared evidence");
		selected.getSignature().getArgs()[0] = TyType.fromHintText("String");
		require(state.commit(selected), "selected evidence was not retained");
		final retained = state.signature(method, original);
		require(retained.getArgs()[0].getSemanticKey() == callback.getSemanticKey(), "candidate view mutated its retained evidence");
		require(original.getArgs()[0].isUnknown(), "declaration header was mutated");
		retained.getArgs()[0] = TyType.fromHintText("String");
		require(state.signature(method, original).getArgs()[0].isFunction(), "returned signature mutated the stored solution");
		rejects(() -> {
			state.commit(discarded);
		}, "stale");
		rejects(() -> {
			new TyMethodInputState().commit(selected);
		}, "foreign");
		require(!state.commit(state.trial(method, original, [callback])) && state.getRevision() == 1, "repeated caller changed revision");
		final conflict = state.trial(method, original, [TyType.fromHintText("String")]);
		require(conflict.getSignature().getArgs()[0].isFunction(), "later caller rebound an established input");
		for (hint in [":String", ":Dynamic"]) {
			final written = declaration(hint);
			final writtenState = new TyMethodInputState();
			final trial = writtenState.trial(written, written.getSignature(), [callback]);
			require(!writtenState.commit(trial), "written annotation acquired caller evidence");
		}
		for (actual in [
			TyType.fromHintText("Dynamic"),
			TyType.fromHintText("Null"),
			TyType.unknown(),
			TyType.typeParameter(new TyTypeParameterId("caller", 0, "T"))
		]) {
			final unconstrained = new TyMethodInputState();
			require(!unconstrained.commit(unconstrained.trial(method, original, [actual])), "non-evidence solved an omitted input");
		}
		final mutable = declaration("");
		final changing = new TyMethodInputState();
		final prior = changing.trial(mutable, mutable.getSignature(), [callback]);
		HxFunctionDecl.getArgs(mutable.getSourceDeclaration()).pop();
		rejects(() -> {
			changing.commit(prior);
		}, "changed source");
		final replacement = declaration("");
		rejects(() -> {
			state.signature(replacement, replacement.getSignature());
		}, "changed declaration");
		final partialState = new TyMethodInputState();
		final partial = callback.withFunctionTypes([TyType.unknown()], TyType.fromHintText("Int"));
		require(partialState.commit(partialState.trial(method, original, [partial])), "callback shape was discarded with its unused input");
		final partialSnapshot = partialState.signature(method, original);
		require(partialState.commit(partialState.trial(method, original, [callback])), "later caller did not solve an unused callback input");
		require(partialSnapshot.getArgs()[0].getFunctionArguments()[0].isUnknown(), "partial callback snapshot was mutated");
		require(partialState.signature(method, original).getArgs()[0].getSemanticKey() == callback.getSemanticKey(), "callback input remained stale");
		require(TyAssignmentCompatibility.classify(partial, partial, Unchecked) == Unknown, "ordinary incomplete assignment was weakened");
		final unproved = TyCallbackArgumentContext.align(TyCallableSignature.fromFunctionValue(TyType.functionType([partial], TyType.fromHintText("Void"))),
			[EIdent("unproved")], [partial], null);
		require(switch unproved {
			case Rejected(_): true;
			case _: false;
		}, "an arbitrary incomplete stored callable was admitted");
		bodyPublication();
		genericMethodUnsettledReturnCapture();
		callbackExpectedMethodReferenceInput();
		Sys.println("METHOD_INPUT_STATE:PASS");
	}
}

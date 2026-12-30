import sys.io.File;

/** Selected conversions retain exact ownership, binder substitution, declaration order, and storage types. */
class M14MultiTypeSelectionTest {
	static function require(value:Bool, message:String):Void {
		if (!value)
			throw message;
	}

	/** A generic structural parameter sees the chosen provider, with its value parameter applied. */
	static function structuralProvider():Void {
		for (item in ['"moss"', '88']) {
			final source = 'interface Vessel<Key,Value> {}
				class Tray<T> implements Vessel<Int,T> {
					public function new() {}
					public function refill(seed:T):T return seed;
				}
				@:multiType(Key)
				abstract Stock<Key,Value>(Vessel<Key,Value>) {
					public function new();
					@:to static inline function make<K:Int,V>(base:Vessel<K,V>):Tray<V> return new Tray<V>();
				}
				typedef Supply<T> = {function refill(seed:T):T;}
				class Main {
					static function use<T>(provider:Supply<T>, item:T):T return provider.refill(item);
					static function main() {
						var rack = new Stock<Int,String>();
						var filled:String = use(rack, $item);
					}
				}';
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
			try {
				TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
			} catch (error:TyperError) {
				if (item != "88" || error.message.indexOf("No compatible method signature") < 0)
					throw error;
				continue;
			}
			require(item != "88", "provider accepted an incompatible value");
		}
	}

	/** A parameterless instance conversion receives the initial backing value as its receiver. */
	static function instanceFactory():Void {
		function pipe(input:{
			parameters:String,
			result:String,
			value:String,
			arguments:String
		}):String {
			return 'typedef Whistle = { function pitch(${input.parameters}):${input.result}; }
				extern class Tin { public inline function pitch(${input.parameters}):Int return ${input.value}; }
				@:multiType abstract Pipe(Whistle) {
					public function new();
					@:to extern inline function asMetal():Tin return null;
					public inline function ring():${input.result} return this.pitch(${input.arguments});
				}
				class Main { static function main() trace(new Pipe().ring()); }';
		}
		final source = pipe({
			parameters: "",
			result: "Int",
			value: "73",
			arguments: ""
		});
		for (entry in [
			{program: StringTools.replace(source, "asMetal()", "asMetal(note:Int)"), excess: false},
			{program: StringTools.replace(source, "@:to", ""), excess: false},
			{program: StringTools.replace(source, "new Pipe()", "new Pipe(1)"), excess: true}
		]) {
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(entry.program, "Main.hx"));
			final index = TyperIndex.build([module]);
			final owner = index.getAbstractByFullName("Main.Pipe");
			if (owner == null)
				throw "missing multi-type abstract";
			if (!entry.excess)
				require(TyMultiTypeSelection.select(index, TyType.nominal(owner.getIdentity(), [])).match(Rejected(_)), "invalid factory selected");
			final context = new TyperContext(index, "Main.hx", "Main", "", [], "Main");
			// A type-only macro request must diagnose the constructor without waiting for body replay.
			for (standalone in [true, false]) {
				try {
					if (standalone)
						TyperStage.typeStandaloneExpression(ENew("Pipe", entry.excess ? [EInt(1)] : []), context, null, new HxPos(0, 1, 1));
					else
						TyperStage.typeResolvedModule(module, index);
					throw "invalid multi-type construction accepted";
				} catch (error:TyperError) {
					require(error.filePath == "Main.hx" && error.pos.line > 0 && error.pos.column > 0, "missing construction location");
					require(error.message.indexOf(entry.excess ? "Too many arguments" : "no applicable declared conversion") >= 0, error.message);
				}
			}
		}
		for (entry in [
			{
				parameters: "",
				result: "Int",
				value: "73",
				arguments: "",
				output: "73"
			},
			{
				parameters: "offset:Int",
				result: "Int",
				value: "73 + offset",
				arguments: "2",
				output: "75"
			},
			{
				parameters: "offset:Int, step:Int",
				result: "Int",
				value: "73 + offset - step",
				arguments: "2, 4",
				output: "71"
			},
			{
				parameters: "?offset:Int",
				result: "Int",
				value: "offset == null ? 72 : offset",
				arguments: "",
				output: "72"
			},
			{
				parameters: "offset:Int",
				result: "Float",
				value: "73 + offset",
				arguments: "2",
				output: "75"
			}
		]) {
			final program = pipe(entry);
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(program, "Main.hx"));
			JsRuntimeFixture.assertRuntime(TyperStage.typeResolvedModule(module, TyperIndex.build([module])), "Main", entry.output + "\n");
		}
	}

	static function main():Void {
		instanceFactory();
		structuralProvider();
		final source = File.getContent("test/fixtures/multitype_specialization/Main.hx");
		final alternate = ' @:to static inline function alternate<T:String>(unused:Storage<T>):TextStorage return new TextStorage();\n';
		final cases = [
			{
				name: "text",
				source: source,
				key: "String",
				method: "text",
				storage: "Main.TextStorage"
			},
			{
				name: "number",
				source: source,
				key: "Int",
				method: "number",
				storage: "Main.NumberStorage"
			},
			{
				name: "unsupported",
				source: source,
				key: "Float",
				method: "",
				storage: ""
			},
			{
				name: "unknown",
				source: source,
				key: "",
				method: "",
				storage: ""
			},
			{
				name: "bare",
				source: StringTools.replace(source, "@:multiType(@:followWithAbstracts T)", "@:multiType"),
				key: "String",
				method: "text",
				storage: "Main.TextStorage"
			},
			{
				name: "ignored_name",
				source: StringTools.replace(source, "@:multiType(@:followWithAbstracts T)", "@:multiType(Missing)"),
				key: "String",
				method: "text",
				storage: "Main.TextStorage"
			},
			{
				name: "first",
				source: StringTools.replace(source, "@:to static inline function text", alternate + "@:to static inline function text"),
				key: "String",
				method: "alternate",
				storage: "Main.TextStorage"
			},
			{
				name: "later",
				source: StringTools.replace(source, "@:to static inline function number", alternate + "@:to static inline function number"),
				key: "String",
				method: "text",
				storage: "Main.TextStorage"
			}
		];
		for (item in cases) {
			final index = indexSource(item.source);
			final owner = index.getAbstractByFullName("Main.Choice");
			require(owner != null && owner.getMultiTypePolicy() != null, "missing declared specialization policy");
			final supplied = item.key == "" ? TyType.unknown() : TyType.fromHintText(item.key);
			final type = TyType.nominal(owner.getIdentity(), [supplied]);
			final before = owner.getDeclarations().map(value -> value.getIdentity().getCanonicalKey()).join("|");
			switch TyMultiTypeSelection.select(index, type) {
				case Ordinary:
					throw "declared multi-type became ordinary";
				case Rejected(_):
					require(item.method == "", "valid provider rejected: " + item.name);
				case Selected(plan):
					require(item.method != "", "unsupported key selected a provider");
					require(plan.getDeclaration().getSignature().getName() == item.method, "wrong conversion: " + item.name);
					require(plan.getStorageType().getNominalIdentity().getCanonicalName() == item.storage, "wrong storage type");
					require(plan.getCallableType().getFunctionArguments()[0].getTypeArguments()[0].getSemanticKey() == supplied.getSemanticKey(),
						"method binder was not specialized");
					require(owner.getDeclarations().indexOf(plan.getDeclaration()) >= 0, "conversion identity was copied");
					plan.assertCurrent(index, type);
					final construction = new TypedMultiTypeConstruction(plan, index, [], []);
					final applied = construction.apply([], type, null);
					require(applied.getTag() == Cast && applied.getExpressions()[0].getDeclaration() == plan.getDeclaration(),
						"construction lost its exact selected factory");
					reject(() -> construction.apply([], TyType.nominal(owner.getIdentity(), [TyType.fromHintText("Bool")]), null),
						"multi-type construction belongs to another applied result");
					reject(() -> construction.apply([TypedExpr.boolLiteral(true, TyType.fromHintText("Bool"), null)], type, null),
						"call argument binding has a stale signature or operand count");
					reject(() -> plan.assertCurrent(indexSource(item.source), type));
					reject(() -> plan.assertCurrent(index, TyType.nominal(owner.getIdentity(), [TyType.fromHintText("Bool")])));
			}
			require(before == owner.getDeclarations().map(value -> value.getIdentity().getCanonicalKey()).join("|"),
				"selection mutated declaration signatures");
			final policy = owner.getMultiTypePolicy();
			final count = policy.getParameters().length;
			policy.getParameters().pop();
			require(policy.getParameters().length == count, "policy exposed a mutable parameter array");
			Sys.println("MULTITYPE_SELECTION:" + item.name + ":PASS");
		}
		for (follow in [true, false]) {
			final prefix = "abstract TextKey(String) {}\n";
			final index = indexSource(prefix + (follow ? source : StringTools.replace(source, "@:followWithAbstracts T", "T")));
			final owner = index.getAbstractByFullName("Main.Choice");
			final key = TyType.nominal(index.getAbstractByFullName("Main.TextKey").getIdentity(), []);
			final type = TyType.nominal(owner.getIdentity(), [key]);
			switch TyMultiTypeSelection.select(index, type) {
				case Selected(plan):
					require(follow && plan.getDeclaration().getSignature().getName() == "text", "opaque abstract selected String storage");
				case Rejected(_):
					require(!follow, "explicit abstract following was rejected");
				case Ordinary:
					throw "multi-type declaration lost";
			}
			require(type.getTypeArguments()[0].getSemanticKey() == key.getSemanticKey(), "following changed the source type argument");
		}
		final ordinary = indexSource(StringTools.replace(source, "@:multiType(@:followWithAbstracts T)", "@:multiTypeDecoy(T)"));
		require(TyMultiTypeSelection.select(ordinary,
			TyType.nominal(ordinary.getAbstractByFullName("Main.Choice").getIdentity(), [TyType.fromHintText("String")]))
			.match(Ordinary),
			"unrelated metadata activated specialization");
		Sys.println("MULTITYPE_SELECTION:PASS");
	}

	static function indexSource(source:String):TyperIndex {
		final resolved = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		return TyperIndex.build([resolved]);
	}

	static function reject(action:Void->Void, expected:String = "multi-type selection belongs to another provider or type application"):Void {
		var failed = false;
		try
			action()
		catch (error:haxe.Exception) {
			require(error.message == expected, "unexpected ownership failure: " + error.message);
			failed = true;
		}
		require(failed, "foreign selection was accepted");
	}
}

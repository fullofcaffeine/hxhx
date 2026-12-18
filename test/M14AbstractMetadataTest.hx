/** Abstract headers keep authored metadata and binders before their bodies are enriched. */
class M14AbstractMetadataTest {
	static function require(value:Bool, message:String):Void {
		if (!value)
			throw message;
	}

	static function main():Void {
		final metadata = [
			'@:multiType(@:followWithAbstracts T)',
			'@:probe("spaced (value)", [1, 2])',
			'@:probe("second")'
		];
		final source = metadata.join("\n")
			+
			'\nprivate abstract Choice<T>(Array<T>) { public function new(); public function after():Int return 7; }\n@:neighbor class Main { static function main():Void {} }\nabstract Plain(Int) {}';
		for (path in ["Main.hx", "Choice.hx"]) {
			final parsed = ParserStage.parse(source, path).getDecl();
			final matches = HxModuleDecl.getClasses(parsed).filter(value -> HxClassDecl.getName(value) == "Choice");
			require(matches.length == 1, "abstract declaration is missing or duplicated");
			final declaration = matches[0];
			final actual = HxClassDecl.getMetadata(declaration);
			for (value in metadata)
				require(actual.indexOf(value) >= 0, "authored abstract metadata disappeared: " + value);
			require(actual.indexOf("@:neighbor") < 0, "following class metadata entered the abstract");
			require(HxClassDecl.getVisibility(declaration) == HxVisibility.Private, "abstract visibility changed");
			require(HxClassDecl.getTypeParameters(declaration).length == 1 && HxClassDecl.getTypeParameters(declaration)[0].name == "T",
				"abstract binder syntax disappeared");
			require(HxClassDecl.getFunctions(declaration).length == 2, "abstract body enrichment lost its members");
			require(HxClassDecl.getName(HxModuleDecl.getMainClass(parsed)) == path.split(".")[0], "requested main declaration changed");
			for (other in HxModuleDecl.getClasses(parsed))
				if (other != declaration)
					for (value in metadata)
						require(HxClassDecl.getMetadata(other).indexOf(value) < 0, "abstract metadata leaked to another declaration");
		}
		for (inferred in [new HxParser(source).parseModule(), ParserStage.parse(source).getDecl()])
			require(HxClassDecl.getName(HxModuleDecl.getMainClass(inferred)) == "Main", "abstract header displaced ordinary main selection");
		final direct = new HxParser(source).parseModule("Choice");
		require(HxClassDecl.getMetadata(HxModuleDecl.getMainClass(direct)).indexOf(metadata[0]) >= 0, "main parser discarded abstract policy");
		final only = ParserStage.parse(metadata[0] + "\nabstract Choice<T>(Array<T>) { public function new(); }", "Choice.hx").getDecl();
		require(HxClassDecl.getMetadata(HxModuleDecl.getMainClass(only)).indexOf(metadata[0]) >= 0, "primary abstract metadata disappeared");

		// Abstract `@:op(a in b)` preserves word spacing and trailing optional `PosInfos` on binary
		// `@:op(A + B)` is accepted, while non-`PosInfos` optional operands remain rejected.
		final opSource = [
			"typedef PosInfos = { fileName:String, lineNumber:Int, className:String, methodName:String };",
			"abstract OpHost(Int) from Int {",
			"	@:op(A + B) public function addPos(i:Int, ?p:PosInfos):Int return this + i;",
			"	@:op(a in b) public static function contains(a:OpHost, b:OpHost):Bool return a == b;",
			"}"
		].join("\n");
		final opMod = new ResolvedModule("OpHost", "OpHost.hx", ParserStage.parse(opSource, "OpHost.hx"));
		final opIndex = TyperIndex.build([opMod]);
		final opInfo = opIndex.getAbstractByFullName("OpHost");
		require(opInfo != null && opInfo.getBinaryOperators("+").length == 1 && opInfo.getBinaryOperators("in").length == 1,
			"expected both @:op(A + B) with PosInfos and @:op(a in b) to catalog");

		final badOpSource = "abstract BadOp(Int) { @:op(A + B) public function addBad(i:Int, ?extra:Int):Int return this + i; }";
		final badOpMod = new ResolvedModule("BadOp", "BadOp.hx", ParserStage.parse(badOpSource, "BadOp.hx"));
		var rejectedNonPosInfos = false;
		try {
			TyperIndex.build([badOpMod]);
		} catch (error:TyperError) {
			if (error.message.indexOf("Binary @:op declaration cannot use optional or rest arguments") >= 0)
				rejectedNonPosInfos = true;
		}
		require(rejectedNonPosInfos, "binary @:op with non-PosInfos optional parameter must still fail");

		Sys.println("ABSTRACT_METADATA:PASS");
	}
}

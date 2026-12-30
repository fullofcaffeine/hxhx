import sys.io.File;

/** Compare authored metadata expressions with upstream before checking typed ownership. */
class M14ExpressionMetadataTest {
	static function main():Void {
		quoteContract();
		mergedBlocks();
		final root = "test/fixtures/expression_metadata";
		final output = JsRuntimeFixture.reserveOutput();
		@:privateAccess M14JsExprEmitterTryCatchIntegrationTest.command("haxe", ["-cp", root, "-main", "Main", "-js", output + "/upstream.js"]);
		@:privateAccess M14JsExprEmitterTryCatchIntegrationTest.command("node", [output + "/upstream.js"]);
		Sys.println("EXPRESSION_METADATA_UPSTREAM:PASS");
		final path = root + "/Main.hx";
		final resolved = new ResolvedModule("Main", path, ParserStage.parse(File.getContent(path), path));
		final typed = TyperStage.typeResolvedModule(resolved, TyperIndex.build([resolved]));
		var preciseLocals = 0;
		function inspect(statement:TypedStmt):Void {
			for (binding in statement.getLocalBindings())
				if (binding.getSourceName() == "first" || binding.getSourceName() == "second") {
					if (binding.getType().getSemanticKey() != "primitive:Int")
						throw "metadata erased the inferred value type";
					preciseLocals++;
				}
			for (child in statement.getStatements())
				inspect(child);
		}
		for (owner in typed.getTypedClasses())
			for (fn in owner.getFunctions())
				for (statement in fn.getBody().getStatements())
					inspect(statement);
		if (preciseLocals != 2)
			throw "metadata fixture lost its typed locals";
		JsRuntimeFixture.assertRuntime(typed, "Main", "");
		@:privateAccess JsRuntimeFixture.removeOutput(output);
		Sys.println("EXPRESSION_METADATA_RUNTIME:PASS");
	}

	/** Only a compiler-marked block contributes its elements to the containing lexical scope. */
	static function mergedBlocks():Void {
		final context = new TyperContext(TyperIndex.build([]), "Main.hx", "Main", "", [], "Main");
		function inferred(text:String):TyType
			return TyperStage.typeStandaloneExpression(HxParser.parseCompleteExprText(text), context, null, HxPos.unknown());
		if (!inferred("{}").isAnonymous() || !inferred("{ @:mergeBlock {} }").isVoid())
			throw "an empty merged block must yield Void while authored {} is a record";
		function typeBody(body:String):TypedModule {
			final source = 'class Main {
				static function score<N>(quantity:N, benchmark:N):N return quantity;
				static function main() { $body }
			}';
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
			return TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
		}
		final merged = 'var total = score({ @:mergeBlock {var seed = 37; var scale = 5;} seed *= scale; seed; }, 9);';
		JsRuntimeFixture.assertRuntime(typeBody(merged + 'trace(total);'), "Main", "185\n");
		JsRuntimeFixture.assertRuntime(typeBody('@:mergeBlock {var width = 23;} trace(width);'), "Main", "23\n");
		JsRuntimeFixture.assertRuntime(typeBody('var result = { @:mergeBlock { @:mergeBlock {var side = 23;} } side; }; trace(result);'), "Main", "23\n");
		JsRuntimeFixture.assertRuntime(typeBody('var rounds = 0;
			var work = () -> { while (rounds < 1) { @:mergeBlock {var step = 4;} rounds += step; } };
			work(); trace(rounds);'), "Main", "4\n");
		JsRuntimeFixture.assertRuntime(typeBody('var width = "linen";
			{var width = 23;} trace(width);
			@mergeBlock {var width = 24;} trace(width);
			var value = { @:mergeBlock {var width = 25;} width; };
			trace(value); trace(width);'), "Main", "linen\nlinen\n25\nlinen\n");
		try {
			typeBody('score({ @:mergeBlock {var width = 23;} width; }, "bad");');
			throw "merged result lost its type";
		} catch (error:TyperError) {
			if (error.getMessage().indexOf("No compatible") < 0)
				throw error;
		}
	}

	/** Quotation keeps names, arguments, nesting, and revision identity until a macro consumes them. */
	static function quoteContract():Void {
		final text = '@:probe("kept") @:nested 7';
		final source = HxParser.parseCompleteExprText(text);
		final quote = TypedBodyBuilder.buildExpression(EMacroExpr(source, []), HxPos.unknown(), null);
		final value = quote.getExpressions()[0];
		if (value.getTag() != Metadata || value.getExpressions()[0].getTag() != Metadata)
			throw "metadata quote lost its nested typed wrappers";
		if (TypedBodyFingerprint.exactExpression(TypedSourceSyntax.expression(value)) != TypedBodyFingerprint.exactExpression(source))
			throw "metadata quote changed authored syntax";
		final revision = CompilerTypedTreeRevision.expression("metadata", value);
		for (variant in ['@:other("kept") @:nested 7', '@:probe("changed") @:nested 7']) {
			final altered = TypedBodyBuilder.buildExpression(EMacroExpr(HxParser.parseCompleteExprText(variant), []), HxPos.unknown(), null)
				.getExpressions()[0];
			if (CompilerTypedTreeRevision.expression("metadata", altered) == revision)
				throw "metadata change did not invalidate typed revision";
		}
		Sys.println("EXPRESSION_METADATA_QUOTE:PASS");
	}
}

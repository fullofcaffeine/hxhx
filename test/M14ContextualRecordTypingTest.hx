/** Check allocation field types separately from the source types of their children. */
class M14ContextualRecordTypingTest {
	static function typeSource(source:String):TypedModule {
		final resolved = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
		return TyperStage.typeResolvedModule(resolved, TyperIndex.build([resolved]));
	}

	/** Quoted keys outside the identifier grammar still evaluate and occupy storage.
		Quoting an ordinary name cannot evade field checks. */
	static function quotedKeys():Void {
		function check(body:String, accepted:Bool):Void {
			final source = 'typedef Address = {?zip:Int, ?city:String}
				class Main {
					static function post(place:Address) {}
					static function main() { $body }
				}';
			try {
				typeSource(source);
			} catch (error:TyperError) {
				if (accepted)
					throw error;
				return;
			}
			if (!accepted)
				throw "invalid quoted record key admitted in " + body;
		}
		check('var src = {city:"Lima", "route.number":77}; post(src); src = {city:"Quito"};', true);
		check('var a = {"road-a":1}; var b = {"road-b":2}; a = b;', true);
		check('post({"city":"Quito", "route.number":9});', true);
		check('post({"2nd":4, "if":true});', true);
		check('var row = {as:1, super:2};', true);
		check('post({as:9});', false);
		check('var bag:Dynamic<Int> = {"route.number":7};', true);
		check('var bag:Dynamic<Int> = {"route.number":"bad"};', false);
		for (key in "abstract dynamic enum extends extern implements interface macro operator overload override typedef".split(" "))
			check('post({"$key":1});', true);
		for (key in ["as", "super", "is"])
			check('post({"$key":9});', false);
		check('var place:Address = {"road-name":"Path"};', true);
		check('post({city:"Lima", "zone":77});', false);
		check('post({"city":true, "route.number":9});', false);
		check('var place:{street:String} = {"road-name":"Path"};', false);
		final typed = typeSource('class Main {
			static function next(n:Int):Int { Sys.println(n); return n; }
			static function main() { var a = {"route.number":next(1), city:next(2), "enum":next(3)}; Sys.println(a.city); }
		}');
		final literal = typed.getTypedClasses()[0].getFunctions()[1].getBody().getStatements()[0].getExpressions()[0];
		if (literal.getTexts().join(",") != "route.number,city,enum" || literal.getType().getAnonymousFieldNames().join(",") != "city")
			throw "runtime keys and structural fields were conflated";
		JsRuntimeFixture.assertRuntime(typed, "Main", "1\n2\n3\n2\n");
	}

	/** Each call through a cast record must instantiate the method's binder anew. */
	static function genericRecordMethod():Void {
		for (reference in ["63", '"incorrect"']) {
			final source = '
				typedef Routes = {function forward<R>(parcel:R):R;}
				class Road {
					public static function forward<A>(parcel:A):A return parcel;
				}
				class Main {
					static function verify<V>(actual:V, reference:V):Void {}
					static function main() {
						var channel:Routes = cast Road;
						verify(channel.forward(63), $reference);
						verify(channel.forward("express"), "express");
					}
				}';
			try {
				final typed = typeSource(source);
				if (reference != "63")
					throw "generic record method lost its result constraint";
				final results = [];
				for (owner in typed.getTypedClasses())
					for (fn in owner.getFunctions())
						if (fn.getDeclaration().getSignature().getName() == "main")
							for (stmt in fn.getBody().getStatements()) {
								final expr = stmt.getExpressions()[0];
								if (expr.getTag() == Call) {
									final argument = expr.getExpressions()[1];
									argument.assertArgumentBinding();
									results.push(argument.getType().getDisplay());
								}
							}
				if (results.join(",") != "Int,String")
					throw "unexpected generic method results " + results;
			} catch (error:TyperError) {
				if (reference == "63" || error.message.indexOf("No compatible method signature for verify") < 0)
					throw error;
			}
		}
	}

	static function main():Void {
		genericRecordMethod();
		quotedKeys();
		final typed = typeSource(sys.io.File.getContent("test/oracle/contextual_record_seed/Main.hx"));
		var literals = 0;
		var location = "";
		function expression(value:TypedExpr):Void {
			if (value.getTag() == Anonymous) {
				literals++;
				final names = value.getType().getAnonymousFieldNames();
				if (names.indexOf("absent") >= 0)
					throw "optional field absence became an allocated field";
				final index = names.indexOf("item");
				if (index >= 0) {
					final expected = location == "inferred" ? "primitive:Bool" : "dynamic";
					if (value.getType().getAnonymousFieldTypes()[index].getSemanticKey() != expected)
						throw "literal lost field context in " + location;
					final child = value.getExpressions()[0];
					if (!child.getType().isNullLiteral() && child.getType().getSemanticKey() != "primitive:Bool")
						throw "field context erased the authored child type in " + location;
				}
			}
			for (child in value.getExpressions())
				expression(child);
		}
		function statement(value:TypedStmt):Void {
			for (child in value.getExpressions())
				expression(child);
			for (child in value.getStatements())
				statement(child);
		}
		for (owner in typed.getTypedClasses())
			for (method in owner.getFunctions()) {
				location = HxFunctionDecl.getName(method.getSourceDeclaration());
				for (child in method.getBody().getStatements())
					statement(child);
			}
		if (literals != 9)
			throw "contextual record fixture lost a literal: " + literals;
		for (invalid in [
			"final value:{item:Int} = {item: true};",
			"final value:{item:Int} = {item: 1.2};",
			"final value:{item:Int} = {item: 1, extra: true};",
			"final value:{item:Int, other:String} = {item: 1};"
		]) {
			var rejected = false;
			try {
				typeSource("class Main { static function main():Void { " + invalid + " } }");
			} catch (_:TyperError) {
				rejected = true;
			}
			if (!rejected)
				throw "invalid contextual record was accepted: " + invalid;
		}
		typeSource("class Main { static function main():Void { final value:{amount:Float} = {amount: 2}; } }");
		Sys.println("CONTEXTUAL_RECORD_TYPING:PASS");
	}
}

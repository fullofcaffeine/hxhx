/** Enum defaults and constructor patterns retain their declared enum and shared payload constraints. */
class M14EnumParameterInferenceTest {
	/** Each callable shares one payload between its default, omitted results and later arguments. */
	static function enumDefaults():Void {
		final prefix = 'enum Cargo<P> { Vacant; Loaded(part:P); }
			class Main {
				static function select(piece = Vacant) return piece;
				static function pair<K>(left:K, right:K) return left == right;
				static function main() {
					var pick = function(piece = Vacant) return piece;
				';
		final checks = 'trace(pair(select(), Vacant)); trace(pair(Vacant, pick()));';
		final bind = 'var n:Cargo<Int> = select(); var s:Cargo<String> = pick();';
		final specialized = checks + bind + 'select(Loaded(17)); pick(Loaded("wire"));';
		final forms = [
			checks + 'pair(pick(), Vacant); pair(Vacant, select());',
			'select(Vacant); pick(Vacant);' + checks,
			specialized
		];
		final conflicts = [
			'pair(select(), 81);',
			'pair(pick(), true);',
			bind + 'select(Loaded("wire"));',
			bind + 'pick(Loaded(17));',
			bind + 'var other:Cargo<String> = select();',
			bind + 'var other:Cargo<Int> = pick();',
			'pair(select(), pick());' + bind,
			'var copy = select(); var fixed:Cargo<Int> = copy; select(Loaded("wire"));',
			'pick(Loaded(17)); var wrong:Cargo<String> = pick();'
		];
		for (tail in forms.concat(conflicts)) {
			final valid = forms.indexOf(tail) >= 0;
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(prefix + (valid ? tail : checks + tail) + '}}', "Main.hx"));
			final index = TyperIndex.build([module]);
			final typed = try {
				TyperStage.typeResolvedModule(module, index);
			} catch (error:TyperError) {
				final text = error.getMessage();
				if (valid || (text.indexOf("No compatible") < 0 && text.indexOf("not compatible") < 0 && text.indexOf("conflict") < 0))
					throw error;
				continue;
			}
			if (!valid)
				throw "enum default lost its payload constraint: " + tail;
			final owner = index.getByFullName("Main");
			final method = index.getMethodBodyResults().signature(owner.declarationForSignature(owner.staticMethod("select")));
			var closure:Null<TyType> = null;
			for (cls in typed.getTypedClasses())
				for (fn in cls.getFunctions())
					for (local in fn.getEnvironment().getLocals())
						if (local.getName() == "pick")
							closure = local.getType();
			final left = method.getReturnType();
			if (closure == null)
				throw "missing local callable";
			final right = closure.getFunctionReturn();
			if (left.hasUnknownComponent()
				|| right.hasUnknownComponent()
				|| left.getSemanticKey() != method.getArgs()[0].getSemanticKey()
				|| right.getSemanticKey() != closure.getFunctionArguments()[0].getSemanticKey()
				|| left.getSemanticKey() == right.getSemanticKey())
				throw "enum input and return identities were lost or shared between callables";
			if (tail == specialized) {
				if (left.getSemanticKey() != "nominal:Main.Cargo<primitive:Int>"
					|| right.getSemanticKey() != "nominal:Main.Cargo<primitive:String>")
					throw "later uses failed to specialize both signatures";
			} else if (!left.hasOpenMethodParameter() || !right.hasOpenMethodParameter())
				throw "comparison prematurely fixed an enum payload";
			JsRuntimeFixture.assertRuntime(typed, "Main", "true\ntrue\n");
		}
	}

	static function main():Void {
		enumDefaults();
		for (entry in [
			{name: "explicit", hint: ":Node", body: "return switch(node) { case Leaf(value): value; case Nest(child): read(child); };"},
			{name: "inferred", hint: "", body: "return switch(node) { case Leaf(value): value; case Nest(child): read(child); };"},
			{name: "statement", hint: "", body: "switch(node) { case Leaf(value): return value; case Nest(child): return read(child); }"},
			{name: "qualified", hint: "", body: "return switch(node) { case Node.Leaf(value): value; case Node.Nest(child): read(child); };"}
		]) {
			final root = ".tmp/enum_parameter_inference_" + entry.name;
			final source = "enum Node { Leaf(value:Int); Nest(child:Node); } class Main { static function read(node"
				+ entry.hint
				+ "):Int { "
				+ entry.body
				+ " } static function main():Void { if(read(Nest(Leaf(7))) != 7) throw 'wrong enum result'; } }";
			sys.FileSystem.createDirectory(root);
			sys.io.File.saveContent(root + "/Main.hx", source);
			final upstream = new sys.io.Process("node_modules/.bin/haxe", ["-cp", root, "-main", "Main", "--interp"]);
			final stdout = upstream.stdout.readAll().toString();
			final stderr = upstream.stderr.readAll().toString();
			final code = upstream.exitCode();
			upstream.close();
			if (code != 0 || stdout != "")
				throw "upstream enum parameter failed: " + stdout + stderr;
			final module = new ResolvedModule("Main", root + "/Main.hx", ParserStage.parse(source, root + "/Main.hx"));
			final index = TyperIndex.build([module]);
			final typed = TyperStage.typeResolvedModule(module, index);
			var found = false;
			for (cls in typed.getTypedClasses())
				for (fn in cls.getFunctions()) {
					if (HxFunctionDecl.getName(fn.getSourceDeclaration()) != "read")
						continue;
					found = true;
					if (fn.getEnvironment().getParams()[0].getType().getSemanticKey() != "nominal:Main.Node"
						|| index.getMethodBodyResults().signature(fn.getDeclaration()).getArgs()[0].getSemanticKey() != "nominal:Main.Node")
						throw "enum parameter was not published: " + entry.name;
					final sourceHint = HxFunctionArg.getTypeHint(HxFunctionDecl.getArgs(fn.getSourceDeclaration())[0]);
					if (entry.hint == "" && sourceHint != null && sourceHint != "")
						throw "enum inference changed the source annotation";
					final revision = CompilerTypedTreeRevision.functionBody(fn);
					typed.getBackendDeclaration();
					if (revision != CompilerTypedTreeRevision.functionBody(fn))
						throw "enum projection changed the typed body";
				}
			if (!found)
				throw "missing read declaration";
			JsRuntimeFixture.assertRuntime(typed, "Main", "");
			Sys.println("ENUM_PARAMETER_INFERENCE:PASS " + entry.name);
		}
	}
}

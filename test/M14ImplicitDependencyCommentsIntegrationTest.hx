/** Checks that documentation cannot add modules to either dependency discovery path. */
@:access(ResolverStage)
@:access(ModuleLoader)
class M14ImplicitDependencyCommentsIntegrationTest {
	static function check(label:String, actual:Array<String>, expected:String):Void {
		if (actual.join(",") != expected)
			throw label + ": expected " + expected + ", got " + actual.join(",");
	}

	static function main():Void {
		final source = [
			"// documentation.LineOnly",
			"/** documentation.BlockOnly */",
			"class Main { static function main() { real.Dependency.run(); } }"
		].join("\n");
		check("eager discovery", ResolverStage.implicitQualifiedTypeDeps(source), "real.Dependency");
		check("lazy discovery", ModuleLoader.implicitQualifiedTypeDeps(source), "real.Dependency");

		final separated = [
			"real /* comment */ . /* spanning",
			"lines */ Dependency.run();",
			"split/* boundary */name.NotJoined.run();",
			"@:build(macros.Excluded.build())"
		].join("\n");
		check("eager token boundaries", ResolverStage.implicitQualifiedTypeDeps(separated), "name.NotJoined,real.Dependency");
		check("lazy token boundaries", ModuleLoader.implicitQualifiedTypeDeps(separated), "name.NotJoined,real.Dependency");

		final samePackage = [
			"// new CommentConstructor(); CommentStatic.run();",
			"/* extends CommentBase implements CommentFace */",
			"@:build(SamePkgBuildMacro.build())",
			"@:genericBuild(app.SamePkgGenericBuildMacro.build())",
			"class Main extends /* gap */ Base implements Face {",
			"static function main() { new/* gap */ Nearby(); Static/* gap */.run(); } }"
		].join("\n");
		final decl = new HxParser("package app; class Main {}").parseModule();
		final quoted = [
			'if (target == "foreign.Library") return "new Phantom()";',
			"var label = 'unused.Type ${real.Factory.make(\"other.Hidden\")} $valid.Text';",
			"var escaped = '$${escaped.Dollar}';",
			"var pattern = ~/fake.Pattern/; actual.Module.run();"
		].join("\n");
		check("eager literal boundaries", ResolverStage.implicitQualifiedTypeDeps(quoted), "actual.Module,real.Factory");
		check("lazy literal boundaries", ModuleLoader.implicitQualifiedTypeDeps(quoted), "actual.Module,real.Factory");
		check("same-package literal boundaries", ResolverStage.implicitSamePackageDeps(quoted, "app.Main", decl), "Factory,Module,app.Factory,app.Module");
		check("same-package discovery", ResolverStage.implicitSamePackageDeps(samePackage, "app.Main", decl),
			"Base,Face,Nearby,Static,app.Base,app.Face,app.Nearby,app.Static");

		// Token-level metadata masking keeps same-line declarations and whitespace-separated
		// parenthesized expressions while excluding single-line, midline, and multiline metadata args.
		final sameLineMeta = [
			"@:keep class Child extends SamePkgBase {}",
			"@:genericBuild(MacroMod.build()) class GenChild extends SamePkgGenBase {}",
			"class Holder {",
			"	@:optional var m:haxe.ds.ObjectMap<String, Int>;",
			"	static function run() { @:privateAccess (SamePkgHelper.run()); }",
			"}",
			"@:build(",
			"	MultiMacro.build()",
			")",
			"class Multi extends RealAfterMulti {}",
			"class Prefix {} @:build(pkg.MidMacro.build()) class MidTarget extends RealAfterMid {}"
		].join("\n");
		check("same-line metadata same-package discovery", ResolverStage.implicitSamePackageDeps(sameLineMeta, "app.Main", decl),
			"RealAfterMid,RealAfterMulti,SamePkgBase,SamePkgGenBase,SamePkgHelper,app.RealAfterMid,app.RealAfterMulti,app.SamePkgBase,app.SamePkgGenBase,app.SamePkgHelper");
		check("same-line metadata qualified discovery", ResolverStage.implicitQualifiedTypeDeps(sameLineMeta), "haxe.ds.ObjectMap");
		check("same-line metadata lazy discovery", ModuleLoader.implicitQualifiedTypeDeps(sameLineMeta), "haxe.ds.ObjectMap");

		// Eval's regex substring offsets can disagree with matchedPos after Unicode.
		// Enough multibyte text makes a manual offset loop repeat the same match.
		final unicode = 'var text = "é😀é😀é😀é😀é😀é😀";\n';
		Sys.println("IMPLICIT_DEPENDENCY_UNICODE:BEGIN");
		check("Unicode same-package discovery", ResolverStage.implicitSamePackageDeps(unicode + samePackage + " new Later();", "app.Main", decl),
			"Base,Face,Later,Nearby,Static,app.Base,app.Face,app.Later,app.Nearby,app.Static");
		check("Unicode interfaces", ResolverStage.implicitSamePackageDeps(unicode + "class Child implements One, Two {}", "app.Main", decl),
			"One,Two,app.One,app.Two");
		check("Unicode eager discovery", ResolverStage.implicitQualifiedTypeDeps(unicode + "first.Dependency.run(); second.Later.run();"),
			"first.Dependency,second.Later");
		check("Unicode lazy discovery", ModuleLoader.implicitQualifiedTypeDeps(unicode + "first.Dependency.run(); second.Later.run();"),
			"first.Dependency,second.Later");
		final root = ".tmp/implicit-dependency-unicode";
		for (pack in ["one", "two"]) {
			sys.FileSystem.createDirectory(root + "/" + pack);
			sys.io.File.saveContent(root + "/" + pack + "/TestCase.hx", "");
			sys.io.File.saveContent(root + "/" + pack + "/Ignored.hx", "");
		}
		check("Unicode test package discovery",
			ResolverStage.implicitUtestAddCasesDeps(unicode + 'runner.addCases("one"); runner.addCases("two");', [root], new CompilerSourceProvider()),
			"one.TestCase,two.TestCase");

		final literals = "var a = \"https://example/\\\"/*text*/\"; var b = '/*text*/'; var c = ~/[/][*]text[*][/]/;";
		if (HxLexer.maskComments(literals) != literals)
			throw "Comment-looking string or regular-expression text changed";
		final comments = "a/*x\r\ny*/b//z\n";
		if (HxLexer.maskComments(comments) != "a   \r\n   b   \n")
			throw "Comment masking changed source length, newlines, or token boundaries";
		Sys.println("IMPLICIT_DEPENDENCY_COMMENTS:PASS");
	}
}

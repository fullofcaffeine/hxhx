enum Color {
	Red;
	Green;
}

private class Hidden {}

/**
	Types printed by `TypeText.typeString` (`Context.typeExpr`, then `TypeTools.toString`). Each line
	must be what haxe 4.3.7 prints (`expected.stdout`).

	Arguments whose root AST node does not yet own a start position (literals, binary ops, array
	literals, field access, object literals, `new`) are wrapped in parentheses so
	`MacroSyntaxExport.argument` has a root source position until `haxe_ocaml-9sj5p.2` lands.
**/
class Main {
	static function scale(value:Float, ?times:Int):Float {
		return times == null ? value : value * times;
	}

	static function main():Void {
		Sys.println(TypeText.typeString((null : Int)));
		Sys.println(TypeText.typeString(("text")));
		Sys.println(TypeText.typeString((1 < 2)));
		Sys.println(TypeText.typeString(([1.5, 2.5])));
		Sys.println(TypeText.typeString((null : Null<Int>)));
		Sys.println(TypeText.typeString((null : Array<Null<String>>)));
		Sys.println(TypeText.typeString((null : (Int, Int) -> Int)));
		Sys.println(TypeText.typeString((null : (a:Int, Int) -> Int)));
		Sys.println(TypeText.typeString((null : (a:Int) -> (Int->Int))));
		Sys.println(TypeText.typeString((null : Void->Void)));
		Sys.println(TypeText.typeString((null : Int->Void)));
		Sys.println(TypeText.typeString((null : (Int->Void)->Int)));
		Sys.println(TypeText.typeString((Main.scale)));
		Sys.println(TypeText.typeString((Math.max)));
		Sys.println(TypeText.typeString(({x: 1, y: "a"})));
		Sys.println(TypeText.typeString((null : {})));
		Sys.println(TypeText.typeString((Color.Red)));
		Sys.println(TypeText.typeString((null : haxe.ds.StringMap<Int>)));
		Sys.println(TypeText.typeString((new haxe.Exception("x"))));
		Sys.println(TypeText.typeString((null : Dynamic)));
		Sys.println(TypeText.typeString((null : Hidden)));
		Sys.println(TypeText.typeString((new pack.Thing())));
		Sys.println(TypeText.typeString(([])));
		Sys.println(TypeText.typeString((null : Map<String, Int>)));
		Sys.println(TypeText.typeString((null : (?a:String) -> Void)));
	}
}

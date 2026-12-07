import haxe.macro.Context;

/**
	Upstream's parsed form of macro quotations (haxe_ocaml-09i7i): text with `macro e` given to
	Context.parseInlineString comes back as the syntax that builds the quoted `Expr`, printed here.
	M14MacroQuotationExportTest compares hxhx's export with expected.txt, position numbers aside.
**/
class Probe {
	public static final CASES = [
		"macro 1",
		"macro \"text\"",
		"macro foo(1, \"a\")",
		"macro a.b",
		"macro $v{x}",
		"macro $i{name}",
		"macro $e{e}",
		"macro macro 1",
		"macro { var a = 1; a; }",
		"macro [1, 2]",
		"macro new String(\"s\")",
		"macro [$a{xs}]",
		"macro f($a{xs})",
		"macro $a{xs}",
		"macro $b{es}",
		"macro $p{parts}",
		"macro $p{parts}.foo",
		"macro $p{parts}(1)",
		"macro @:pos(p) $p{parts}",
		"macro new pack.Mod.Sub()",
		"macro untyped 1",
		"macro if (c) a",
		"macro if (c) a else b",
		"macro o.$field",
		"macro new $tp()",
		"macro new $tp<Int>()",
		"macro new $tp<Int, String>(1)",
		"macro @:pos(p) 1",
		"macro @:pos(p) $v{x}",
		"macro function(x:Int) return x",
		"macro function(x:Int = 1) return x",
		"macro function(?x:Int) return x",
		"macro function<T>(x:T) return x",
		"macro function<T:String>(x:T) return x",
		"macro @myMeta 1",
		"macro @:meta null",
		"macro @myMeta(1, \"a\") x",
		"macro $v{(s:String)}",
		"macro $v{(i:Int)}",
		"macro $v{(f:Float)}",
		"macro $v{123i64}",
		"macro var $vname = $e",
		"macro final $vname = 1",
		"macro var $a = 1, $b:Int = 2",
		"macro var $vname:Int",
		"macro { var $vname = $e; }",
		"macro @:pos(p) var $vname = $e",
		"macro [for (x in xs) x * 2]",
		"macro [for (x in xs) if (x > 0) x * 2]",
		"macro [for (i in 0...3) for (j in 0...2) i + j]",
		"macro [for (k => v in m) k => v]",
		"macro [while (c) next()]",
		"macro switch (x) { case A(v): v; case _ if (ok): 0; default: 1; }",
		"macro switch (x) { case _.length => 0: 1; case f(_) => A(v): v; }",
		"macro switch (x) { case f($v{k}) => 0: 1; }",
		"macro switch (x) { case $e{fn}(_) => 0: 1; }",
		"macro switch (x) { case $fn(_) => 0: 1; }",
		"macro switch (x) { case (_ : Int) => 0: 1; }",
		"macro switch (x) { case (f(_)) => 0: 1; }",
		"macro switch (x) { case (a(_) => 1) | (b(_) => 2): 0; }",
		"macro switch (x) { case (_ + 1) * 2 => 0: 1; }",
		"macro switch (x) { case -(a + b) => 0: 1; }",
		"macro switch (x) { case ~/a\\/b/i.match(_) => true: 1; }",
		"macro switch (x) { case x = f(_) => 2: 0; }",
		"macro switch (x) { case (a => b) => c: 0; }"
	];

	static function main() {
		final pos = Context.makePosition({min: 0, max: 0, file: "Probe.txt"});
		for (code in CASES)
			Sys.println(code + "\n  => " + new haxe.macro.Printer().printExpr(Context.parseInlineString(code, pos)));
	}
}

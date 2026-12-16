enum NodeKind {
	TypePath(name:String, args:Array<String>);
	Optional(inner:SyntaxNode);
}

class SyntaxNode {
	public final kind:NodeKind;
	public final start:Int;
	public final end:Int;

	public function new(kind:NodeKind, start:Int, end:Int) {
		this.kind = kind;
		this.start = start;
		this.end = end;
	}
}

class MiniParser {
	var end:Int = 0;

	public function new() {}

	function parseArgs():Array<String> {
		end = 11;
		return ["T"];
	}

	function parseInner():SyntaxNode {
		final start = end;
		end = 8;
		return new SyntaxNode(TypePath("Iterator", parseArgs()), start, end);
	}

	public function parseOptional():SyntaxNode {
		final start = end;
		return new SyntaxNode(Optional(parseInner()), start, end);
	}

	public function formatSpan(label:String, spanEnd:Int):String {
		return label + ":" + spanEnd;
	}

	public function testInstanceOrder():String {
		end = 2;
		return formatSpan(advanceAndLabel(), end);
	}

	function advanceAndLabel():String {
		end = 9;
		return "ok";
	}
}

class Pair {
	public final a:Int;
	public final b:Int;

	public function new(a:Int, b:Int) {
		this.a = a;
		this.b = b;
	}
}

class ChildNode extends SyntaxNode {
	var cursor:Int = 3;

	function readArgs():Array<String> {
		cursor = 14;
		return ["K", "V"];
	}

	public function new() {
		super(TypePath("Map", readArgs()), 3, cursor);
	}
}

class Main {
	static function staticPair(first:Int, second:Int):String {
		return first + "," + second;
	}

	static function main() {
		final parser = new MiniParser();
		final node = parser.parseOptional();
		switch (node.kind) {
			case Optional(inner):
				Sys.println("ctor_inner=" + inner.start + ".." + inner.end);
			case _:
				Sys.println("ctor_inner=unexpected");
		}
		Sys.println("ctor_outer=" + node.start + ".." + node.end);
		Sys.println("instance=" + parser.testInstanceOrder());

		var x = 1;
		function bumpX():Int {
			x = 2;
			return x;
		}
		final p = new Pair(x, bumpX());
		Sys.println("local_mut=" + p.a + "," + p.b);

		var y = 10;
		function bumpY():Int {
			y = 20;
			return y;
		}
		Sys.println("static=" + staticPair(y, bumpY()));

		final child = new ChildNode();
		Sys.println("super_ctor=" + child.start + ".." + child.end);
	}
}

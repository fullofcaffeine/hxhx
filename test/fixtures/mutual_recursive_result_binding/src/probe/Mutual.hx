package probe;

import haxe.ds.List;

enum Node {
	Leaf(name:String);
	Wrap(child:Node);
	Group(items:List<Node>);
}

/**
	Exercises Haxe 4.3.7's active-method result binding under mutual recursion.
	When `A` calls `B` before `A`'s first return and `B` uses `A()` at a non-nullable `Node`
	destination, `A`'s return monomorph binds to `Node` so `A`'s later `return l.first()`
	(`Null<Node>`) unifies into `Node` instead of widening to `Null<Node>`.
**/
class Mutual {
	var root:Node;

	public function new() {
		root = viaCallerA(false);
	}

	function viaCallerA(stop:Bool) {
		var l = new List();
		l.add(viaCallerB(stop));
		if (l.length == 1)
			return l.first();
		return Group(l);
	}

	function viaCallerB(stop:Bool) {
		if (stop)
			return Leaf("end");
		var sub = new List();
		sub.add(viaCallerA(true));
		return Group(sub);
	}

	public static function directA(stop:Bool) {
		var l = new List();
		l.add(directB(stop));
		if (l.length == 1)
			return l.first();
		return Group(l);
	}

	public static function directB(stop:Bool) {
		if (stop)
			return Leaf("direct");
		return Wrap(directA(true));
	}

	public static function triA(stop:Bool) {
		var l = new List();
		l.add(triB(stop));
		if (l.length == 1)
			return l.first();
		return Group(l);
	}

	public static function triB(stop:Bool) {
		return triC(stop);
	}

	public static function triC(stop:Bool) {
		if (stop)
			return Leaf("tri");
		return Wrap(triA(true));
	}

	public static function revB(stop:Bool) {
		if (stop)
			return Leaf("rev");
		return Wrap(revA(true));
	}

	public static function revA(stop:Bool) {
		var l = new List();
		l.add(revB(stop));
		if (l.length == 1)
			return l.first();
		return Group(l);
	}

	public static function earlyReturnA(stop:Bool) {
		var l = new List();
		if (stop)
			return l.first();
		l.add(earlyReturnB(stop));
		return Group(l);
	}

	public static function earlyReturnB(stop:Bool) {
		if (stop)
			return Leaf("early");
		return Wrap(earlyReturnA(true));
	}

	public static function nonRecursive(l:List<Node>) {
		if (l.length == 1)
			return l.first();
		return Group(l);
	}

	public static function describe(n:Null<Node>):String {
		if (n == null)
			return "null";
		return switch (n) {
			case Leaf(name): name;
			case Wrap(child): "W(" + describe(child) + ")";
			case Group(items):
				var parts = [];
				for (item in items)
					parts.push(describe(item));
				"G[" + parts.join(",") + "]";
		};
	}

	public static function main():Void {
		final m = new Mutual();
		Sys.println(describe(m.root));
		Sys.println(describe(directA(false)));
		Sys.println(describe(triA(false)));
		Sys.println(describe(revA(false)));
		Sys.println(describe(earlyReturnA(true)));
		final list = new List<Node>();
		list.add(Leaf("one"));
		Sys.println(describe(nonRecursive(list)));
	}
}

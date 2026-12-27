class Ancestor {
	public var inherited:Bool;

	public static var shared:Int;

	public function label():String
		return "ancestor";
}

class Middle extends Ancestor {}

class Subject<T> extends Middle {
	public var value:T;

	public static var local:Float;
	public static var count = 3;

	public function new() {}

	public override function label():String
		return "subject";

	public function inferred()
		return value;
}

typedef Fields<T> = {
	var z:T;
	var a:String;
	var m:Array<T>;
}

typedef Pair<L, R> = {first:L, second:R};
typedef Alias = Subject<String>;

enum Choice<L, R> {
	Left(l:L);
	Right(r:R);
}

abstract SampleAbs(Int) {
	public static inline var ZERO = 0;
}

typedef BaseFields<T> = {
	var a:T;
}

typedef ExtendedFields<T> = {
	> BaseFields<T>,
	var z:String;
	var y:Bool;
}

/** Exercise insertion orders with a different root and a taller right subtree. */
typedef SortedFields<T> = {
	var a:T;
	var b:Bool;
	var c:Float;
	var d:String;
	var e:Array<T>;
	var f:Array<String>;
}

typedef MixedFields<T> = {
	var z:T;
	var y:Bool;
	var w:Float;
	var x:String;
	var a:Array<T>;
	var b:Array<String>;
}

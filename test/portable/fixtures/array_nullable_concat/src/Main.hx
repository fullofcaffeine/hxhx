private typedef IntArr = Array<Int>;
private typedef NullIntArr = Null<Array<Int>>;

private class Box {
	public final value:Int;

	public function new(value:Int) {
		this.value = value;
	}

	public function toString():String {
		return 'Box($value)';
	}
}

private enum Color {
	Red;
	Rgb(r:Int);
}

/**
	Checks `Array.concat` and sibling standard `Array` operations when the
	receiver or argument is typed as `Null<Array<T>>`, an optional `?xs:Array<T>`,
	or a typedef alias over `Array<T>` / `Null<Array<T>>`.
**/
class Main {
	static function concatOptInt(a:Array<Int>, ?b:Array<Int>):Array<Int> {
		return a.concat(b);
	}

	static function concatOptRecv(?a:Array<Int>, b:Array<Int>):Array<Int> {
		return a.concat(b);
	}

	static function concatBothOpt(?a:Array<Int>, ?b:Array<Int>):Array<Int> {
		return a.concat(b);
	}

	static function concatAliases(a:Array<Int>, b:IntArr, c:NullIntArr, ?d:IntArr):Array<Int> {
		return a.concat(b).concat(c).concat(d);
	}

	static function concatOptNullInt(a:Array<Null<Int>>, ?b:Array<Null<Int>>):Array<Null<Int>> {
		return a.concat(b);
	}

	static function concatOptFloat(a:Array<Float>, ?b:Array<Float>):Array<Float> {
		return a.concat(b);
	}

	static function concatOptBool(a:Array<Bool>, ?b:Array<Bool>):Array<Bool> {
		return a.concat(b);
	}

	static function concatOptString(a:Array<String>, ?b:Array<String>):Array<String> {
		return a.concat(b);
	}

	static function concatNullStringMix(a:Array<Null<String>>, ?b:Array<String>):Array<Null<String>> {
		return a.concat(b);
	}

	static function concatStringWithNullElements(a:Array<String>, ?b:Array<Null<String>>):Array<String> {
		return a.concat(b);
	}

	static function concatOptBox(a:Array<Box>, ?b:Array<Box>):Array<Box> {
		return a.concat(b);
	}

	static function concatOptEnum(a:Array<Color>, ?b:Array<Color>):Array<Color> {
		return a.concat(b);
	}

	static function concatOptGeneric<T>(a:Array<T>, ?b:Array<T>):Array<T> {
		return a.concat(b);
	}

	static function siblingOpsOnNullableReceiver(?xs:Array<Int>):String {
		final copied = xs.copy();
		copied.push(4);
		copied.unshift(0);
		copied.insert(1, 9);
		final removed = copied.remove(9);
		final hasFour = copied.contains(4);
		final idx = copied.indexOf(2);
		final lastIdx = copied.lastIndexOf(2);
		final popped = copied.pop();
		final shifted = copied.shift();
		final sliced = copied.slice(0, 2);
		final spliced = copied.splice(1, 1);
		copied.reverse();
		copied.sort((a, b) -> a - b);
		final mapped = copied.map(v -> v * 10);
		final filtered = mapped.filter(v -> v >= 20);
		copied.resize(1);
		return
			'rm=$removed,has=$hasFour,idx=$idx/$lastIdx,pop=$popped,shift=$shifted,slice=${sliced.join(",")},splice=${spliced.join(",")},map=${mapped.join(",")},flt=${filtered.join(",")},resz=${copied.length}';
	}

	static function main():Void {
		final rInt:Null<Array<Int>> = concatOptInt([1, 2], [3, 4]);
		final rAlias:IntArr = concatAliases([1], [2], [3], [4]);
		Sys.println("int=" + rInt.join(","));
		Sys.println("recv=" + concatOptRecv([1, 2], [3, 4]).join(","));
		Sys.println("both=" + concatBothOpt([5], [6]).join(","));
		Sys.println("alias=" + rAlias.join(","));
		Sys.println("nint=" + concatOptNullInt([1, null], [null, 2]).map(v -> Std.string(v)).join(","));
		Sys.println("float=" + concatOptFloat([1.5], [2.5]).join(","));
		Sys.println("bool=" + concatOptBool([true], [false]).join(","));
		Sys.println("str=" + concatOptString(["a"], ["b"]).join(","));
		Sys.println("nstr=" + concatNullStringMix([null, "x"], ["y"]).map(s -> Std.string(s)).join(","));
		Sys.println("strn=" + concatStringWithNullElements(["a"], ["b"]).join(","));
		Sys.println("box=" + concatOptBox([new Box(1)], [new Box(2)]).map(b -> b.toString()).join(","));
		Sys.println("enum=" + concatOptEnum([Red], [Rgb(7)]).map(c -> Std.string(c)).join(","));
		Sys.println("gen=" + concatOptGeneric([10], [20]).join(","));
		Sys.println("siblings=" + siblingOpsOnNullableReceiver([1, 2, 3, 2]));
	}
}

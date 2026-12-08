import haxe.Constraints.IMap;

enum Color {
	Red;
	Blue;
	Rgb(r:Int, g:Int, b:Int);
	Tagged(inner:Color, label:String);
}

enum OtherEnum {
	Alpha;
}

class KeyObj {
	public final id:String;

	public function new(id:String) {
		this.id = id;
	}
}

class Box<T> {
	public final value:T;

	public function new(value:T) {
		this.value = value;
	}

	public function map<U>(f:T->U):Box<U> {
		return new Box<U>(f(value));
	}
}

class CustomColorIterator {
	final items:Array<Color>;
	var idx:Int = 0;

	public function new(items:Array<Color>) {
		this.items = items;
	}

	public function hasNext():Bool {
		return idx < items.length;
	}

	public function next():Color {
		return items[idx++];
	}
}

class CustomBoolIterator {
	final items:Array<Bool>;
	var idx:Int = 0;

	public function new(items:Array<Bool>) {
		this.items = items;
	}

	public function hasNext():Bool {
		return idx < items.length;
	}

	public function next():Bool {
		return items[idx++];
	}
}

class Main {
	static function describeColor(c:Color):String {
		return switch (c) {
			case Red: "red";
			case Blue: "blue";
			case Rgb(r, g, b): 'rgb($r,$g,$b)';
			case Tagged(inner, label): 'tagged(${describeColor(inner)},$label)';
		};
	}

	static function describeMaybeColor(c:Null<Color>):String {
		return c == null ? "none" : describeColor(c);
	}

	static function describeMaybeBool(b:Null<Bool>):String {
		return b == null ? "null" : (b ? "T" : "F");
	}

	static function project<T>(xs:Array<T>, fallback:T):Array<T> {
		final out:Array<T> = [];
		out.push(xs.length > 0 ? xs[0] : fallback);
		out.push(fallback);
		return out;
	}

	static function appendOne<T>(xs:Array<T>, v:T):Void {
		xs.push(v);
	}

	static function setAt<T>(xs:Array<T>, i:Int, v:T):T {
		return xs[i] = v;
	}

	static function makePair<T>(a:T, b:T):Array<T> {
		return [a, b];
	}

	static function showFirst<T>(xs:Array<T>):String {
		return Std.string(xs[0]);
	}

	static function putGeneric<V>(m:Map<String, V>, k:String, v:V):Void {
		m.set(k, v);
	}

	static function getGeneric<V>(m:Map<String, V>, k:String):Null<V> {
		return m.get(k);
	}

	static function showMapVal<V>(m:Map<String, V>, k:String):String {
		return Std.string(m.get(k));
	}

	static function apply<T, U>(x:T, f:T->U):U {
		return f(x);
	}

	static function applyOpt<T, U>(x:T, ?f:T->U, fallback:U):U {
		return f == null ? fallback : f(x);
	}

	static function forEach<T>(xs:Array<T>, f:T->Void):Void {
		for (x in xs)
			f(x);
	}

	static function wrapApply<A>(a:A):Array<A> {
		return apply(a, (x:A) -> [x]);
	}

	static function isEven(n:Int):Bool {
		return (n % 2) == 0;
	}

	static function colorOrder(c:Color):Int {
		return switch (c) {
			case Red: 1;
			case Blue: 2;
			case Rgb(r, _, _): 10 + r;
			case Tagged(_, _): 100;
		};
	}

	static function main() {
		// 1. Generic projection on concrete Enum / Bool / Null<Bool> / Null<Enum> / Int / String arrays
		final projectedColors = project([Color.Red], Color.Rgb(1, 2, 3));
		Sys.println("proj_color_0=" + describeColor(projectedColors[0]));
		Sys.println("proj_color_1=" + describeColor(projectedColors[1]));
		final projectedNested = project([Color.Tagged(Color.Rgb(4, 5, 6), "ok")], Color.Blue);
		Sys.println("proj_nested_0=" + describeColor(projectedNested[0]));
		Sys.println("proj_nested_1=" + describeColor(projectedNested[1]));
		final projectedBools = project([true], false);
		Sys.println("proj_bool=" + projectedBools[0] + "," + projectedBools[1]);
		final projectedNullBools = project(([true, null] : Array<Null<Bool>>), (null : Null<Bool>));
		Sys.println("proj_null_bool=" + describeMaybeBool(projectedNullBools[0]) + "," + describeMaybeBool(projectedNullBools[1]));
		final projectedNullColors = project(([Color.Rgb(9, 8, 7), null] : Array<Null<Color>>), (null : Null<Color>));
		Sys.println("proj_null_color=" + describeMaybeColor(projectedNullColors[0]) + "," + describeMaybeColor(projectedNullColors[1]));
		final projectedInts = project([10], 20);
		Sys.println("proj_int=" + projectedInts[0] + "," + projectedInts[1]);

		// 2. Generic mutation & creation observed concretely + generic Std.string(xs[0]) + Dynamic Std.string(arr)
		final mutColors:Array<Color> = [Color.Red];
		appendOne(mutColors, Color.Rgb(2, 3, 4));
		final prevSetColor = setAt(mutColors, 0, Color.Blue);
		Sys.println("mut_color=" + describeColor(prevSetColor) + "|" + describeColor(mutColors[0]) + "|" + describeColor(mutColors[1]));
		final pairBool = makePair(true, false);
		Sys.println("pair_bool=" + pairBool[0] + "," + pairBool[1] + " show=" + showFirst(pairBool));
		final pairColor = makePair(Color.Red, Color.Rgb(7, 8, 9));
		Sys.println("pair_color=" + describeColor(pairColor[0]) + "," + describeColor(pairColor[1]) + " show=" + showFirst(pairColor));
		final dynColors:Dynamic = [Color.Red, Color.Rgb(1, 2, 3)];
		final dynBools:Dynamic = [true, false];
		final dynNullBools:Dynamic = ([true, null, false] : Array<Null<Bool>>);
		Sys.println("dyn_arr_color=" + Std.string(dynColors));
		Sys.println("dyn_arr_bool=" + Std.string(dynBools));
		Sys.println("dyn_arr_null_bool=" + Std.string(dynNullBools));

		// 3. Concrete Array operations on Color / Null<Color> / Bool / Null<Bool>
		final rgb = Color.Rgb(1, 2, 3);
		final rgb2 = Color.Rgb(1, 2, 3);
		final colors:Array<Color> = [Color.Red, rgb];
		final assignedColor:Color = (colors[0] = Color.Blue);
		Sys.println("arr_assign_color=" + describeColor(assignedColor) + "|" + describeColor(colors[0]));
		colors.unshift(Color.Red);
		colors.insert(1, Color.Blue);
		Sys.println("arr_contains_const="
			+ colors.contains(Color.Red)
			+ " same_ref="
			+ colors.contains(rgb)
			+ " diff_ref="
			+ colors.contains(rgb2));
		Sys.println("arr_indexOf_same=" + colors.indexOf(rgb) + " diff=" + colors.indexOf(rgb2) + " last=" + colors.lastIndexOf(Color.Blue));
		final poppedColor = colors.pop();
		final shiftedColor = colors.shift();
		Sys.println("arr_pop_shift_color=" + describeMaybeColor(poppedColor) + "|" + describeMaybeColor(shiftedColor) + "|empty="
			+ describeMaybeColor(([] : Array<Color>).pop()));
		final remArr = [Color.Red, rgb, Color.Blue];
		Sys.println("arr_remove_same=" + remArr.remove(rgb) + " len=" + remArr.length + " join=" + remArr.join("|"));
		final sortedColors = [Color.Rgb(5, 0, 0), Color.Blue, Color.Red];
		sortedColors.sort((a, b) -> colorOrder(a) - colorOrder(b));
		Sys.println("arr_sort_color=" + sortedColors.map(describeColor).join(","));
		final filteredColors = [Color.Red, Color.Rgb(2, 3, 4), Color.Blue].filter(c -> switch (c) {
			case Rgb(_, _, _): true;
			case _: false;
		});
		Sys.println("arr_filter_color=" + filteredColors.map(describeColor).join(","));

		final bools:Array<Bool> = [true, false];
		final assignedBool:Bool = (bools[1] = true);
		Sys.println("arr_assign_bool=" + assignedBool + "|" + bools[1]);
		bools.push(false);
		Sys.println("arr_bool_ops=" + bools.contains(false) + "," + bools.indexOf(false) + "," + bools.join("/") + "," + bools.toString());
		final poppedBool = bools.pop();
		final emptyBoolPop = ([] : Array<Bool>).pop();
		Sys.println("arr_bool_pop=" + describeMaybeBool(poppedBool) + "|" + describeMaybeBool(emptyBoolPop));
		final boolsMapped = [1, 2, 3, 4].map(n -> (n % 2) == 0);
		final intsFromBools = boolsMapped.map(b -> b ? 1 : 0);
		final filteredBools = boolsMapped.filter(b -> b);
		final sortedBools = [true, false, true, false];
		sortedBools.sort((a, b) -> (a == b) ? 0 : (a ? 1 : -1));
		Sys.println("arr_bool_hof="
			+ boolsMapped.join(",")
			+ "|"
			+ intsFromBools.join(",")
			+ "|"
			+ filteredBools.length
			+ "|"
			+ sortedBools.join(","));

		final nullBools:Array<Null<Bool>> = [true, null, false];
		nullBools.push(null);
		final nbPop = nullBools.pop();
		final nbShift = nullBools.shift();
		Sys.println("arr_null_bool=" + describeMaybeBool(nbShift) + "|" + describeMaybeBool(nullBools[0]) + "|" + describeMaybeBool(nullBools[1]) + "|"
			+ describeMaybeBool(nbPop) + "|str=" + nullBools.join(","));

		// 4. Iterators: concrete ArrayIterator, structural Iterator<T>, captured next, Iterable<T>, custom Iterator
		final iterOut:Array<String> = [];
		final sitColor:Iterator<Color> = [Color.Red, Color.Rgb(3, 4, 5)].iterator();
		final nextColorFn = sitColor.next;
		while (sitColor.hasNext())
			iterOut.push(describeColor(nextColorFn()));
		final itbColor:Iterable<Color> = [Color.Blue, Color.Red];
		for (c in itbColor)
			iterOut.push(describeColor(c));
		final customColorIt:Iterator<Color> = new CustomColorIterator([Color.Red, Color.Rgb(6, 7, 8)]);
		while (customColorIt.hasNext())
			iterOut.push(describeColor(customColorIt.next()));
		final customBoolIt:Iterator<Bool> = new CustomBoolIterator([true, false]);
		final customBoolOut:Array<String> = [];
		while (customBoolIt.hasNext())
			customBoolOut.push(customBoolIt.next() ? "T" : "F");
		Sys.println("iter_color=" + iterOut.join(",") + " custom_bool=" + customBoolOut.join(","));

		// 5. Lambda operations on concrete Array<Color>, Array<Bool>, Array<Null<Bool>>, Map<String, Color>
		Sys.println("lambda_has_color=" + Lambda.has([Color.Red, rgb], Color.Red) + "," + Lambda.has([Color.Red, rgb], rgb) + ","
			+ Lambda.has([Color.Red, rgb], rgb2) + "," + Lambda.has([Color.Red], Color.Blue));
		Sys.println("lambda_has_bool=" + Lambda.has([true], true) + "," + Lambda.has([true], false) + ","
			+ Lambda.has(([true, null] : Array<Null<Bool>>), true) + "," + Lambda.has(([true, null] : Array<Null<Bool>>), null));
		final lMapColorToBool = Lambda.map([Color.Red, Color.Blue, Color.Red], (c:Color) -> c == Color.Red);
		Sys.println("lambda_map_c2b=" + lMapColorToBool.join(","));
		final lFoldBool = Lambda.fold([true, false, true], (b:Bool, acc:Int) -> acc + (b ? 1 : 0), 0);
		Sys.println("lambda_fold_bool=" + lFoldBool);
		final lFilterColor = Lambda.filter([Color.Red, Color.Rgb(9, 9, 9), Color.Blue], (c:Color) -> c != Color.Blue);
		Sys.println("lambda_filter_color=" + lFilterColor.map(describeColor).join(","));

		// 6. Maps & IMap on Bool, Null<Bool>, Color, Null<Color>, IntMap, ObjectMap + generic Map helpers
		final mColor:Map<String, Color> = new Map();
		mColor.set("a", Color.Red);
		putGeneric(mColor, "b", Color.Rgb(1, 2, 3));
		Sys.println("map_color_get=" + describeMaybeColor(mColor.get("a")) + "|" + describeMaybeColor(mColor.get("b")) + "|"
			+ describeMaybeColor(mColor.get("missing")) + "|gen=" + describeMaybeColor(getGeneric(mColor, "b")) + "|show=" + showMapVal(mColor, "a"));
		final mColorPairs:Array<String> = [];
		for (k => v in mColor)
			mColorPairs.push(k + ":" + describeColor(v));
		mColorPairs.sort(Reflect.compare);
		Sys.println("map_color_kv=" + mColorPairs.join(","));
		final mColorVals:Array<String> = [];
		for (v in mColor)
			mColorVals.push(describeColor(v));
		mColorVals.sort(Reflect.compare);
		Sys.println("map_color_vals=" + mColorVals.join(",") + "|has=" + Lambda.has({iterator: () -> mColor.iterator()}, Color.Red));

		final mBool:Map<String, Bool> = new Map();
		mBool.set("t", true);
		putGeneric(mBool, "f", false);
		Sys.println("map_bool_get=" + describeMaybeBool(mBool.get("t")) + "|" + describeMaybeBool(mBool.get("f")) + "|"
			+ describeMaybeBool(mBool.get("missing")) + "|show=" + showMapVal(mBool, "f"));
		final mBoolPairs:Array<String> = [];
		for (k => v in mBool)
			mBoolPairs.push(k + ":" + (v ? "T" : "F"));
		mBoolPairs.sort(Reflect.compare);
		Sys.println("map_bool_kv=" + mBoolPairs.join(","));

		final mNullBool:Map<String, Null<Bool>> = new Map();
		mNullBool.set("t", true);
		mNullBool.set("n", null);
		putGeneric(mNullBool, "f", false);
		Sys.println("map_null_bool=" + describeMaybeBool(mNullBool.get("t")) + "|" + describeMaybeBool(mNullBool.get("n")) + "|"
			+ describeMaybeBool(mNullBool.get("f")) + "|" + describeMaybeBool(mNullBool.get("missing")));

		final imBool:IMap<String, Bool> = mBool;
		imBool.set("t2", true);
		imBool.set("f2", false);
		Sys.println("imap_bool=" + describeMaybeBool(imBool.get("t2")) + "|" + describeMaybeBool(imBool.get("f2")) + "|"
			+ describeMaybeBool(imBool.get("missing")) + "|" + describeMaybeBool(mBool.get("f2")));
		final singleBoolMap:Map<String, Bool> = ["only" => false];
		final singleBoolIMap:IMap<String, Bool> = singleBoolMap;
		Sys.println("imap_bool_str=" + singleBoolIMap.toString());

		final imColor:IMap<String, Color> = mColor;
		imColor.set("c", Color.Blue);
		Sys.println("imap_color=" + describeMaybeColor(imColor.get("c")) + "|" + describeMaybeColor(imColor.get("b")) + "|"
			+ describeMaybeColor(imColor.get("missing")));
		final singleColorMap:Map<String, Color> = ["only" => Color.Rgb(2, 4, 6)];
		final singleColorIMap:IMap<String, Color> = singleColorMap;
		Sys.println("imap_color_str=" + singleColorIMap.toString());

		final intColorMap:Map<Int, Color> = [1 => Color.Red, 2 => Color.Rgb(5, 6, 7)];
		Sys.println("int_map_color=" + describeMaybeColor(intColorMap.get(1)) + "|" + describeMaybeColor(intColorMap.get(2)) + "|"
			+ describeMaybeColor(intColorMap.get(3)));
		final k1 = new KeyObj("k1");
		final objColorMap:Map<KeyObj, Color> = [k1 => Color.Rgb(8, 9, 10)];
		Sys.println("obj_map_color=" + describeMaybeColor(objColorMap.get(k1)));

		// 7. Generic callbacks (TFun -> TFun) across Bool / Null<Bool> / Color / Null<Color> / Int / Array<T> / Void / nullable / nested
		Sys.println("apply_bool=" + apply(false, (b:Bool) -> b ? "YES" : "NO") + "," + apply(true, (b:Bool) -> b ? "YES" : "NO"));
		Sys.println("apply_color=" + apply(Color.Rgb(4, 5, 6), describeColor) + "," + apply(Color.Red, describeColor));
		Sys.println("apply_static_i2b=" + apply(4, isEven) + "," + apply(5, isEven));
		Sys.println("apply_i2c=" + describeColor(apply(7, (n:Int) -> Color.Rgb(n, n + 1, n + 2))));
		Sys.println("apply_null_bool="
			+ describeMaybeBool(apply((null : Null<Bool>), (b:Null<Bool>) -> b == null ? true : !b))
			+ ","
			+ describeMaybeBool(apply((true : Null<Bool>), (b:Null<Bool>) -> b == null ? null : !b)));
		Sys.println("apply_null_color=" + describeMaybeColor(apply((null : Null<Color>), (c:Null<Color>) -> c == null ? Color.Blue : c)));
		Sys.println("apply_arr_color=" + apply([Color.Red, Color.Blue], (cs:Array<Color>) -> cs.length));
		final optNullFn:Null<Bool->String> = null;
		final optPresentFn:Null<Bool->String> = (b:Bool) -> b ? "P_T" : "P_F";
		Sys.println("apply_opt=" + applyOpt(true, null, "FALLBACK") + "," + applyOpt(true, optNullFn, "FALLBACK2") + ","
			+ applyOpt(false, optPresentFn, "FALLBACK3"));
		var voidCount = 0;
		forEach([Color.Red, Color.Rgb(1, 1, 1)], (c:Color) -> {
			voidCount += colorOrder(c);
		});
		Sys.println("foreach_color=" + voidCount);
		final wrappedArr = wrapApply(Color.Rgb(3, 2, 1));
		Sys.println("wrap_apply=" + describeColor(wrappedArr[0]));
		final boxed = new Box<Bool>(false).map((b:Bool) -> b ? Color.Red : Color.Rgb(9, 1, 2)).map(describeColor);
		Sys.println("box_map=" + boxed.value);

		// 8. Dynamic enum identity (same ref vs different ref vs different enum)
		Sys.println("dyn_eq_same_ref=" + ((rgb : Dynamic) == (rgb : Dynamic)) + " diff_ref=" + ((rgb : Dynamic) == (rgb2 : Dynamic)) + " other_enum="
			+ ((Color.Red : Dynamic) == (OtherEnum.Alpha : Dynamic)));
	}
}

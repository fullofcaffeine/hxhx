package probe;

import haxe.ds.List;

enum Item {
	Leaf(label:String);
	Pair(left:Item, right:Item);
}

class GenericHolder<T> {
	public var stored = null;

	public function new() {}

	public function set(value:T) {
		stored = value;
	}

	public function get() {
		return stored;
	}
}

/**
	Exercises Haxe 4.3.7's type refinement for unannotated fields initialized to `null`
	(as in `haxe.zip.InflateImpl.FIXED_HUFFMAN` / `buildFixedHuffman`).

	Each `var f = null` starts as `Null<?>` and settles to `Null<T>` on its first concrete
	write or typed read across methods, constructors, static/instance fields, and generic
	class fields, while `Dynamic` and `null` writes leave it open for concrete evidence.
**/
class NullFields {
	static var CACHE = null;
	static var ASSIGNED_LATER = null;
	static var ASSIGNED_EARLIER = null;
	static var DYNAMIC_THEN_CONCRETE = null;
	static var NULL_DYNAMIC_THEN_CONCRETE = null;
	static var NULL_THEN_INT = null;
	static var FROM_NULLABLE = null;
	static var READ_CONTEXT = null;
	static var QUALIFIED_READ_CONTEXT = null;

	var instField = null;
	var ctorField = null;
	var thisReadField = null;

	public function new() {
		ctorField = Leaf("ctor");
	}

	public static function buildCached() {
		if (CACHE != null)
			return CACHE;
		CACHE = Leaf("cached");
		return CACHE;
	}

	public static function readBeforeAssign() {
		return ASSIGNED_LATER;
	}

	public static function assignAfterRead() {
		ASSIGNED_LATER = Leaf("later");
	}

	public static function assignBeforeRead() {
		ASSIGNED_EARLIER = Leaf("earlier");
	}

	public static function readAfterAssign() {
		return ASSIGNED_EARLIER;
	}

	public static function writeDynamicThenConcrete(d:Dynamic) {
		DYNAMIC_THEN_CONCRETE = d;
		DYNAMIC_THEN_CONCRETE = Leaf("concrete");
		return DYNAMIC_THEN_CONCRETE;
	}

	public static function writeNullDynamicThenConcrete(nd:Null<Dynamic>) {
		NULL_DYNAMIC_THEN_CONCRETE = nd;
		NULL_DYNAMIC_THEN_CONCRETE = Leaf("after-null-dyn");
		return NULL_DYNAMIC_THEN_CONCRETE;
	}

	public static function writeNullThenInt() {
		NULL_THEN_INT = null;
		NULL_THEN_INT = 42;
		NULL_THEN_INT = null;
		return NULL_THEN_INT;
	}

	public static function writeNullable(items:List<Item>) {
		FROM_NULLABLE = items.first();
		return FROM_NULLABLE;
	}

	public static function readTypedContext() {
		var typed:Item = READ_CONTEXT;
		return READ_CONTEXT;
	}

	public static function readQualifiedStaticContext() {
		var typed:Item = NullFields.QUALIFIED_READ_CONTEXT;
		return NullFields.QUALIFIED_READ_CONTEXT;
	}

	public function buildInstance() {
		if (instField != null)
			return instField;
		instField = Pair(Leaf("l"), Leaf("r"));
		return instField;
	}

	public function readCtorField() {
		return ctorField;
	}

	public function readThisFieldContext() {
		var typed:Null<Int> = this.thisReadField;
		return this.thisReadField;
	}

	static function describe(item:Null<Item>):String {
		if (item == null)
			return "null";
		return switch (item) {
			case Leaf(label): label;
			case Pair(left, right): "(" + describe(left) + "," + describe(right) + ")";
		};
	}

	public static function main():Void {
		final n = new NullFields();
		Sys.println(describe(buildCached()));
		assignAfterRead();
		Sys.println(describe(readBeforeAssign()));
		assignBeforeRead();
		Sys.println(describe(readAfterAssign()));
		Sys.println(describe(writeDynamicThenConcrete(null)));
		Sys.println(describe(writeNullDynamicThenConcrete(null)));
		Sys.println(Std.string(writeNullThenInt()));
		final list = new List<Item>();
		list.add(Leaf("head"));
		Sys.println(describe(writeNullable(list)));
		Sys.println(describe(n.buildInstance()));
		Sys.println(describe(n.readCtorField()));
		Sys.println(Std.string(n.readThisFieldContext()));
		final holder = new GenericHolder<String>();
		holder.set("held");
		Sys.println(holder.get());
	}
}

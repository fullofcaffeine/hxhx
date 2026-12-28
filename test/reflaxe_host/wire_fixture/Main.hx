typedef Message = {
	final text:String;
}

typedef Box<T> = {
	final value:T;
	@:optional var note:String;
}

/** The literal contains both escaped delimiters and text resembling a frame escape. */
@:wireNote("café\n%0D")
class Parent {
	public function new() {}

	public function label(item:Message):String {
		return item.text;
	}
}

class Main extends Parent {
	override public function label(item:Message):String {
		return "[" + super.label(item) + "]";
	}

	static function summarizeBox<T>(box:Box<T>):String {
		return Std.string(box.value) + (box.note == null ? "" : ":" + box.note);
	}

	static function main():Void {
		final parent:Parent = new Main();
		final print = parent.label;
		inline function wrap(s:String):String {
			return s;
		}
		function walk(x:String, n:Int):String {
			return n <= 0 ? wrap(x) : walk(x, n - 1);
		}
		final walked = walk(print({text: "café\n%0D\r%25"}), 2);
		final boxed:Box<String> = {value: walked, note: "ok"};
		final pairs:Map<String, Int> = ["a" => 1, "b" => 2];
		var total = 0;
		for (k => v in pairs)
			total += k.length + v;
		Sys.println(summarizeBox(boxed) + "|" + total);
	}
}

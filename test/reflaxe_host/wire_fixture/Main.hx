typedef Message = {
	final text:String;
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

	static function main():Void {
		final parent:Parent = new Main();
		final print = parent.label;
		Sys.println(print({text: "café\n%0D\r%25"}));
	}
}

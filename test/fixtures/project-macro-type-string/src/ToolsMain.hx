enum Mode {
	Fast;
	Slow;
}

class BaseItem {
	public var tag:Int = 1;

	public function new() {}
}

class ChildItem extends BaseItem {
	public static final KIND:String = "child";

	public var label:String = "ok";

	public function new() {
		super();
	}
}

class ToolsMain {
	static function main():Void {
		// Parenthesized until `haxe_ocaml-9sj5p.2` records root positions on field access / literals.
		Sys.println(TypeText.inspectTools((null : Null<ChildItem>), (null : Null<Mode>), (1)));
	}
}

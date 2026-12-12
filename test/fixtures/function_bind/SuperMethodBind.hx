/**
	Upstream Haxe 4.3.7 rejects `super.method.bind(...)` with
	`Cannot create closure on super method` (never emitting `final _ = super;`).
**/
class BaseFmt {
	public function new() {}

	public function fmt(a:Int, b:Int):Int
		return a + b;
}

class SuperMethodBind extends BaseFmt {
	public function new()
		super();

	override public function fmt(a:Int, b:Int):Int
		return a * b;

	public function bad():Int->Int
		return super.fmt.bind(2);

	static function main() {
		new SuperMethodBind().bad()(3);
	}
}

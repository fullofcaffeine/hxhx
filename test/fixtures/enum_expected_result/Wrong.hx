import haxe.ds.Option;

class Wrong {
	static function describe(shape:Option<Main.Shape>):Void {}

	static function main() {
		final held = Some(new Main.Square(2));
		describe(held);
	}
}

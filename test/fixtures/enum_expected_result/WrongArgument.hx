import haxe.ds.Option;

class WrongArgument {
	static function describe(shape:Option<Main.Shape>):Void {}

	static function main() {
		describe(Some(1));
	}
}

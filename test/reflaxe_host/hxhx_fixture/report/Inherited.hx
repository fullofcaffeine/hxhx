package report;

/** An initializer must not replace the inherited new(offset:Int) with new(). */
class Inherited extends Tally {
	final extra:Int = 1;

	static function main():Void {}
}

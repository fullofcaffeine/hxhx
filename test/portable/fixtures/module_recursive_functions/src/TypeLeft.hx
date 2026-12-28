/** Constants coexist with a mutual record-type dependency, without value recursion. */
class TypeLeft {
	public static final tag:String = "left";

	public var other:Null<TypeRight>;

	public function new() {}

	/** The factory and the constructor have different argument lists. */
	public static function create(peer:TypeRight):TypeLeft {
		final item = new TypeLeft();
		item.other = peer;
		return item;
	}
}

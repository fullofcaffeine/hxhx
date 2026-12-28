/** Exercises a zero-argument super-constructor inside the recursive module group. */
abstract class Root {
	public abstract function describe():String;

	public function new() {}

	public function marker():String {
		return First.label("root", 0);
	}
}

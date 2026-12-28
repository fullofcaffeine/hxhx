package hxhxmacrohost;

/**
	Bind a lazy wire read to the call that issued it. A later request can reuse
	the same handle number, so check the generation even on a cache miss.
	A method value also lets Stage3 return nullable or structural results.
**/
class MacroWireValue<T> {
	final read:() -> T;
	final currentGeneration:() -> Int;
	final generation:Int;
	final cacheValues:Bool;
	var loaded = false;
	var value:Null<T>;

	public function new(read:() -> T, currentGeneration:() -> Int, cacheValues:Bool) {
		this.read = read;
		this.currentGeneration = currentGeneration;
		this.generation = currentGeneration();
		this.cacheValues = cacheValues;
	}

	public function get():T {
		if (generation != currentGeneration())
			throw "macro context: invalid: stale type reference";
		if (!cacheValues)
			return read();
		if (!loaded) {
			value = read();
			loaded = true;
		}
		return value;
	}
}

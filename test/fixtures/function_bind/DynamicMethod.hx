/**
	`dynamic` method reassignment after `.bind(...)`: `TyFunctionBind` classifies a `dynamic`
	method as `ValueCallee`, capturing the function value at bind time so later reassignment of
	`holder.op` does not change the already-bound closure. Tested on upstream `--interp`, `hxhx`
	typer, and `js-native` (Stage3 OCaml `Stage3OcamlMethodValue` does not yet support dynamic
	method values).
**/
class DynHolder {
	public function new() {}

	public dynamic function op(a:Int, b:Int):Int
		return a + b;
}

class DynamicMethod {
	static function main() {
		final holder = new DynHolder();
		final boundDyn = holder.op.bind(2);
		holder.op = (a:Int, b:Int) -> a * b;
		Sys.println(boundDyn(5) + " " + holder.op(2, 5));
	}
}

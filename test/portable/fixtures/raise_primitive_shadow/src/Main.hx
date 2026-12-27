/** User functions and locals must not intercept OCaml exception or mutable-cell primitives. **/
class Main {
	static function ref(value:String):String {
		return value + "!";
	}

	static function sum(ref:Array<Int>):Int {
		var result = 0;
		for (value in ref)
			result += value;
		return result;
	}

	static function raise(value:String):Void {
		Sys.println("user=" + value);
	}

	static function throwValue():Void {
		throw "boom";
	}

	static function main():Void {
		if (ref("ok") != "ok!" || sum([2, 3]) != 5)
			throw "ref shadowed a mutable cell";
		raise("ordinary");
		try {
			throwValue();
		} catch (value:String) {
			Sys.println("caught=" + value);
		}
		var step = 0;
		var total = 0;
		while (step < 4) {
			step++;
			try {
				if (step == 2)
					continue;
				if (step == 4)
					break;
				total += step;
			} catch (value:String) {
				Sys.println("unexpected=" + value);
			}
		}
		Sys.println("total=" + total);
	}
}

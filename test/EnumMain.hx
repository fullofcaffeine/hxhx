private enum PairChoice {
	Empty;
	Item(left:Int, right:Int);
}

private enum SingleChoice {
	Empty;
	Item(value:Int);
}

/** Two enums in this module share both a constant and a constructor with different arities. */
class EnumMain {
	static function pair(ready:Bool):PairChoice {
		return ready ? PairChoice.Item(3, 4) : PairChoice.Empty;
	}

	static function single(ready:Bool):SingleChoice {
		return ready ? SingleChoice.Item(8) : SingleChoice.Empty;
	}

	static function main():Void {
		if (!pair(false).match(Empty) || !single(false).match(Empty))
			throw "Wrong empty constructor";
		switch pair(true) {
			case Item(3, 4):
			case _:
				throw "Wrong pair constructor";
		}
		switch single(true) {
			case Item(8):
			case _:
				throw "Wrong single constructor";
		}

		var e = MyEnum.C(1, "x");

		switch (e) {
			case A:
				e = B(2);
			case B(i):
				e = C(i, "y");
			case C(i, s):
				e = A;
			default:
		}
	}
}

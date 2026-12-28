private enum PairChoice {
	Empty;
	Item(left:Int, right:Int);
}

private enum SingleChoice {
	Empty;
	Item(value:Int);
}

private enum TreeA<T> {
	Empty;
	Node(left:TreeA<T>, right:TreeA<T>, tag:Int);
}

private enum TreeB<T> {
	Empty;
	Node(tag:Int);
}

/** Two enums in this module share both a constant and a constructor with different arities. */
class EnumMain {
	static function pair(ready:Bool):PairChoice {
		return ready ? PairChoice.Item(3, 4) : PairChoice.Empty;
	}

	static function single(ready:Bool):SingleChoice {
		return ready ? SingleChoice.Item(8) : SingleChoice.Empty;
	}

	static function wrapTreeA<T>(tag:Int):TreeA<T> {
		return TreeA.Node(TreeA.Empty, TreeA.Empty, tag);
	}

	static function wrapTreeB<T>(tag:Int):TreeB<T> {
		return TreeB.Node(tag);
	}

	static function main():Void {
		if (!pair(false).match(Empty) || !single(false).match(Empty))
			throw "Wrong empty constructor";
		if (Type.enumConstructor(pair(true)) != "Item" || Type.enumConstructor(pair(false)) != "Empty")
			throw "Wrong Type.enumConstructor for pair";
		if (Type.enumConstructor(single(true)) != "Item" || Type.enumConstructor(single(false)) != "Empty")
			throw "Wrong Type.enumConstructor for single";
		final treeA:TreeA<Int> = TreeA.Node(TreeA.Empty, TreeA.Empty, 7);
		switch (treeA) {
			case Node(Empty, Empty, 7):
			case _:
				throw "Wrong concrete TreeA";
		}
		final genericTreeA:TreeA<Int> = wrapTreeA(11);
		switch (genericTreeA) {
			case Node(Empty, Empty, 11):
			case _:
				throw "Wrong generic TreeA";
		}
		if (Type.enumConstructor(genericTreeA) != "Node")
			throw "Wrong Type.enumConstructor for TreeA";
		final treeB:TreeB<Int> = wrapTreeB(9);
		switch (treeB) {
			case Node(9):
			case _:
				throw "Wrong TreeB";
		}
		if (Type.enumConstructor(treeB) != "Node")
			throw "Wrong Type.enumConstructor for TreeB";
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

enum TreeNode {
	Leaf(value:Int);
	Group(items:Array<TreeNode>);
}

/**
	Exercises `Array.map` and array comprehensions inside local block functions, including a
	recursive local function passed as a value inside its own body (`items.map(loop)`, mirroring
	upstream's `unit.HelperMacros.pipeMarkupLiteral`, `haxe_ocaml-hoxig`).
**/
class Main {
	static function walk(root:TreeNode):TreeNode {
		function loop(node:TreeNode):TreeNode {
			return switch node {
				case Leaf(value):
					Leaf(value + 1);
				case Group(items):
					final mapped = items.map(loop);
					Group(mapped);
			};
		}
		return loop(root);
	}

	static function doubleAll(values:Array<Int>):Array<Int> {
		function build(input:Array<Int>):Array<Int> {
			final out = [for (v in input) v * 2];
			return out;
		}
		return build(values);
	}

	static function main():Void {
		final transformed = walk(Group([Leaf(1), Group([Leaf(2), Leaf(3)])]));
		function render(node:TreeNode):String {
			return switch node {
				case Leaf(value): "L(" + value + ")";
				case Group(items): "G[" + items.map(render).join(",") + "]";
			};
		}
		Sys.println(render(transformed));
		Sys.println(doubleAll([3, 5, 7]).join(","));
	}
}

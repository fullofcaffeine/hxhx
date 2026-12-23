using WalkTree.BranchTools;
using WalkTree.CaptionTools;

typedef Branch = {final count:Int;}
typedef Caption = {final text:String;}

class BranchTools {
	public static function descend(node:Branch, step:Branch->Int):Int
		return step({count: node.count - 1});
}

class CaptionTools {
	public static function descend(node:Caption, step:Caption->String):String
		return step(node);
}

class WalkTree {
	static function main():Void {
		function depth(node:Branch) {
			if (node.count == 0)
				return 0;
			return 1 + node.descend(depth);
		}
		Sys.println(depth({count: 5}));
	}
}

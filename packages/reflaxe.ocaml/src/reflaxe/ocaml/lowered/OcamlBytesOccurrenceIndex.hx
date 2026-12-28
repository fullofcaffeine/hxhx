package reflaxe.ocaml.lowered;

#if (macro || reflaxe_runtime)
import haxe.ds.ObjectMap;
import haxe.macro.Type.TypedExpr;

/**
	Bind each admitted Bytes operation to its ordinal in the typed root's
	preorder walk. The ordinal is deterministic within a family and body
	revision. Object identity is only used to find that ordinal during emission,
	so two inlined copies can share a source span without sharing a runtime use.

	Plans reconstructed without typed nodes keep the stricter span-only check.
	An indexed plan must never fall back to that lookup for an unknown node.
**/
class OcamlBytesOccurrenceIndex {
	final byNode:ObjectMap<TypedExpr, Int> = new ObjectMap();
	final indexed:Bool;

	public function new(nodes:Null<Array<TypedExpr>>, count:Int) {
		indexed = nodes != null;
		if (nodes == null)
			return;
		if (nodes.length != count)
			throw "reflaxe.ocaml [ocaml-bytes:missing-occurrence]: expected one typed node per Bytes decision";
		for (index => node in nodes) {
			if (byNode.exists(node))
				throw "reflaxe.ocaml [ocaml-bytes:duplicate-occurrence]: one typed node has multiple Bytes decisions";
			byNode.set(node, index);
		}
	}

	public function sameOccurrence(left:Int, right:Int):Bool {
		return !indexed || left == right;
	}

	public function matches(node:TypedExpr, ordinal:Int):Bool {
		return !indexed || byNode.get(node) == ordinal;
	}
}
#end

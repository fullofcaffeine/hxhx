/**
	Exercise Int-backed and String-backed enum abstract comparisons, static fields holding
	enum-abstract values, contextual bare names without imports, switch lowering, local
	shadowing, custom `@:op(A == B)`, and real `haxe.xml.Parser.parse` in native JS.
**/
class Main {
	static function id<T>(value:T):T
		return value;

	static function describeKind(kind:pk.Kinds.MyKind):String {
		return switch (kind) {
			case Element: "kind:element";
			case Text: "kind:text";
			case Comment: "kind:comment";
		};
	}

	static function describeTag(tag:pk.Kinds.MyTag):String {
		return switch (tag) {
			case Alpha: "tag:alpha";
			case Beta: "tag:beta";
			case null: "tag:null";
		};
	}

	static function checkAuthored(holder:pk.Holder, ordered:pk.Kinds.Ordered, flex:pk.Kinds.Flex, nullableKind:Null<pk.Kinds.MyKind>,
			nullableTone:Null<pk.Kinds.Tone>, flag:Bool):Void {
		// Unqualified Int-backed and String-backed enum abstract comparisons (no import of pk.Kinds).
		if (holder.kind != Element)
			throw "expected holder.kind == Element";
		if (!(holder.kind == Element) || holder.kind == Text || holder.kind == Comment)
			throw "Int enum-abstract comparison failed";
		if (holder.tag != Alpha || holder.tag == Beta)
			throw "String enum-abstract comparison failed";

		// Qualified static class fields holding enum-abstract values, including short-name collision with other.Element.
		if (other.Element.marker != "other-element-class")
			throw "other.Element marker mismatch";
		if (holder.kind != pk.Holder.Element || pk.Holder.Element != Element)
			throw "pk.Holder.Element comparison failed";
		if (holder.kind == pk.Holder.Text || pk.Holder.Text != Text)
			throw "pk.Holder.Text comparison failed";
		if (holder.tag != pk.Holder.Alpha || pk.Holder.Alpha != Alpha)
			throw "pk.Holder.Alpha comparison failed";

		// Grouped, ternary, if-expression, try/catch, block, switch, and nullable comparisons.
		if (!(holder.kind == (Element)))
			throw "parenthesized enum-abstract comparison failed";
		if (!(holder.kind == (flag ? Element : Text)))
			throw "ternary enum-abstract comparison failed";
		if (!(holder.kind == (if (flag) Element else Comment)))
			throw "if-expr enum-abstract comparison failed";
		if (!(holder.kind == try Element catch (_:String) Text))
			throw "try-expr enum-abstract comparison failed";
		if (holder.kind == try {
			throw "boom";
			Element;
		} catch (_:String)
			Text)
			throw "catch-expr enum-abstract comparison failed";
		var ticks = 0;
		function tick():Void {
			ticks++;
		}
		if (!(holder.kind == {
			tick();
			Element;
		}) || ticks != 1)
			throw "block-expr enum-abstract comparison failed";
		if (!(holder.kind == switch (flag) {
			case true: Element;
			case false: Text;
		}))
			throw "switch-expr enum-abstract comparison failed";
		if (!(holder.kind == (nullableKind ?? Element)))
			throw "coalesce-expr enum-abstract comparison failed";
		if (nullableKind == Element || !(nullableKind != Element))
			throw "null enum-abstract comparison failed";
		final presentKind:Null<pk.Kinds.MyKind> = pk.Kinds.MyKind.Comment;
		if (presentKind != Comment || presentKind == Element)
			throw "present nullable enum-abstract comparison failed";

		// Ordering comparisons on enum abstract with @:op.
		if (!(ordered < High) || !(ordered <= High) || ordered > High || !(ordered >= Low))
			throw "ordered enum-abstract comparison failed";

		// Custom @:op(A == B) with a different RHS type (including generic call) and bare member.
		if (!(flex == "0") || !(flex == id("0")) || !(flex == Zero) || flex == One)
			throw "custom @:op(A == B) comparison failed";

		// Assignment (direct and try/catch) and null-coalescing with bare enum-abstract values.
		var assigned:pk.Kinds.MyKind = pk.Kinds.MyKind.Element;
		assigned = try Element catch (_:String) Text;
		if (assigned != Element)
			throw "enum-abstract try assignment failed";
		assigned = try {
			throw "boom";
			Element;
		} catch (_:String)
			Text;
		if (assigned != Text)
			throw "enum-abstract catch assignment failed";
		assigned = Comment;
		if (assigned != Comment)
			throw "enum-abstract assignment failed";
		final fallbackKind = nullableKind ?? Text;
		if (fallbackKind != Text)
			throw "enum-abstract null-coalesce failed";

		// Ordinary enum singleton comparisons, assignment, and null-coalescing.
		if (holder.tone != Warm || holder.tone == Cool)
			throw "ordinary enum comparison failed";
		var tone:pk.Kinds.Tone = Warm;
		tone = Cool;
		if (tone != Cool)
			throw "ordinary enum assignment failed";
		final fallbackTone = nullableTone ?? Cool;
		if (fallbackTone != Cool)
			throw "ordinary enum null-coalesce failed";

		// Local variable shadowing must take precedence over contextual enum-abstract values.
		final Element = pk.Kinds.MyKind.Text;
		if (holder.kind == Element)
			throw "local variable failed to shadow contextual enum-abstract value";

		// Switch over Int-backed and String-backed enum abstracts.
		if (describeKind(holder.kind) != "kind:element"
			|| describeKind(pk.Holder.Text) != "kind:text"
			|| describeKind(assigned) != "kind:comment")
			throw "Int enum-abstract switch failed";
		if (describeTag(holder.tag) != "tag:alpha" || describeTag(pk.Kinds.MyTag.Beta) != "tag:beta")
			throw "String enum-abstract switch failed";
	}

	static function checkXmlParser():Void {
		final doc = haxe.xml.Parser.parse("<root attr=\"&lt;&amp;&gt;&quot;&apos;\">ok</root>");
		final root = doc.firstElement();
		if (root == null)
			throw "missing parsed root element";
		if (root.nodeType != Xml.Element || root.nodeType != Element)
			throw "parsed root nodeType mismatch";
		if (root.nodeName != "root")
			throw "parsed root nodeName mismatch: " + root.nodeName;
		if (root.get("attr") != "<&>\"'")
			throw "parsed root attr mismatch: " + root.get("attr");
		final textNode = root.firstChild();
		if (textNode == null || textNode.nodeType != PCData || textNode.nodeValue != "ok")
			throw "parsed text child mismatch";

		var sawUnclosed = false;
		try {
			haxe.xml.Parser.parse("<open></wrong>");
		} catch (err:haxe.xml.Parser.XmlParserException) {
			sawUnclosed = err.message == "Expected </open>";
		}
		if (!sawUnclosed)
			throw "expected XmlParserException for mismatched closing tag";
	}

	static function main():Void {
		checkAuthored(new pk.Holder(pk.Kinds.MyKind.Element, pk.Kinds.MyTag.Alpha, pk.Kinds.Tone.Warm), pk.Kinds.Ordered.Low, pk.Kinds.Flex.Zero, null, null,
			true);
		checkXmlParser();
	}
}

package pk;

import pk.Kinds;

/** Holds static and instance fields typed with enum abstracts from a sibling module. */
class Holder {
	public static var Element(default, null):MyKind = MyKind.Element;
	public static var Text(default, never) = MyKind.Text;
	public static var Alpha(default, null):MyTag = MyTag.Alpha;

	public var kind(default, null):MyKind;
	public var tag(default, null):MyTag;
	public var tone(default, null):Tone;

	public function new(kind:MyKind, tag:MyTag, tone:Tone) {
		this.kind = kind;
		this.tag = tag;
		this.tone = tone;
	}
}

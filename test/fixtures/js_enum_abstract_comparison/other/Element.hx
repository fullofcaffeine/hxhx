package other;

/**
	Unrelated class sharing the short name `Element` with `pk.Kinds.MyKind.Element`
	and `pk.Holder.Element`. Retaining this class in the program proves that neither
	bare `Element` nor qualified `pk.Holder.Element` gets hijacked by a short-name class ref.
**/
class Element {
	public static var marker:String = "other-element-class";
}

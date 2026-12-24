/** Select whether each iterator result supplies one value or a key/value pair. */
enum TyIteratorProtocolKind {
	Values;
	KeyValues;
}

/**
	Exact generated query occurrences belonging to one authored iterable occurrence.
	Inference and executable replay share these objects so solved callback/call facts
	are never looked up using freshly synthesized expressions with similar text.
 */
class TyIteratorProtocolSource {
	final source:HxExpr;
	final owner:String;
	final fingerprint:String;

	public final acquire:HxExpr;
	public final factory:Null<HxExpr>;
	public final condition:HxExpr;
	public final next:HxExpr;
	public final kind:TyIteratorProtocolKind;
	public final key:Null<HxExpr>;
	public final value:HxExpr;
	public final acquireTargetType:Null<TyType>;
	public final indexed:Bool;
	public final indexExpr:Null<HxExpr>;
	public final lengthExpr:Null<HxExpr>;

	final queryFingerprint:String;

	public function new(source:HxExpr, owner:String, kind:TyIteratorProtocolKind, direct:Bool = false, ?acquireTargetType:TyType, indexed:Bool = false) {
		this.source = source;
		this.owner = owner;
		this.kind = kind;
		this.acquireTargetType = acquireTargetType;
		this.indexed = indexed;
		fingerprint = TypedBodyFingerprint.exactExpression(source);
		if (indexed) {
			if (kind != Values)
				throw "indexed length/@:arrayAccess loop supports value iteration only";
			final idx = HxExpr.EInt(0);
			final len = HxExpr.EField(source, "length");
			indexExpr = idx;
			lengthExpr = len;
			factory = null;
			acquire = source;
			condition = HxExpr.EBinop("<", idx, len);
			next = HxExpr.EArrayAccess(source, idx);
			key = null;
			value = next;
		} else if (acquireTargetType != null) {
			indexExpr = null;
			lengthExpr = null;
			factory = null;
			acquire = HxExpr.ECast(source, null);
			condition = HxExpr.ECall(HxExpr.EField(acquire, "hasNext"), []);
			next = HxExpr.ECall(HxExpr.EField(acquire, "next"), []);
			key = kind == Values ? null : HxExpr.EField(next, "key");
			value = kind == Values ? next : HxExpr.EField(next, "value");
		} else {
			indexExpr = null;
			lengthExpr = null;
			factory = direct ? null : HxExpr.EField(source, kind == Values ? "iterator" : "keyValueIterator");
			acquire = direct ? source : HxExpr.ECall(factory, []);
			condition = HxExpr.ECall(HxExpr.EField(acquire, "hasNext"), []);
			next = HxExpr.ECall(HxExpr.EField(acquire, "next"), []);
			key = kind == Values ? null : HxExpr.EField(next, "key");
			value = kind == Values ? next : HxExpr.EField(next, "value");
		}
		queryFingerprint = queries();
	}

	/** Abstract value iteration via an implicit `to Iterator<T>` header or `@:to` method. */
	public static function convertedIterator(source:HxExpr, owner:String, targetType:TyType):TyIteratorProtocolSource
		return new TyIteratorProtocolSource(source, owner, Values, true, targetType, false);

	/** Abstract value iteration via `length:Int` and `@:arrayAccess(Int):T`. */
	public static function indexedLoop(source:HxExpr, owner:String):TyIteratorProtocolSource
		return new TyIteratorProtocolSource(source, owner, Values, true, null, true);

	/** One function's inference records cannot authorize another function's protocol replay. */
	public function assertOwner(candidate:String):Void {
		if (owner == null || owner.length == 0 || candidate != owner)
			throw "iterator protocol belongs to another inference owner";
	}

	function queries():String
		return [
			for (entry in [acquire, condition, next].concat(key == null ? [] : [key, value]))
				TypedBodyFingerprint.exactExpression(entry)
		].join("|");

	/** Similar source text is not authority to reuse another occurrence's inferred facts. */
	public function owns(candidate:HxExpr):Bool {
		if (candidate != source)
			return false;
		if (TypedBodyFingerprint.exactExpression(source) != fingerprint || queries() != queryFingerprint)
			throw "iterator source or protocol queries changed after inference selection";
		return true;
	}
}

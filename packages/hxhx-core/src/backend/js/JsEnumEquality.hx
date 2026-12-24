package backend.js;

/**
	Recursive Haxe-semantic value equality for JavaScript enum value matching.

	Why
	- `JsExprEmitter.emitEnumMatchValue` previously compared enum constructor
	  parameters with `JSON.stringify`, which throws on cyclic objects, conflates
	  `NaN`/`Infinity` with `null`, treats distinct functions as equal
	  (`undefined === undefined`), and ignores object reference identity.

	What / How
	- Emits an ES5-strict self-contained IIFE that verifies both values belong to
	  the same `$hx_enum_constructor` and compares payload values recursively:
	  - Identical references and IEEE-equal numbers (`-0.0 === 0.0`) match first.
	  - `NaN` never equals `NaN` or `null`.
	  - `null` and `undefined` match each other, and never match `0`, `false`, or `""`.
	  - Nested enum values compare by `$hx_enum_constructor` and `$hx_enum_parameters`.
	  - Arrays compare element-by-element with an active-ancestor cycle stack so shared
		DAGs match while cyclic arrays terminate without overflowing the stack.
	  - Functions and non-enum, non-array objects compare strictly by reference identity
		(`===`), so cyclic objects never throw.
**/
class JsEnumEquality {
	/** Emit a JavaScript boolean expression matching `subjectJs` against enum value `patternJs`. **/
	public static function emitMatch(subjectJs:String, patternJs:String):String {
		return "(function(__hx_v, __hx_p) {"
			+ "function __hx_seen(s, a, b) {"
			+ "for (var k = 0; k < s.length; k += 2) { if (s[k] === a && s[k + 1] === b) return true; }"
			+ "return false;"
			+ "}"
			+ "function __hx_eq(a, b, s) {"
			+ "if (a === b) return true;"
			+ "if (a == null || b == null) return a == null && b == null;"
			+ "if (typeof a !== \"object\" || typeof b !== \"object\") return false;"
			+ "var ca = $hx_enum_constructor(a);"
			+ "var cb = $hx_enum_constructor(b);"
			+ "if (ca != null || cb != null) {"
			+ "if (ca == null || ca !== cb) return false;"
			+ "if (__hx_seen(s, a, b)) return false;"
			+ "var pa = $hx_enum_parameters(a);"
			+ "var pb = $hx_enum_parameters(b);"
			+ "if (pa.length !== pb.length) return false;"
			+ "s.push(a, b);"
			+ "try {"
			+ "for (var i = 0; i < pb.length; i++) { if (!__hx_eq(pa[i], pb[i], s)) return false; }"
			+ "} finally { s.pop(); s.pop(); }"
			+ "return true;"
			+ "}"
			+ "if (Array.isArray(a) && Array.isArray(b)) {"
			+ "if (a.length !== b.length) return false;"
			+ "if (__hx_seen(s, a, b)) return false;"
			+ "s.push(a, b);"
			+ "try {"
			+ "for (var j = 0; j < b.length; j++) { if (!__hx_eq(a[j], b[j], s)) return false; }"
			+ "} finally { s.pop(); s.pop(); }"
			+ "return true;"
			+ "}"
			+ "return false;"
			+ "}"
			+ "if (__hx_v == null || __hx_p == null) return false;"
			+ "if ($hx_enum_constructor(__hx_v) == null || $hx_enum_constructor(__hx_v) !== $hx_enum_constructor(__hx_p)) return false;"
			+ "return __hx_eq(__hx_v, __hx_p, []);"
			+ "})("
			+ subjectJs
			+ ", "
			+ patternJs
			+ ")";
	}
}

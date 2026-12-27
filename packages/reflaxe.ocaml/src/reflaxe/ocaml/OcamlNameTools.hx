package reflaxe.ocaml;

/**
 * Shared naming utilities for reflaxe.ocaml emission.
 *
 * Why this exists:
 * - Haxe modules can contain **multiple types** (e.g. `Main.hx` contains `Main` + `Counter`).
 * - Reflaxe writes output **per module** (`FilePerModule`), so all those types end up in a single
 *   OCaml compilation unit (`Main.ml`).
 * - OCaml requires identifiers in a module to be unique, so per-type “instance surfaces”
 *   (`type t`, `create`, instance methods, static members) must be *namespaced* to avoid collisions.
 *
 * Mapping policy (portable mode, current milestone):
 * - If a Haxe type is the “primary” type of its module (`Type.name == moduleBaseName(Type.module)`),
 *   we keep the short OCaml names:
 *   - `type t`, `let create`, `let foo`, ...
 * - Otherwise (secondary types in a module), we scope identifiers with a stable, lowercase prefix:
 *   - `type counter_t`, `let counter_create`, `let counter_foo`, ...
 *
 * This keeps output stable for the common “one type per file” case, while making multi-type
 * modules safe and deterministic.
 */
class OcamlNameTools {
	/** Names a declared OCaml variant type, including reserved Haxe enum names. */
	public static function enumTypeName(haxeName:String):String {
		final normalized = sanitizeLowerIdent(haxeName);
		if (normalized.length == 0)
			return "t";
		return isOcamlReservedValueName(normalized) ? "hx_" + normalized : normalized;
	}

	/**
		True if `name` is an OCaml reserved keyword (value identifier).

		Why this exists:
		- Haxe allows members named like `match`, `end`, `type`, ...
		- OCaml does not: emitting those verbatim as `let match = ...` is a syntax error.
		- We keep the mapping stable by prefixing such names with `hx_` at emission time.
	**/
	public static function isOcamlReservedValueName(name:String):Bool {
		return switch (name) {
			// Keywords (OCaml 4.x/5.x)
			case "and", "as", "assert", "asr", "begin", "class", "constraint", "do", "done", "downto", "effect", "else", "end", "exception", "external",
				"false", "for", "fun", "function", "functor", "if", "in", "include", "inherit", "initializer", "land", "lazy", "let", "lor", "lsl", "lsr",
				"lxor", "match", "method", "mod", "module", "mutable", "new", "nonrec", "object", "of", "open", "or", "private", "rec", "sig", "struct",
				"then", "to", "true", "try", "type", "val", "virtual", "when", "while", "with":
				true;
			case _:
				false;
		}
	}

	/**
		True when `name` starts with a valid OCaml value-identifier prefix:
		- lowercase ASCII letter, or
		- `_`

		Why:
		- OCaml parses uppercase-leading identifiers as constructors/modules, not values.
		- Emitted `let CHARS = ...` therefore fails with `Unbound constructor CHARS`.
	**/
	public static function hasValidOcamlValueStart(name:String):Bool {
		if (name == null || name.length == 0)
			return false;
		final first = name.charCodeAt(0);
		if (first == null)
			return false;
		final isLower = first >= 97 && first <= 122;
		final isUnderscore = first == "_".code;
		return isLower || isUnderscore;
	}

	/**
		Normalizes a Haxe member/local name into a syntactically-valid OCaml value identifier.

		Policy:
		- Keep original spelling when already valid.
		- Escape the keyword `effect` and the mutable-cell constructor `ref`
		  with an apostrophe, which cannot occur in a Haxe name. Otherwise a
		  user binding can capture the compiler's generated `ref value` calls.
		- Prefix `hx_` when name is reserved or starts with an invalid value prefix.

		This is intentionally minimal and stable (no lossy lowercasing), so we preserve
		debuggability while avoiding constructor/keyword parse failures.
	**/
	public static function normalizeValueIdentifier(name:String):String {
		final base = (name == null || name.length == 0) ? "value" : name;
		if (base == "effect" || base == "ref")
			return base + "'";
		return (isOcamlReservedValueName(base) || !hasValidOcamlValueStart(base)) ? ("hx_" + base) : base;
	}

	/**
	 * Returns the last segment of a Haxe module id.
	 *
	 * Example:
	 * - `"haxe.io.Path"` -> `"Path"`
	 * - `"Main"` -> `"Main"`
	 */
	public static function moduleBaseName(moduleId:String):String {
		if (moduleId == null || moduleId.length == 0)
			return "";
		final parts = moduleId.split(".");
		return parts.length == 0 ? moduleId : parts[parts.length - 1];
	}

	/**
	 * True when the type name matches the module's base name.
	 *
	 * In Haxe, this is the “primary” type and can be referenced as `pack.Module` (without `.Type`).
	 */
	public static function isPrimaryTypeInModule(moduleId:String, typeName:String):Bool {
		return moduleBaseName(moduleId) == typeName;
	}

	/**
	 * Convert a Haxe-ish identifier to a safe, lowercase OCaml value/type identifier segment.
	 *
	 * - Lowercases ASCII letters.
	 * - Non-alphanumeric characters become `_`.
	 * - Leading digit becomes `_` prefix.
	 */
	public static function sanitizeLowerIdent(name:String):String {
		if (name == null)
			return "";
		final out = new StringBuf();
		for (i in 0...name.length) {
			final c = name.charCodeAt(i);
			if (c == null)
				throw "OCaml name normalization found an invalid source character";
			final isAlphaNum = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57);
			out.add(isAlphaNum ? String.fromCharCode(c).toLowerCase() : "_");
		}
		var s = out.toString();
		if (s.length == 0)
			return s;
		final first = s.charCodeAt(0);
		if (first == null)
			return s;
		if (first >= 48 && first <= 57)
			s = "_" + s;
		return s;
	}

	/**
	 * Returns the per-type identifier prefix used for “secondary types” in a module.
	 *
	 * Example: `Counter` -> `counter`
	 */
	public static function typePrefix(typeName:String):String {
		return sanitizeLowerIdent(typeName);
	}

	/**
	 * OCaml type name for the Haxe type's “instance record”.
	 *
	 * - Primary type: `"t"`
	 * - Secondary type: `"<prefix>_t"`
	 */
	public static function scopedInstanceTypeName(moduleId:String, typeName:String):String {
		return isPrimaryTypeInModule(moduleId, typeName) ? "t" : (typePrefix(typeName) + "_t");
	}

	/**
	 * OCaml value name for a member (function/let binding) belonging to a given Haxe type.
	 *
	 * - Primary type: `memberName`
	 * - Secondary type: `"<prefix>_<memberName>"`
	 */
	public static function scopedValueName(moduleId:String, typeName:String, memberName:String):String {
		return isPrimaryTypeInModule(moduleId, typeName) ? memberName : (typePrefix(typeName) + "_" + memberName);
	}
}

import haxe.macro.Expr.Position;

/**
	A generated module can pass a macro's syntax to another macro. Keep the supplied
	range on nodes that store only an HxPos, without adding fields to every lexer token.
	The import has no source text from which to compute a line or column.
**/
private class ImportedMacroPosition extends HxPos {
	public final range:HxSourceRange;

	public function new(range:HxSourceRange) {
		super(range.min, 1, 1);
		this.range = range;
	}
}

/**
	Source positions shared by the export and import of one expression-macro call.

	A macro receives `haxe.macro.Expr` values whose `pos` says where each piece of syntax was
	written. During the migration (`docs/00-project/MACRO_SOURCE_POSITIONS_PLAN.md`), syntax nodes
	carry one of two parser-owned position representations:

	- Exact ranges (`HxSourceRange`): admitted D9 expression nodes (`EBool`, `EString`, `EInt`,
	  `EFloat`, `EIdent`, `ECall`, `EArrayDecl`) export `{file: range.file, min: range.min,
	  max: range.max}` via `exportRange`, using original-source Unicode code-point offsets with an
	  exclusive end.
	- Start-only positions (`HxPos`): legacy positioned nodes export a zero-width span
	  `{file: <call file>, min: start, max: start}` via `export`; it is never widened by guessing.
	- Macro-defined syntax can carry an exact range even on a start-only node. Include the file
	  in the lookup key so equal offsets in different files restore their own positions.
**/
class MacroSyntaxPositions {
	final file:String;
	final exported:Map<String, HxPos>;
	var first:Null<HxPos>;

	public function new(file:String) {
		if (file == null || file.length == 0)
			throw "macro syntax positions require the call's source file";
		this.file = file;
		exported = new Map();
		first = null;
	}

	public function getFile():String
		return file;

	static inline function key(position:Position):String
		return position.min + ":" + position.max + ":" + position.file;

	function record(span:Position, start:HxPos):Position {
		final spanKey = key(span);
		if (!exported.exists(spanKey))
			exported.set(spanKey, start);
		if (first == null)
			first = start;
		return span;
	}

	/** A definition has no call arguments to anchor its syntax. Preserve the supplied span if known. */
	public static function importedStart(position:Null<Position>):HxPos {
		if (position == null || position.file == null || position.file.length == 0 || position.min < 0)
			return HxPos.unknown();
		return new ImportedMacroPosition(new HxSourceRange(position.file, position.min, position.max));
	}

	/** True when the parser recorded where this node starts; `HxPos.unknown()` has line 0. */
	public static function isKnown(position:Null<HxPos>):Bool
		return position != null && position.getLine() > 0;

	/** Public position for a node start that hxhx owns. Rejects positions it cannot prove. */
	public function export(position:HxPos):Position {
		if (!isKnown(position))
			throw "macro syntax export: a source position was requested for syntax whose start is unknown";
		final imported = Std.downcast(position, ImportedMacroPosition);
		if (imported != null) {
			final range = imported.range;
			return record({file: range.file, min: range.min, max: range.max}, position);
		}
		final index = position.getIndex();
		return record({file: file, min: index, max: index}, position);
	}

	/** Public position for an exact `HxSourceRange` recorded by the parser. Rejects unknown ranges. */
	public function exportRange(range:Null<HxSourceRange>):Position {
		if (range == null || range.isUnknown())
			throw "macro syntax export: a source position was requested for syntax whose range is unknown";
		return record({file: range.file, min: range.min, max: range.max}, new HxPos(range.min, 1, 1));
	}

	/** The original `HxPos` for a position this call exported, or null for any other position. */
	public function resolve(position:Null<Position>):Null<HxPos> {
		return position == null ? null : exported.get(key(position));
	}

	/** The first exported position (the first argument's start), used as the import fallback. */
	public function getAnchor():Null<HxPos>
		return first;
}

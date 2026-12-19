/**
	Lightweight source position information for the Haxe-in-Haxe parser.

	Why:
	- Even a “subset” parser should produce actionable errors.
	- Downstream stages (typer, macros, codegen) will need stable positions to
	  report diagnostics that resemble the real Haxe compiler.

	What:
	- A 0-based index into the original source string.
	- 1-based line and column for human-friendly messages.

	How:
	- The lexer increments the cursor for every consumed character and updates
	  line/column on newlines.
**/
class HxPos {
	public final index:Int;
	public final line:Int;
	public final column:Int;

	private var sourceRange:Null<HxSourceRange>;

	public function new(index:Int, line:Int, column:Int) {
		this.index = index;
		this.line = line;
		this.column = column;
		this.sourceRange = null;
	}

	/**
		Position carrying an explicit source range for macro-imported syntax whose
		node stores only an `HxPos`, without changing the 3-argument constructor used
		by the lexer and parser.
	**/
	public static function fromSourceRange(range:HxSourceRange):HxPos {
		if (range == null)
			return unknown();
		final pos = new HxPos(range.min, 1, 1);
		pos.sourceRange = range;
		return pos;
	}

	public function getSourceRange():Null<HxSourceRange>
		return sourceRange;

	public function toString():String {
		return 'line ${line}, col ${column}';
	}

	/**
		Accessors for cross-module use.

		Why
		- The OCaml build uses dune `-opaque`, which can make direct field access
		  across compilation units fragile during bootstrap.
	**/
	public function getIndex():Int
		return index;

	public function getLine():Int
		return line;

	public function getColumn():Int
		return column;

	/**
		Sentinel “unknown” position.

		Why
		- Best-effort recovery can retain useful syntax without a trustworthy
		  statement-level position.
		- We still want to construct a well-typed AST and report diagnostics in a
		  uniform shape, even when the location is not available.
	**/
	public static function unknown():HxPos {
		return new HxPos(0, 0, 0);
	}
}

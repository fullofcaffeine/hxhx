/**
	A placeholder “parsed module”.

	Why:
	- We intentionally avoid structural typing (typedef {...}) for now, so the
	  OCaml target doesn’t need full anonymous-structure support to run this
	  acceptance example.
**/
class ParsedModule {
	final source:String;
	final filePath:String;
	final decl:HxModuleDecl;

	/**
		Flat `[start, end, ...]` host-string index pairs into `source` covering quoted `macro`
		expressions, types, classes, and switch patterns (excluding unquoted splices). Used by
		implicit-dependency scanning so target-only types inside quoted syntax are never loaded
		into macro or target compiles.
	**/
	final macroQuoteSpans:Array<Int>;

	/**
		Raw decoded text of single-quoted string literals (`'...'`) keyed by `"file:min:max"` Unicode
		code-point range from parsing or `MacroSyntaxImport`, used by `ExprMacroExpander` to restore
		unexpanded `SingleQuotes` strings at expression-macro call boundaries.
	**/
	final singleQuotedStrings:Null<haxe.ds.StringMap<String>>;

	public function new(source:String, decl:HxModuleDecl, filePath:String, ?macroQuoteSpans:Array<Int>, ?singleQuotedStrings:haxe.ds.StringMap<String>) {
		this.source = source;
		this.decl = decl;
		this.filePath = filePath;
		this.macroQuoteSpans = macroQuoteSpans == null ? [] : macroQuoteSpans.copy();
		this.singleQuotedStrings = singleQuotedStrings;
	}

	public function getSource():String {
		return source;
	}

	/**
		Best-effort source file path used for diagnostics.

		Why
		- Stage 3 typer errors must report `file:line:col` to be actionable and
		  to match the ergonomics of the upstream Haxe compiler.
		- Some bootstrap seams (e.g. parsing from raw strings) have no real file;
		  we still want a stable placeholder rather than `null`.
	**/
	public function getFilePath():String {
		return filePath;
	}

	public function getDecl():HxModuleDecl {
		return decl;
	}

	/** Return a defensive copy of the parser-recorded quoted `macro` host-string `[start, end)` spans. */
	public function getMacroQuoteSpans():Array<Int> {
		return macroQuoteSpans.copy();
	}

	/** Return the recorded `"file:min:max" -> raw` single-quoted string map (read-only), or `null`. */
	public function getSingleQuotedStrings():Null<haxe.ds.StringMap<String>> {
		return singleQuotedStrings;
	}
}

package reflaxe.ocaml.ast;

#if (macro || reflaxe_runtime)
import haxe.macro.Expr.Position;
import haxe.macro.Type.TypedExpr;
import reflaxe.ocaml.ast.OcamlDebugPos;

/**
	Maps Haxe byte offsets to stable generated-OCaml debug positions.

	File contents and line starts are cached only within one compiler request
	because the expression builder may request positions for many nodes in the
	same source. The request boundary must release those snapshots: an upstream
	Haxe compilation server can reuse this macro process after a file changes at
	the same path.
**/
class OcamlSourcePositionMapper {
	#if (macro || reflaxe_host)
	static var sourceContentByFile:Map<String, String> = [];
	static var lineStartsByFile:Map<String, Array<Int>> = [];
	static var normalizedFileByFile:Map<String, String> = [];

	/**
		Starts a source-position snapshot for one target request.

		Callers may rely on repeated positions in the same request sharing one
		file read. No file contents or line offsets from an older request remain
		reachable after this call.
	**/
	public static function beginRequest():Void {
		sourceContentByFile.clear();
		lineStartsByFile.clear();
		normalizedFileByFile.clear();
	}

	static function normalizeHaxeFilePath(file:String):String {
		if (file == null)
			return "";
		var normalized = StringTools.replace(file, "\\", "/");
		final cwd = StringTools.replace(Sys.getCwd(), "\\", "/");
		if (StringTools.startsWith(normalized, cwd)) {
			normalized = normalized.substr(cwd.length);
			if (StringTools.startsWith(normalized, "/"))
				normalized = normalized.substr(1);
		}
		return normalized;
	}

	static function ensureLineStarts(file:String):Array<Int> {
		final cached = lineStartsByFile.get(file);
		if (cached != null)
			return cached;

		final content = try {
			final cachedContent = sourceContentByFile.get(file);
			if (cachedContent != null)
				cachedContent
			else {
				final loaded = sys.io.File.getContent(file);
				sourceContentByFile.set(file, loaded);
				loaded;
			}
		} catch (_:Dynamic) {
			"";
		}

		final starts:Array<Int> = [0];
		for (index in 0...content.length) {
			if (content.charCodeAt(index) == "\n".code)
				starts.push(index + 1);
		}
		lineStartsByFile.set(file, starts);
		return starts;
	}

	/** Returns the one-based file, line, and column for a Haxe position. */
	public static function debugPosition(position:Position):Null<OcamlDebugPos> {
		final info = haxe.macro.Context.getPosInfos(position);
		if (info == null || info.file == null || info.file.length == 0)
			return null;

		final starts = ensureLineStarts(info.file);
		final min:Null<Int> = info.min;
		if (min == null || min < 0)
			return null;

		var low = 0;
		var high = starts.length - 1;
		while (low < high) {
			final middle = Std.int((low + high + 1) / 2);
			if (starts[middle] <= min)
				low = middle;
			else
				high = middle - 1;
		}

		var normalizedFile = normalizedFileByFile.get(info.file);
		if (normalizedFile == null) {
			normalizedFile = normalizeHaxeFilePath(info.file);
			normalizedFileByFile.set(info.file, normalizedFile);
		}
		return {
			file: normalizedFile,
			line: low + 1,
			col: min - starts[low] + 1
		};
	}

	/** Whether wrapping this expression adds useful source information. */
	public static inline function shouldWrap(expression:TypedExpr):Bool {
		return switch (expression.expr) {
			case TConst(_), TLocal(_), TTypeExpr(_): false;
			case _: true;
		}
	}
	#end
}
#end

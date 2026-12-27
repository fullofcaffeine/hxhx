package reflaxe.ocaml.lowered;

import reflaxe.ocaml.util.OcamlSha256 as Sha256;
#if (macro || reflaxe_runtime || eval)
import haxe.macro.Expr;
import haxe.macro.Expr.MetadataEntry;
import haxe.macro.Expr.Position;
#if (macro || reflaxe_host)
import haxe.macro.Context;
#end
#end

/** Stable source information carried from target input into lowered nodes. */
typedef OcamlLoweredSourceSpan = {
	final file:String;
	final min:Int;
	final max:Int;
}

/**
	Creates and reads stable target-lowering origins.

	The metadata is internal to the target adapter. Besides giving a lowered node
	a deterministic identity, its wrapper prevents Reflaxe's generic
	Everything-Is-An-Expression pass from splitting an admitted assignment into a
	write followed by a second read of its place.
**/
class OcamlLoweredOrigin {
	public static inline final PLACE_META = ":reflaxeOcamlPlaceOrigin";
	public static inline final PLACE_PROTECTION_META = ":reflaxeOcamlPlaceProtection";

	static var cachedCwdRaw:Null<String> = null;
	static var cachedCwdNormalized:String = "";
	static final normalizedSourcePathCache:Map<String, String> = [];
	static final windowsDriveRegex = ~/^[A-Za-z]:\//;

	/** Removes machine-local prefixes while keeping useful diagnostic context. **/
	public static function normalizeSourcePath(path:String):String {
		if (path == null)
			return "";
		final rawCwd = Sys.getCwd();
		if (cachedCwdRaw != rawCwd) {
			cachedCwdRaw = rawCwd;
			var normalizedCwd = StringTools.replace(rawCwd, "\\", "/");
			while (normalizedCwd.length > 1 && StringTools.endsWith(normalizedCwd, "/"))
				normalizedCwd = normalizedCwd.substr(0, normalizedCwd.length - 1);
			cachedCwdNormalized = normalizedCwd;
			normalizedSourcePathCache.clear();
		}
		final cached = normalizedSourcePathCache.get(path);
		if (cached != null)
			return cached;
		final computed = computeNormalizedSourcePath(path, cachedCwdNormalized);
		normalizedSourcePathCache.set(path, computed);
		return computed;
	}

	static function computeNormalizedSourcePath(path:String, cwd:String):String {
		var normalized = StringTools.replace(path, "\\", "/");
		while (normalized.indexOf("//") >= 0)
			normalized = StringTools.replace(normalized, "//", "/");
		if (normalized == cwd) {
			return ".";
		}
		if (StringTools.startsWith(normalized, cwd + "/")) {
			normalized = normalized.substr(cwd.length);
			if (StringTools.startsWith(normalized, "/"))
				normalized = normalized.substr(1);
		}
		final repositoryMarkers = ["/packages/reflaxe.ocaml/", "/test/", "/examples/"];
		for (marker in repositoryMarkers) {
			final markerIndex = normalized.indexOf(marker);
			if (markerIndex >= 0)
				return normalized.substr(markerIndex + 1);
		}
		final absolute = StringTools.startsWith(normalized, "/") || windowsDriveRegex.match(normalized);
		if (absolute) {
			final stdMarker = "/std/";
			final stdIndex = normalized.lastIndexOf(stdMarker);
			if (stdIndex >= 0)
				return "haxe-stdlib/" + normalized.substr(stdIndex + stdMarker.length);
			final sourceMarker = "/src/";
			final sourceIndex = normalized.lastIndexOf(sourceMarker);
			if (sourceIndex >= 0)
				return "external-source/" + normalized.substr(sourceIndex + sourceMarker.length);
			final parts = normalized.split("/").filter(part -> part.length > 0);
			return "external-source/" + parts.slice(parts.length > 1 ? parts.length - 2 : 0).join("/");
		}
		final relativeParts = normalized.split("/");
		if (relativeParts.contains("..")) {
			final usefulParts = relativeParts.filter(part -> part.length > 0 && part != "." && part != "..");
			return "external-source/" + usefulParts.slice(usefulParts.length > 1 ? usefulParts.length - 2 : 0).join("/");
		}
		return normalized;
	}

	#if (macro || reflaxe_runtime || eval)
	/** Returns a path-stable source span when the host exposes one. */
	public static function sourceSpan(position:Position):OcamlLoweredSourceSpan {
		#if (macro || reflaxe_host)
		final info = Context.getPosInfos(position);
		return {
			file: normalizeSourcePath(info.file),
			min: info.min,
			max: info.max
		};
		#else
		return {file: "", min: 0, max: 0};
		#end
	}
	#end

	/** Whether a source belongs to the target compatibility library, not user code. */
	public static function isTargetLibrarySource(span:OcamlLoweredSourceSpan):Bool {
		return StringTools.startsWith(span.file, "packages/reflaxe.ocaml/std/")
			|| span.file.indexOf("/packages/reflaxe.ocaml/std/") >= 0
			|| span.file.indexOf("/std/ocaml/_std/") >= 0;
	}

	/**
		Builds a deterministic structural identity within one normalized function.

		Source offsets are intentionally excluded: they remain diagnostic origin
		data and must not change semantic identity after an unrelated earlier edit.
	**/
	public static function placeId(functionId:String, ordinal:Int):String {
		final seed = functionId + "|" + ordinal;
		return "place:" + Sha256.encode(seed).substr(0, 24);
	}

	#if (macro || reflaxe_runtime || eval)
	/** Wraps a typed expression with the stable place identity metadata. */
	public static function metadata(id:String, position:Position):MetadataEntry {
		final value:Expr = {expr: EConst(CString(id)), pos: position};
		return {name: PLACE_META, params: [value], pos: position};
	}

	/** Wraps an admitted operation while generic Reflaxe value rewrites run. */
	public static function protection(id:String, position:Position):MetadataEntry {
		final value:Expr = {expr: EConst(CString(id)), pos: position};
		return {name: PLACE_PROTECTION_META, params: [value], pos: position};
	}

	/** Whether this metadata is the transient OCaml place-protection envelope. */
	public static function isPlaceProtection(entry:MetadataEntry):Bool {
		return entry.name == PLACE_PROTECTION_META;
	}

	/** Reads the stable identity carried by an early protection envelope. */
	public static function readProtectionId(entry:MetadataEntry):Null<String> {
		if (!isPlaceProtection(entry))
			return null;
		return switch (entry.params) {
			case [{expr: EConst(CString(value, _))}]: value;
			case _: null;
		}
	}

	/** Reads the stable identity from target-owned place metadata. */
	public static function readPlaceId(entry:MetadataEntry):Null<String> {
		if (entry.name != PLACE_META)
			return null;
		return switch (entry.params) {
			case [{expr: EConst(CString(value, _))}]: value;
			case _: null;
		}
	}
	#end
}

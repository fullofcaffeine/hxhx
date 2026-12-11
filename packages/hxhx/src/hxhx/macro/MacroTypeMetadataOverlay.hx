package hxhx.macro;

import haxe.ds.StringMap;
import haxe.macro.Expr;

/**
	One ordered metadata mutation recorded for a compiler type through `BaseType.meta.add` or
	`BaseType.meta.remove`.
**/
private enum MacroMetadataMutation {
	AddMetadata(entry:MetadataEntry);
	RemoveMetadata(name:String);
}

/**
	Request-local overlay of `BaseType.meta.add` and `BaseType.meta.remove` mutations.

	Why
	- Build macros such as `utest.utils.TestBuilder.build()` check `cls.meta.has(":utestProcessed")`
	  and immediately call `cls.meta.add(":utestProcessed", [], cls.pos)` so the same class is not
	  rebuilt twice, or remove/replace metadata entries before returning fields.
	- Because hxhx's compilation server forbids mutable global/static compiler state across
	  requests, metadata mutations live on a per-request instance passed through `MacroCallTyper`
	  and `MacroTypeServices` rather than in static tables.

	What
	- Records ordered `AddMetadata` and `RemoveMetadata` operations keyed by a type's canonical
	  compiler name (for example `"my.pkg.MyTest"` or `"StdTypes.Int"`).
	- `applyToMetadata(typeKey, original)` replays recorded mutations onto parsed `Metadata`
	  entries so subsequent `Context.getLocalClass().get().meta` or `Context.getType(...)` calls
	  in the same request immediately see added and removed entries without losing argument ASTs.
	- `applyToRawMetadata(typeKey, originalRaw, label)` replays the same mutations onto the raw
	  parser `Array<String>` carried by `HxClassDecl` (leaving non-`@` compiler markers such as
	  `"final"` or `"__hxhx_*"` intact), allowing the build-macro pipeline to flush metadata
	  updates back onto rebuilt declarations.
**/
class MacroTypeMetadataOverlay {
	final mutationsByType:StringMap<Array<MacroMetadataMutation>>;

	public function new() {
		mutationsByType = new StringMap<Array<MacroMetadataMutation>>();
	}

	/** Prepend a metadata entry for `typeKey` (`BaseType.meta.add`, newest-first like Haxe 4.3.7). */
	public function add(typeKey:String, name:String, params:Null<Array<Expr>>, pos:Position):Void {
		final entry:MetadataEntry = {
			name: name,
			params: params == null ? [] : params.copy(),
			pos: pos
		};
		mutationsFor(typeKey).push(AddMetadata(entry));
	}

	/** Remove all metadata entries named `name` on `typeKey` (`BaseType.meta.remove`). */
	public function remove(typeKey:String, name:String):Void {
		mutationsFor(typeKey).push(RemoveMetadata(name));
	}

	/** True when at least one `add` or `remove` has been recorded for `typeKey`. */
	public function hasMutations(typeKey:String):Bool {
		final list = mutationsByType.get(typeKey);
		return list != null && list.length > 0;
	}

	/**
		Clear recorded mutations for `typeKey` after they have been flushed onto the rebuilt
		`HxClassDecl` metadata so subsequent lookups do not replay the same additions a second time.
	**/
	public function clearType(typeKey:String):Void {
		if (typeKey != null)
			mutationsByType.remove(typeKey);
	}

	/** Create a deep-copied snapshot of all pending metadata mutations for rerun rollback. */
	public function clone():MacroTypeMetadataOverlay {
		final copy = new MacroTypeMetadataOverlay();
		for (key in mutationsByType.keys()) {
			final list = mutationsByType.get(key);
			if (list != null)
				copy.mutationsByType.set(key, list.copy());
		}
		return copy;
	}

	/** Replace all pending metadata mutations with those captured in `snapshot`. */
	public function restoreFrom(snapshot:Null<MacroTypeMetadataOverlay>):Void {
		final existingKeys = new Array<String>();
		for (key in mutationsByType.keys())
			existingKeys.push(key);
		for (key in existingKeys)
			mutationsByType.remove(key);
		if (snapshot == null)
			return;
		for (key in snapshot.mutationsByType.keys()) {
			final list = snapshot.mutationsByType.get(key);
			if (list != null)
				mutationsByType.set(key, list.copy());
		}
	}

	/** Apply recorded mutations for `typeKey` onto a parsed `Metadata` array. */
	public function applyToMetadata(typeKey:String, original:Null<Metadata>):Metadata {
		var out:Metadata = original == null ? [] : original.copy();
		final mutations = mutationsByType.get(typeKey);
		if (mutations == null || mutations.length == 0)
			return out;
		for (mutation in mutations) {
			switch mutation {
				case AddMetadata(entry):
					final next:Metadata = [entry];
					for (existing in out)
						next.push(existing);
					out = next;
				case RemoveMetadata(name):
					final kept:Metadata = [];
					for (existing in out)
						if (existing.name != name)
							kept.push(existing);
					out = kept;
			}
		}
		return out;
	}

	/**
		Apply recorded mutations for `typeKey` onto raw parser metadata strings (`HxClassDecl.getMetadata`).

		Non-`@` entries (such as modifier flags `"final"` / `"abstract"` or internal compiler
		markers `"__hxhx_*"`) are never removed. Added entries are formatted via
		`MacroDefinitionImport.formatMetadataEntry` and prepended newest-first to match upstream
		Haxe 4.3.7 (`BaseType.meta.add`).
	**/
	public function applyToRawMetadata(typeKey:String, originalRaw:Null<Array<String>>, label:String):Array<String> {
		var out = originalRaw == null ? new Array<String>() : originalRaw.copy();
		final mutations = mutationsByType.get(typeKey);
		if (mutations == null || mutations.length == 0)
			return out;
		for (mutation in mutations) {
			switch mutation {
				case AddMetadata(entry):
					final next = [MacroDefinitionImport.formatMetadataEntry(entry, label)];
					for (existing in out)
						next.push(existing);
					out = next;
				case RemoveMetadata(name):
					final kept = new Array<String>();
					for (raw in out) {
						final parsedName = rawMetadataName(raw);
						if (parsedName == null || parsedName != name)
							kept.push(raw);
					}
					out = kept;
			}
		}
		return out;
	}

	function mutationsFor(typeKey:String):Array<MacroMetadataMutation> {
		var list = mutationsByType.get(typeKey);
		if (list == null) {
			list = new Array<MacroMetadataMutation>();
			mutationsByType.set(typeKey, list);
		}
		return list;
	}

	/** Extract the metadata name (`":depends"`, `"tag"`) from a raw `@...` entry, or `null` for non-`@` markers. */
	public static function rawMetadataName(entry:Null<String>):Null<String> {
		if (entry == null)
			return null;
		final trimmed = StringTools.trim(entry);
		if (!StringTools.startsWith(trimmed, "@"))
			return null;
		final body = trimmed.substr(1);
		final open = body.indexOf("(");
		final name = StringTools.trim(open < 0 ? body : body.substr(0, open));
		return name.length == 0 ? null : name;
	}
}

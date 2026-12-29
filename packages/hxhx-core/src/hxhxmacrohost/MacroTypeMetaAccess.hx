package hxhxmacrohost;

import haxe.macro.Expr;

/**
	Plugin-side `MetaAccess` state for one decoded `BaseType` or field (`MacroTypeWire`).

	Why a separate class
	- A `MetaAccess` exposes five callbacks (`get`, `extract`, `add`, `remove`, `has`) over one
	  mutable entry list. Keeping the entry list in a concrete class instance lets `remove` replace
	  the array cleanly without `Array.resize` (not in Stage3's `HxBootArray`) and lets
	  `MacroTypeWire` bind every `MetaAccess` callback as a single-expression closure.
	- Putting it in its own module avoids Stage3's module-local private helper-stub path while
	  keeping `MacroTypeWire` focused on type decoding.

	Behavior
	- In the standalone WireHost the compiler owns a request-local snapshot. Preprocessing
	  mutates its metadata (including field metadata) without changing the stock frontend.
	- The standalone frontend also owns the decoded TVars in each expression. Passes
	  can mark an unused inline temporary on that TVar without a type handle.
	- When `handle >= 0` and `call != null` (a compiler `BaseType`: `ClassType`, `EnumType`,
	  `AbstractType`, `DefType`), `add` sends `MacroContextWire.TYPE_META_ADD` and prepends to the
	  local entry list (matching upstream Haxe 4.3.7 where `meta.extract(name)[0]` is the newest
	  entry); `remove` sends `MacroContextWire.TYPE_META_REMOVE` and drops matching entries
	  locally so immediate `has`/`extract`/`get` calls see the mutation without another
	  `type.refGet` round-trip.
	- When `handle < 0` or `call == null` (field metadata or unbacked local metadata in pure unit
	  tests), reads work locally and `add` / `remove` throw an explicit unsupported error without
	  sending an invalid handle.
**/
class MacroTypeMetaAccess {
	final call:String->String;
	final handle:Int;
	final localVariable:Bool;
	var entries:Metadata;

	public function new(call:String->String, handle:Int, entries:Metadata, localVariable:Bool = false) {
		this.call = call;
		this.handle = handle;
		this.localVariable = localVariable;
		this.entries = entries == null ? [] : entries;
	}

	/** Return a shallow copy of the current metadata entries. */
	public function get():Metadata
		return entries.copy();

	/** Return all metadata entries whose name equals `name`, in order. */
	public function extract(name:String):Array<MetadataEntry> {
		final out:Array<MetadataEntry> = [];
		for (entry in entries)
			if (entry.name == name)
				out.push(entry);
		return out;
	}

	/** Return whether at least one metadata entry has name `name`. */
	public function has(name:String):Bool
		return extract(name).length > 0;

	/** Prepend metadata `(name, params, pos)` on the host type handle and locally (newest first). */
	public function add(name:String, params:Array<Expr>, pos:Position):Void {
		final actualParams:Array<Expr> = params == null ? [] : params.copy();
		#if !reflaxe_wire_host
		if (!localVariable) {
			if (handle < 0 || call == null)
				throw "macro context: unsupported: changing metadata without a compiler type handle (MetaAccess.add) is not available in hxhx yet";
			MacroContextWire.readUnit(call(MacroContextWire.requestTypeMetaAdd(handle, name, actualParams, pos)));
		}
		#end
		final added:MetadataEntry = {name: name, params: actualParams, pos: pos};
		final next:Metadata = [added];
		for (existing in entries)
			next.push(existing);
		entries = next;
	}

	/** Remove all entries named `name` on the host type handle and locally. */
	public function remove(name:String):Void {
		#if !reflaxe_wire_host
		if (!localVariable) {
			if (handle < 0 || call == null)
				throw "macro context: unsupported: changing metadata without a compiler type handle (MetaAccess.remove) is not available in hxhx yet";
			MacroContextWire.readUnit(call(MacroContextWire.requestTypeMetaRemove(handle, name)));
		}
		#end
		final kept:Metadata = [];
		for (entry in entries)
			if (entry.name != name)
				kept.push(entry);
		entries = kept;
	}
}

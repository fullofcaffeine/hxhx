package hxhx.macro;

/**
	Saved handle-validity state of an enclosing macro call when a nested macro call (such as a
	`@:genericBuild` triggered inside `Context.typeof`) executes before the outer call finishes.
**/
typedef MacroTypeHandleScope = {
	final call:Int;
	final issuedIn:Array<Int>;
}

/**
	The type handles of one compilation.

	A `Ref` in a plugin is one of these handles (`hxhxmacrohost.MacroTypeWire`). The same
	declaration gets the same handle for the whole compilation (it is interned by name), but a
	handle is valid only in the macro call that last received it: `beginCall` makes every older
	handle stale, and a stale or unknown handle is an `invalid` request.

	Nested macro calls (for example, an expression macro calling `Context.typeof` on a
	`@:genericBuild` type) bracket themselves with `enterCallScope` / `exitCallScope`. Inside the
	nested call, `beginCall` still isolates the nested call with a fresh call id; on exit, the
	enclosing call's handles are restored so the outer macro can continue reading handles it
	received before the nested call ran.
**/
class MacroTypeHandles {
	static var entries:Array<MacroTypeEntry> = [];
	static var issuedIn:Array<Int> = [];
	static var interned = new haxe.ds.StringMap<Int>();
	static var call = 0;
	static var nextCall = 0;
	static var activeDepth = 0;

	/**
		The hook lifecycle is one outer call, released by reset at request teardown.
		Any declaration invoked during or between callbacks borrows a nested scope,
		so returning from it restores the handles captured by earlier callbacks.
	**/
	public static function beginHookScope():Void {
		if (activeDepth != 0)
			throw "cannot start generation inside a macro call";
		beginCall();
		activeDepth = 1;
	}

	/** A macro call starts: handles given to earlier calls become stale. */
	public static function beginCall():Void {
		nextCall++;
		call = nextCall;
	}

	/**
		Mark entry into a macro call that may invoke nested macros.

		Returns `null` for a top-level call, or the enclosing call's validity snapshot for a nested
		call. Every `enterCallScope` must be paired with `exitCallScope` on both normal return and
		error paths.
	**/
	public static function enterCallScope():Null<MacroTypeHandleScope> {
		final saved:Null<MacroTypeHandleScope> = activeDepth > 0 ? {call: call, issuedIn: issuedIn.copy()} : null;
		activeDepth++;
		return saved;
	}

	/** Restore the enclosing macro call's handle validity after a nested call completes. */
	public static function exitCallScope(saved:Null<MacroTypeHandleScope>):Void {
		if (activeDepth > 0)
			activeDepth--;
		if (saved != null) {
			call = saved.call;
			for (index in 0...saved.issuedIn.length)
				if (saved.issuedIn[index] == saved.call)
					issuedIn[index] = saved.call;
		}
	}

	/** The handle of `entry`; with a `key`, the same handle as earlier entries with that key. */
	public static function issue(key:Null<String>, entry:MacroTypeEntry):Int {
		if (key != null && interned.exists(key)) {
			final handle = interned.get(key);
			// The index may have been rebuilt since; keep this call's facts.
			entries[handle] = entry;
			issuedIn[handle] = call;
			return handle;
		}
		final handle = entries.length;
		entries.push(entry);
		issuedIn.push(call);
		if (key != null)
			interned.set(key, handle);
		return handle;
	}

	public static function get(handle:Int):MacroTypeEntry {
		if (handle < 0 || handle >= entries.length)
			throw "unknown type handle " + handle;
		if (issuedIn[handle] != call)
			throw "type handle " + handle + " is stale: an earlier macro call received it";
		return entries[handle];
	}

	public static function reset():Void {
		entries = [];
		issuedIn = [];
		interned = new haxe.ds.StringMap<Int>();
		call = 0;
		nextCall = 0;
		activeDepth = 0;
	}
}

package hxhxmacrohost;

import haxe.macro.Type.Ref;

/**
	The compiler's handles for one kind of `Ref` that `MacroTypeWire` built.

	A ref is found by identity, and each compiler handle is cached to one canonical `Ref` instance
	per wire session so repeated wire decodes (across `typeof`, `follow`, `params`, and `fields`)
	preserve physical `Ref` identity (`==`). `Ref` is a structure, and `==` on structures is
	physical equality, in the interpreter and in a Stage3 plugin
	(`Stage3OcamlClassStorage.usesIdentity`). A `Ref` that the macro built itself is not found here.
**/
class MacroTypeRefHandles<T> {
	var refs:Array<Ref<T>> = [];
	var handles:Array<Int> = [];

	public function new() {}

	/** Drop all cached handle-to-Ref mappings at a macro call boundary. */
	public function clear():Void {
		refs = [];
		handles = [];
	}

	/** Return the canonical `Ref` already decoded for `handle`, or `null` on a miss. */
	public function refForHandle(handle:Int):Null<Ref<T>> {
		for (index in 0...handles.length)
			if (handles[index] == handle)
				return refs[index];
		return null;
	}

	/** Remember `entryRef` with its handle, and return it. */
	public function remember(entryRef:Ref<T>, handle:Int):Ref<T> {
		refs.push(entryRef);
		handles.push(handle);
		return entryRef;
	}

	/** Whether `entryRef` was issued by this wire decoder and carries a compiler handle. */
	public function hasHandle(entryRef:Ref<T>):Bool {
		for (index in 0...refs.length)
			if (refs[index] == entryRef)
				return true;
		return false;
	}

	/** The handle of `entryRef`; a ref this store did not remember is `invalid`. */
	public function handleOf(entryRef:Ref<T>):Int {
		for (index in 0...refs.length)
			if (refs[index] == entryRef)
				return handles[index];
		throw "macro context: invalid: this Ref was not given by the compiler, so it cannot be sent back";
	}
}

package hxhxmacrohost;

import haxe.ds.IntMap;
import haxe.ds.ObjectMap;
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
	final byHandle = new IntMap<Ref<T>>();
	final byRef = new ObjectMap<Ref<T>, Int>();

	final cacheValues:Bool;
	final currentGeneration:Null<() -> Int>;

	/** A bare identity table leaves caller-owned refs untouched. Wire tables also enforce the call boundary. */
	public function new(cacheValues:Bool = false, ?currentGeneration:() -> Int) {
		this.cacheValues = cacheValues;
		this.currentGeneration = currentGeneration;
	}

	/** Drop all cached handle-to-Ref mappings at a macro call boundary. */
	public function clear():Void {
		byHandle.clear();
		byRef.clear();
	}

	/** Return the canonical `Ref` already decoded for `handle`, or `null` on a miss. */
	public function refForHandle(handle:Int):Null<Ref<T>> {
		return byHandle.get(handle);
	}

	/** Register a freshly decoded ref on a cache miss. */
	public function remember(entryRef:Ref<T>, handle:Int):Ref<T> {
		final canonical:Ref<T> = currentGeneration == null ? entryRef : {
			get: new MacroWireValue<T>(entryRef.get, currentGeneration, cacheValues).get,
			toString: entryRef.toString
		};
		byHandle.set(handle, canonical);
		byRef.set(canonical, handle);
		return canonical;
	}

	/** A copied object can carry the same map key on JS. Only the original ref may use the handle. */
	function verifiedHandle(entryRef:Ref<T>):Null<Int> {
		final handle = byRef.get(entryRef);
		return handle != null && byHandle.get(handle) == entryRef ? handle : null;
	}

	/** Whether `entryRef` was issued by this wire decoder and carries a compiler handle. */
	public function hasHandle(entryRef:Ref<T>):Bool {
		return verifiedHandle(entryRef) != null;
	}

	/** The handle of `entryRef`; a ref this store did not remember is `invalid`. */
	public function handleOf(entryRef:Ref<T>):Int {
		final handle = verifiedHandle(entryRef);
		if (handle != null)
			return handle;
		throw "macro context: invalid: this Ref was not given by the compiler, so it cannot be sent back";
	}
}

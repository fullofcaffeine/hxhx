import haxe.macro.Type.Ref;
import hxhxmacrohost.IMacroHost;
import hxhxmacrohost.MacroHost;
import hxhxmacrohost.MacroTypeRefHandles;
import hxhxmacrohost.UnsupportedMacroHost;

/** Exercise the same request and wire contracts in the interpreter and JavaScript. */
class M14IMacroHostContractTest {
	static function require(ok:Bool, message:String):Void {
		if (!ok)
			throw message;
	}

	static function failure(fn:Void->Void):haxe.Exception {
		try {
			fn();
		} catch (error:haxe.Exception) {
			return error;
		}
		throw "Expected an exception";
	}

	static function unbound():Void {
		require(!MacroHost.hasActive(), "Leaked a host across requests");
		require(failure(() -> MacroHost.current()).message == "MacroHost.current() requires an active macro host", "Missing host diagnostic");
	}

	static function scopes():Void {
		unbound();
		final outer:IMacroHost = new UnsupportedMacroHost("outer");
		final inner:IMacroHost = new UnsupportedMacroHost("inner");
		final problem = new haxe.Exception("callback failed");
		final result = MacroHost.withHost(outer, () -> {
			require(MacroHost.hasActive() && MacroHost.current() == outer, "Missing outer host");
			final value = MacroHost.withHost(inner, () -> {
				require(MacroHost.current() == inner, "Missing inner host");
				return 42;
			});
			require(MacroHost.current() == outer, "Normal exit lost the outer host");
			final error = failure(() -> MacroHost.withHost(inner, () -> {
				require(MacroHost.current() == inner, "Missing throwing host");
				throw problem;
			}));
			require(error == problem && MacroHost.current() == outer, "Exceptional exit changed the exception or lost the outer host");
			require(failure(() -> MacroHost.current().getType("Example")).message == "IMacroHost.getType is not supported by outer",
				"Missing lookup diagnostic");
			require(failure(() -> outer.reset()).message == "IMacroHost.reset is not supported by outer", "Missing teardown diagnostic");
			return value;
		});
		require(result == 42, "Lost callback result");
		unbound();
		require(failure(() -> MacroHost.withHost(inner, () -> {
			throw "failed request";
		})).message == "failed request", "Lost request error");
		unbound();
		MacroHost.withHost(outer, () -> {
			MacroHost.withHost(inner, MacroHost.clear);
			unbound();
		});
		unbound();
	}

	static function reject(store:MacroTypeRefHandles<Int>, ref:Ref<Int>):Void {
		require(!store.hasHandle(ref), "Accepted a foreign ref");
		require(failure(() -> store.handleOf(ref)).message.indexOf("this Ref was not given by the compiler") >= 0, "Missing invalid ref diagnostic");
	}

	static function handles():Void {
		final store = new MacroTypeRefHandles<Int>();
		final refs:Array<Ref<Int>> = [];
		// Even identical callbacks and labels do not make two refs interchangeable.
		final read = () -> 7;
		final label = () -> "same";
		for (i in 0...4096) {
			final ref:Ref<Int> = {get: read, toString: label};
			final handle = i * 17;
			require(store.refForHandle(handle) == null, "Unexpected cache hit");
			require(store.remember(ref, handle) == ref, "Changed ref during registration");
			refs.push(ref);
		}
		for (i in 0...refs.length) {
			final index = refs.length - 1 - i;
			final ref = refs[index];
			final handle = index * 17;
			require(store.refForHandle(handle) == ref, "Lost canonical ref");
			require(store.hasHandle(ref) && store.handleOf(ref) == handle, "Wrong reverse lookup");
		}
		final other = new MacroTypeRefHandles<Int>();
		reject(store, {get: read, toString: label});
		#if js
		// Haxe 4.3.7's JS ObjectMap keys can carry an enumerable ID. Copying it must not grant access.
		final original:{ > Ref<Int>, ?__id__:Int} = {get: read, toString: label};
		store.remember(original, 1);
		final copy = {get: read, toString: label, __id__: original.__id__};
		reject(store, copy);
		#end
		final foreign = other.remember({get: read, toString: label}, 0);
		reject(store, foreign);
		store.clear();
		require(store.refForHandle(0) == null, "Stale handle after clear");
		reject(store, refs[0]);
		store.remember(foreign, 0);
		require(store.refForHandle(0) == foreign && store.handleOf(foreign) == 0, "Could not reuse a cleared handle");
		reject(store, refs[0]);
	}

	static function main():Void {
		scopes();
		handles();
		trace("M14_IMACRO_HOST_CONTRACT:PASS");
	}
}

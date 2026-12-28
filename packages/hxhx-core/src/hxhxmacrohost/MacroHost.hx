package hxhxmacrohost;

/**
	Dynamically scopes the host for synchronous, re-entrant macro calls. A nested call
	can temporarily bind a different host without taking ownership of either host.
**/
class MacroHost {
	static final hosts:Array<IMacroHost> = [];

	public static function hasActive():Bool
		return hosts.length != 0;

	public static function current():IMacroHost {
		if (!hasActive())
			throw "MacroHost.current() requires an active macro host";
		return hosts[hosts.length - 1];
	}

	/** Pop on both exits so a failing macro cannot leave its host bound for the next request. */
	public static function withHost<T>(host:IMacroHost, fn:Void->T):T {
		if (host == null)
			throw "MacroHost.withHost() requires a non-null macro host";
		hosts.push(host);
		final result = try {
			fn();
		} catch (error:haxe.Exception) {
			hosts.pop();
			throw error;
		}
		hosts.pop();
		return result;
	}

	/** Forget every binding at request teardown. Unwinding a cleared scope cannot restore it. */
	public static function clear():Void
		hosts.resize(0);
}

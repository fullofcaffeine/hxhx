package hxhxmacrointerp;

import haxe.ds.IntMap;

typedef MacroInterpCell = {var value:MacroInterpValue;}

/** Each activation allocates new cells. A lookup returns the original cell so writers
	and readers in sibling closures share state even after their caller has returned. */
class MacroInterpEnv {
	final cells = new IntMap<MacroInterpCell>();
	final parent:Null<MacroInterpEnv>;

	public final receiver:Null<MacroInterpValue>;
	public final owner:Null<MacroInterpClass>;

	public function new(?parent:MacroInterpEnv, ?receiver:MacroInterpValue, ?owner:MacroInterpClass) {
		this.receiver = receiver ?? parent?.receiver;
		this.owner = owner ?? parent?.owner;
		this.parent = parent;
	}

	public function bind(id:Int, value:MacroInterpValue):MacroInterpCell {
		final cell = {value: value};
		cells.set(id, cell);
		return cell;
	}

	public function lookup(id:Int):MacroInterpCell {
		final cell = cells.get(id);
		if (cell != null)
			return cell;
		if (parent != null)
			return parent.lookup(id);
		throw new MacroInterpUnsupportedError('Unbound local #$id');
	}
}

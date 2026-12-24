class BasePos {
	public final index:Int;
	public final line:Int;
	public final column:Int;

	public function new(index:Int, line:Int, column:Int) {
		this.index = index;
		this.line = line;
		this.column = column;
	}

	public function getIndex():Int {
		return index;
	}

	public function getLine():Int {
		return line;
	}

	public function getColumn():Int {
		return column;
	}

	public function toString():String {
		return 'line $line, col $column';
	}
}

package report;

enum Reading {
	Empty;
	Total(value:Int);
}

class Tally {
	static final threshold:Int = 2;

	final offset:Int;

	public function new(offset:Int) {
		this.offset = offset;
	}

	public function measure(values:Array<Int>):Reading {
		var total = this.offset;
		var i = 0;
		while (i < values.length) {
			if (values[i] >= threshold)
				total += values[i];
			i++;
		}
		return values.length == 0 ? Empty : Total(total);
	}
}

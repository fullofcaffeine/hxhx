package report;

import report.Tally;
import report.Tally.Reading;

class Main {
	static function label(reading:Reading):String {
		return switch reading {
			case Empty: "empty";
			case Total(value): "total=" + value;
		}
	}

	static function main():Void {
		final tally = new Tally(Adjustment.initial(new Adjustment(1), {name: "start", amount: 2}));
		Sys.println(label(tally.measure([1, 2, 3])));
		Sys.println(label(tally.measure([])));
	}
}

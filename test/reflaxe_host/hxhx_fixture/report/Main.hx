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
		run();
	}

	public static function run():Void {
		final tally = new Inherited(Adjustment.initial(new Adjustment(1), {name: "start", amount: 2}));
		Sys.println(label(tally.measure([tally.extra, 2, 3])));
		Sys.println(label(tally.measure([])));
	}
}

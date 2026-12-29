package report;

import report.Tally;
import report.Tally.Reading;

class Main {
	static function label(reading:Reading):String {
		return switch reading {
			case Empty: "EMPTY";
			case Total(value): "TOTAL=" + value;
		}
	}

	static function main():Void {
		run();
	}

	/** The filtered host needs the inline library body even though it emits no StringTools module. */
	static inline function printLines(lines:Array<String>):Void {
		for (line in lines)
			if (StringTools.contains(line, "T"))
				Sys.println(line.toLowerCase());
	}

	public static function run():Void {
		final tally = new Inherited(Adjustment.initial(new Adjustment(1), {name: "start", amount: 2}));
		printLines([label(tally.measure([tally.extra, 2, 3])), label(tally.measure([])), "SKIP"]);
	}
}

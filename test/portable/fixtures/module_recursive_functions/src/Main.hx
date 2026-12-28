/** Keeps an enum declaration in the same program as a recursive module group. */
enum Marker {
	Ready;
}

/** Both original module paths must remain callable after recursive grouping. */
class Main {
	static function describe(label:Null<CycleRight.Label>):String {
		if (label == null)
			return "missing";
		return switch (label) {
			case Ready: "present";
			case Busy: "waiting";
			case Done: "finished";
		}
	}

	static function main() {
		final label = CycleRight.Label.Ready;
		if (CycleRight.pick({count: 1, label: label}) != label || CycleRight.pick({count: 0, label: label}) != null)
			throw "nullable label changed";
		if (CycleRight.status(CycleRight.State.Active) != CycleRight.State.Active || CycleRight.names(["ok"])[0] != "ok")
			throw "abstract storage changed";
		final selected = CycleRight.pick({count: 1, label: label});
		if (describe(selected) != "present" || describe(null) != "missing")
			throw "nullable label switch changed";
		if (selected == null || [(selected : String)].join("") != "ready")
			throw "nullable label failed to narrow";
		final marker = Marker.Ready;
		switch (marker) {
			case Ready:
				Sys.println(CycleLeft.value(3));
				Sys.println(CycleRight.value(4));
				Sys.println(CycleLeft.tag);
		}
		final left = new TypeLeft();
		final right = new TypeRight();
		if (TypeLeft.create(right).other != right)
			throw "factory did not call the constructor";
		left.other = right;
		right.other = left;
		if (left.other != right || right.other != left)
			throw "mutually referential record identity changed";
		Sys.println(TypeLeft.tag + ":" + TypeRight.tag);
	}
}

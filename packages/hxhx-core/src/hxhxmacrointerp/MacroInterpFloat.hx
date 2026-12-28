package hxhxmacrointerp;

/** Stock eval chooses the first of 12, 15 and 18 significant digits that
	round-trips. Build the exact decimal once so hosts with shorter default
	formatting don't lose low digits before rounding. */
function decimal(f:Float, vm:Null<MacroTypedExprInterp>):String {
	if (!Math.isFinite(f))
		return Math.isNaN(f) ? "nan" : f > 0 ? "infinity" : "neg_infinity";
	if (f == 0)
		return 1 / f < 0 ? "-0" : "0";
	if (f < 0)
		return "-" + decimal(-f, vm);
	if (f <= 2147483647 && Std.int(f) == f)
		return Std.string(Std.int(f));
	var n = f;
	var power = 0;
	while (n >= 9007199254740992.0) {
		n /= 2;
		power++;
	}
	while (n % 1 != 0) {
		n *= 2;
		power--;
	}
	// Negative powers of two become powers of five and a decimal point shift.
	// Chunks of seven digits keep every product and carry below 2^53.
	final shift = power < 0 ? power : 0;
	final chunks = [];
	while (n > 0) {
		chunks.push(Std.int(n % 10000000));
		n = Math.ffloor(n / 10000000);
	}
	while (power != 0) {
		final step = Std.int(Math.min(Math.abs(power), 10));
		final factor = Math.pow(power < 0 ? 5 : 2, step);
		power += power < 0 ? step : -step;
		vm?.spend(chunks.length);
		var carry = 0;
		for (i in 0...chunks.length) {
			final product = chunks[i] * factor + carry;
			chunks[i] = Std.int(product % 10000000);
			carry = Std.int(product / 10000000);
		}
		if (carry > 0)
			chunks.push(carry);
	}
	var digits = Std.string(chunks.pop());
	while (chunks.length > 0)
		digits += StringTools.lpad(Std.string(chunks.pop()), "0", 7);
	for (precision in [12, 15, 18]) {
		var exp = digits.length + shift - 1;
		var s = digits.substr(0, precision);
		final next = digits.charAt(precision);
		if (next > "5" || (next == "5" && (digits.length > precision + 1 || s.charCodeAt(precision - 1) % 2 == 1))) {
			// Carry through the significant digits before removing trailing zeros.
			var i = s.length;
			while (i > 0 && s.charAt(i - 1) == "9")
				i--;
			s = i == 0 ? "1" : s.substr(0, i - 1) + String.fromCharCode(StringTools.fastCodeAt(s, i - 1) + 1);
			if (i == 0)
				exp++;
		}
		while (StringTools.endsWith(s, "0"))
			s = s.substr(0, s.length - 1);
		final point = exp < -4 || exp >= precision ? 1 : exp + 1;
		if (point <= 0)
			s = "0." + StringTools.lpad(s, "0", s.length - point);
		else if (point < s.length)
			s = s.substr(0, point) + "." + s.substr(point);
		else
			s = StringTools.rpad(s, "0", point);
		if (exp < -4 || exp >= precision)
			s += (exp < 0 ? "e-" : "e+") + StringTools.lpad(Std.string(Std.int(Math.abs(exp))), "0", 2);
		if (Std.parseFloat(s) == f)
			return s;
	}
	throw new MacroInterpUnsupportedError("Cannot format number");
}

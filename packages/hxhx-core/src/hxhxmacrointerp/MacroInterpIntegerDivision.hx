package hxhxmacrointerp;

import haxe.Int64;

/** Divide unsigned magnitudes one bit at a time. The remainder before
	each shift is smaller than the divisor (at most 2^63), so the shift
	is exact even for the most negative signed operand. Restore signs
	only at the end to truncate toward zero. */
function divide(a:Int64, b:Int64):{quotient:Int64, modulus:Int64} {
	if (b == 0)
		throw "divide by zero";
	final numerator = a < 0 ? -a : a;
	final denominator = b < 0 ? -b : b;
	var quotient = Int64.ofInt(0);
	var remainder = Int64.ofInt(0);
	var bit = 64;
	while (bit > 0) {
		bit--;
		remainder = (remainder << 1) | ((numerator >>> bit) & 1);
		if (Int64.ucompare(remainder, denominator) >= 0) {
			remainder -= denominator;
			quotient |= Int64.ofInt(1) << bit;
		}
	}
	return {quotient: (a < 0) != (b < 0) ? -quotient : quotient, modulus: a < 0 ? -remainder : remainder};
}

/** Formatting uses the same signed division as the interpreted operators.
	No magnitude has to fit into a host Float or a positive signed Int64. */
function decimal(value:Int64):String {
	final negative = value < 0;
	var digits = "";
	do {
		final parts = divide(value, Int64.ofInt(10));
		final digit = Int64.toInt(parts.modulus);
		digits = String.fromCharCode("0".code + (negative ? -digit : digit)) + digits;
		value = parts.quotient;
	} while (value != 0);
	return negative ? "-" + digits : digits;
}

/**
	Identify the bare, nonempty trace syntax owned by the language. With no-traces,
	its operands are not typed or evaluated, even when a local has the same name.
	Qualified calls, parenthesized callees, and empty calls remain ordinary calls.
	Enabled logging keeps a language operation, not a callable declaration.
 */
function isLanguageCall(expression:HxExpr):Bool {
	return switch expression {
		case ECall(EIdent(name), arguments): arguments.length > 0 && (name == "trace" || isTraceLineMarker(name));
		case _: false;
	};
}

private inline final TRACE_LINE_MARKER_PREFIX = "__hxhx_trace_at_";

/** A trace in an arrow body retains its source line and still returns Void. */
function isTraceLineMarker(marker:String):Bool {
	if (!StringTools.startsWith(marker, TRACE_LINE_MARKER_PREFIX))
		return false;
	final digits = marker.substr(TRACE_LINE_MARKER_PREFIX.length);
	if (!HxIntegerLiteral.isDecimalDigits(digits))
		return false;
	final line = Std.parseInt(digits);
	return line != null && line > 0;
}

/** Apply request policy before typing any operands of the language operation. */
function isDisabled(expression:HxExpr, disabled:Bool):Bool
	return disabled && isLanguageCall(expression);

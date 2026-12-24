package backend.js;

import TypedExactStaticCallSource.TypedExactStaticCall;

/**
	Emit JavaScript syntax from its selected target API declaration. Aliased calls
	keep that owner; unrelated or bodied methods with the same short name stay
	ordinary. Operands appear once in their native operator positions, with
	parentheses preserving JavaScript precedence and receiver/operand evaluation order.
 */
function emit(call:TypedExactStaticCall, operand:HxExpr->String, inlineCode:Array<HxExpr>->String):Null<String> {
	if (call.owner != "js.Syntax" || call.hasBody)
		return null;
	return switch call.method {
		case "code":
			if (call.arguments.length == 0)
				throw "JavaScript code requires its selected string literal template";
			final template = constantString(call.arguments[0]);
			if (template == null)
				throw "JavaScript code requires a constant string literal template";
			final normalized = call.arguments[0].match(EString(_)) ? call.arguments : [HxExpr.EString(template)].concat(call.arguments.slice(1));
			inlineCode(normalized);
		case "plainCode":
			if (call.arguments.length != 1)
				throw "JavaScript plainCode requires its selected one-argument string literal contract";
			final raw = constantString(call.arguments[0]);
			if (raw == null)
				throw "JavaScript plainCode requires a constant string literal";
			raw;
		case "delete":
			if (call.arguments.length != 2 || call.resultType != "Bool")
				throw "JavaScript delete requires its selected two-argument Bool contract";
			"(delete (" + operand(call.arguments[0]) + ")[" + operand(call.arguments[1]) + "])";
		case "construct":
			if (call.arguments.length == 0)
				throw "JavaScript construct requires its selected constructor operand";
			// The API's literal-string overload names native syntax. Every other
			// operand is a runtime constructor expression, evaluated once before
			// its arguments. Parentheses keep calls and member accesses grouped.
			final constructor = switch call.arguments[0] {
				case EString(name): name;
				case value: operand(value);
			};
			"new (" + constructor + ")(" + call.arguments.slice(1).map(operand).join(", ") + ")";
		case "instanceof":
			if (call.arguments.length != 2 || call.resultType != "Bool")
				throw "JavaScript instanceof requires its selected two-argument Bool contract";
			"((" + operand(call.arguments[0]) + ") instanceof (" + operand(call.arguments[1]) + "))";
		case "typeof":
			if (call.arguments.length != 1 || call.resultType != "String")
				throw "JavaScript typeof requires its selected one-argument String contract";
			"(typeof (" + operand(call.arguments[0]) + "))";
		case "strictEq":
			if (call.arguments.length != 2 || call.resultType != "Bool")
				throw "JavaScript strictEq requires its selected two-argument Bool contract";
			"((" + operand(call.arguments[0]) + ") === (" + operand(call.arguments[1]) + "))";
		case "strictNeq":
			if (call.arguments.length != 2 || call.resultType != "Bool")
				throw "JavaScript strictNeq requires its selected two-argument Bool contract";
			"((" + operand(call.arguments[0]) + ") !== (" + operand(call.arguments[1]) + "))";
		case "field":
			if (call.arguments.length != 2)
				throw "JavaScript field requires its selected two-argument contract";
			final receiver = "(" + operand(call.arguments[0]) + ")";
			final literalName = constantString(call.arguments[1]);
			if (literalName != null) "(" + receiver + JsNameMangler.propertySuffix(literalName) + ")" else "(" + receiver + "[" + operand(call.arguments[1])
				+ "])";
		case other:
			throw "Unsupported JavaScript syntax intrinsic: js.Syntax." + other;
	};
}

private function constantString(expr:HxExpr):Null<String> {
	return switch expr {
		case EString(value): value;
		case EParenthesized(inner, _): constantString(inner);
		case _: null;
	};
}

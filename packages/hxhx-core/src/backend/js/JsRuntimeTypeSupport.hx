package backend.js;

/** Consume the original projected occurrence before rendering its operand exactly once. */
function emit(expression:HxExpr, scope:JsEmitScope):String {
	if (scope == null || scope.runtimeTypes == null)
		throw "JavaScript runtime type operand requires its exact executable scope";
	final occurrence = scope.runtimeTypes.requireOccurrence(expression);
	final reference = scope.runtimeTypes.reference(occurrence.getTarget());
	final value = occurrence.getValue();
	if (value == null)
		return reference;
	final operand = JsExprEmitter.emit(value, scope);
	return switch occurrence.getTarget().getKind() {
		// Haxe's JavaScript Array check uses prototype identity, including its
		// cross-realm behavior. Interface metadata cannot confer core membership.
		case ArrayCore: "((" + operand + ") instanceof " + reference + ")";
		// A String instance test checks the primitive representation. Boxed
		// strings and replacement constructors do not change this contract.
		case StringCore: "(typeof (" + operand + ") === \"string\")";
		// Int checks signed 32-bit integer numbers without re-evaluating the operand.
		case IntCore: "$hx_is_int(" + operand + ")";
		// Float and Bool check primitive JavaScript typeof representations.
		case FloatCore: "(typeof (" + operand + ") === \"number\")";
		case BoolCore: "(typeof (" + operand + ") === \"boolean\")";
		case DynamicCore: "((" + operand + ") != null)";
		case ClassCore: "$hx_is_class(" + operand + ")";
		case EnumCore: "$hx_is_enum(" + operand + ")";
		case EnumDeclaration(_): "$hx_is_enum_value(" + operand + ", " + reference + ")";
		case Nominal(_): "__hx_is_nominal(" + operand + ", " + reference + ")";
	};
}

/**
	Read the native constructor at the occurrence, after any left-operand effects.
	The accessor's dollar sign cannot occur in a mangled source local. Its outer
	scope keeps an Array-named parameter from replacing the type operand.
 */
function arrayReference():String {
	return "$hx_array_type()";
}

/** String class values observe the host constructor; instance checks use primitive representation instead. */
function stringReference():String {
	return "$hx_string_type()";
}

/** Int uses a dedicated sentinel object distinct from Number, matching upstream Haxe 4.3.7 JS. */
function intReference():String {
	return "$hx_int_type()";
}

/** Float observes the host Number constructor; instance checks use primitive typeof === "number". */
function floatReference():String {
	return "$hx_float_type()";
}

/** Bool observes the host Boolean constructor; instance checks use primitive typeof === "boolean". */
function boolReference():String {
	return "$hx_bool_type()";
}

/** Dynamic uses a dedicated sentinel object matching upstream Haxe 4.3.7 JS. */
function dynamicReference():String {
	return "$hx_dynamic_type()";
}

/** Class uses a dedicated sentinel object matching upstream Haxe 4.3.7 JS. */
function classReference():String {
	return "$hx_class_type()";
}

/** Enum uses a dedicated sentinel object matching upstream Haxe 4.3.7 JS. */
function enumReference():String {
	return "$hx_enum_type()";
}

/**
	Nominal objects use native prototype identity and the typed interface closure.
	Class objects and enum values do not gain membership from names or string tags.
	The evaluated operand is a function argument, so effects occur exactly once.
 */
function emitDefinition(writer:JsWriter):Void {
	writer.writeln("var $hx_int = {};");
	writer.writeln("var $hx_dynamic = {};");
	writer.writeln("var $hx_class = {};");
	writer.writeln("var $hx_enum = {};");
	writer.writeln("var $hx_orig_string = String;");
	writer.writeln("var $hx_orig_array = Array;");
	writer.writeln("var $hx_orig_date = Date;");
	writer.writeln("function $hx_array_type() { return Array; }");
	writer.writeln("function $hx_string_type() { return String; }");
	writer.writeln("function $hx_int_type() { return $hx_int; }");
	writer.writeln("function $hx_float_type() { return Number; }");
	writer.writeln("function $hx_bool_type() { return Boolean; }");
	writer.writeln("function $hx_dynamic_type() { return $hx_dynamic; }");
	writer.writeln("function $hx_class_type() { return $hx_class; }");
	writer.writeln("function $hx_enum_type() { return $hx_enum; }");
	writer.writeln("function $hx_is_int(value) { return typeof value === \"number\" && (value | 0) === value; }");
	writer.writeln("function $hx_is_class(value) { return value != null && (value.__name__ != null || value.__hx_name != null || value === $hx_orig_string || value === $hx_orig_array || value === $hx_orig_date); }");
	writer.writeln("function $hx_is_enum(value) { return value != null && value.__ename__ != null; }");
	writer.writeln("function $hx_is_enum_value(value, enumObj) { return enumObj != null && value != null && typeof value === \"object\" && value.__enum__ != null && $hxEnums[value.__enum__] === enumObj; }");
	writer.writeln("function __hx_is_nominal(value, type) {");
	writer.pushIndent();
	writer.writeln("if (value == null || typeof type !== \"function\") return false;");
	writer.writeln("if (value instanceof type) return true;");
	writer.writeln("var owner = value.__class__;");
	writer.writeln("var interfaces = owner == null ? null : owner.__interfaces__;");
	writer.writeln("return interfaces != null && interfaces.indexOf(type) >= 0;");
	writer.popIndent();
	writer.writeln("}");
}

/** Emit upstream-compatible `__isInterface__` and `__interfaces__` metadata for one generated unit. */
function emitInterfaceMetadata(writer:JsWriter, jsRef:String, isInterface:Bool, interfaceRefs:Array<String>):Void {
	if (isInterface)
		writer.writeln(jsRef + ".__isInterface__ = true;");
	if (interfaceRefs.length > 0)
		writer.writeln(jsRef + ".__interfaces__ = [" + interfaceRefs.join(", ") + "];");
}

#if macro
import haxe.macro.ComplexTypeTools;
import haxe.macro.Context;
import haxe.macro.Expr;
import reflaxe.ocaml.lowered.OcamlCallPlan;
import reflaxe.ocaml.lowered.OcamlCallPlan.OcamlCallCarrierConversion;
import reflaxe.ocaml.lowered.OcamlGenericCallConversion.OcamlGenericValueShape;
import reflaxe.ocaml.lowered.OcamlRepresentationModel.OcamlRepresentationDomain;
import reflaxe.ocaml.lowered.OcamlNativeEnumRepresentation.OcamlNativeEnumDescriptor;
import reflaxe.ocaml.lowered.OcamlRepresentationRegistry;
import reflaxe.ocaml.lowered.OcamlValueConversion;
#end

enum ConversionColor {
	Red;
	Green;
}

enum ConversionShape {
	Dot;
}

class ConversionBox {
	public function new() {}
}

abstract ConversionList(Array<Int>) {}
abstract ConversionInt(Int) from Int to Int {}
abstract ConversionStr(String) from String to String {}
abstract ConversionNullInt(Null<Int>) from Null<Int> to Null<Int> {}
abstract ConversionNullFloat(Null<Float>) from Null<Float> to Null<Float> {}
abstract ConversionNullBool(Null<Bool>) from Null<Bool> to Null<Bool> {}

class ConversionHolder<T> {
	public var value:T;

	public function new(value:T)
		this.value = value;
}

typedef ConversionMaybeColor = Null<ConversionColor>;
typedef ConversionMaybeFn = Null<Int->Int>;

/**
	Checks the value conversion table of `reflaxe.ocaml` (bead `haxe_ocaml-9cqxj`).

	For each pair of Haxe types, the test compares the carrier of both types and
	the selected conversion with the expected result. The check runs at compile
	time, in a macro, because the table reads typed Haxe types. A wrong entry
	stops the compile with the pair and both results.
**/
class ValueConversionTableTest {
	static function main() {
		Sys.println(check());
	}

	static macro function check():Expr {
		final failures:Array<String> = [];
		final carriers:Array<{type:ComplexType, expected:String}> = [
			{type: macro :Int, expected: "NativePrimitive(int)"},
			{type: macro :haxe.Int32, expected: "NativePrimitive(int)"},
			{type: macro :Float, expected: "NativePrimitive(float)"},
			{type: macro :Bool, expected: "NativePrimitive(bool)"},
			{type: macro :Null<Int>, expected: "NullablePrimitive(int)"},
			{type: macro :Null<Float>, expected: "NullablePrimitive(float)"},
			{type: macro :Null<Bool>, expected: "NullablePrimitive(bool)"},
			{type: macro :ConversionColor, expected: "NativeEnum(ConversionColor)"},
			{type: macro :Null<ConversionColor>, expected: "NullableEnum(ConversionColor)"},
			{type: macro :ConversionMaybeColor, expected: "NullableEnum(ConversionColor)"},
			{type: macro :Dynamic, expected: "DynamicObj"},
			{type: macro :Any, expected: "DynamicObj"},
			{type: macro :{a:Int}, expected: "DynamicObj"},
			{type: macro :ConversionBox, expected: "ObjectReference"},
			{type: macro :Null<ConversionBox>, expected: "ObjectReference"},
			{type: macro :String, expected: "ObjectReference"},
			{type: macro :ConversionList, expected: "ObjectReference"},
			{type: macro :Null<ConversionList>, expected: "NullableObjectReference"},
			{type: macro :ConversionInt, expected: "NativePrimitive(int)"},
			{type: macro :Null<ConversionInt>, expected: "NullablePrimitive(int)"},
			{type: macro :ConversionNullInt, expected: "NullablePrimitive(int)"},
			{type: macro :ConversionNullFloat, expected: "NullablePrimitive(float)"},
			{type: macro :ConversionNullBool, expected: "NullablePrimitive(bool)"},
			{type: macro :ConversionStr, expected: "ObjectReference"},
			{type: macro :Null<ConversionStr>, expected: "NullableObjectReference"},
			{type: macro :Map<String, Int>, expected: "ObjectReference"},
			{type: macro :Null<Map<String, Int>>, expected: "NullableObjectReference"},
			{type: macro :Null<haxe.CallStack>, expected: "ObjectReference"},
			{type: macro :Int->Int, expected: "FunctionValue"},
			{type: macro :Null<Int->Int>, expected: "NullableFunction"},
			{type: macro :ConversionMaybeFn, expected: "NullableFunction"},
			{type: macro :Void, expected: "UnclassifiedCarrier"},
		];
		for (entry in carriers) {
			final actual = Std.string(OcamlValueConversion.carrierOf(ComplexTypeTools.toType(entry.type)));
			if (actual != entry.expected)
				failures.push('carrier of ${ComplexTypeTools.toString(entry.type)}: expected ${entry.expected}, got $actual');
		}

		// An unresolved type variable (here the type of `null`, `Null<Unknown>`) has no known
		// runtime carrier, so a cast from it, such as `cast(__ocaml__(...))`, converts nothing.
		final unresolved = haxe.macro.Context.typeof(macro null);
		final unresolvedCarrier = Std.string(OcamlValueConversion.carrierOf(unresolved));
		if (unresolvedCarrier != "UnclassifiedCarrier")
			failures.push('carrier of an unresolved type: expected UnclassifiedCarrier, got $unresolvedCarrier');
		final fromUnresolved = OcamlValueConversion.decide(unresolved, ComplexTypeTools.toType(macro :Null<String>));
		if (fromUnresolved != null)
			failures.push('cast from an unresolved type to Null<String>: expected no conversion, got $fromUnresolved');

		final pairs:Array<{from:ComplexType, to:ComplexType, expected:String}> = [
			// Same carrier.
			{from: macro :Int, to: macro :Int, expected: "SameCarrier"},
			{from: macro :Int, to: macro :haxe.Int32, expected: "SameCarrier"},
			{from: macro :Null<Int>, to: macro :Null<Int>, expected: "SameCarrier"},
			{from: macro :ConversionColor, to: macro :ConversionColor, expected: "SameCarrier"},
			{from: macro :Null<ConversionColor>, to: macro :ConversionMaybeColor, expected: "SameCarrier"},
			{from: macro :Dynamic, to: macro :Any, expected: "SameCarrier"},
			{from: macro :ConversionBox, to: macro :Null<ConversionBox>, expected: "SameCarrier"},
			{from: macro :Int->Int, to: macro :Int->Int, expected: "SameCarrier"},
			{from: macro :Null<Int->Int>, to: macro :ConversionMaybeFn, expected: "SameCarrier"},
			// A native value enters a nullable carrier.
			{from: macro :Int, to: macro :Null<Int>, expected: "BoxNullable"},
			{from: macro :Float, to: macro :Null<Float>, expected: "BoxNullable"},
			{from: macro :Bool, to: macro :Null<Bool>, expected: "BoxNullable"},
			{from: macro :Int, to: macro :Null<Float>, expected: "BoxIntAsNullableFloat"},
			{from: macro :Null<Int>, to: macro :Null<Float>, expected: "WidenNullableIntToNullableFloat"},
			{from: macro :Null<Int>, to: macro :Float, expected: "UnboxNullableIntAsFloat"},
			{from: macro :ConversionColor, to: macro :Null<ConversionColor>, expected: "BoxNullable"},
			{from: macro :ConversionColor, to: macro :ConversionMaybeColor, expected: "BoxNullable"},
			{from: macro :Int->Int, to: macro :Null<Int->Int>, expected: "BoxNullable"},
			{from: macro :Int->Int, to: macro :ConversionMaybeFn, expected: "BoxNullable"},
			// A nullable carrier gives its native value.
			{from: macro :Null<Int>, to: macro :Int, expected: "UnboxNullablePrimitive(int)"},
			{from: macro :Null<Float>, to: macro :Float, expected: "UnboxNullablePrimitive(float)"},
			{from: macro :Null<Bool>, to: macro :Bool, expected: "UnboxNullablePrimitive(bool)"},
			{from: macro :Null<ConversionColor>, to: macro :ConversionColor, expected: "UnboxObj"},
			{from: macro :ConversionMaybeColor, to: macro :ConversionColor, expected: "UnboxObj"},
			{from: macro :Null<Int->Int>, to: macro :Int->Int, expected: "UnboxObj"},
			{from: macro :ConversionMaybeFn, to: macro :Int->Int, expected: "UnboxObj"},
			// A Dynamic value gives a typed reference, function, or enum.
			{from: macro :Dynamic, to: macro :ConversionColor, expected: "UnboxDynamicEnum(ConversionColor)"},
			{from: macro :Dynamic, to: macro :Null<ConversionColor>, expected: "UnboxDynamicEnum(ConversionColor)"},
			{from: macro :Dynamic, to: macro :ConversionBox, expected: "UnboxObj"},
			{from: macro :Any, to: macro :String, expected: "UnboxObj"},
			{from: macro :Dynamic, to: macro :ConversionList, expected: "UnboxObj"},
			{from: macro :Dynamic, to: macro :Int->Int, expected: "UnboxObj"},
			{from: macro :Dynamic, to: macro :Null<Int->Int>, expected: "SameCarrier"},
			{from: macro :Null<Int->Int>, to: macro :Dynamic, expected: "SameCarrier"},
			// A Dynamic value read as a basic type; null gives the default value.
			{from: macro :Dynamic, to: macro :Int, expected: "UnboxNullablePrimitive(int)"},
			{from: macro :Dynamic, to: macro :Float, expected: "UnboxNullablePrimitive(float)"},
			{from: macro :Any, to: macro :Bool, expected: "UnboxNullablePrimitive(bool)"},
			// A nullable Boolean enters Dynamic with its tag.
			{from: macro :Null<Bool>, to: macro :Dynamic, expected: "TagNullableBool"},
			{from: macro :Null<Bool>, to: macro :Any, expected: "TagNullableBool"},
			// A Boolean read out of Dynamic accepts the tag.
			{from: macro :Dynamic, to: macro :Null<Bool>, expected: "UntagNullableBool"},
			{from: macro :Dynamic, to: macro :Bool, expected: "UnboxNullablePrimitive(bool)"},
			// Nullable abstract reference carrier matches OcamlCompiler's Obj.t representation.
			{from: macro :ConversionStr, to: macro :Null<ConversionStr>, expected: "BoxNullable"},
			{from: macro :Null<ConversionStr>, to: macro :ConversionStr, expected: "UnboxObj"},
			{from: macro :Null<ConversionStr>, to: macro :String, expected: "UnboxObj"},
			{from: macro :Null<ConversionStr>, to: macro :Null<ConversionStr>, expected: "SameCarrier"},
			// Abstracts backed by Null<Int|Float|Bool> share the nullable primitive carriers.
			{from: macro :Int, to: macro :ConversionNullInt, expected: "BoxNullable"},
			{from: macro :Null<Int>, to: macro :ConversionNullInt, expected: "SameCarrier"},
			{from: macro :Int, to: macro :ConversionNullFloat, expected: "BoxIntAsNullableFloat"},
			{from: macro :Float, to: macro :ConversionNullFloat, expected: "BoxNullable"},
			{from: macro :Bool, to: macro :ConversionNullBool, expected: "BoxNullable"},
			{from: macro :ConversionNullBool, to: macro :Dynamic, expected: "TagNullableBool"},
			{from: macro :Dynamic, to: macro :ConversionNullBool, expected: "UntagNullableBool"},
			// Pairs that the table does not list yet.
			{from: macro :ConversionColor, to: macro :Null<ConversionShape>, expected: "null"},
			{from: macro :ConversionShape, to: macro :ConversionColor, expected: "null"},
			{from: macro :Int, to: macro :Dynamic, expected: "null"},
		];
		for (pair in pairs) {
			final actual = Std.string(OcamlValueConversion.decide(ComplexTypeTools.toType(pair.from), ComplexTypeTools.toType(pair.to)));
			if (actual != pair.expected)
				failures.push('${ComplexTypeTools.toString(pair.from)} -> ${ComplexTypeTools.toString(pair.to)}: expected ${pair.expected}, got $actual');
		}

		// A field declared with the class type parameter, read at concrete types.
		final holderValue = switch (Context.getType("ConversionHolder")) {
			case TInst(classRef, _): classRef.get().fields.get().filter(field -> field.name == "value")[0].type;
			case _: throw "ConversionHolder is not a class";
		}
		final typeParameterCarrier = Std.string(OcamlValueConversion.carrierOf(holderValue));
		if (typeParameterCarrier != "TypeParameterValue")
			failures.push('carrier of ConversionHolder.T: expected TypeParameterValue, got $typeParameterCarrier');
		final genericReads:Array<{actual:ComplexType, expected:String}> = [
			{actual: macro :Int, expected: "UnboxNullablePrimitive(int)"},
			{actual: macro :Float, expected: "UnboxNullablePrimitive(float)"},
			{actual: macro :Bool, expected: "UnboxNullablePrimitive(bool)"},
			{actual: macro :String, expected: "UnboxObj"},
			{actual: macro :Array<Int>, expected: "UnboxObj"},
			{actual: macro :ConversionBox, expected: "UnboxObj"},
			{actual: macro :ConversionInt, expected: "UnboxNullablePrimitive(int)"},
			{actual: macro :ConversionStr, expected: "UnboxObj"},
			{actual: macro :Null<ConversionStr>, expected: "null"},
			{actual: macro :Map<String, Int>, expected: "UnboxObj"},
			{actual: macro :Int->Int, expected: "UnboxObj"},
			{actual: macro :Null<Int->Int>, expected: "SameCarrier"},
			{actual: macro :ConversionMaybeFn, expected: "SameCarrier"},
			{actual: macro :Null<Int>, expected: "null"},
			{actual: macro :Null<Bool>, expected: "UntagNullableBool"},
			{actual: macro :Dynamic, expected: "null"},
			{actual: macro :ConversionColor, expected: "UnboxDynamicEnum(ConversionColor)"},
			{actual: macro :Null<ConversionColor>, expected: "UnboxDynamicEnum(ConversionColor)"},
		];
		for (read in genericReads) {
			final actual = Std.string(OcamlValueConversion.decideGenericRead(holderValue, ComplexTypeTools.toType(read.actual)));
			if (actual != read.expected)
				failures.push('ConversionHolder.value read as ${ComplexTypeTools.toString(read.actual)}: expected ${read.expected}, got $actual');
		}
		final dynamicToParameter = Std.string(OcamlValueConversion.between(DynamicObj, OcamlValueConversion.carrierOf(holderValue)));
		if (dynamicToParameter != "UnboxObj")
			failures.push('Dynamic -> ConversionHolder.T: expected UnboxObj, got $dynamicToParameter');
		final plainRead = Std.string(OcamlValueConversion.decideGenericRead(ComplexTypeTools.toType(macro :Int), ComplexTypeTools.toType(macro :Int)));
		if (plainRead != "null")
			failures.push('a field declared Int is not a generic read: expected null, got $plainRead');

		// Boxing into Dynamic, as the call and local plans box it; `between` does not return these.
		final boxes:Array<{type:ComplexType, expected:String}> = [
			{type: macro :Int, expected: "BoxIntoDynamic"},
			{type: macro :Float, expected: "BoxIntoDynamic"},
			{type: macro :Bool, expected: "BoxBoolIntoDynamic"},
			{type: macro :String, expected: "BoxIntoDynamic"},
			{type: macro :Int->Int, expected: "BoxIntoDynamic"},
			{type: macro :Null<Int->Int>, expected: "SameCarrier"},
			{type: macro :Dynamic, expected: "SameCarrier"},
			{type: macro :Null<Int>, expected: "null"},
		];
		for (box in boxes) {
			final actual = Std.string(OcamlValueConversion.boxIntoDynamic(OcamlValueConversion.carrierOf(ComplexTypeTools.toType(box.type))));
			if (actual != box.expected)
				failures.push('${ComplexTypeTools.toString(box.type)} into Dynamic: expected ${box.expected}, got $actual');
		}

		// A plan reads carriers from registry decisions; they must agree with carrierOf.
		final registry = new OcamlRepresentationRegistry();
		registry.beginProgram("value-conversion-table-test");
		final colorFacts:OcamlNativeEnumDescriptor = {
			semanticTypeId: "ConversionColor",
			sourceModuleId: "ValueConversionTableTest",
			sourceTypeName: "ConversionColor",
			targetModuleName: "ValueConversionTableTest",
			targetTypeName: reflaxe.ocaml.OcamlNameTools.enumTypeName("ConversionColor"),
			revision: ""
		};
		final colorDescriptor:OcamlNativeEnumDescriptor = {
			semanticTypeId: colorFacts.semanticTypeId,
			sourceModuleId: colorFacts.sourceModuleId,
			sourceTypeName: colorFacts.sourceTypeName,
			targetModuleName: colorFacts.targetModuleName,
			targetTypeName: colorFacts.targetTypeName,
			revision: @:privateAccess reflaxe.ocaml.lowered.OcamlNativeEnumRepresentation.revision(colorFacts)
		};
		final decisions:Array<{type:ComplexType, select:() -> Dynamic}> = [
			{type: macro :Int, select: () -> registry.selectExactInt(OcamlRepresentationDomain.InternalValue)},
			{type: macro :Float, select: () -> registry.selectExactFloat(OcamlRepresentationDomain.InternalValue)},
			{type: macro :Bool, select: () -> registry.selectExactBool(OcamlRepresentationDomain.InternalValue)},
			{type: macro :Null<Int>, select: () -> registry.selectExactNullInt(OcamlRepresentationDomain.InternalValue)},
			{type: macro :Null<Bool>, select: () -> registry.selectExactNullBool(OcamlRepresentationDomain.InternalValue)},
			{type: macro :String, select: () -> registry.selectExactString(OcamlRepresentationDomain.InternalValue)},
			{type: macro :Dynamic, select: () -> registry.selectExactDynamic(OcamlRepresentationDomain.InternalValue)},
			{type: macro :{name:String}, select: () -> registry.selectAnonymousStructure("anonymous{name:String}")},
			{type: macro :ConversionColor, select: () -> registry.selectNativeEnum(colorDescriptor)},
			{type: macro :Null<ConversionColor>, select: () -> registry.selectNullableNativeEnum(colorDescriptor)},
			{
				type: macro :Int->Int,
				select: () -> registry.selectCallableView(OcamlGenericValueShape.FunctionValue([Integer], Integer), OcamlRepresentationDomain.InternalValue)
			},
		];
		for (entry in decisions) {
			final expected = Std.string(OcamlValueConversion.carrierOf(ComplexTypeTools.toType(entry.type)));
			final actual = Std.string(OcamlValueConversion.carrierOfRepresentation(entry.select()));
			if (actual != expected)
				failures.push('registry decision for ${ComplexTypeTools.toString(entry.type)}: carrierOf gives $expected, carrierOfRepresentation gives $actual');
		}

		// Every call-plan carrier conversion maps explicitly to the shared table kind or null.
		final callConversions:Array<{conversion:OcamlCallCarrierConversion, expected:String}> = [
			{conversion: Identity, expected: "SameCarrier"},
			{conversion: PreserveNullableIntCarrier, expected: "SameCarrier"},
			{conversion: PreserveNullableBoolCarrier, expected: "SameCarrier"},
			{conversion: PreserveDynamicCarrier, expected: "SameCarrier"},
			{conversion: BoxExactIntToNullableInt, expected: "BoxNullable"},
			{conversion: BoxExactBoolToNullableBool, expected: "BoxNullable"},
			{conversion: BoxExactEnumToNullableEnum, expected: "BoxNullable"},
			{conversion: BoxConcreteToDynamic, expected: "BoxIntoDynamic"},
			{conversion: BoxExactBoolToDynamic, expected: "BoxBoolIntoDynamic"},
			{conversion: UnboxNullableInt, expected: "UnboxNullablePrimitive(int)"},
			{conversion: UnboxNullableBool, expected: "UnboxNullablePrimitive(bool)"},
			{conversion: MaterializeOmittedNullableInt, expected: "null"},
			{conversion: MaterializeOmittedNullableBool, expected: "null"},
			{conversion: MaterializeOmittedString, expected: "null"},
			{conversion: MaterializeOmittedDynamic, expected: "null"},
			{conversion: MaterializeExplicitNullString, expected: "null"},
			{conversion: MaterializeExplicitNullDynamic, expected: "null"},
		];
		for (entry in callConversions) {
			final actual = Std.string(OcamlCallPlan.valueConversionOf(entry.conversion));
			if (actual != entry.expected)
				failures.push('call conversion ${entry.conversion}: expected ${entry.expected}, got $actual');
		}

		// Carriers whose concrete representation differs from `TypeParameterValue` storage (`haxe_ocaml-9cqxj.9`).
		final tpBoxChecks:Array<{type:ComplexType, expected:Bool}> = [
			{type: macro :Bool, expected: true},
			{type: macro :Null<Bool>, expected: true},
			{type: macro :ConversionColor, expected: true},
			{type: macro :Null<ConversionColor>, expected: true},
			{type: macro :ConversionMaybeColor, expected: true},
			{type: macro :Int, expected: false},
			{type: macro :Float, expected: false},
			{type: macro :Null<Int>, expected: false},
			{type: macro :Null<Float>, expected: false},
			{type: macro :String, expected: false},
			{type: macro :ConversionBox, expected: false},
			{type: macro :Array<Int>, expected: false},
			{type: macro :Int->Int, expected: false},
			{type: macro :Null<Int->Int>, expected: false},
			{type: macro :Dynamic, expected: false},
			{type: macro :Any, expected: false},
		];
		for (entry in tpBoxChecks) {
			final carrier = OcamlValueConversion.carrierOf(ComplexTypeTools.toType(entry.type));
			final actual = OcamlValueConversion.requiresTypeParameterBox(carrier);
			if (actual != entry.expected)
				failures.push('requiresTypeParameterBox(${ComplexTypeTools.toString(entry.type)}): expected ${entry.expected}, got $actual');
		}
		if (OcamlValueConversion.requiresTypeParameterBox(OcamlValueConversion.carrierOf(holderValue)))
			failures.push('requiresTypeParameterBox(TypeParameterValue): expected false, got true');
		if (OcamlValueConversion.requiresTypeParameterBox(NativeEnum("ocaml.Option")))
			failures.push('requiresTypeParameterBox(NativeEnum("ocaml.Option")): expected false, got true');
		if (OcamlValueConversion.requiresTypeParameterBox(NullableEnum("ocaml.Option")))
			failures.push('requiresTypeParameterBox(NullableEnum("ocaml.Option")): expected false, got true');

		if (failures.length > 0)
			Context.error("VALUE_CONVERSION_TABLE:FAIL\n" + failures.join("\n"), Context.currentPos());
		final summary = 'VALUE_CONVERSION_TABLE:PASS carriers=${carriers.length + 1} pairs=${pairs.length} generic_reads=${genericReads.length + 1} boxes=${boxes.length} registry_decisions=${decisions.length} call_conversions=${callConversions.length} tp_box=${tpBoxChecks.length + 3}';
		return macro $v{summary};
	}
}

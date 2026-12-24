package reflaxe.ocaml.ast;

#if (macro || reflaxe_runtime)
import haxe.macro.Type;
import haxe.macro.Type.TypedExpr;
import haxe.macro.TypeTools;
import reflaxe.ocaml.ast.OcamlExpr.OcamlBinop;
import reflaxe.ocaml.lowered.OcamlIMapInterfaceModel.OcamlIMapInterfaceCallDecision;
import reflaxe.ocaml.lowered.OcamlIMapInterfaceModel.OcamlIMapInterfaceContract;
import reflaxe.ocaml.lowered.OcamlIMapInterfaceModel.OcamlIMapInterfaceSourceKind;
import reflaxe.ocaml.lowered.OcamlIMapInterfacePlan;
import reflaxe.ocaml.lowered.OcamlIMapInterfacePlan.OcamlIMapInterfaceConversionMaterialization;
import reflaxe.ocaml.lowered.OcamlIMapInterfacePlan.OcamlIMapInterfaceMethodMaterialization;
import reflaxe.ocaml.lowered.OcamlRepresentationRegistry;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapCallContract;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapOperation;
import reflaxe.ocaml.lowered.OcamlStandardIMapCallModel.OcamlStandardIMapStringifier;
import reflaxe.ocaml.runtimegen.OcamlRuntimeUseAuthority;

/**
	Target-syntax operations supplied by the request-local OCaml builder.

	The syntax helper needs to render nested Haxe expressions and resolve the
	already-selected user method to its generated OCaml name. These callbacks do
	not decide which interface method or runtime implementation is used; those
	choices are fixed in the sealed `IMap` plan before this helper runs.
**/
typedef OcamlIMapInterfaceSyntaxServices = {
	final buildExpression:TypedExpr->OcamlExpr;
	final freshName:String->String;
	final typeExpression:Type->OcamlTypeExpr;
	final coerceToObjectCarrier:(Type, OcamlExpr) -> OcamlExpr;
	final unboxNullableContainerResult:(Type, OcamlExpr) -> OcamlExpr;
	final adaptUserKeyValueIteratorResult:(Type, OcamlExpr) -> OcamlExpr;
	final userMethodTarget:OcamlIMapInterfaceMethodMaterialization->OcamlExpr;
}

/** One completed adapter plus only the private names inserted by this syntax owner. */
typedef OcamlIMapInterfaceConversionSyntax = {
	final expression:OcamlExpr;
	final runtimeReferences:Array<OcamlExpr>;
}

/**
	Renders the sealed OCaml representation of Haxe `IMap` conversions and calls.

	A concrete standard Map and a user-defined `IMap` class have different runtime
	shapes. Planning converts either source into one checked dispatch record whose
	fields implement the `IMap` methods retained by Haxe dead-code elimination.
	This module only builds
	OCaml expressions from that record: it never infers the receiver implementation
	from a key type, class name, or generated text.
**/
class OcamlIMapInterfaceSyntax {
	/**
		Keeps the existing IMap adapter record independent of ordinary interfaces.
		Its conversions construct this exact class marker and method field layout.
	**/
	public static function buildDeclaration(owner:ClassType, typeName:String, label:String->String, typeExpression:Type->OcamlTypeExpr):OcamlTypeDecl {
		if (!OcamlStandardIMapCallContract.isIMapClass(owner))
			throw "reflaxe.ocaml [ocaml-imap-interface:wrong-declaration]: only the standard IMap owns this adapter record";
		final order:Array<String> = [];
		final declarations:Map<String, ClassField> = [];
		function collect(current:ClassType):Void {
			for (edge in current.interfaces)
				collect(edge.t.get());
			for (field in current.fields.get())
				switch (field.kind) {
					case FMethod(_):
						if (!declarations.exists(field.name))
							order.push(field.name);
						declarations.set(field.name, field);
					case _:
				}
		}
		collect(owner);
		final fields:Array<OcamlTypeRecordField> = [];
		for (name in order) {
			final methodType = switch (declarations.get(name).type) {
				case TFun(arguments, result):
					var signature = typeExpression(result);
					if (arguments.length == 0)
						signature = OcamlTypeExpr.TArrow(OcamlTypeExpr.TIdent("unit"), signature);
					else
						for (index in 0...arguments.length)
							signature = OcamlTypeExpr.TArrow(typeExpression(arguments[arguments.length - 1 - index].t), signature);
					OcamlTypeExpr.TArrow(OcamlTypeExpr.TIdent("Obj.t"), signature);
				case _: OcamlTypeExpr.TIdent("Obj.t");
			};
			fields.push({name: label(name), isMutable: false, typ: methodType});
		}
		return reflaxe.ocaml.target.OcamlTargetInstanceRecord.declareInstanceRecord({typeName: typeName, fields: fields});
	}

	/** Evaluates the receiver and arguments once, then invokes the sealed dispatch field. */
	public static function buildCall(decision:OcamlIMapInterfaceCallDecision, callee:TypedExpr, arguments:Array<TypedExpr>,
			services:OcamlIMapInterfaceSyntaxServices):OcamlExpr {
		OcamlIMapInterfacePlan.requireCallDecision(decision);
		final receiver = switch (callee.expr) {
			case TField(receiverExpression, FInstance(classRef, parameters, fieldRef))
				if (OcamlStandardIMapCallContract.isIMapClass(classRef.get()) && parameters.length == 2):
				final operation = OcamlStandardIMapCallContract.operationFor(fieldRef.get().name, arguments.length);
				if (operation == null || operation != decision.operation)
					throw 'IMap interface call "${decision.id}" no longer matches its sealed method';
				receiverExpression;
			case _:
				throw 'IMap interface call "${decision.id}" no longer has its typed interface receiver';
		};
		if (arguments.length != decision.argumentSemanticTypeIds.length)
			throw 'IMap interface call "${decision.id}" has a different argument count from its sealed decision';

		final receiverName = services.freshName("imap_interface_receiver");
		final receiverValue = OcamlExpr.EIdent(receiverName);
		final materialized:Array<{name:String, value:OcamlExpr}> = [{name: receiverName, value: services.buildExpression(receiver)}];
		final invocationArguments:Array<OcamlExpr> = [receiverValue];
		for (index in 0...arguments.length) {
			final argumentName = services.freshName("imap_interface_arg_" + index);
			materialized.push({name: argumentName, value: services.buildExpression(arguments[index])});
			invocationArguments.push(services.coerceToObjectCarrier(arguments[index].t, OcamlExpr.EIdent(argumentName)));
		}
		if (arguments.length == 0)
			invocationArguments.push(OcamlExpr.EConst(OcamlConst.CUnit));

		final record = OcamlExpr.EAnnot(OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "obj"), [receiverValue]),
			OcamlTypeExpr.TIdent("Haxe_Constraints.imap_t"));
		final field = OcamlExpr.EField(record, OcamlStandardIMapCallContract.sourceFieldName(decision.operation));
		final resultHaxeType = switch (TypeTools.follow(callee.t)) {
			case TFun(_, result): result;
			case _: throw 'IMap interface call "${decision.id}" lost its typed result';
		};
		final resultType = services.typeExpression(resultHaxeType);
		var out = adaptCallResult(decision.operation, resultType, OcamlExpr.EApp(field, invocationArguments));
		if (decision.operation == OcamlStandardIMapOperation.Get)
			out = services.unboxNullableContainerResult(resultHaxeType, out);
		for (offset in 0...materialized.length) {
			final binding = materialized[materialized.length - 1 - offset];
			out = OcamlExpr.ELet(binding.name, binding.value, out, false);
		}
		return out;
	}

	/** Builds one concrete-to-interface adapter selected from the final typed body. */
	public static function buildConversion(materialization:OcamlIMapInterfaceConversionMaterialization, value:TypedExpr,
			services:OcamlIMapInterfaceSyntaxServices, runtimeAuthority:OcamlRuntimeUseAuthority):OcamlIMapInterfaceConversionSyntax {
		OcamlIMapInterfacePlan.requireConversionDecision(materialization.decision);
		final runtimeReferences:Array<OcamlExpr> = [];
		final expression = switch (materialization.decision.sourceKind) {
			case UserImplementation:
				buildUserAdapter(materialization, value, services, runtimeAuthority, runtimeReferences);
			case StandardStringMap, StandardIntMap, StandardObjectMap, StandardStringMapAbstract, StandardIntMapAbstract, StandardObjectMapAbstract:
				buildStandardAdapter(materialization, value, services, runtimeAuthority, runtimeReferences);
			case _:
				throw 'IMap conversion "${materialization.decision.id}" has an unsupported source kind';
		};
		final finalRuntimeReferences = ownedRuntimeReferencesInFinalOrder(expression, materialization.decision.id);
		if (finalRuntimeReferences.length != runtimeReferences.length)
			throw 'IMap conversion "${materialization.decision.id}" lost a private runtime reference while assembling its final expression';
		return {expression: expression, runtimeReferences: finalRuntimeReferences};
	}

	/**
		Returns this adapter's private names in final structured-expression order.

		Helper constructors run while the target tree is assembled, which is not
		always the order a nested expression is later traversed. Local and final
		reconciliation must compare the same preorder. References owned by the source
		expression are deliberately excluded because their own plans validate them.
	**/
	static function ownedRuntimeReferencesInFinalOrder(expression:OcamlExpr, ownerId:String):Array<OcamlExpr> {
		final references:Array<OcamlExpr> = [];
		OcamlASTTraversal.walkExprPre(expression, current -> switch (current) {
			case ERuntimeIdent(reference) if (reference.ownerId == ownerId):
				references.push(current);
			case _:
		}, _ -> {}, _ -> {});
		return references;
	}

	/** Converts an erased dispatch result to the carrier fixed by the typed call. */
	static function adaptCallResult(operation:OcamlStandardIMapOperation, resultType:OcamlTypeExpr, result:OcamlExpr):OcamlExpr {
		return switch (operation) {
			case Set, Exists, Remove, ToString, Clear:
				result;
			case Get, Copy:
				isObjectCarrierType(resultType) ? result : OcamlExpr.EAnnot(OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "obj"), [result]),
					resultType);
			case Keys, Values, Pairs:
				// Iterator interfaces are opaque in the generated declaration. Leaving
				// `Obj.obj` polymorphic lets the typed consumer fix the HxIterator carrier.
				OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "obj"), [result]);
			case _:
				throw 'reflaxe.ocaml [ocaml-imap-interface:invalid-result]: unsupported operation "$operation"';
		};
	}

	/** Builds a record whose closures invoke the original user class methods. */
	static function buildUserAdapter(materialization:OcamlIMapInterfaceConversionMaterialization, value:TypedExpr, services:OcamlIMapInterfaceSyntaxServices,
			runtimeAuthority:OcamlRuntimeUseAuthority, runtimeReferences:Array<OcamlExpr>):OcamlExpr {
		final receiverName = services.freshName("imap_user_receiver");
		final receiver = OcamlExpr.EIdent(receiverName);
		final fields:Array<{name:String, value:OcamlExpr}> = [typeMarkerField(materialization.decision, runtimeAuthority, runtimeReferences)];
		for (method in materialization.methods) {
			final parameterNames = [for (index in 0...method.argumentTypes.length) "a" + index];
			final parameters:Array<OcamlPat> = [OcamlPat.PAny];
			if (parameterNames.length == 0) {
				parameters.push(OcamlPat.PConst(OcamlConst.CUnit));
			} else {
				for (name in parameterNames)
					parameters.push(OcamlPat.PVar(name));
			}
			final callArguments:Array<OcamlExpr> = [receiver];
			for (index in 0...parameterNames.length)
				callArguments.push(decodeArgument(materialization.decision, 'decode-bool:${method.decision.name}:$index', method.argumentTypes[index],
					OcamlExpr.EIdent(parameterNames[index]), services, runtimeAuthority, runtimeReferences));
			if (parameterNames.length == 0)
				callArguments.push(OcamlExpr.EConst(OcamlConst.CUnit));
			final call = OcamlExpr.EApp(services.userMethodTarget(method), callArguments);
			fields.push({
				name: OcamlStandardIMapCallContract.sourceFieldName(method.operation),
				value: OcamlExpr.EFun(parameters, adaptConcreteMethodResult(method.operation, method.resultType, call, services))
			});
		}
		final record = OcamlExpr.EAnnot(OcamlExpr.ERecord(fields), OcamlTypeExpr.TIdent("Haxe_Constraints.imap_t"));
		return OcamlExpr.ELet(receiverName, services.buildExpression(value), OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [record]),
			false);
	}

	/** Builds the same dispatch surface around one proven standard Map carrier. */
	static function buildStandardAdapter(materialization:OcamlIMapInterfaceConversionMaterialization, value:TypedExpr,
			services:OcamlIMapInterfaceSyntaxServices, runtimeAuthority:OcamlRuntimeUseAuthority, runtimeReferences:Array<OcamlExpr>):OcamlExpr {
		final keyKind = materialization.decision.standardKeyKind;
		if (keyKind == null)
			throw 'standard IMap conversion "${materialization.decision.id}" has no sealed key carrier';
		final adapterName = services.freshName("adapt_standard_imap");
		final receiverName = services.freshName("standard_imap_receiver");
		final receiver = OcamlExpr.EIdent(receiverName);
		final fields:Array<{name:String, value:OcamlExpr}> = [typeMarkerField(materialization.decision, runtimeAuthority, runtimeReferences)];
		for (operation in materialization.operations) {
			final argumentTypes = argumentTypes(operation, materialization.keyType, materialization.valueType);
			final parameterNames = [for (index in 0...argumentTypes.length) "a" + index];
			final parameters:Array<OcamlPat> = [OcamlPat.PAny];
			if (parameterNames.length == 0) {
				parameters.push(OcamlPat.PConst(OcamlConst.CUnit));
			} else {
				for (name in parameterNames)
					parameters.push(OcamlPat.PVar(name));
			}
			final runtimeArguments:Array<OcamlExpr> = [receiver];
			for (index in 0...argumentTypes.length) {
				final keepBoxedValue = operation == OcamlStandardIMapOperation.Set && index == 1;
				runtimeArguments.push(decodeArgument(materialization.decision,
					'decode-bool:${OcamlStandardIMapCallContract.sourceFieldName(operation)}:$index', argumentTypes[index],
					OcamlExpr.EIdent(parameterNames[index]), services, runtimeAuthority, runtimeReferences, keepBoxedValue));
			}
			final methodName = OcamlStandardIMapCallContract.sourceFieldName(operation);
			final runtimeCall = OcamlExpr.EApp(runtimeIdentifier(materialization.decision, 'standard-map:$methodName',
				"HxMap." + OcamlStandardIMapCallContract.runtimeFunction(operation, keyKind), runtimeAuthority, runtimeReferences),
				runtimeArguments);
			final methodBody = switch (operation) {
				case Get:
					OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [runtimeCall]);
				case Keys, Values, Pairs:
					OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [
						OcamlExpr.EApp(runtimeIdentifier(materialization.decision, 'wrap-iterator:$methodName', "HxIterator.of_array", runtimeAuthority,
							runtimeReferences),
							[runtimeCall])
					]);
				case Copy:
					OcamlExpr.EApp(OcamlExpr.EIdent(adapterName), [runtimeCall]);
				case ToString:
					final keyStringifier = materialization.decision.keyStringifier;
					final valueStringifier = materialization.decision.valueStringifier;
					if (keyStringifier == null || valueStringifier == null)
						throw 'standard IMap conversion "${materialization.decision.id}" has no sealed text conversion';
					formatStandardEntries(materialization.decision, runtimeCall, keyStringifier, valueStringifier, services.freshName, runtimeAuthority,
						runtimeReferences);
				case Set, Exists, Remove, Clear:
					runtimeCall;
				case _:
					throw 'standard IMap conversion "${materialization.decision.id}" selected an unsupported operation';
			};
			fields.push({
				name: OcamlStandardIMapCallContract.sourceFieldName(operation),
				value: OcamlExpr.EFun(parameters, methodBody)
			});
		}
		final record = OcamlExpr.EAnnot(OcamlExpr.ERecord(fields), OcamlTypeExpr.TIdent("Haxe_Constraints.imap_t"));
		final adapter = OcamlExpr.EFun([OcamlPat.PVar(receiverName)], OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [record]));
		final recursive = materialization.operations.indexOf(OcamlStandardIMapOperation.Copy) >= 0;
		final decision = materialization.decision;
		if (!OcamlIMapInterfaceContract.hasNullableStandardSource(decision))
			return OcamlExpr.ELet(adapterName, adapter, OcamlExpr.EApp(OcamlExpr.EIdent(adapterName), [services.buildExpression(value)]), recursive);
		// A `Null<Map<K,V>>` source is an `Obj.t` holding the map or the Haxe null
		// sentinel. Evaluate it once and test it before building the record. Null
		// either stays null (the IMap carrier is also `Obj.t`) or throws the same
		// catchable `Null Access` error as a nullable static Map receiver.
		final sourceName = services.freshName("nullable_imap_source");
		final source = OcamlExpr.EIdent(sourceName);
		final isNull = OcamlExpr.EApp(runtimeIdentifier(decision, "check-null", "HxRuntime.is_null", runtimeAuthority, runtimeReferences), [source]);
		final whenNull = OcamlIMapInterfaceContract.throwsOnNullSource(decision) ? OcamlExpr.EApp(runtimeIdentifier(decision, "throw-null-access",
			"HxRuntime.hx_throw_typed", runtimeAuthority, runtimeReferences), [
				OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [OcamlExpr.EConst(OcamlConst.CString("Null Access"))]),
				OcamlExpr.EList([
					OcamlExpr.EConst(OcamlConst.CString("String")),
					OcamlExpr.EConst(OcamlConst.CString("Dynamic"))
				])
			]) : source;
		final converted = OcamlExpr.ELet(adapterName, adapter,
			OcamlExpr.EApp(OcamlExpr.EIdent(adapterName), [OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "obj"), [source])]), recursive);
		return OcamlExpr.ELet(sourceName, OcamlExpr.EAnnot(services.buildExpression(value), OcamlTypeExpr.TIdent("Obj.t")),
			OcamlExpr.EIf(isNull, whenNull, converted), false);
	}

	/** Returns the typed source arguments for one already-admitted operation. */
	static function argumentTypes(operation:OcamlStandardIMapOperation, keyType:Type, valueType:Type):Array<Type> {
		return switch (operation) {
			case Set: [keyType, valueType];
			case Get, Exists, Remove: [keyType];
			case Keys, Values, Pairs, Copy, ToString, Clear: [];
			case _: throw 'reflaxe.ocaml [ocaml-imap-interface:invalid-operation]: unsupported operation "$operation"';
		};
	}

	/** Allocates a fresh identity header containing the shared IMap descriptor. */
	static function typeMarkerField(decision:reflaxe.ocaml.lowered.OcamlIMapInterfaceModel.OcamlIMapInterfaceConversionDecision,
			runtimeAuthority:OcamlRuntimeUseAuthority, runtimeReferences:Array<OcamlExpr>):{
		name:String,
		value:OcamlExpr
	} {
		return {
			name: "__hx_type",
			value: OcamlExpr.EApp(runtimeIdentifier(decision, "type-marker", "HxType.instance_marker", runtimeAuthority, runtimeReferences),
				[OcamlExpr.EConst(OcamlConst.CString("haxe.IMap"))])
		};
	}

	/** Converts one erased interface argument to its already-selected OCaml carrier. */
	static function decodeArgument(decision:reflaxe.ocaml.lowered.OcamlIMapInterfaceModel.OcamlIMapInterfaceConversionDecision, role:String, type:Type,
			value:OcamlExpr, services:OcamlIMapInterfaceSyntaxServices, runtimeAuthority:OcamlRuntimeUseAuthority, runtimeReferences:Array<OcamlExpr>,
			keepBoxedValue:Bool = false):OcamlExpr {
		final carrier = services.typeExpression(type);
		if (isObjectCarrierType(carrier))
			return value;
		if (!keepBoxedValue && OcamlRepresentationRegistry.isExactBool(type))
			return OcamlExpr.EApp(runtimeIdentifier(decision, role, "HxRuntime.unbox_bool_or_obj", runtimeAuthority, runtimeReferences), [value]);
		return OcamlExpr.EAnnot(OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "obj"), [value]), carrier);
	}

	/** Converts one concrete user-method result to the erased interface field. */
	static function adaptConcreteMethodResult(operation:OcamlStandardIMapOperation, resultType:Type, result:OcamlExpr,
			services:OcamlIMapInterfaceSyntaxServices):OcamlExpr {
		return switch (operation) {
			case Pairs:
				services.adaptUserKeyValueIteratorResult(resultType, result);
			case Get, Keys, Values, Copy:
				services.coerceToObjectCarrier(resultType, result);
			case Set, Exists, Remove, ToString, Clear:
				result;
			case _:
				throw 'reflaxe.ocaml [ocaml-imap-interface:invalid-user-result]: unsupported operation "$operation"';
		};
	}

	/** Returns whether a target type is the opaque carrier used by interface values. */
	static function isObjectCarrierType(type:OcamlTypeExpr):Bool {
		return switch (type) {
			case TIdent("Obj.t"): true;
			case TApp("Obj", [TIdent("t")]): true;
			case _: false;
		};
	}

	/** Formats standard Map entries with the value-to-text choices saved by planning. */
	static function formatStandardEntries(decision:reflaxe.ocaml.lowered.OcamlIMapInterfaceModel.OcamlIMapInterfaceConversionDecision, pairs:OcamlExpr,
			keyStringifier:OcamlStandardIMapStringifier, valueStringifier:OcamlStandardIMapStringifier, freshName:String->String,
			runtimeAuthority:OcamlRuntimeUseAuthority, runtimeReferences:Array<OcamlExpr>):OcamlExpr {
		final iteratorName = freshName("imap_pairs");
		final entriesName = freshName("imap_entries");
		final entryName = freshName("imap_entry");
		final itemName = freshName("imap_text");
		final iterator = OcamlExpr.EIdent(iteratorName);
		final entries = OcamlExpr.EIdent(entriesName);
		final entry = OcamlExpr.EIdent(entryName);
		final nextEntry = OcamlExpr.EApp(runtimeIdentifier(decision, "format-next", "HxIterator.next", runtimeAuthority, runtimeReferences), [iterator]);
		final key = OcamlExpr.EApp(OcamlExpr.EIdent("fst"), [entry]);
		final value = OcamlExpr.EApp(OcamlExpr.EIdent("snd"), [entry]);
		final text = OcamlExpr.EBinop(OcamlBinop.Concat, stringify(decision, "format-key", keyStringifier, key, runtimeAuthority, runtimeReferences),
			OcamlExpr.EBinop(OcamlBinop.Concat, OcamlExpr.EConst(OcamlConst.CString(" => ")),
				stringify(decision, "format-value", valueStringifier, value, runtimeAuthority, runtimeReferences)));
		final push = OcamlExpr.EApp(OcamlExpr.EIdent("ignore"), [
			OcamlExpr.EApp(runtimeIdentifier(decision, "format-push", "HxArray.push", runtimeAuthority, runtimeReferences), [entries, text])
		]);
		final loop = OcamlExpr.EWhile(OcamlExpr.EApp(runtimeIdentifier(decision, "format-has-next", "HxIterator.hasNext", runtimeAuthority,
			runtimeReferences), [iterator]),
			OcamlExpr.ELet(entryName, nextEntry, push, false));
		final joined = OcamlExpr.EApp(runtimeIdentifier(decision, "format-join", "HxArray.join", runtimeAuthority, runtimeReferences), [
			entries,
			OcamlExpr.EConst(OcamlConst.CString(", ")),
			OcamlExpr.EFun([OcamlPat.PVar(itemName)], OcamlExpr.EIdent(itemName))
		]);
		final formatted = OcamlExpr.EBinop(OcamlBinop.Concat, OcamlExpr.EConst(OcamlConst.CString("[")),
			OcamlExpr.EBinop(OcamlBinop.Concat, joined, OcamlExpr.EConst(OcamlConst.CString("]"))));
		return OcamlExpr.ELet(iteratorName,
			OcamlExpr.EApp(runtimeIdentifier(decision, "format-of-array", "HxIterator.of_array", runtimeAuthority, runtimeReferences), [pairs]),
			OcamlExpr.ELet(entriesName,
				OcamlExpr.EApp(runtimeIdentifier(decision, "format-create-array", "HxArray.create", runtimeAuthority, runtimeReferences),
					[OcamlExpr.EConst(OcamlConst.CUnit)]),
				OcamlExpr.ESeq([loop, formatted]), false),
			false);
	}

	/** Applies one sealed Haxe value-to-text family. */
	static function stringify(decision:reflaxe.ocaml.lowered.OcamlIMapInterfaceModel.OcamlIMapInterfaceConversionDecision, role:String,
			stringifier:OcamlStandardIMapStringifier, value:OcamlExpr, runtimeAuthority:OcamlRuntimeUseAuthority,
			runtimeReferences:Array<OcamlExpr>):OcamlExpr {
		return switch (stringifier) {
			case ExactString:
				OcamlExpr.EApp(runtimeIdentifier(decision, role, "HxString.toStdString", runtimeAuthority, runtimeReferences), [value]);
			case ExactInt:
				OcamlExpr.EApp(OcamlExpr.EIdent("string_of_int"), [value]);
			case ExactBool:
				OcamlExpr.EApp(OcamlExpr.EIdent("string_of_bool"), [
					OcamlExpr.EApp(runtimeIdentifier(decision, role, "HxRuntime.unbox_bool_or_obj", runtimeAuthority, runtimeReferences),
						[OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [value])])
				]);
			case DynamicObject:
				OcamlExpr.EApp(runtimeIdentifier(decision, role, "HxDynamic.toStdString", runtimeAuthority, runtimeReferences),
					[OcamlExpr.EApp(OcamlExpr.EField(OcamlExpr.EIdent("Obj"), "repr"), [value])]);
			case _:
				throw 'reflaxe.ocaml [ocaml-imap-interface:invalid-stringifier]: unsupported stringifier "$stringifier"';
		};
	}

	static function runtimeIdentifier(decision:reflaxe.ocaml.lowered.OcamlIMapInterfaceModel.OcamlIMapInterfaceConversionDecision, role:String,
			exactSymbol:String, authority:OcamlRuntimeUseAuthority, runtimeReferences:Array<OcamlExpr>):OcamlExpr {
		final use = Lambda.find(decision.runtimeUseOccurrences, occurrence -> occurrence.role == role);
		if (use == null)
			throw 'IMap conversion "${decision.id}" has no planned runtime use for $role';
		final reference = OcamlExpr.ERuntimeIdent(authority.expressionIdentifier(use.id, use.planRevision, exactSymbol));
		runtimeReferences.push(reference);
		return reference;
	}
}
#end

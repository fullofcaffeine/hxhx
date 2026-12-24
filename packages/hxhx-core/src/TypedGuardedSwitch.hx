import HxSwitchPattern;
import haxe.ds.StringMap;

/** A guard's lowered effects stay inside its matching case and before its Boolean result. */
typedef LoweredSwitchGuard = {
	final steps:Array<TypedExpr>;
	final value:Null<TypedExpr>;
	final completes:Bool;
}

/** Exact case bindings and nominal selections survive the decomposition into individual matches. */
typedef GuardedSwitchInput = {
	final source:TypedExpr;
	final input:TyLocalBinding;
	final selected:TyLocalBinding;
	final bodies:Array<TypedExpr>;
	final guards:Array<LoweredSwitchGuard>;
	final extractors:Array<TypedExpr>;
	final lowerExpression:TypedExpr->LoweredSwitchGuard;
	final freshTemporary:(String, TyType) -> TyLocalBinding;
	final freshPatternTemporary:(String, TyType) -> TyLocalBinding;
	final declareTemporary:(TyLocalBinding, Null<TypedExpr>, Null<HxPos>) -> TypedExpr;
	final completionType:TyType;
	final exhaustive:Bool;
}

private typedef Cursor<T> = {
	final items:Array<T>;
	var index:Int;
}

private typedef PatternSlice = {
	final bindings:Array<TyLocalBinding>;
	final selections:Array<Null<TypedNamedPattern>>;
	final extractors:Array<TypedExpr>;
}

private typedef ExtractorCacheSlot = {
	final done:TyLocalBinding;
	final value:TyLocalBinding;
}

private typedef PeeledExtractorStage = {
	final slot:TyLocalBinding;
	final pathKey:String;
	final extractorText:String;
	final inputBinding:TyLocalBinding;
	final extractorExpr:TypedExpr;
	final innerPattern:HxSwitchPattern;
	final innerBindings:Array<TyLocalBinding>;
	final innerSelections:Array<Null<TypedNamedPattern>>;
	final innerExtractors:Array<TypedExpr>;
}

private typedef PeeledOrAlternative = {
	final pattern:HxSwitchPattern;
	final bindings:Array<TyLocalBinding>;
	final selections:Array<Null<TypedNamedPattern>>;
	final extractors:Array<TypedExpr>;
}

private typedef PeeledOrStage = {
	final slot:TyLocalBinding;
	final pathKey:String;
	final alternatives:Array<PeeledOrAlternative>;
	final patternBindings:Array<TyLocalBinding>;
}

private typedef PeeledRuntimeFieldStage = {
	final slot:TyLocalBinding;
	final field:TyFieldInfo;
	final resolvedFieldType:Null<TyType>;
}

private enum PeeledStage {
	ExtractorStage(stage:PeeledExtractorStage);
	OrExtractorStage(stage:PeeledOrStage);
	RuntimeFieldStage(stage:PeeledRuntimeFieldStage);
}

/** Whether any named pattern selection refers to a non-inline runtime static field (`static final` / `(default|null, never)`). */
function hasRuntimeFieldPatterns(facts:Null<TypedSwitchPatterns>):Bool {
	if (facts == null)
		return false;
	for (selection in facts.getSelections())
		if (isRuntimeFieldSelection(selection))
			return true;
	return false;
}

private function isRuntimeFieldSelection(selection:Null<TypedNamedPattern>):Bool {
	if (selection == null)
		return false;
	return switch selection.getKind() {
		case Constant(field): !field.getConstant().isEnumValue() && !field.getConstant().hasResolvedValue();
		case Constructor(_, _, _, _): false;
	};
}

private function hasRuntimeFieldInPatterns(patterns:Array<HxSwitchPattern>, sCursor:Null<Cursor<Null<TypedNamedPattern>>>):Bool {
	if (sCursor == null || patterns == null || patterns.length == 0)
		return false;
	final count = TypedSwitchPatterns.named(patterns).length;
	final end = sCursor.index + count;
	for (index in sCursor.index...(end < sCursor.items.length ? end : sCursor.items.length))
		if (isRuntimeFieldSelection(sCursor.items[index]))
			return true;
	return false;
}

private typedef PeeledPattern = {
	final pattern:HxSwitchPattern;
	final bindings:Array<TyLocalBinding>;
	final selections:Array<Null<TypedNamedPattern>>;
	final stages:Array<PeeledStage>;
}

/**
	Lower guarded switches and switches containing extractors into ordinary
	`ControlPatternAttempts` regions and compiler temporaries.

	The caller snapshots the switch input once and initializes `selected = false`.
	Each case runs its outer structural match, then evaluates any peeled extractors
	(sharing the result across cases that apply the same extractor at the same
	structural path), then matches the extractor's inner pattern and evaluates the
	case guard. Marking `selected = true` before running the case body keeps later
	cases ineligible even when the body mutates the input or guard variables. No
	function or loop is introduced, so authored returns and loop exits retain their
	original destinations across every backend.
**/
function lower(request:GuardedSwitchInput):Array<TypedExpr> {
	final source = request.source;
	final patterns = source.getPatterns();
	if (request.bodies.length != patterns.length || request.guards.length != patterns.length)
		throw "guarded switch requires one body and guard per case";
	final position = source.getPosition();
	final voidType = TyType.fromHintText("Void");
	final boolType = TyType.fromHintText("Bool");
	final input = TypedExpr.localRead(request.input.getSourceName(), request.input.getType(), position, request.input);
	final selected = TypedExpr.localRead(request.selected.getSourceName(), boolType, position, request.selected);
	final bindings = source.getLocalBindings();
	final facts = source.getSwitchPatterns();
	final selections = facts == null ? [] : facts.getSelections();
	final derivedPatterns = [for (pattern in patterns) TypedSwitchGuards.pattern(pattern)];
	if (request.extractors.length == 0 && !hasRuntimeFieldPatterns(facts)) {
		final bodies = [
			for (index in 0...patterns.length)
				TypedExpr.controlRegion(guardContinuation(request.guards[index], request.bodies[index], selected, position), voidType, position)
		];
		var result = TypedExpr.controlPatternAttempts(input, TypedExpr.unary(LogicalNot, Prefix, selected, boolType, position), bodies, derivedPatterns,
			bindings, position, request.exhaustive)
			.withType(request.completionType);
		if (facts != null)
			result = result.withSwitchPatterns(new TypedSwitchPatterns(input.getType(), derivedPatterns, selections));
		return [result];
	}

	final bindingCursor:Cursor<TyLocalBinding> = {items: bindings, index: 0};
	final selectionCursor:Null<Cursor<Null<TypedNamedPattern>>> = facts == null ? null : {items: selections, index: 0};
	final extractorCursor:Cursor<TypedExpr> = {items: request.extractors, index: 0};
	final peeledCases = [
		for (index in 0...derivedPatterns.length) {
			final slice = consumeSlice(derivedPatterns[index], bindingCursor, selectionCursor, extractorCursor);
			peelPattern(derivedPatterns[index], "root", request.input.getType(), slice, request.freshPatternTemporary);
		}
	];
	if (bindingCursor.index != bindings.length
		|| (selectionCursor != null && selectionCursor.index != selections.length)
		|| extractorCursor.index != request.extractors.length)
		throw "switch extractor lowering lost aligned pattern bindings, selections, or extractors";

	// Share an extractor's evaluation across cases that run the exact same
	// extractor text and result type at the same structural path, matching
	// upstream Haxe 4.3.7 (for example multiple `TAbstract(_.get() => ...)` cases).
	final keyCounts = new StringMap<Int>();
	final keyTypes = new StringMap<TyType>();
	for (peeled in peeledCases)
		countCacheKeysInStages(peeled.stages, keyCounts, keyTypes);
	final prefix = new Array<TypedExpr>();
	final caches = new StringMap<ExtractorCacheSlot>();
	final sortedKeys = [for (key in keyCounts.keys()) if (keyCounts.get(key) >= 2) key];
	sortedKeys.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
	for (key in sortedKeys) {
		final valueType = keyTypes.get(key);
		if (valueType == null || valueType.isVoid() || valueType.hasUnknownComponent())
			continue;
		final done = request.freshTemporary("__ext_done", boolType);
		final slot = request.freshTemporary("__ext_val", valueType);
		prefix.push(request.declareTemporary(done, TypedExpr.boolLiteral(false, boolType, position), position));
		prefix.push(request.declareTemporary(slot, defaultSlotInitializer(valueType, position), position));
		caches.set(key, {done: done, value: slot});
	}

	final outerPatterns = new Array<HxSwitchPattern>();
	final outerBindings = new Array<TyLocalBinding>();
	final outerSelections = new Array<Null<TypedNamedPattern>>();
	final bodies = new Array<TypedExpr>();
	for (index in 0...peeledCases.length) {
		final peeled = peeledCases[index];
		outerPatterns.push(peeled.pattern);
		for (binding in peeled.bindings)
			outerBindings.push(binding);
		for (selection in peeled.selections)
			outerSelections.push(selection);
		final guard = request.guards[index];
		final trivialGuard = isTrivialTrueGuard(guard);
		final continuation = guardContinuation(guard, request.bodies[index], selected, position);
		final attemptSteps = peeled.stages.length == 0 ? continuation : buildStages(peeled.stages, 0, continuation, selected, trivialGuard, caches, request,
			position);
		bodies.push(TypedExpr.controlRegion(attemptSteps, voidType, position));
	}

	var result = TypedExpr.controlPatternAttempts(input, TypedExpr.unary(LogicalNot, Prefix, selected, boolType, position), bodies, outerPatterns,
		outerBindings, position, request.exhaustive)
		.withType(request.completionType);
	if (TypedSwitchPatterns.named(outerPatterns).length > 0)
		result = result.withSwitchPatterns(new TypedSwitchPatterns(input.getType(), outerPatterns, outerSelections));
	prefix.push(result);
	return prefix;
}

/**
	Read completion from the canonical typed attempt before statement projection.
	Only a completing accepted body needs a target exit after it. A guard that
	exits the function or loop never reaches either its accepted body or a retry.
	Checking this layout here avoids rediscovering completion from generated text.
 */
function acceptedCanComplete(body:TypedExpr):Bool {
	if (body.getTag() != ControlRegion)
		throw "guarded completion requires a canonical typed attempt";
	final entries = body.getExpressions();
	for (index in 0...entries.length) {
		final entry = entries[index];
		if (entry.getType().isNoNormalCompletion())
			return false;
		if (index == entries.length - 1 && entry.getTag() == ControlBranch) {
			final children = entry.getExpressions();
			if (children.length != 2)
				throw "guarded attempt must end with its one-armed acceptance branch";
			return !children[1].getType().isNoNormalCompletion();
		}
	}
	throw "guarded attempt lost its acceptance branch or abrupt guard";
}

private function guardContinuation(guard:LoweredSwitchGuard, body:TypedExpr, selected:TypedExpr, position:Null<HxPos>):Array<TypedExpr> {
	final voidType = TyType.fromHintText("Void");
	final boolType = TyType.fromHintText("Bool");
	final selectedBody = TypedExpr.controlRegion([
		TypedExpr.assign(selected, TypedExpr.boolLiteral(true, boolType, position), boolType, position),
		body
	], body.getType(), position);
	final steps = guard.steps.copy();
	if (guard.completes) {
		if (guard.value == null)
			throw "a completing switch guard must provide its Boolean value";
		steps.push(TypedExpr.controlBranch(guard.value, selectedBody, null, voidType, position));
	}
	return steps;
}

private function isTrivialTrueGuard(guard:LoweredSwitchGuard):Bool {
	return guard.steps.length == 0 && guard.completes && guard.value != null && guard.value.getTag() == BoolValue && guard.value.getBoolValue();
}

private function effectiveType(type:Null<TyType>):TyType
	return type == null || type.isUnknown() ? TyType.fromHintText("Dynamic") : type;

/**
	Provide an explicit zero/null initializer for flag-guarded compiler slots (`result` in
	extractor value switches, `__ext_val`, `__ext_or_cap`) so static targets with
	definite-assignment checking (Java, C#) accept reads protected by `selected` /
	`__ext_done` / `__ext_or_ok`.
**/
function defaultSlotInitializer(type:Null<TyType>, position:Null<HxPos>):TypedExpr {
	final slotType = effectiveType(type);
	if (slotType.isNullable())
		return TypedExpr.nullValue(slotType, position);
	return switch (TyAliasExpansion.revealNonNullable(slotType).getSemanticKey()) {
		case "primitive:Int": TypedExpr.intLiteral(0, slotType, position);
		case "primitive:Float": TypedExpr.floatLiteral(0.0, slotType, position);
		case "primitive:Bool": TypedExpr.boolLiteral(false, slotType, position);
		case _: TypedExpr.nullValue(slotType, position);
	};
}

private function arrayItemType(type:Null<TyType>):TyType {
	if (type == null || type.isUnknown())
		return TyType.fromHintText("Dynamic");
	var container = TyAliasExpansion.revealNonNullable(type);
	final arguments = container.getTypeArguments();
	final identity = container.getNominalIdentity();
	final path = identity == null ? container.getUnresolvedPath() : identity.getCanonicalName();
	return arguments.length == 1 && (path == "Array" || path == "haxe.Array") ? arguments[0] : TyType.fromHintText("Dynamic");
}

private function extractorCacheKey(pathKey:String, extractorText:String, resultType:TyType):String
	return pathKey + "\n" + StringTools.trim(extractorText) + "\n" + resultType.getSemanticKey();

private function consumeSlice(pattern:HxSwitchPattern, bindings:Cursor<TyLocalBinding>, selections:Null<Cursor<Null<TypedNamedPattern>>>,
		extractors:Cursor<TypedExpr>):PatternSlice {
	final outBindings = new Array<TyLocalBinding>();
	final outSelections = new Array<Null<TypedNamedPattern>>();
	final outExtractors = new Array<TypedExpr>();
	function visit(node:HxSwitchPattern):Void {
		switch node {
			case PBind(name):
				if (name != null && name.length > 0 && name != "_") {
					if (bindings.index >= bindings.items.length)
						throw "switch extractor slice ran out of typed local bindings";
					final idx = bindings.index;
					bindings.index = idx + 1;
					outBindings.push(bindings.items[idx]);
				}
			case PCapture(name, inner):
				if (name != null && name.length > 0 && name != "_") {
					if (bindings.index >= bindings.items.length)
						throw "switch extractor slice ran out of typed local bindings";
					final idx = bindings.index;
					bindings.index = idx + 1;
					outBindings.push(bindings.items[idx]);
				}
				visit(inner);
			case PEnumValue(_):
				if (selections != null) {
					if (selections.index >= selections.items.length)
						throw "switch extractor slice ran out of named pattern selections";
					final idx = selections.index;
					selections.index = idx + 1;
					outSelections.push(selections.items[idx]);
				}
			case PEnumExtract(_, args):
				if (selections != null) {
					if (selections.index >= selections.items.length)
						throw "switch extractor slice ran out of named pattern selections";
					final idx = selections.index;
					selections.index = idx + 1;
					outSelections.push(selections.items[idx]);
				}
				if (args != null)
					for (arg in args)
						visit(arg);
			case PObject(_, children) | PArray(children) | POr(children):
				if (children != null)
					for (child in children)
						visit(child);
			case PExtractor(_, inner):
				if (extractors.index >= extractors.items.length)
					throw "switch extractor slice ran out of typed extractor operands";
				final idx = extractors.index;
				extractors.index = idx + 1;
				outExtractors.push(extractors.items[idx]);
				visit(inner);
			case PGuard(inner, _) | PUnsupportedPattern(inner):
				visit(inner);
			case PNull | PWildcard | PBool(_) | PString(_) | PInt(_) | PFloat(_):
		}
	}
	visit(pattern);
	return {bindings: outBindings, selections: outSelections, extractors: outExtractors};
}

private function distinctBindings(bindings:Array<TyLocalBinding>):Array<TyLocalBinding> {
	final seen = new StringMap<Bool>();
	final out = new Array<TyLocalBinding>();
	for (binding in bindings) {
		final key = binding.getIdentity().getCanonicalKey();
		if (!seen.exists(key)) {
			seen.set(key, true);
			out.push(binding);
		}
	}
	return out;
}

private function peelPattern(pattern:HxSwitchPattern, rootPath:String, rootType:Null<TyType>, slice:PatternSlice,
		freshPatternTemporary:(String, TyType) -> TyLocalBinding):PeeledPattern {
	final bCursor:Cursor<TyLocalBinding> = {items: slice.bindings, index: 0};
	final sCursor:Null<Cursor<Null<TypedNamedPattern>>> = slice.selections.length == 0 ? null : {items: slice.selections, index: 0};
	final eCursor:Cursor<TypedExpr> = {items: slice.extractors, index: 0};
	final outerBindings = new Array<TyLocalBinding>();
	final outerSelections = new Array<Null<TypedNamedPattern>>();
	final stages = new Array<PeeledStage>();

	function visit(node:HxSwitchPattern, pathKey:String, columnType:Null<TyType>, targetStages:Array<PeeledStage>):HxSwitchPattern {
		return switch node {
			case PExtractor(text, inner):
				if (eCursor.index >= eCursor.items.length)
					throw "switch extractor peeling lost its typed extractor operand";
				final eIdx = eCursor.index;
				eCursor.index = eIdx + 1;
				final unpacked = TypedSwitchExtractors.unpack(eCursor.items[eIdx]);
				final innerSlice = consumeSlice(inner, bCursor, sCursor, eCursor);
				final slot = freshPatternTemporary("__ext_in", effectiveType(unpacked.input.getType()));
				outerBindings.push(slot);
				targetStages.push(ExtractorStage({
					slot: slot,
					pathKey: pathKey,
					extractorText: text,
					inputBinding: unpacked.input,
					extractorExpr: unpacked.expression,
					innerPattern: inner,
					innerBindings: innerSlice.bindings,
					innerSelections: innerSlice.selections,
					innerExtractors: innerSlice.extractors
				}));
				PBind(slot.getSourceName());
			case POr(children) if (TypedSwitchExtractors.has(children) || hasRuntimeFieldInPatterns(children, sCursor)):
				final alternatives = new Array<PeeledOrAlternative>();
				var detectedType = columnType;
				for (child in children) {
					final altSlice = consumeSlice(child, bCursor, sCursor, eCursor);
					if ((detectedType == null || detectedType.isUnknown())
						&& child.match(PExtractor(_, _))
						&& altSlice.extractors.length > 0)
						detectedType = TypedSwitchExtractors.unpack(altSlice.extractors[0]).input.getType();
					alternatives.push({
						pattern: child,
						bindings: altSlice.bindings,
						selections: altSlice.selections,
						extractors: altSlice.extractors
					});
				}
				final slot = freshPatternTemporary("__ext_or", effectiveType(detectedType));
				outerBindings.push(slot);
				final patternBindings = alternatives.length == 0 ? [] : distinctBindings(alternatives[0].bindings);
				targetStages.push(OrExtractorStage({
					slot: slot,
					pathKey: pathKey,
					alternatives: alternatives,
					patternBindings: patternBindings
				}));
				PBind(slot.getSourceName());
			case PObject(names, children):
				// Match upstream Haxe's alphabetical field evaluation order for object extractors
				// while keeping the rewritten PObject's written field order aligned with bindings.
				final fieldEntries = new Array<{final name:String; final stages:Array<PeeledStage>;}>();
				final rewritten = new Array<HxSwitchPattern>();
				for (i in 0...names.length) {
					final fieldStages = new Array<PeeledStage>();
					final fieldType = columnType == null ? null : TyStructuralFieldRead.resolve(effectiveType(columnType), names[i]);
					rewritten.push(visit(children[i], pathKey + "/field(" + names[i] + ")", fieldType, fieldStages));
					if (fieldStages.length > 0)
						fieldEntries.push({name: names[i], stages: fieldStages});
				}
				fieldEntries.sort((a, b) -> a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
				for (entry in fieldEntries)
					for (stage in entry.stages)
						targetStages.push(stage);
				PObject(names.copy(), rewritten);
			case PEnumExtract(name, args, provenance):
				final selected = if (sCursor == null) null else {
					final sIdx = sCursor.index;
					sCursor.index = sIdx + 1;
					sCursor.items[sIdx];
				};
				if (sCursor != null)
					outerSelections.push(selected);
				final ctorKey = selected != null ? selected.getSemanticKey() : name;
				final argTypes = selected == null ? null : selected.getArgumentTypes();
				final rewritten = [
					for (i in 0...args.length)
						visit(args[i], pathKey + "/ctor(" + ctorKey + ")[" + i + "]", argTypes != null
							&& i < argTypes.length ? argTypes[i] : null,
							targetStages)
				];
				PEnumExtract(name, rewritten, provenance);
			case PEnumValue(_):
				final selected = if (sCursor == null) null else {
					final sIdx = sCursor.index;
					sCursor.index = sIdx + 1;
					sCursor.items[sIdx];
				};
				if (selected != null) {
					switch selected.getKind() {
						case Constant(field) if (!field.getConstant().isEnumValue() && !field.getConstant().hasResolvedValue()):
							final resolvedFieldType = selected.getResolvedFieldType();
							final fallbackType = resolvedFieldType != null
								&& !resolvedFieldType.isUnknown() ? resolvedFieldType : field.getType();
							final slotType = columnType != null && !columnType.isUnknown() ? columnType : effectiveType(fallbackType);
							final slot = freshPatternTemporary("__field_pat", effectiveType(slotType));
							outerBindings.push(slot);
							targetStages.push(RuntimeFieldStage({slot: slot, field: field, resolvedFieldType: resolvedFieldType}));
							return PBind(slot.getSourceName());
						case _:
					}
				}
				if (sCursor != null)
					outerSelections.push(selected);
				node;
			case PArray(items):
				final itemType = arrayItemType(columnType);
				PArray([
					for (i in 0...items.length)
						visit(items[i], pathKey + "/arr(" + items.length + ")[" + i + "]", itemType, targetStages)
				]);
			case POr(children):
				POr([
					for (child in children)
						visit(child, pathKey, columnType, targetStages)
				]);
			case PCapture(name, inner):
				if (name != null && name.length > 0 && name != "_") {
					final bIdx = bCursor.index;
					bCursor.index = bIdx + 1;
					outerBindings.push(bCursor.items[bIdx]);
				}
				PCapture(name, visit(inner, pathKey, columnType, targetStages));
			case PBind(name):
				if (name != null && name.length > 0 && name != "_") {
					final bIdx = bCursor.index;
					bCursor.index = bIdx + 1;
					outerBindings.push(bCursor.items[bIdx]);
				}
				node;
			case PGuard(inner, _):
				visit(inner, pathKey, columnType, targetStages);
			case PUnsupportedPattern(inner):
				PUnsupportedPattern(visit(inner, pathKey, columnType, targetStages));
			case PNull | PWildcard | PBool(_) | PString(_) | PInt(_) | PFloat(_):
				node;
		};
	}

	final rewritten = visit(pattern, rootPath, rootType, stages);
	if (bCursor.index != slice.bindings.length
		|| (sCursor != null && sCursor.index != slice.selections.length)
		|| eCursor.index != slice.extractors.length)
		throw "switch extractor peeling did not consume its complete pattern slice";
	return {
		pattern: rewritten,
		bindings: outerBindings,
		selections: outerSelections,
		stages: stages
	};
}

private function countCacheKeysInStages(stages:Array<PeeledStage>, counts:StringMap<Int>, types:StringMap<TyType>):Void {
	for (stage in stages)
		switch stage {
			case ExtractorStage(info):
				final resType = effectiveType(info.extractorExpr.getType());
				final key = extractorCacheKey(info.pathKey, info.extractorText, resType);
				counts.set(key, (counts.exists(key) ? counts.get(key) : 0) + 1);
				if (!types.exists(key))
					types.set(key, resType);
				if (info.innerExtractors.length > 0) {
					final nestedPath = info.pathKey + "/ext(" + StringTools.trim(info.extractorText) + ")";
					countCacheKeysInPattern(info.innerPattern, nestedPath, {
						bindings: info.innerBindings,
						selections: info.innerSelections,
						extractors: info.innerExtractors
					}, counts, types);
				}
			case OrExtractorStage(info):
				for (alt in info.alternatives)
					if (alt.extractors.length > 0)
						countCacheKeysInPattern(alt.pattern, info.pathKey, {
							bindings: alt.bindings,
							selections: alt.selections,
							extractors: alt.extractors
						}, counts, types);
			case RuntimeFieldStage(_):
		}
}

private function countCacheKeysInPattern(pattern:HxSwitchPattern, pathKey:String, slice:PatternSlice, counts:StringMap<Int>, types:StringMap<TyType>):Void {
	final sCursor:Null<Cursor<Null<TypedNamedPattern>>> = slice.selections.length == 0 ? null : {items: slice.selections, index: 0};
	final eCursor:Cursor<TypedExpr> = {items: slice.extractors, index: 0};
	function visit(node:HxSwitchPattern, currentPath:String):Void {
		switch node {
			case PExtractor(text, inner):
				final eIdx = eCursor.index;
				eCursor.index = eIdx + 1;
				final unpacked = TypedSwitchExtractors.unpack(eCursor.items[eIdx]);
				final resType = effectiveType(unpacked.expression.getType());
				final key = extractorCacheKey(currentPath, text, resType);
				counts.set(key, (counts.exists(key) ? counts.get(key) : 0) + 1);
				if (!types.exists(key))
					types.set(key, resType);
				visit(inner, currentPath + "/ext(" + StringTools.trim(text) + ")");
			case PObject(names, children):
				for (i in 0...names.length)
					visit(children[i], currentPath + "/field(" + names[i] + ")");
			case PEnumExtract(name, args):
				final selected = if (sCursor == null) null else {
					final sIdx = sCursor.index;
					sCursor.index = sIdx + 1;
					sCursor.items[sIdx];
				};
				final ctorKey = selected != null ? selected.getSemanticKey() : name;
				for (i in 0...args.length)
					visit(args[i], currentPath + "/ctor(" + ctorKey + ")[" + i + "]");
			case PEnumValue(_):
				if (sCursor != null)
					sCursor.index = sCursor.index + 1;
			case PArray(items):
				for (i in 0...items.length)
					visit(items[i], currentPath + "/arr(" + items.length + ")[" + i + "]");
			case POr(children):
				for (child in children)
					visit(child, currentPath);
			case PCapture(_, inner) | PGuard(inner, _) | PUnsupportedPattern(inner):
				visit(inner, currentPath);
			case PBind(_) | PNull | PWildcard | PBool(_) | PString(_) | PInt(_) | PFloat(_):
		}
	}
	visit(pattern, pathKey);
}

private function buildStages(stages:Array<PeeledStage>, index:Int, continuation:Array<TypedExpr>, selected:TypedExpr, trivialGuard:Bool,
		caches:StringMap<ExtractorCacheSlot>, request:GuardedSwitchInput, position:Null<HxPos>):Array<TypedExpr> {
	if (index >= stages.length)
		return continuation;
	final nextSteps = buildStages(stages, index + 1, continuation, selected, trivialGuard, caches, request, position);
	final voidType = TyType.fromHintText("Void");
	final boolType = TyType.fromHintText("Bool");
	return switch stages[index] {
		case ExtractorStage(stage):
			final slotRead = TypedExpr.localRead(stage.slot.getSourceName(), stage.slot.getType(), position, stage.slot);
			final initInput = request.declareTemporary(stage.inputBinding, slotRead, position);
			final loweredExt = request.lowerExpression(stage.extractorExpr);
			final resType = effectiveType(stage.extractorExpr.getType());
			final cacheKey = extractorCacheKey(stage.pathKey, stage.extractorText, resType);
			final cache = caches.get(cacheKey);
			final evalSteps = new Array<TypedExpr>();
			var extResultRead:Null<TypedExpr> = null;
			if (cache != null) {
				final doneRead = TypedExpr.localRead(cache.done.getSourceName(), boolType, position, cache.done);
				final valRead = TypedExpr.localRead(cache.value.getSourceName(), cache.value.getType(), position, cache.value);
				final computeSteps = [initInput].concat(loweredExt.steps);
				if (loweredExt.completes) {
					if (loweredExt.value == null)
						throw "completing switch extractor must produce a value";
					computeSteps.push(TypedExpr.assign(valRead, loweredExt.value, cache.value.getType(), position));
					computeSteps.push(TypedExpr.assign(doneRead, TypedExpr.boolLiteral(true, boolType, position), boolType, position));
				}
				evalSteps.push(TypedExpr.controlBranch(TypedExpr.unary(LogicalNot, Prefix, doneRead, boolType, position),
					TypedExpr.controlRegion(computeSteps, loweredExt.completes ? voidType : TyType.noNormalCompletion(), position), null, voidType, position));
				extResultRead = valRead;
			} else {
				evalSteps.push(initInput);
				for (step in loweredExt.steps)
					evalSteps.push(step);
				if (!loweredExt.completes)
					return evalSteps;
				if (loweredExt.value == null)
					throw "completing switch extractor must produce a value";
				final extVal = request.freshTemporary("__ext_val", effectiveType(loweredExt.value.getType()));
				evalSteps.push(request.declareTemporary(extVal, loweredExt.value, position));
				extResultRead = TypedExpr.localRead(extVal.getSourceName(), extVal.getType(), position, extVal);
			}

			if (stage.innerPattern.match(PWildcard)) {
				evalSteps.concat(nextSteps);
			} else {
				final nestedPath = stage.pathKey + "/ext(" + StringTools.trim(stage.extractorText) + ")";
				final peeledInner = peelPattern(stage.innerPattern, nestedPath, extResultRead.getType(), {
					bindings: stage.innerBindings,
					selections: stage.innerSelections,
					extractors: stage.innerExtractors
				}, request.freshPatternTemporary);
				final innerBodySteps = peeledInner.stages.length == 0 ? nextSteps : buildStages(peeledInner.stages, 0, nextSteps, selected, trivialGuard,
					caches, request, position);
				var innerSwitch = TypedExpr.controlPatternAttempts(extResultRead, TypedExpr.unary(LogicalNot, Prefix, selected, boolType, position),
					[TypedExpr.controlRegion(innerBodySteps, voidType, position)], [peeledInner.pattern], peeledInner.bindings, position, false)
					.withType(voidType);
				if (TypedSwitchPatterns.named([peeledInner.pattern]).length > 0)
					innerSwitch = innerSwitch.withSwitchPatterns(new TypedSwitchPatterns(extResultRead.getType(), [peeledInner.pattern],
						peeledInner.selections));
				evalSteps.concat([
					innerSwitch,
					TypedExpr.controlBranch(selected, TypedExpr.controlRegion([], voidType, position), null, voidType, position)
				]);
			}

		case OrExtractorStage(stage):
			if (stage.patternBindings.length > 0 && !trivialGuard)
				throw "guarded OR-pattern combining extractors and bindings is not yet supported";
			final slotRead = TypedExpr.localRead(stage.slot.getSourceName(), stage.slot.getType(), position, stage.slot);
			final orMatched = request.freshTemporary("__ext_or_ok", boolType);
			final orMatchedRead = TypedExpr.localRead(orMatched.getSourceName(), boolType, position, orMatched);
			final steps = [
				request.declareTemporary(orMatched, TypedExpr.boolLiteral(false, boolType, position), position)
			];
			final capturedTemps = new Array<TyLocalBinding>();
			final capturedByKey = new StringMap<TyLocalBinding>();
			for (binding in stage.patternBindings) {
				final capType = effectiveType(binding.getType());
				final temp = request.freshTemporary("__ext_or_cap", capType);
				steps.push(request.declareTemporary(temp, defaultSlotInitializer(capType, position), position));
				capturedTemps.push(temp);
				capturedByKey.set(binding.getIdentity().getCanonicalKey(), temp);
			}

			for (altIndex in 0...stage.alternatives.length) {
				final alt = stage.alternatives[altIndex];
				final altRewrite = rewriteOrAlternativeBindings(alt.pattern, alt.bindings, capturedByKey, request.freshPatternTemporary);
				final altAssignSteps = new Array<TypedExpr>();
				for (pair in altRewrite.transfers) {
					final destRead = TypedExpr.localRead(pair.dest.getSourceName(), pair.dest.getType(), position, pair.dest);
					final srcRead = TypedExpr.localRead(pair.src.getSourceName(), pair.src.getType(), position, pair.src);
					altAssignSteps.push(TypedExpr.assign(destRead, srcRead, pair.dest.getType(), position));
				}
				altAssignSteps.push(TypedExpr.assign(orMatchedRead, TypedExpr.boolLiteral(true, boolType, position), boolType, position));
				final altDone = [
					TypedExpr.controlBranch(TypedExpr.boolLiteral(true, boolType, position), TypedExpr.controlRegion(altAssignSteps, voidType, position),
						null, voidType, position)
				];
				final peeledAlt = peelPattern(altRewrite.pattern, stage.pathKey, slotRead.getType(), {
					bindings: altRewrite.bindings,
					selections: alt.selections,
					extractors: alt.extractors
				}, request.freshPatternTemporary);
				final altBodySteps = peeledAlt.stages.length == 0 ? altDone : buildStages(peeledAlt.stages, 0, altDone, orMatchedRead, true, caches, request,
					position);
				var altSwitch = TypedExpr.controlPatternAttempts(slotRead, TypedExpr.unary(LogicalNot, Prefix, orMatchedRead, boolType, position),
					[TypedExpr.controlRegion(altBodySteps, voidType, position)], [peeledAlt.pattern], peeledAlt.bindings, position, false)
					.withType(voidType);
				if (TypedSwitchPatterns.named([peeledAlt.pattern]).length > 0)
					altSwitch = altSwitch.withSwitchPatterns(new TypedSwitchPatterns(slotRead.getType(), [peeledAlt.pattern], peeledAlt.selections));
				if (altIndex == 0) {
					steps.push(altSwitch);
				} else {
					steps.push(TypedExpr.controlBranch(TypedExpr.unary(LogicalNot, Prefix, orMatchedRead, boolType, position),
						TypedExpr.controlRegion([altSwitch], voidType, position), null, voidType, position));
				}
			}

			final matchedBody:Array<TypedExpr> = if (stage.patternBindings.length == 0) {
				nextSteps;
			} else if (stage.patternBindings.length == 1) {
				final targetBinding = stage.patternBindings[0];
				final capRead = TypedExpr.localRead(capturedTemps[0].getSourceName(), capturedTemps[0].getType(), position, capturedTemps[0]);
				[
					TypedExpr.controlPatternAttempts(capRead, TypedExpr.unary(LogicalNot, Prefix, selected, boolType, position),
						[TypedExpr.controlRegion(nextSteps, voidType, position)], [PBind(targetBinding.getSourceName())], [targetBinding], position, false)
						.withType(voidType)];
			} else {
				final tuple = TypedExpr.arrayDecl([
					for (temp in capturedTemps)
						TypedExpr.localRead(temp.getSourceName(), temp.getType(), position, temp)
				], TyType.fromHintText("Array<Dynamic>"), position);
				final tuplePattern = PArray([for (binding in stage.patternBindings) PBind(binding.getSourceName())]);
				[
					TypedExpr.controlPatternAttempts(tuple, TypedExpr.unary(LogicalNot, Prefix, selected, boolType, position),
						[TypedExpr.controlRegion(nextSteps, voidType, position)], [tuplePattern], stage.patternBindings, position, false)
						.withType(voidType)];
			};
			steps.push(TypedExpr.controlBranch(orMatchedRead, TypedExpr.controlRegion(matchedBody, voidType, position), null, voidType, position));
			steps.push(TypedExpr.controlBranch(selected, TypedExpr.controlRegion([], voidType, position), null, voidType, position));
			steps;

		case RuntimeFieldStage(stage):
			final slotRead = TypedExpr.localRead(stage.slot.getSourceName(), stage.slot.getType(), position, stage.slot);
			final fieldType = if (stage.resolvedFieldType != null && !stage.resolvedFieldType.isUnknown()) {
				stage.resolvedFieldType;
			} else if (!stage.field.getType().isUnknown()) {
				stage.field.getType();
			} else {
				stage.slot.getType();
			};
			final fieldRead = TypedExpr.nameRead(stage.field.getName(), fieldType, position, stage.field, true);
			final matchCond = TypedExpr.binary("==", slotRead, fieldRead, boolType, position);
			[
				TypedExpr.controlBranch(matchCond, TypedExpr.controlRegion(nextSteps, voidType, position), null, voidType, position)
			];
	};
}

private function rewriteOrAlternativeBindings(pattern:HxSwitchPattern, bindings:Array<TyLocalBinding>, capturedByKey:StringMap<TyLocalBinding>,
		freshPatternTemporary:(String, TyType) -> TyLocalBinding):{
	final pattern:HxSwitchPattern;
	final bindings:Array<TyLocalBinding>;
	final transfers:Array<{final src:TyLocalBinding; final dest:TyLocalBinding;}>;
} {
	if (bindings.length == 0)
		return {pattern: pattern, bindings: [], transfers: []};
	final cursor:Cursor<TyLocalBinding> = {items: bindings, index: 0};
	final localMap = new StringMap<TyLocalBinding>();
	final outBindings = new Array<TyLocalBinding>();
	final transfers = new Array<{final src:TyLocalBinding; final dest:TyLocalBinding;}>();
	function rewriteBinding(original:TyLocalBinding):TyLocalBinding {
		final key = original.getIdentity().getCanonicalKey();
		var replacement = localMap.get(key);
		if (replacement == null) {
			replacement = freshPatternTemporary("__ext_or_alt", effectiveType(original.getType()));
			localMap.set(key, replacement);
			final dest = capturedByKey.get(key);
			if (dest == null)
				throw "OR-pattern extractor lost its destination temporary";
			transfers.push({src: replacement, dest: dest});
		}
		outBindings.push(replacement);
		return replacement;
	}
	function visit(node:HxSwitchPattern):HxSwitchPattern {
		return switch node {
			case PBind(name):
				if (name != null && name.length > 0 && name != "_") {
					final idx = cursor.index;
					cursor.index = idx + 1;
					PBind(rewriteBinding(cursor.items[idx]).getSourceName());
				} else {
					node;
				}
			case PCapture(name, inner):
				if (name != null && name.length > 0 && name != "_") {
					final idx = cursor.index;
					cursor.index = idx + 1;
					PCapture(rewriteBinding(cursor.items[idx]).getSourceName(), visit(inner));
				} else {
					PCapture(name, visit(inner));
				}
			case PEnumExtract(name, args, provenance):
				PEnumExtract(name, [for (arg in args) visit(arg)], provenance);
			case PObject(names, children):
				PObject(names.copy(), [for (child in children) visit(child)]);
			case PArray(items):
				PArray([for (item in items) visit(item)]);
			case POr(children):
				POr([for (child in children) visit(child)]);
			case PExtractor(text, inner):
				PExtractor(text, visit(inner));
			case PGuard(inner, guard):
				PGuard(visit(inner), guard);
			case PUnsupportedPattern(inner):
				PUnsupportedPattern(visit(inner));
			case PNull | PWildcard | PBool(_) | PString(_) | PInt(_) | PFloat(_) | PEnumValue(_):
				node;
		};
	}
	return {pattern: visit(pattern), bindings: outBindings, transfers: transfers};
}

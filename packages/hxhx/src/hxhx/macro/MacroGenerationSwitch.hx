package hxhx.macro;

/** Cross targets receive a decision tree. Evaluate the subject once and preserve case-local identities. */
function lower(node:TypedExpr, temps:MacroEnumSwitch, isEnum:Bool):Null<TypedExpr> {
	final patterns = node.getPatterns();
	final branches = node.getSwitchBranches();
	final input = MacroEnumSwitch.subject(node);
	final pos = node.getPosition();
	final result = node.getType();
	final locals = node.getLocalBindings();
	if (patterns.length == 2 && patterns[0] == PNull && patterns[1].match(PBind(_)) && locals.length == 1) {
		final temp = temps.payload(input.getType());
		final saved = TypedExpr.temporary("_g", "", input, TyType.fromHintText("Void"), pos, temp);
		final read = TypedExpr.localRead("_g", temp.getType(), pos, temp);
		final local = locals[0];
		final bind = TypedExpr.temporary(local.getSourceName(), "", read, TyType.fromHintText("Void"), pos, local);
		final tree = TypedExpr.block([
			saved,
			nullBranch(read, branches[0], TypedExpr.block([bind, branches[1]], result, pos), node)
		], result, pos);
		return TypedExpr.metadata(":ast", "", tree, pos);
	}
	if (input.getTag() == ArrayDecl && input.getExpressions().length == 2 && patterns.length > 1) {
		final parts = input.getExpressions();
		if (parts[0].getTag() == LocalRead
			&& parts[1].getTag() == LocalRead
			&& patterns[0].match(PArray(_))
			&& patterns[patterns.length - 1] == PWildcard
			&& !TypedSwitchGuards.has(patterns)) {
			switch pair(node, temps, parts) {
				case null:
				case tree:
					return tree;
			}
		}
		return new MacroGenerationPatterns(node, temps).lower(input);
	}
	if (isEnum && (temps.needsNullTest(node) || MacroGenerationPatterns.needsPlan(patterns)))
		return new MacroGenerationPatterns(node, temps).lower(input);
	if (!isEnum && needsNonEnumPlan(patterns))
		return new MacroGenerationPatterns(node, temps).lower(input);
	if (!TypedSwitchGuards.has(patterns))
		return null;
	if (input.getType().unwrapNull().getDisplay() != "Int" || !literalRows(patterns))
		return new MacroGenerationPatterns(node, temps).lower(input);
	// A guard can introduce side effects, including mutations of the original subject.
	// Evaluate a computed subject once, before splitting it into independent literal paths.
	if (input.getTag() == LocalRead)
		return literals(node, input);
	final temp = temps.payload(input.getType());
	final save = TypedExpr.temporary("_g", "", input, TyType.fromHintText("Void"), pos, temp);
	final read = TypedExpr.localRead("_g", temp.getType(), pos, temp);
	return TypedExpr.block([save, literals(node, read)], result, pos);
}

/** Only unbound integer alternatives can share a dispatch key without copying capture scopes. */
private function needsNonEnumPlan(patterns:Array<HxSwitchPattern>):Bool {
	for (pattern in patterns)
		switch TypedSwitchGuards.pattern(pattern) {
			case PBind(_) | PArray(_) | PCapture(_, _):
				return true;
			case _:
		}
	return false;
}

private function literalRows(patterns:Array<HxSwitchPattern>):Bool {
	for (pattern in patterns)
		switch TypedSwitchGuards.pattern(pattern) {
			case PInt(_) | PWildcard:
			case POr(parts) if (literalRows(parts)):
			default:
				return false;
		}
	return true;
}

/**
	For each possible key, retain matching rows and wildcards in source order.
	Fold from the end so a failed guard resumes at the next eligible row and an
	unguarded row cuts off all later tests. The wildcard path also handles null.
**/
private function literals(node:TypedExpr, input:TypedExpr):TypedExpr {
	final patterns = node.getPatterns();
	final branches = node.getSwitchBranches();
	final guards = node.getSwitchGuards();
	final result = node.getType();
	final pos = node.getPosition();
	final keys = new Array<Int>();
	function collect(pattern:HxSwitchPattern, row:Array<Int>):Void {
		switch pattern {
			case PInt(value, _):
				row.push(value);
				if (!keys.contains(value))
					keys.push(value);
			case POr(parts, _):
				for (part in parts)
					collect(part, row);
			case _:
				throw new MacroTypeUnsupported("unsupported guarded pattern " + Type.enumConstructor(pattern));
		}
	}
	final rows = [
		for (pattern in patterns) {
			final row = new Array<Int>();
			final inner = TypedSwitchGuards.pattern(pattern);
			if (inner != PWildcard) collect(inner, row);
			row;
		}
	];
	function path(key:Null<Int>):TypedExpr {
		var next:Null<TypedExpr> = null;
		for (offset in 0...rows.length) {
			final i = rows.length - 1 - offset;
			if (rows[i].length != 0 && (key == null || !rows[i].contains(key)))
				continue;
			next = patterns[i].match(PGuard(_, _)) ? TypedExpr.controlBranch(guards[i], branches[i], next, result, pos) : branches[i];
		}
		if (next != null)
			return next;
		if (result.isVoid())
			return TypedExpr.block([], result, pos);
		throw new MacroTypeUnsupported("guarded value switch requires a default");
	}
	keys.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
	final fallback = path(null);
	if (keys.length == 0)
		return fallback;
	final cases:Array<HxSwitchPattern> = [for (key in keys) PInt(key)];
	final bodies = [for (key in keys) path(key)];
	cases.push(PWildcard);
	bodies.push(fallback);
	final match = TypedExpr.switchExpr(input, cases, bodies, result, pos);
	return input.getType().isNullable() ? nullBranch(input, fallback, match, node) : match;
}

private function nullBranch(input:TypedExpr, yes:TypedExpr, no:TypedExpr, source:TypedExpr):TypedExpr {
	final pos = source.getPosition();
	final check = TypedExpr.binary("==", input, TypedExpr.nullValue(input.getType(), pos), TyType.fromHintText("Bool"), pos);
	return TypedExpr.controlBranch(TypedExpr.parenthesized(check, pos), yes, no, source.getType(), pos);
}

/** Split pairs of local enum values by the left constructor, then the right. Bind payloads only after both tests succeed. */
private function pair(node:TypedExpr, temps:MacroEnumSwitch, inputs:Array<TypedExpr>):Null<TypedExpr> {
	final patterns = node.getPatterns();
	final facts = node.getSwitchPatterns();
	final branches = node.getSwitchBranches();
	final pos = node.getPosition();
	final type = node.getType();
	final last = patterns.length - 1;
	if (facts == null || patterns[last] != PWildcard || inputs[0].getTag() != LocalRead || inputs[1].getTag() != LocalRead)
		return null;
	final fallback = branches[last];
	final selections = facts.getSelections();
	final bindings = node.getLocalBindings();
	var cursor = 0;
	var slot = 0;
	final seenLeft = new haxe.ds.IntMap<Bool>();
	final leftKeys = new Array<HxSwitchPattern>();
	final leftFacts = new Array<Null<TypedNamedPattern>>();
	final leftBindings = new Array<TyLocalBinding>();
	final choices = new Array<TypedExpr>();
	var onNull = fallback;
	for (i in 0...last) {
		final keys = switch patterns[i] {
			case PArray([PNull, PNull]):
				onNull = nullBranch(inputs[1], branches[i], fallback, node);
				continue;
			case PArray(parts) if (parts.length == 2): parts;
			case _: return null;
		};
		final body = new Array<TypedExpr>();
		final rightBindings = new Array<TyLocalBinding>();
		final matched = new Array<HxSwitchPattern>();
		for (side in 0...2) {
			final selected = selections[cursor++];
			if (selected == null)
				return null;
			final ordinal = switch selected.getKind() {
				case Constructor(_, _, index, _): index;
				case _: return null;
			};
			final target = side == 0 ? leftBindings : rightBindings;
			final aliases = new Array<TypedExpr>();
			switch keys[side] {
				case PEnumValue(_):
					matched.push(keys[side]);
				case PEnumExtract(name, args):
					final parameters = new Array<HxSwitchPattern>();
					for (arg in args) {
						if (!arg.match(PBind(_)))
							return null;
						final local = bindings[slot++];
						final temp = temps.payload(local.getType(), parameters.length + (side == 1 ? body.length : 0));
						target.push(temp);
						parameters.push(PBind(temp.getSourceName()));
						final value = TypedExpr.localRead(temp.getSourceName(), temp.getType(), pos, temp);
						aliases.push(TypedExpr.temporary(local.getSourceName(), "", value, TyType.fromHintText("Void"), pos, local));
					}
					matched.push(PEnumExtract(name, parameters));
				case _:
					return null;
			}
			if (side == 0) {
				if (seenLeft.exists(ordinal))
					return null;
				seenLeft.set(ordinal, true);
				leftFacts.push(selected);
			}
			// Each successive left binding encloses the earlier ones. The
			// innermost right arm then introduces its aliases in slot order.
			if (side == 0)
				aliases.reverse();
			for (j in 0...aliases.length)
				body.insert(j, aliases[j]);
		}
		body.push(branches[i]);
		final rightKeys:Array<HxSwitchPattern> = [matched[1], PWildcard];
		final right = TypedExpr.switchExpr(inputs[1], rightKeys, [TypedExpr.block(body, type, pos), fallback], type, pos, rightBindings)
			.withSwitchPatterns(new TypedSwitchPatterns(inputs[1].getType(), rightKeys, [selections[cursor - 1]]));
		choices.push(nullBranch(inputs[1], fallback, temps.afterNullTest(right), node));
		leftKeys.push(matched[0]);
	}
	if (slot != bindings.length || cursor != selections.length)
		throw new MacroTypeUnsupported("inconsistent enum pair bindings");
	leftKeys.push(PWildcard);
	choices.push(fallback);
	final tree = TypedExpr.switchExpr(inputs[0], leftKeys, choices, type, pos, leftBindings)
		.withSwitchPatterns(new TypedSwitchPatterns(inputs[0].getType(), leftKeys, leftFacts));
	return nullBranch(inputs[0], onNull, temps.afterNullTest(tree), node);
}

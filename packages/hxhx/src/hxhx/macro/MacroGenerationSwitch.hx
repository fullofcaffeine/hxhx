package hxhx.macro;

/** Cross targets receive a decision tree. Evaluate the subject once and preserve case-local identities. */
function lower(node:TypedExpr, temps:MacroEnumSwitch):Null<TypedExpr> {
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
	if (input.getTag() == ArrayDecl && input.getExpressions().length == 2 && patterns.length > 1 && patterns[0].match(PArray(_)))
		return pair(node, temps, input.getExpressions());
	if (!TypedSwitchGuards.has(patterns))
		return null;
	// Distinct literal cases can fall straight through to the final wildcard when their guard fails.
	final last = patterns.length - 1;
	if (last < 1 || patterns[last] != PWildcard || input.getTag() != LocalRead)
		throw new MacroTypeUnsupported("guarded switch requires local input and a default");
	checkSharedFallback(branches[last]);
	final guards = node.getSwitchGuards();
	final cases = new Array<{key:Int, body:TypedExpr}>();
	for (i in 0...last) {
		final key = switch TypedSwitchGuards.pattern(patterns[i]) {
			case PInt(value, _): value;
			case _: throw new MacroTypeUnsupported("expected integer guard pattern");
		};
		if (Lambda.exists(cases, entry -> entry.key == key))
			throw new MacroTypeUnsupported("overlapping guarded patterns");
		final body = patterns[i].match(PGuard(_, _)) ? TypedExpr.controlBranch(guards[i], branches[i], branches[last], result, pos) : branches[i];
		cases.push({key: key, body: body});
	}
	cases.sort((a, b) -> a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
	final keys:Array<HxSwitchPattern> = [for (entry in cases) PInt(entry.key)];
	final bodies = [for (entry in cases) entry.body];
	keys.push(PWildcard);
	bodies.push(branches[last]);
	final match = TypedExpr.switchExpr(input, keys, bodies, result, pos);
	return input.getType().isNullable() ? nullBranch(input, branches[last], match, node) : match;
}

/** Each copy would declare the same TVar id. Reads of an enclosing local can safely share its id. */
private function checkSharedFallback(node:TypedExpr):Void {
	if (node.getTag().match(VariableDeclaration | VariableDeclarations | Temporary)
		|| (node.getTag() != LocalRead && node.getLocalBindings().length != 0))
		throw new MacroTypeUnsupported("cannot duplicate a switch fallback with local declarations");
	for (child in node.getExpressions())
		checkSharedFallback(child);
}

private function nullBranch(input:TypedExpr, yes:TypedExpr, no:TypedExpr, source:TypedExpr):TypedExpr {
	final pos = source.getPosition();
	final check = TypedExpr.binary("==", input, TypedExpr.nullValue(input.getType(), pos), TyType.fromHintText("Bool"), pos);
	return TypedExpr.controlBranch(TypedExpr.parenthesized(check, pos), yes, no, source.getType(), pos);
}

/** Split pairs of local enum values by the left constructor, then the right. Bind payloads only after both tests succeed. */
private function pair(node:TypedExpr, temps:MacroEnumSwitch, inputs:Array<TypedExpr>):TypedExpr {
	final patterns = node.getPatterns();
	final facts = node.getSwitchPatterns();
	final branches = node.getSwitchBranches();
	final pos = node.getPosition();
	final type = node.getType();
	final last = patterns.length - 1;
	if (facts == null || patterns[last] != PWildcard || inputs[0].getTag() != LocalRead || inputs[1].getTag() != LocalRead)
		throw new MacroTypeUnsupported("pair pattern requires two local inputs and a default");
	final fallback = branches[last];
	checkSharedFallback(fallback);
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
			case _: throw new MacroTypeUnsupported("expected enum pair");
		};
		final body = new Array<TypedExpr>();
		final rightBindings = new Array<TyLocalBinding>();
		final matched = new Array<HxSwitchPattern>();
		for (side in 0...2) {
			final selected = selections[cursor++];
			if (selected == null)
				throw new MacroTypeUnsupported("unresolved enum pair");
			final ordinal = switch selected.getKind() {
				case Constructor(_, _, index, _): index;
				case _: throw new MacroTypeUnsupported("expected selected enum constructor in pair");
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
							throw new MacroTypeUnsupported("expected a named enum payload");
						final local = bindings[slot++];
						final temp = temps.payload(local.getType(), parameters.length + (side == 1 ? body.length : 0));
						target.push(temp);
						parameters.push(PBind(temp.getSourceName()));
						final value = TypedExpr.localRead(temp.getSourceName(), temp.getType(), pos, temp);
						aliases.push(TypedExpr.temporary(local.getSourceName(), "", value, TyType.fromHintText("Void"), pos, local));
					}
					matched.push(PEnumExtract(name, parameters));
				case _:
					throw new MacroTypeUnsupported("expected enum constructor in pair");
			}
			if (side == 0) {
				if (seenLeft.exists(ordinal))
					throw new MacroTypeUnsupported("repeated left constructor in pair");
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

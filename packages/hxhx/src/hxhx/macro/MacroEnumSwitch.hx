package hxhx.macro;

private typedef EnumArm = {
	final index:Int;
	final payload:Array<{slot:Int, binding:TyLocalBinding}>;
	final body:TypedExpr;
}

/**
	Match selected enum constructors to case-local bindings in source order, before
	sorting arms by constructor index for generators. Each switch uses its own
	subject once. Synthetic bindings are private to one exported tree.
**/
class MacroEnumSwitch {
	var nextTemporary = 0;
	final checked = new haxe.ds.ObjectMap<TypedExpr, Bool>();

	/** A surrounding decision node already diverted null before entering this switch. */
	public function afterNullTest(node:TypedExpr):TypedExpr {
		checked.set(node, true);
		return node;
	}

	public function needsNullTest(node:TypedExpr):Bool
		return subject(node).getType().isNullable() && !checked.exists(node);

	public function new() {}

	public function temporary(type:TyType, name:String = "`"):TyLocalBinding {
		final id = TyLocalId.forCompilerTemporary("macro-export", "enum-switch", nextTemporary++, name);
		return new TyLocalBinding(id, name, type, CompilerTemporary);
	}

	/** Cross-target generation separates the extracted payload from the user's named binding. */
	public function payload(type:TyType, slot:Int = 0):TyLocalBinding
		return temporary(type, slot == 0 ? "_g" : "_g" + slot);

	public static function subject(node:TypedExpr):TypedExpr {
		var input = node.getExpressions()[0];
		while (input.getTag() == Parenthesized)
			input = input.getExpressions()[0];
		return input;
	}

	/** Keep a side-effecting scrutinee out of repeated TEnumParameter reads. */
	public function append(node:TypedExpr, block:Array<TypedExpr>):Void {
		final input = subject(node);
		if (input.getTag() == LocalRead) {
			block.push(node);
			return;
		}
		final binding = temporary(input.getType());
		final pos = input.getPosition();
		block.push(TypedExpr.temporary(binding.getSourceName(), "", input, binding.getType(), pos, binding));
		final children = node.getExpressions();
		children[0] = TypedExpr.localRead(binding.getSourceName(), binding.getType(), pos, binding);
		block.push(node.withExpressions(children));
	}

	/** Generation pushes a return into each arm. Keep preceding statements and early exits intact. */
	public static function returning(node:TypedExpr):TypedExpr {
		final children = node.getExpressions();
		final branches = node.getSwitchBranches();
		for (i in 0...branches.length) {
			final branch = branches[i];
			final group = branch.getTag().match(SourceGroup | Block);
			final items = group ? branch.getExpressions() : [branch];
			if (items.length == 0)
				throw new MacroTypeUnsupported("missing result in enum switch pattern");
			final last = items[items.length - 1];
			if (!last.getType().isNoNormalCompletion())
				items[items.length - 1] = TypedExpr.returnExpr(last, TyType.noNormalCompletion(), last.getPosition());
			children[i + 1] = group ? branch.withExpressions(items) : items[0];
		}
		return node.withExpressions(children).withType(TyType.fromHintText("Void"));
	}

	/** Never discard a guard, a nested test or an unresolved binding to produce a simpler switch. */
	public function arms(node:TypedExpr, owner:TyNominalInfo):{cases:Array<EnumArm>, otherwise:Null<TypedExpr>} {
		final facts = node.getSwitchPatterns();
		if (facts == null || needsNullTest(node))
			throw new MacroTypeUnsupported("enum pattern requires a resolved non-null subject");
		final selections = facts.getSelections();
		final patterns = facts.projectPayloads(node.getPatterns());
		final branches = node.getSwitchBranches();
		final bindings = node.getLocalBindings();
		final cases:Array<EnumArm> = [];
		final seenIndices = new haxe.ds.IntMap<Bool>();
		var otherwise:Null<TypedExpr> = null;
		var cursor = 0;
		var selectionCursor = 0;
		for (i in 0...patterns.length) {
			final args = switch patterns[i] {
				case PWildcard if (i == patterns.length - 1):
					otherwise = branches[i];
					continue;
				case PEnumValue(_): [];
				case PEnumExtract(_, children): children;
				case _: throw new MacroTypeUnsupported("unsupported enum switch pattern " + Type.enumConstructor(patterns[i]));
			};
			final selected = selections[selectionCursor++];
			if (selected == null)
				throw new MacroTypeUnsupported("unresolved enum pattern");
			final index = switch selected.getKind() {
				case Constructor(id, _, ordinal, arity) if (id.equals(owner.getIdentity()) && arity == args.length): ordinal;
				case _: throw new MacroTypeUnsupported("enum pattern does not match its constructor");
			};
			// Haxe emits ignored slots first, then named bindings, each in slot order.
			final ignored = [];
			final named = [];
			final types = selected.getArgumentTypes();
			for (slot in 0...args.length) {
				final binding = switch args[slot] {
					case PBind(name):
						final local = bindings[cursor++];
						if (local == null || local.getSourceName() != name)
							throw new MacroTypeUnsupported("missing enum pattern binding " + name);
						local;
					case PWildcard if (types != null && slot < types.length): temporary(types[slot]);
					// Projection pads a validated omitted suffix. It has neither
					// a written binding nor an observed value to export.
					case PWildcard if (types != null): continue;
					case _: throw new MacroTypeUnsupported("unsupported nested enum pattern");
				};
				final group = args[slot] == PWildcard ? ignored : named;
				group.push({slot: slot, binding: binding});
			}
			// Keep the first reachable case per constructor, matching Haxe 4.3.7 and keeping sort deterministic.
			if (!seenIndices.exists(index)) {
				seenIndices.set(index, true);
				cases.push({index: index, payload: ignored.concat(named), body: branches[i]});
			}
		}
		if (cursor != bindings.length || selectionCursor != selections.length)
			throw new MacroTypeUnsupported("inconsistent enum pattern selections");
		cases.sort((a, b) -> a.index - b.index);
		return {cases: cases, otherwise: otherwise};
	}
}

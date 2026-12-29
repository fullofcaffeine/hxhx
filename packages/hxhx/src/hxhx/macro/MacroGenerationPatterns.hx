package hxhx.macro;

import TypedGuardedPatternPlan;

/**
	Project the shared match plan onto the generation tree. Each enum decision
	binds its payloads once, before nested tests. A failed guard reuses those
	observations but does not introduce names from the next case too early.
**/
class MacroGenerationPatterns {
	final temps:MacroEnumSwitch;
	final patterns:Array<HxSwitchPattern>;
	final branches:Array<TypedExpr>;
	final guards:Array<TypedExpr>;
	final result:TyType;
	final pos:Null<HxPos>;
	final unit = TyType.fromHintText("Void");
	final intType = TyType.fromHintText("Int");
	final columns:Array<GuardedPatternRead>;
	final values = new haxe.ds.IntMap<TypedExpr>();
	final elements = new Array<TypedExpr>();
	final locals = new Array<Array<TyLocalBinding>>();
	final plan:TypedGuardedPatternPlan;

	/** Leave flat constructor tables to the direct, sorted enum writer. */
	public static function needsPlan(patterns:Array<HxSwitchPattern>):Bool {
		for (pattern in patterns)
			switch pattern {
				case PEnumValue(_) | PWildcard:
				case PEnumExtract(_, args):
					for (arg in args)
						if (!arg.match(PBind(_) | PWildcard))
							return true;
				default:
					return true;
			}
		return false;
	}

	public function new(node:TypedExpr, temps:MacroEnumSwitch) {
		this.temps = temps;
		final facts = node.getSwitchPatterns();
		final selected = facts == null ? [] : facts.getSelections();
		for (item in selected)
			if (item == null)
				throw new MacroTypeUnsupported("unresolved named pattern");
		patterns = facts == null ? node.getPatterns() : facts.projectPayloads(node.getPatterns());
		if (node.getSwitchExtractors().length != 0)
			throw new MacroTypeUnsupported("generation cannot project an extractor");
		branches = node.getSwitchBranches();
		guards = node.getSwitchGuards();
		result = node.getType();
		pos = node.getPosition();
		final bindings = node.getLocalBindings();
		var offset = 0;
		for (pattern in patterns) {
			final end = offset + TySwitchPatternBindings.occurrenceCount(pattern);
			locals.push(bindings.slice(offset, end));
			offset = end;
		}
		if (offset != bindings.length)
			throw new MacroTypeUnsupported("inconsistent pattern bindings");
		plan = TypedGuardedPatternPlan.fromSelected([for (pattern in patterns) TypedSwitchGuards.pattern(pattern)], selected, !result.isNoNormalCompletion(),
			node.getSwitchHasExhaustiveCoverage(), [for (branch in branches) !branch.getType().isNoNormalCompletion()]);
		columns = plan.getColumns();
	}

	public function lower(input:TypedExpr):TypedExpr {
		final items = new Array<TypedExpr>();
		function snapshot(expr:TypedExpr):TypedExpr {
			final temp = temps.payload(expr.getType(), items.length);
			items.push(TypedExpr.temporary(temp.getSourceName(), "", expr, unit, pos, temp));
			return TypedExpr.localRead(temp.getSourceName(), temp.getType(), pos, temp);
		}
		// Literal pairs can have different element types. Keep the individual
		// expression types and evaluate both operands before testing either one.
		if (input.getTag() == ArrayDecl && input.getExpressions().length == 2) {
			for (part in input.getExpressions())
				elements.push(snapshot(part));
		} else
			values.set(0, snapshot(input));
		items.push(decision(plan.getRoot()));
		return TypedExpr.block(items, result, pos);
	}

	function value(column:Int):TypedExpr {
		final read = values.get(column);
		if (read == null)
			throw new MacroTypeUnsupported("unobserved pattern column");
		return read;
	}

	function decision(step:GuardedPatternDecision):TypedExpr {
		return switch step {
			case Attempt(index, captures, rejected):
				final items = new Array<TypedExpr>();
				for (capture in captures) {
					final name = switch capture.source {
						case PBind(name) | PCapture(name, _): name;
						case _: throw new MacroTypeUnsupported("invalid case binding");
					};
					final binding = [for (local in locals[index]) if (local.getSourceName() == name) local][0];
					if (binding == null)
						throw new MacroTypeUnsupported("missing case binding " + name);
					items.push(TypedExpr.temporary(name, "", value(capture.column), unit, pos, binding));
				}
				final body = branches[index];
				final attempt = patterns[index].match(PGuard(_, _)) ? TypedExpr.controlBranch(guards[index], body, decision(rejected), result, pos) : body;
				if (items.length == 0)
					return attempt;
				items.push(attempt);
				TypedExpr.block(items, result, pos);
			case Test(0, IsNull, _, other) if (elements.length != 0):
				decision(other);
			case Test(0, ArrayLength(length), yes, no) if (elements.length != 0):
				decision(length == elements.length ? yes : no);
			case Test(column, ArrayLength(length), yes, no):
				final size = TypedExpr.fieldRead(value(column), "length", intType, pos);
				final check = TypedExpr.binary("==", size, TypedExpr.intLiteral(length, intType, pos), TyType.fromHintText("Bool"), pos);
				TypedExpr.controlBranch(check, decision(yes), decision(no), result, pos);
			case Read(ids, next):
				// Observe each requested element once, after its length test and before any guard can mutate the array.
				final items = new Array<TypedExpr>();
				for (id in ids)
					switch columns[id] {
						case ArrayItem(0, index) if (index < elements.length): values.set(id, elements[index]);
						case ArrayItem(parent, index):
							final array = value(parent);
							final element = switch TypedArrayLiteral.elementType(array.getType()) {
								case null: throw new MacroTypeUnsupported("array pattern requires a known element type");
								case type: type;
							};
							final read = TypedExpr.arrayAccess(array, TypedExpr.intLiteral(index, intType, pos), element, pos);
							final local = temps.payload(element, index);
							items.push(TypedExpr.temporary(local.getSourceName(), "", read, unit, pos, local));
							values.set(id, TypedExpr.localRead(local.getSourceName(), element, pos, local));
						default: throw new MacroTypeUnsupported("unsupported pattern observation");
					}
				if (items.length == 0)
					return decision(next);
				items.push(decision(next));
				TypedExpr.block(items, result, pos);
			case Test(column, IsNull, NullAccess, other):
				// For a nullable subject, null misses every constructor. The remaining
				// wildcard/bind rows still run their guards in source order.
				final subject = value(column);
				if (!subject.getType().isNullable())
					return decision(other);
				var fallback = other;
				while (true)
					switch fallback {
						case Test(id, EnumConstructor(_, _) | ArrayLength(_), _, next) if (id == column): fallback = next;
						default: break;
					}
				final check = TypedExpr.binary("==", subject, TypedExpr.nullValue(subject.getType(), pos), TyType.fromHintText("Bool"), pos);
				// A constructor-only exhaustive match has no default. Stock eval raises Null Access there.
				final onNull = fallback.match(Exhausted) ? TypedExpr.throwExpr(TypedExpr.stringLiteral("Null Access", TyType.fromHintText("String"), pos),
					pos) : decision(fallback);
				TypedExpr.controlBranch(check, onNull, decision(other), result, pos);
			case Test(column, EnumConstructor(_, _), _, _):
				constructors(column, step);
			case Test(column, test, yes, no):
				final subject = value(column);
				final constant = switch test {
					case IsNull: TypedExpr.nullValue(subject.getType(), pos);
					case IsInt(n): TypedExpr.intLiteral(n, TyType.fromHintText("Int"), pos);
					case IsString(s): TypedExpr.stringLiteral(s, TyType.fromHintText("String"), pos);
					case IsBool(b): TypedExpr.boolLiteral(b, TyType.fromHintText("Bool"), pos);
					default: throw new MacroTypeUnsupported("unsupported pattern test " + Type.enumConstructor(test));
				};
				final check = TypedExpr.binary("==", subject, constant, TyType.fromHintText("Bool"), pos);
				TypedExpr.controlBranch(check, decision(yes), decision(no), result, pos);
			case Exhausted if (result.isVoid()):
				TypedExpr.block([], unit, pos);
			default:
				throw new MacroTypeUnsupported("unsupported pattern decision " + Type.enumConstructor(step));
		}
	}

	/** Group consecutive tests of the same tag. Match the selected declaration, never its spelling alone. */
	function constructors(column:Int, first:GuardedPatternDecision):TypedExpr {
		final subject = value(column);
		final keys = new Array<HxSwitchPattern>();
		final bodies = new Array<TypedExpr>();
		final bindings = new Array<TyLocalBinding>();
		final selections = new Array<Null<TypedNamedPattern>>();
		var step = first;
		while (true)
			switch step {
				case Test(id, EnumConstructor(source, selected), matched, next) if (id == column):
					selections.push(selected);
					final args = new Array<HxSwitchPattern>();
					final types = selected.getArgumentTypes();
					switch matched {
						case Read(ids, _):
							for (child in ids)
								switch columns[child] {
									case EnumArgument(parent, _, slot) if (parent == column && types != null && slot < types.length):
										final binding = temps.payload(types[slot], slot);
										bindings.push(binding);
										values.set(child, TypedExpr.localRead(binding.getSourceName(), binding.getType(), pos, binding));
										while (args.length < slot)
											args.push(PWildcard);
										args.push(PBind(binding.getSourceName()));
									default:
										throw new MacroTypeUnsupported("invalid constructor observation");
								}
						default:
					}
					keys.push(switch source {
						case PEnumValue(_): source;
						case PEnumExtract(name, payload):
							while (args.length < payload.length)
								args.push(PWildcard);
							PEnumExtract(name, args);
						default: throw new MacroTypeUnsupported("invalid constructor selection");
					});
					bodies.push(decision(switch matched {
						case Read(_, nested): nested;
						default: matched;
					}));
					step = next;
				default:
					break;
			}
		if (!step.match(Exhausted)) {
			keys.push(PWildcard);
			bodies.push(decision(step));
		}
		final tree = TypedExpr.switchExpr(subject, keys, bodies, result, pos, bindings)
			.withSwitchPatterns(new TypedSwitchPatterns(subject.getType(), keys, selections));
		return temps.afterNullTest(tree);
	}
}

/**
	Prove that structured cases cover every constructor of the exact input enum.

	A constructor counts as covered when either:
	- one unguarded arm matches it with irrefutable patterns for all payload positions, or
	- several unguarded arms cover every combination of its primitive (non-nullable) `Bool`
	  payload positions (for example `case EUnop(op, true, e1):` and `case EUnop(op, false, e1):`
	  in `haxe.macro.Printer.printExpr`), while every non-`Bool` payload position in each
	  contributing arm is irrefutable.

	Guards, restricted non-`Bool` payloads, and `Null<Bool>` / optional `?Bool` payloads
	contribute no proof. The declaration index owns constructor identity; spellings alone
	cannot prove coverage for another enum with similarly named constructors.
 */
function proves(input:TyType, patterns:Array<HxSwitchPattern>, context:TyperContext, position:HxPos, isCapture:(String, Null<TyType>) -> Bool,
		?extractorType:HxSwitchPattern->Null<TyType>):Bool {
	if (input == null || context == null || context.getIndex() == null || patterns == null)
		return false;
	var type = input;
	while (type.isNullable())
		type = type.unwrapNull();
	final identity = type.getNominalIdentity();
	final owner = identity == null ? null : context.getIndex().getByFullName(identity.getCanonicalName());
	if (owner == null || !owner.getIsEnum())
		return false;
	final constructors = owner.getEnumDeclaration().getConstructors();
	if (constructors.length == 0)
		return false;
	final covered = new haxe.ds.StringMap<Bool>();
	final boolStates = new haxe.ds.StringMap<Array<Bool>>();
	final maxTrackedBoolArgs = 8;

	function isPrimitiveBool(argType:TyType):Bool {
		if (argType == null || argType.isNullable())
			return false;
		final revealed = TyAliasExpansion.reveal(argType);
		return revealed != null && !revealed.isNullable() && revealed.isPrimitive() && revealed.getDisplay() == "Bool";
	}

	// Bit 0 (1): covers `false`; bit 1 (2): covers `true`; 3: covers both.
	function boolPatternMask(pattern:HxSwitchPattern, argType:TyType):Int {
		if (TySwitchIrrefutable.proves(pattern, argType, isCapture, extractorType))
			return 3;
		return switch pattern {
			case PBool(false): 1;
			case PBool(true): 2;
			case PCapture(_, inner): boolPatternMask(inner, argType);
			case POr(alternatives):
				var mask = 0;
				if (alternatives != null)
					for (alternative in alternatives)
						mask = mask | boolPatternMask(alternative, argType);
				mask;
			case _: 0;
		};
	}

	function constructor(name:String, children:Array<HxSwitchPattern>, extractor:Bool, suffix:Bool = false):Void {
		final dot = name.lastIndexOf('.');
		final member = dot < 0 ? name : name.substr(dot + 1);
		if (dot >= 0) {
			final qualifier = context.resolveType(name.substr(0, dot));
			if (qualifier == null || !qualifier.getIdentity().equals(identity))
				throw new TyperError(context.getFilePath(), position, 'Invalid enum pattern ' + name + ': constructor belongs to another enum');
		}
		final selected = constructors.filter(candidate -> candidate.name == member);
		if (selected.length != 1 || (!extractor && selected[0].arity != 0))
			throw new TyperError(context.getFilePath(), position, 'Invalid enum pattern ' + name + ': constructor or payload arity differs');
		final fullArity = selected[0].arity;
		final arguments = fullArity == 0
			&& children.length == 0 ? [] : TyEnumPatternArguments.resolve(type, name, children.length, context, position, suffix);
		if (arguments == null)
			return;
		var allIrrefutable = true;
		for (index in 0...children.length) {
			if (!TySwitchIrrefutable.proves(children[index], arguments[index], isCapture, extractorType)) {
				allIrrefutable = false;
				break;
			}
		}
		if (allIrrefutable) {
			// Names are keys only within this validated declaration's complete inventory.
			covered.set(member, true);
			return;
		}
		if (covered.exists(member))
			return;
		final fullArguments = children.length == fullArity ? arguments : TyEnumPatternArguments.resolve(type, name, fullArity, context, position, false);
		if (fullArguments == null)
			return;
		final argMasks = new Array<Int>();
		for (index in 0...fullArity) {
			final argType = fullArguments[index];
			if (index < children.length) {
				final child = children[index];
				if (isPrimitiveBool(argType)) {
					final mask = boolPatternMask(child, argType);
					if (mask == 0)
						return;
					argMasks.push(mask);
				} else if (!TySwitchIrrefutable.proves(child, argType, isCapture, extractorType)) {
					return;
				}
			} else if (isPrimitiveBool(argType)) {
				// Validated omitted trailing slot (bare wildcard suffix) covers both Bool values.
				argMasks.push(3);
			}
		}
		final boolCount = argMasks.length;
		if (boolCount == 0 || boolCount > maxTrackedBoolArgs)
			return;
		final totalCombos = 1 << boolCount;
		var states = boolStates.get(member);
		if (states == null) {
			states = [for (_ in 0...totalCombos) false];
			boolStates.set(member, states);
		}
		for (combo in 0...totalCombos) {
			var matches = true;
			for (bit in 0...boolCount) {
				final needed = ((combo >> bit) & 1) == 0 ? 1 : 2;
				if ((argMasks[bit] & needed) == 0) {
					matches = false;
					break;
				}
			}
			if (matches)
				states[combo] = true;
		}
		for (entry in states)
			if (!entry)
				return;
		covered.set(member, true);
	}
	function collect(pattern:HxSwitchPattern):Void {
		switch pattern {
			case PEnumValue(name):
				constructor(name, [], false);
			case PEnumExtract(name, arguments, provenance):
				constructor(name, arguments == null ? [] : arguments, true, TyEnumPatternArguments.hasWildcardSuffix(arguments, provenance));
			case POr(alternatives):
				if (alternatives != null)
					for (alternative in alternatives)
						collect(alternative);
			case PCapture(_, inner):
				collect(inner);
			case _:
		}
	}
	for (pattern in patterns)
		collect(pattern);
	for (declaration in constructors)
		if (!covered.exists(declaration.name))
			return false;
	return true;
}
